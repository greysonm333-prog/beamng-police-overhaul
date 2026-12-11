-- pog_ballistics: vehicle-side glue of the bullet system (vehicle VM, any car that gets hit).
--
-- Loaded on demand by the GE subsystem pog_weapons_main the first time a round enters this
-- car's bounding box, in the same queued chunk as the first hit:
--   if not pog_ballistics then extensions.load("pog_ballistics") end
--   if pog_ballistics then pog_ballistics.hit({...}) end
-- Calls from GE:
--   pog_ballistics.hit(req)       trace one round through this car, apply damage, reply
--   pog_ballistics.repair()       forget leaks and glass damage (after a reset)
--   pog_ballistics.describe()     send the hit model summary to GE (debug panel)
--   pog_ballistics.shot(event, volume, pitch, weapon, interior, useFiles)   gunshot sound at this car
-- Reply: pog_weapons_main.onVehicleResult(result) through obj:queueGameEngineLua.
--
-- The geometry and damage choices are pure (pog/vehicle_hits, unit-tested). This file reads
-- node positions, applies the effects with vanilla functions, and runs slow tyre leaks.
--
-- Engine / vanilla calls (docs/weapons.md has the full list):
--   [verified in code]  obj:getPosition, obj:getNodePosition (relative to obj position;
--                       beamstate/fire use it), obj:breakBeam (engine then calls the global
--                       onBeamBroke: beamstate, wheels, powertrain, energyStorage),
--                       global onBeamDeformed(id, ratio) (main.lua), beamstate.breakBreakGroup,
--                       beamstate.deflateTire, beamstate.isTriangleBroken, beamstate.addDamage,
--                       obj:getGroupPressure / obj:setGroupPressure, powertrain.getDevice /
--                       getDevicesByType, device:applyDeformGroupDamage(amount, type),
--                       device.engineBlockNodes, energyStorage.getStorages,
--                       obj:applyForceVectorTime(cid, force, dt), sounds.playSoundOnceAtNode,
--                       obj:addParticleByNodesRelative, obj:queueGameEngineLua
--   [unverified]        that all of these behave as read when called from an extension
--                       (none was exercised in game yet); semantics of applyForceVectorTime's
--                       third argument (assumed: duration in s)
-- Every call is guarded; failures are counted and reported to GE, never raised.

-- luacheck: read globals beamstate powertrain energyStorage sounds

local M = {}

local ATMOSPHERE = 101325          -- Pa
local PSI = 6894.757               -- Pa
local FLAT_GAUGE = 0.1 * PSI       -- Pa; what vanilla deflateTire leaves in a flat tyre
local FLAT_THRESHOLD = 3 * PSI     -- Pa; a leaking tyre below this gauge pressure counts as flat
local LEAK_TAU_9MM = 25            -- s; pressure time constant for one 9 mm hole (realistic slow leak)
local REFERENCE_DIAMETER = 0.009   -- m
local ENGINE_MAIN_DAMAGE_PER_J = 1 / 100000   -- vanilla "main" engine damage per joule absorbed
local ENGINE_MAIN_DAMAGE_MAX = 0.004          -- per hit (0.01 is the vanilla full scale); hit_tuning's
                                              -- ENGINE_HIT_MAX_J / ENGINE_DEAD_J mirror these two numbers
local ENGINE_OIL_DAMAGE_PER_J = 1 / 200000    -- oil pan leak damage per joule (x10 = kg/s leak)
local ENGINE_OIL_DAMAGE_MAX = 0.005
local SOUND_VOLUME = 0.8
local GLASS_PARTICLES = 6
local SHATTER_PARTICLES = 20
local DEFAULT_NODE_MASS = 1.5      -- kg, if a node has no nodeWeight

local B, D, H, Tune = nil, nil, nil, nil
local passPanes -- defined with the player gun code below
local findPane -- defined with the window code below
local loadError = nil

local model = nil
local modelMs = 0
local glassDamage = {}             -- pane -> accumulated damage (1 = gives way), see vehicle_hits
local openPanes = {}               -- pane -> true while the player has that window down (rounds pass)
local leaks = {}                   -- wheelId -> { pg, tau, holes, name }
local tuneCounters = {}            -- hit counts for the softer player-car rules (pog_lib/hit_tuning)
local stats = { hits = 0, lastMs = 0, maxMs = 0, errors = 0, lastError = nil, effects = {} }

local function requireAll()
  if H then return true end
  local ok, err = pcall(function()
    B = require("pog_lib/ballistics")
    D = require("pog_lib/ballistics_data")
    H = require("pog_lib/vehicle_hits")
    Tune = require("pog_lib/hit_tuning")
    -- a shadowed module path returns some other table: fail loudly instead of crashing later
    assert(type(B) == "table" and B.rng and B.impact, "pog_lib/ballistics is not the ballistics module")
    assert(type(D) == "table" and D.weapon, "pog_lib/ballistics_data is not the data module")
    assert(type(H) == "table" and H.build and H.trace, "pog_lib/vehicle_hits is not the hit model")
    assert(type(Tune) == "table" and Tune.temper, "pog_lib/hit_tuning is not the damage rules module")
  end)
  if not ok then
    loadError = tostring(err)
    B, D, H, Tune = nil, nil, nil, nil
    return false
  end
  return true
end

local function clock()
  return os.clock()
end

local GSmod = nil
-- Loaded on first use so a missing data file can only cost the gunshot files, never the hit model.
local function requireGunSound()
  if GSmod == nil then
    local ok, mod = pcall(require, "pog_lib/gun_sound")
    GSmod = ok and type(mod) == "table" and mod.file and mod or false
  end
  return GSmod or nil
end

local function fail(what, err)
  stats.errors = stats.errors + 1
  stats.lastError = what .. ": " .. tostring(err)
end

local function guard(what, fn, ...)
  local ok, res = pcall(fn, ...)
  if not ok then
    fail(what, res)
    return nil
  end
  return res
end

local function sendGE(chunk)
  guard("queueGameEngineLua", function() obj:queueGameEngineLua(chunk) end)
end

-- Model ----------------------------------------------------------------------------------------------

local function source()
  local engines, storages = {}, {}
  if powertrain and powertrain.getDevicesByType then
    local devs = guard("getDevicesByType", powertrain.getDevicesByType, "combustionEngine") or {}
    for _, dev in pairs(devs) do
      if type(dev) == "table" and type(dev.engineBlockNodes) == "table" and #dev.engineBlockNodes > 0 then
        engines[#engines + 1] = { name = dev.name, blockNodes = dev.engineBlockNodes }
      end
    end
  end
  if energyStorage and energyStorage.getStorages then
    local all = guard("getStorages", energyStorage.getStorages) or {}
    for name, s in pairs(all) do
      if type(s) == "table" and s.type == "fuelTank" and s.breakTriggerBeam then
        storages[#storages + 1] = { name = name, triggerBeams = s.breakTriggerBeam }
      end
    end
  end
  return { nodes = v.data.nodes, beams = v.data.beams, triangles = v.data.triangles, wheels = v.data.wheels,
    engines = engines, storages = storages }
end

local function ensureModel()
  if model then return model end
  if not requireAll() then return nil end
  local t0 = clock()
  model = guard("build", H.build, source())
  modelMs = (clock() - t0) * 1000
  return model
end

local base = { x = 0, y = 0, z = 0 }
local function posOf(cid)
  local p = obj:getNodePosition(cid)
  if not p then return nil end
  return { x = base.x + p.x, y = base.y + p.y, z = base.z + p.z }
end

local function refreshBase()
  local p = obj:getPosition()
  base = { x = p.x, y = p.y, z = p.z }
  return base
end

-- Effects --------------------------------------------------------------------------------------------

local function count(kind)
  stats.effects[kind] = (stats.effects[kind] or 0) + 1
end

local function pressureGroupOf(wheelId)
  local w = v.data.wheels and v.data.wheels[wheelId]
  if not w or not w.pressureGroup or not v.data.pressureGroups then return nil end
  return v.data.pressureGroups[w.pressureGroup], w.name
end

local function puncture(e, settings)
  local pg, name = pressureGroupOf(e.wheelId)
  -- e.leak / e.tauScale: the softer rules for the player's car (hit_tuning) override the settings
  local mode = e.leak or settings.tireLeak
  if mode == "instant" or pg == nil then
    guard("deflateTire", beamstate.deflateTire, e.wheelId)
    return
  end
  local holeArea = ((e.diameter or REFERENCE_DIAMETER) / REFERENCE_DIAMETER) ^ 2
  local leak = leaks[e.wheelId] or { pg = pg, holes = 0, name = name }
  leak.holes = leak.holes + holeArea
  leak.tau = LEAK_TAU_9MM / leak.holes * (settings.tireLeakTauScale or 1) * (e.tauScale or 1)
  leaks[e.wheelId] = leak
end

local function nodeMass(cid)
  local n = v and v.data and v.data.nodes and v.data.nodes[cid]
  local m = n and tonumber(n.nodeWeight)
  return (m and m > 0) and m or DEFAULT_NODE_MASS
end

-- Realistic dents push with the round's momentum (e.impulse, N s); small dents kick the hit nodes by a
-- velocity (e.kick, m/s) so the push scales with each node's mass. Both are split by barycentric weight
-- and applied as a force over e.duration with obj:applyForceVectorTime(cid, force, seconds).
local function dent(e)
  local w = e.weights
  for i, cid in ipairs(e.nodes) do
    local share = w[i] or 0
    if share > 0 then
      local j = e.impulse
      if e.kick then
        local m = nodeMass(cid)
        j = { x = e.kick.x * m, y = e.kick.y * m, z = e.kick.z * m }
      end
      local k = share / e.duration
      local f = vec3(j.x * k, j.y * k, j.z * k)
      guard("applyForceVectorTime", function() obj:applyForceVectorTime(cid, f, e.duration) end)
    end
  end
  stats.dentNodes = (stats.dentNodes or 0) + #e.nodes
end

-- Glass (Greyson, run 4): splinter = side glass gets the car's cracked-windshield material through
-- obj:switchMaterial(msc, mat) [verified: vanilla material.lua], a windshield its own via triggerDeformGroup.
-- Shatter = vanilla breaking: beamstate.breakBreakGroup on the pane's glass-only breakGroup (shard material,
-- glass sound and particles), or only the damaged material if the pane has no such group. Never the door's
-- structure beams (run 3). Lights with no beams of their own (trunk/tailgate lights) use their deformGroup.
local triggered = {}       -- deformGroup -> true once switched (until repair)
local function triggerOnce(group)
  if not group or triggered[group] then return end
  triggered[group] = true
  if beamstate and beamstate.triggerDeformGroup then
    guard("triggerDeformGroup", beamstate.triggerDeformGroup, group)
  end
end

local spidered = {}        -- msc -> true while it shows our cracked material (vanilla resets don't know it)
local brokenGroups = {}    -- breakGroup -> true once broken by a round
local function spiderPane(e)
  if not (e.spiderMat and e.mscs and #e.mscs > 0) then
    triggerOnce(e.pane) -- no cracked windshield material on this car: its own damaged look
    return
  end
  for _, msc in ipairs(e.mscs) do
    if not spidered[msc] then
      spidered[msc] = true
      guard("switchMaterial", function() obj:switchMaterial(msc, e.spiderMat) end)
    end
  end
end

local function shatterPane(e)
  triggerOnce(e.pane)
  if e.breakGroup and not brokenGroups[e.breakGroup] then
    brokenGroups[e.breakGroup] = true
    guard("breakBreakGroup", beamstate.breakBreakGroup, e.breakGroup)
  end
end

local function engineDamage(e)
  local dev = powertrain and powertrain.getDevice and guard("getDevice", powertrain.getDevice, e.device)
  if not dev or not dev.applyDeformGroupDamage then return end
  local j = e.joules or 0
  local scale = e.scale or 1 -- below 1 on the player's car (hit_tuning)
  guard("engine main damage", function()
    dev:applyDeformGroupDamage(math.min(ENGINE_MAIN_DAMAGE_MAX, j * ENGINE_MAIN_DAMAGE_PER_J) * scale, "main")
  end)
  guard("engine oil damage", function()
    dev:applyDeformGroupDamage(math.min(ENGINE_OIL_DAMAGE_MAX, j * ENGINE_OIL_DAMAGE_PER_J) * scale, "oilPan")
  end)
end

-- A slow fuel leak (the player's car, hit_tuning): the tank loses capacity / drainS litres per second.
-- Vanilla fuelTank.lua drains storage.currentLeakRate every frame (its own onBreak sets it to capacity / 60);
-- we set the same field to a smaller rate and never lower a leak the tank already has.
-- [verified in game Lua 0.40.6: field read in energyStorage/fuelTank.lua updateGFX; unverified in game]
local function fuelLeak(e)
  local all = energyStorage and energyStorage.getStorages and guard("getStorages", energyStorage.getStorages)
  local storage = all and all[e.storage]
  if type(storage) ~= "table" or type(storage.capacity) ~= "number" or (e.drainS or 0) <= 0 then return end
  local rate = storage.capacity / e.drainS
  if rate > (storage.currentLeakRate or 0) then storage.currentLeakRate = rate end
end

local function apply(e, settings)
  count(e.type)
  if e.type == "puncture" then
    puncture(e, settings)
  elseif e.type == "breakGroup" then
    guard("breakBreakGroup", beamstate.breakBreakGroup, e.group)
  elseif e.type == "breakBeam" then
    guard("breakBeam", function() obj:breakBeam(e.beamCid) end)
  elseif e.type == "deformBeam" then
    local fn = rawget(_G, "onBeamDeformed")
    if fn then guard("onBeamDeformed", fn, e.beamCid, 1) end
  elseif e.type == "engineDamage" then
    engineDamage(e)
  elseif e.type == "dent" then
    dent(e)
  elseif e.type == "glassCrack" then
    if e.kind == "glass" then spiderPane(e) else triggerOnce(e.pane) end
  elseif e.type == "glassShatter" then
    shatterPane(e)
  elseif e.type == "deformGroup" then
    triggerOnce(e.group)
  elseif e.type == "fuelLeak" then
    fuelLeak(e)
  end -- "spared": the part held, nothing to apply
end

local playImpact      -- defined with the sound file code below
local anchorNear      -- likewise: the node a sound plays at (nearest corner of the car to a point)
local impactSoundLib  -- pog_lib/impact_sound, or nil

local DRIP_REPEAT_S = 8 -- s: a holed tank drips once per this long, however many more rounds hit it
local lastDripT = -math.huge

-- Delayed sounds (pending): a hit far from the listener is heard late (settings.soundDelay, set by GE from the
-- distance: sound travels 343 m/s), and a hit's follow-ups (pog_lib/impact_sound.followUps) come a moment
-- after it. Played from updateGFX.
local pendingSounds = {}
local soundClock -- defined with the gunshot code below (wall clock)
local function later(delay, fn)
  if (delay or 0) <= 0 then return fn() end
  pendingSounds[#pendingSounds + 1] = { at = soundClock() + delay, fn = fn }
end

local function feedback(res, settings, energyJ)
  -- sound + particles at the first crossing (cheap, one per hit)
  local c = res.crossings[1]
  local hole = res.holes[1]
  local nodes = hole and hole.nodes
  if not c then return end
  local kind = c.kind
  local shattered = false
  for _, e in ipairs(res.effects) do
    if e.type == "glassShatter" then shattered = true end
  end
  local inside = settings.listenerInside == true
  local delay = tonumber(settings.soundDelay) or 0
  -- the mod's own impact sound (GE asks for it with settings.impactFiles): each part of the car its own, the
  -- cabin version when the listener sits in this car; glass keeps the game's recordings, and so does any hit
  -- whose file cannot be played
  local IS = settings.impactFiles and impactSoundLib() or nil
  local own = IS and IS.forCarHit(kind, c.result, shattered, inside, energyJ, c.rim)
  local gain = tonumber(settings.impactGain) or 1
  if not nodes and c.kind == "glass" and shattered then
    -- a shattering side window leaves no hole record; use the triangle's nodes for sound + particles
    nodes = res.shatterNodes
  end
  -- the game's event at the hole: glass, lights, mirrors, and any hit whose own file cannot be played
  local function gameEvent()
    if not (nodes and sounds and sounds.playSoundOnceAtNode) then return end
    guard("playSoundOnceAtNode", sounds.playSoundOnceAtNode, D.impactSoundFor(kind, shattered, math.random()),
      nodes[1], SOUND_VOLUME * gain, D.IMPACT_PITCH[kind] or 1.4)
  end
  if own and IS.variants(own) > 0 then
    -- at the corner of the car nearest the hit (the cabin version at the driver's head when he sits in it)
    local at = anchorNear(c.pos)
    later(delay, function()
      if not playImpact(own, inside, IS.volume(own) * gain, nil, at) then gameEvent() end
    end)
  else
    later(delay, gameEvent)
  end
  if IS then
    local now = soundClock()
    for _, f in ipairs(IS.followUps(res.crossings, res.effects, inside)) do
      local isDrip = f.name == "drip_ext"
      if not isDrip or now - lastDripT >= DRIP_REPEAT_S then
        if isDrip then lastDripT = now end
        local cc = f.crossing and res.crossings[f.crossing] or c
        local at = anchorNear(cc.pos)
        local fInside = inside and f.name:sub(-4) == "_int"
        later(delay + f.delay, function() playImpact(f.name, fInside, IS.volume(f.name) * f.gain * gain, nil, at) end)
      end
    end
  end
  if nodes then
    -- No particle on metal: the game's spark (BNGP_1) read as a little flame on the panel; Greyson asked
    -- for it to go (2026-12-10). Paint chips and drawn sparks come from pog_lib/impact_fx on the GE side.
    if kind == "windshield" or kind == "glass" then
      local n = (shattered and kind == "glass") and SHATTER_PARTICLES or GLASS_PARTICLES
      guard("particles", function()
        obj:addParticleByNodesRelative(nodes[1], nodes[2], 0.5, D.PARTICLES.glass1, 0, n)
      end)
    elseif kind == "plastic" then
      guard("particles", function()
        obj:addParticleByNodesRelative(nodes[1], nodes[2], 0.5, D.PARTICLES.plastic, 0, 1)
      end)
    end
  end
end

-- GE calls --------------------------------------------------------------------------------------------

-- Hit request (pog_ballistics.hit, below):
-- req = { id, origin, dir, length, mass, diameter, speed, vehPos (GE-time car position, for
--         latency compensation), seed, settings = { dentScale, thicknessScale, tireLeak,
--         tireLeakTauScale, sideGlassShatterJ, sideGlassMinHits, rearGlassMinHits, windshieldBreakJ,
--         smallDents, maxCrossings,
--         applyDamage } }
local function replyError(req, err)
  local msg = tostring(err)
  local chunk = string.format("{id=%d,vehId=%d,ok=false,error=%q}", tonumber(req and req.id) or 0,
    tonumber(obj:getID()) or 0, msg)
  sendGE(string.format("if pog_weapons_main then pog_weapons_main.onVehicleResult(%s) end", chunk))
end

local hitImpl

--- Trace one round through this car (see hitImpl). Never raises: any error goes back to GE as a failed
-- reply, so GE counts it (Perf tab, report) instead of waiting for a timeout.
function M.hit(req)
  local ok, err = pcall(hitImpl, req)
  if not ok then
    fail("hit", err)
    replyError(req, err)
  end
end

-- Gunshot sound ------------------------------------------------------------------------------------------

local gunBank = {}   -- bank key -> { voices = { { snd, busyUntil } }, failed = bool }
local wallClock = rawget(os, "clockhp") or os.clock -- BeamNG wall clock (vanilla inputTests.lua)
soundClock = function() return wallClock() end

local function refNode()
  local refs = v and v.data and v.data.refNodes and v.data.refNodes[0]
  return refs and (refs.ref or refs.leftCorner) or 0
end

-- The driver's head node (pog_lib/driver_camera: the driver camera, where the driver dummy's eyes are) or nil.
local DCmod = nil
local function driverCam()
  if DCmod == nil then
    local ok, m = pcall(require, "pog_lib/driver_camera")
    DCmod = ok and m or false
  end
  return DCmod and v and DCmod.find(v.data) or nil
end

-- Driver's eye node, else ref.
local function eyeNode()
  local c = driverCam()
  return c and c.cid or refNode()
end

-- Sound anchors (pog_lib/sound_anchor): the reference node and the car's 8 corner nodes, picked on first use.
-- Greyson 2026-12-10: gunshots come from the point of firing, impacts from the point of impact.
local SAmod = nil
local anchors = nil

--- The node a sound plays at: the anchor nearest `pos` (world), the reference node without a point.
anchorNear = function(pos)
  if type(pos) ~= "table" or not pos.x then return refNode() end
  if SAmod == nil then
    local ok, m = pcall(require, "pog_lib/sound_anchor")
    SAmod = ok and type(m) == "table" and m.nearest and m or false
  end
  if not SAmod then return refNode() end
  if not anchors then
    local list = {}
    for _, n in pairs((v and v.data and v.data.nodes) or {}) do
      local p = type(n) == "table" and n.cid and obj:getNodePosition(n.cid)
      if p then list[#list + 1] = { cid = n.cid, x = p.x, y = p.y, z = p.z } end
    end
    anchors = SAmod.pick(list, refNode())
  end
  refreshBase()
  return SAmod.nearest(anchors, posOf, pos)
end

local MIN_MIX_VOLUME = 0.03 -- a cross-fade half quieter than this is not played
local lastVariant = {} -- "ext:<weapon>" -> variant played last (the next shot picks another)
local failedSound = {} -- "ext:<weapon>" -> true once a file of it could not be loaded

-- Play one of our recorded gunshot files (a random variant) on a pooled source.
-- obj:createSFXSource(file, description, profile, node) is how vanilla sounds.lua builds sources from sound
-- files (.sbeam banks, beam soundFile); it returns nil when the file or description is unusable, which marks
-- this file failed so the caller falls back.
-- Playback: setVolumePitch + cutSFX + playSFX, the pattern of vanilla playSoundSkipAI/radiator fan.
-- [verified in game Lua 0.40.6: calls and nil check; run 5 log: shots heard, no source failure]
local function playGunFile(weapon, interior, volume, atNode)
  local GS = requireGunSound()
  if not GS then return false end
  local variants = GS.variants(weapon, interior)
  if variants == 0 then return false end
  local lastKey = (interior == "cab" and "cab:" or (interior and "int:" or "ext:")) .. weapon
  if failedSound[lastKey] then return false end
  local n = GS.pickVariant(variants, math.random(), lastVariant[lastKey])
  lastVariant[lastKey] = n
  local file, length, key = GS.file(weapon, interior, n)
  if not file then return false end
  local node = interior and eyeNode() or atNode or refNode()
  key = key .. "@" .. tostring(node) -- sources are fixed to their node: one pool per node
  local entry = gunBank[key]
  if not entry then
    entry = { voices = {}, failed = false }
    gunBank[key] = entry
  end
  if entry.failed then return false end
  local t = wallClock()
  local i = GS.pickVoice(entry, t)
  if i == "new" then
    local profile = string.format("pogGun_%s_%d_%d", key:gsub("@", "_n"), #entry.voices + 1, obj:getID())
    local snd = guard("createSFXSource", function()
      return obj:createSFXSource(file, GS.DESCRIPTION, profile, node)
    end)
    if snd == nil then
      entry.failed = true
      failedSound[lastKey] = true -- one unusable file: this weapon falls back for good (no retry per shot)
      stats.soundFailures = (stats.soundFailures or 0) + 1
      fail("gunSound", "createSFXSource returned nil for " .. file)
      return false
    end
    entry.voices[#entry.voices + 1] = { snd = snd, busyUntil = 0 }
    i = #entry.voices
  end
  local snd = entry.voices[i].snd
  local pitch = GS.pitch(math.random())
  local ok = guard("playGunFile", function()
    obj:setVolumePitch(snd, volume, pitch)
    obj:cutSFX(snd)
    obj:playSFX(snd)
    return true
  end)
  if not ok then return false end
  GS.occupy(entry, i, t, length, pitch)
  stats.gunSounds = (stats.gunSounds or 0) + 1
  return true
end

-- Impact sounds ------------------------------------------------------------------------------------------

local IMPACT_PITCH_JITTER = 0.06 -- +-6 % per hit, so a burst into one panel is not one sample repeated
local impactBank = {}  -- "<name>_<n>:in|out" -> { voices = { { snd, busyUntil } }, failed = bool }
local lastImpact = {}  -- sound name -> variant played last
local impactLib = nil  -- pog_lib/impact_sound once loaded, false if it cannot be

impactSoundLib = function()
  if impactLib == nil then
    local ok, mod = pcall(require, "pog_lib/impact_sound")
    impactLib = (ok and type(mod) == "table" and mod.forCarHit) and mod or false
    if not impactLib then fail("impactSound", ok and "pog_lib/impact_sound is not the impact sound module" or mod) end
  end
  return impactLib or nil
end

-- Play one of the mod's impact sound files (a random variant, never the one played last) on a pooled source
-- at this car: at the driver's head when the listener sits inside (`inside`), else at the reference node.
-- The same engine calls as playGunFile above. Returns false when nothing was played (unknown sound, file
-- unusable), so the caller can fall back to a game event.
playImpact = function(name, inside, volume, pitchScale, atNode)
  local IS, GS = impactSoundLib(), requireGunSound()
  if not IS or not GS then return false end
  local variants = IS.variants(name)
  if variants == 0 then return false end
  local n = GS.pickVariant(variants, math.random(), lastImpact[name])
  lastImpact[name] = n
  local file, length, key = IS.file(name, n)
  local node = inside and eyeNode() or atNode or refNode()
  local bankKey = key .. (inside and ":in" or ":out") .. "@" .. tostring(node)
  local entry = impactBank[bankKey]
  if not entry then
    entry = { voices = {}, failed = false }
    impactBank[bankKey] = entry
  end
  if entry.failed then return false end
  local t = wallClock()
  local i = GS.pickVoice(entry, t)
  if i == "new" then
    local profile = string.format("pogHit_%s_%s_n%s_%d_%d", key, inside and "in" or "out", tostring(node),
      #entry.voices + 1, obj:getID())
    local snd = guard("createSFXSource", function()
      return obj:createSFXSource(file, GS.DESCRIPTION, profile, node)
    end)
    if snd == nil then
      entry.failed = true -- this file falls back for good (no retry per hit)
      stats.soundFailures = (stats.soundFailures or 0) + 1
      fail("impactSound", "createSFXSource returned nil for " .. file)
      return false
    end
    entry.voices[#entry.voices + 1] = { snd = snd, busyUntil = 0 }
    i = #entry.voices
  end
  local snd = entry.voices[i].snd
  local pitch = (pitchScale or 1) * (1 + (2 * math.random() - 1) * IMPACT_PITCH_JITTER)
  local ok = guard("playImpactFile", function()
    obj:setVolumePitch(snd, volume, pitch)
    obj:cutSFX(snd)
    obj:playSFX(snd)
    return true
  end)
  if not ok then return false end
  GS.occupy(entry, i, t, length, pitch)
  stats.impactSounds = (stats.impactSounds or 0) + 1
  return true
end

--- A named impact sound at this car, for sounds the GE side places (a round hitting the world near the
-- player, the snap of a near miss): pog_lib/impact_sound name, the caller's volume (the sound's own volume is
-- applied on top), a pitch factor, and whether the listener sits inside this car.
function M.impactSound(name, volume, pitch, inside)
  local IS = impactSoundLib()
  if not IS or IS.variants(name) == 0 then return end
  playImpact(name, inside == true, (volume or 1) * IS.volume(name), pitch)
end

--- Gunshot sound at this car (the shooter). With useFiles and a weapon that has one, a recorded gunshot
-- (inside-the-car version when the camera is in this car), else the placeholder event: an exhaust
-- backfire crack pitched per weapon (vanilla has no gun sounds), at the reference node.
-- outsideMix (0..1, optional): how far the listener is out of the car (head out of the window). The inside
-- and outside versions play together, equal-power cross-faded, so leaning out changes the sound gradually.
-- muzzle (world {x, y, z}, optional): where the round left; the outside version plays at the car's corner node
-- nearest it (pog_lib/sound_anchor), the inside version at the driver's head.
-- cabVolume (optional): volume of the inside version (the "cabin gunshot loudness" slider), else volume.
-- delay (s, optional): a listener far from the shooter hears the bang this much later (sound at 343 m/s).
-- The inside version is the window-up one ("cab": the blast trapped in the cabin) while every window of this car
-- is up and whole, the window-down one ("int") once one is open or broken.
function M.shot(event, volume, pitch, weapon, interior, useFiles, outsideMix, muzzle, cabVolume, delay)
  volume = volume or 1
  local at = anchorNear(muzzle) -- the outside sound comes from the corner of the car nearest the muzzle
  -- the window state is read when the shot is fired, the sound may come later (a far listener)
  local inKind = next(passPanes()) == nil and "cab" or "int"
  later(tonumber(delay) or 0, function()
    if useFiles and weapon then
      local mix = tonumber(outsideMix) or (interior and 0 or 1)
      mix = math.max(0, math.min(1, mix))
      local vIn = (tonumber(cabVolume) or volume) * math.cos(mix * math.pi / 2)
      local vOut = volume * math.sin(mix * math.pi / 2)
      stats.lastCabin = inKind
      local played = false
      if vIn >= MIN_MIX_VOLUME then played = playGunFile(weapon, inKind, vIn) or played end
      if vOut >= MIN_MIX_VOLUME then played = playGunFile(weapon, false, vOut, at) or played end
      if played then return end
    end
    if not (sounds and sounds.playSoundOnceAtNode) then return end
    guard("shotSound", sounds.playSoundOnceAtNode, event, at, volume, pitch or 1)
  end)
end

hitImpl = function(req)
  local t0 = clock()
  local reply = { id = req.id, vehId = obj:getID(), ok = false }
  if not ensureModel() then
    reply.error = loadError or stats.lastError or "no model"
    sendGE(string.format("if pog_weapons_main then pog_weapons_main.onVehicleResult(%s) end",
      B and B.encode(reply) or string.format("{id=%d,ok=false,error=%q}", req.id or 0, reply.error)))
    return
  end
  local settings = req.settings or {}
  local p = refreshBase()
  local origin = req.origin
  if req.vehPos then
    -- the car moved between GE's test and now: shift the ray with it
    origin = { x = origin.x + p.x - req.vehPos.x, y = origin.y + p.y - req.vehPos.y,
      z = origin.z + p.z - req.vehPos.z }
  end
  local opts = {
    rand = B.rng(req.seed or 1), thicknessScale = settings.thicknessScale, dentScale = settings.dentScale,
    glassDamage = glassDamage, openPanes = passPanes(), sideGlassShatterJ = settings.sideGlassShatterJ,
    sideGlassMinHits = settings.sideGlassMinHits, rearGlassMinHits = settings.rearGlassMinHits,
    windshieldBreakJ = settings.windshieldBreakJ, smallDents = settings.smallDents,
    maxCrossings = settings.maxCrossings,
    isTriBroken = beamstate and beamstate.isTriangleBroken and function(cid)
      local ok, broken = pcall(beamstate.isTriangleBroken, cid)
      return ok and broken
    end or nil,
  }
  local res = guard("trace", H.trace, model, posOf, { origin = origin, dir = req.dir, length = req.length },
    { mass = req.mass, diameter = req.diameter }, req.speed, opts)
  if res then
    -- the softer rules for the player's car rewrite the damaging effects of this hit (GE names the profile)
    if settings.profile and settings.applyDamage ~= false then
      res.effects = Tune.temper(res.effects, settings.profile, tuneCounters)
    end
    if settings.applyDamage ~= false then
      for _, e in ipairs(res.effects) do apply(e, settings) end
      local absorbed = 0
      for _, c in ipairs(res.crossings) do absorbed = absorbed + (c.absorbed or 0) end
      if beamstate and beamstate.addDamage and absorbed > 0 then guard("addDamage", beamstate.addDamage, absorbed) end
      feedback(res, settings, 0.5 * (req.mass or 0) * (req.speed or 0) ^ 2)
    end
    reply.ok = true
    reply.stopped = res.stopped
    reply.exit = res.exit
    reply.tested = res.tested
    reply.candidates = res.candidates
    reply.shift = { x = origin.x - req.origin.x, y = origin.y - req.origin.y, z = origin.z - req.origin.z }
    reply.crossings = {}
    for i, c in ipairs(res.crossings) do
      reply.crossings[i] = { pos = c.pos, normal = c.normal, kind = c.kind, result = c.result,
        speedIn = c.speedIn, speedOut = c.speedOut, absorbed = c.absorbed, grazing = c.grazing, group = c.group,
        glassDamage = c.glassDamage, shattered = c.shattered, rim = c.rim }
    end
    reply.holes = {}
    for i, h in ipairs(res.holes) do
      reply.holes[i] = { kind = h.kind, group = h.group, nodes = h.nodes, bary = h.bary, normal = h.normal,
        pos = h.pos, exit = h.exit, normalSign = h.normalSign }
    end
    reply.effects = {}
    for i, e in ipairs(res.effects) do
      reply.effects[i] = { type = e.type, kind = e.kind, group = e.group, wheelId = e.wheelId, device = e.device,
        hits = e.hits, needed = e.needed, holes = e.holes }
    end
    -- positions relative to the car so GE can place them on the car as it is when the reply lands
    reply.carPos = p
  else
    reply.error = stats.lastError
  end
  local ms = (clock() - t0) * 1000
  stats.hits = stats.hits + 1
  stats.lastMs = ms
  if ms > stats.maxMs then stats.maxMs = ms end
  reply.ms = ms
  reply.modelMs = modelMs
  reply.errors = stats.errors
  reply.lastError = stats.lastError
  sendGE(string.format("if pog_weapons_main then pog_weapons_main.onVehicleResult(%s) end", B.encode(reply)))
end

function M.repair()
  pendingSounds = {}
  for msc in pairs(spidered) do guard("resetMaterials", function() obj:resetMaterials(msc) end) end
  spidered = {}
  brokenGroups = {}
  glassDamage = {}
  triggered = {}
  openPanes = {}
  leaks = {}
  if Tune then Tune.reset(tuneCounters) end
  model = nil
end

--- Send the hit model summary and stats to GE (debug panel).
function M.describe()
  local info = { vehId = obj:getID(), loadError = loadError }
  if ensureModel() then
    info.tris = #model.tris
    info.counts = model.counts
    info.components = {}
    for i, c in ipairs(model.components) do
      info.components[i] = { kind = c.kind, group = c.group, device = c.device, storage = c.storage, nodes = #c.nodes }
    end
    info.groups = model.groups
    info.modelMs = modelMs
  end
  info.stats = stats
  local l = {}
  for wid, leak in pairs(leaks) do l[#l + 1] = { wheelId = wid, name = leak.name, tau = leak.tau } end
  info.leaks = l
  sendGE(string.format("if pog_weapons_main then pog_weapons_main.onVehicleInfo(%s) end", B and B.encode(info)
    or "{}"))
end

-- Vehicle hooks --------------------------------------------------------------------------------------

local function runPendingSounds()
  local now, keep = soundClock(), {}
  for _, p in ipairs(pendingSounds) do
    if p.at <= now then guard("pendingSound", p.fn) else keep[#keep + 1] = p end
  end
  pendingSounds = keep
end

function M.updateGFX(dt)
  if pendingSounds[1] then runPendingSounds() end
  if next(leaks) == nil or dt <= 0 then return end
  for wid, leak in pairs(leaks) do
    local p = guard("getGroupPressure", function() return obj:getGroupPressure(leak.pg) end)
    if p then
      local gauge = p - ATMOSPHERE
      if gauge <= FLAT_THRESHOLD then
        guard("setGroupPressure", function() obj:setGroupPressure(leak.pg, ATMOSPHERE + FLAT_GAUGE) end)
        local w = wheels and wheels.wheels and wheels.wheels[wid]
        if w then w.isTireDeflated = true end
        leaks[wid] = nil
      else
        local newGauge = gauge * math.exp(-dt / leak.tau)
        guard("setGroupPressure", function() obj:setGroupPressure(leak.pg, ATMOSPHERE + newGauge) end)
      end
    else
      leaks[wid] = nil
    end
  end
end

-- Player gun (GE pog_weapons_gun) -----------------------------------------------------------------------

local function vec(t) return t and { x = t.x, y = t.y, z = t.z } or nil end

--- Car axes: forward / up (obj:getDirectionVector / getDirectionVectorUp) and right = forward x up.
local function axes()
  local okD, d = pcall(function() return obj:getDirectionVector() end)
  local okU, u = pcall(function() return obj:getDirectionVectorUp() end)
  local f, up = okD and vec(d), okU and vec(u)
  if not (f and up) then return nil end
  local r = { x = f.y * up.z - f.z * up.y, y = f.z * up.x - f.x * up.z, z = f.x * up.y - f.y * up.x }
  local l = math.sqrt(r.x * r.x + r.y * r.y + r.z * r.z)
  if l < 1e-6 then return nil end
  return { fwd = f, up = up, right = { x = r.x / l, y = r.y / l, z = r.z / l } }
end

local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end

--- The driver's eye, relative to the car position: the driver camera node (pog_lib/driver_camera), with the
-- side it sits on. Returns { rel, side (+1 right / -1 left of the car's centre line), axes, source } or nil.
local function eye()
  local ax = axes()
  if not ax then return nil end
  local cam = driverCam()
  local rel = cam and obj:getNodePosition(cam.cid)
  if not rel then return nil end
  rel = vec(rel)
  local lat = dot(rel, ax.right)
  return { rel = rel, side = lat >= 0 and 1 or -1, axes = ax, source = cam.source }
end

local function paneBroken(name, pane)
  if (glassDamage[name] or 0) >= 1 then return true end
  local bb = beamstate and beamstate.brokenBreakGroups
  return pane.breakGroup ~= nil and type(bb) == "table" and bb[pane.breakGroup] == true
end

--- Panes rounds fly through: the player's open windows and side windows already broken (by us or a crash).
passPanes = function()
  local out = {}
  for name in pairs(openPanes) do out[name] = true end
  for name, pane in pairs(model and model.glass or {}) do
    if pane.kind == "glass" and paneBroken(name, pane) then out[name] = true end
  end
  return out
end

--- The driver's eye for the player gun's hidden muzzle: offsets from the car position along the car's forward,
-- right and up axes, and the side it sits on. Replies pog_weapons_gun.onEye({ id, vehId, found, f, r, u, side }).
function M.eyeInfo(id)
  local reply = { id = id, vehId = obj:getID(), found = false }
  local ok, err = pcall(function()
    local e = eye()
    if not e then return end
    reply.found = true
    reply.f, reply.r, reply.u = dot(e.rel, e.axes.fwd), dot(e.rel, e.axes.right), dot(e.rel, e.axes.up)
    reply.side = e.side
    reply.source = e.source
    -- the driver's door glass, so the gun hand sits just outside it (Greyson 2026-12-11: "aligned with the
    -- dummy's head, and like half a foot outside the window"): its centre across the car
    if ensureModel() then
      local p = refreshBase()
      local _, pane = findPane("driver", p)
      local c = pane and H.centreAndRadius(pane.nodes, posOf, 0, math.huge)
      if c then
        local rel = { x = c.x - p.x, y = c.y - p.y, z = c.z - p.z }
        reply.glassR = math.abs(dot(rel, e.axes.right))
      end
    end
  end)
  if not ok then
    fail("eyeInfo", err)
    reply.error = tostring(err)
  end
  sendGE(string.format("if pog_weapons_gun then pog_weapons_gun.onEye(%s) end", B and B.encode(reply)
    or string.format("{id=%d,vehId=%d,found=false}", tonumber(id) or 0, obj:getID())))
end

M.FRONT_BONUS = 0.25 -- m: a pane named like a front door window wins over a rear one this much closer

--- The driver's or front passenger's side window: the side glass on the eye's side (driver) or the other
-- side, whose centre is nearest the eye along the car (front door glass sits beside the driver).
-- All positions relative to the car position (its ref node, on the centre line). panes = { name -> pane },
-- centreOf(pane) -> relative centre, eyeRel, side = +1/-1 (eye right/left of the centre line), ax = axes.
M.REAR_MAX_LATERAL = 0.6 -- m: a rear window pane sits within this of the centre line

function M.choosePane(panes, centreOf, eyeRel, side, ax, which)
  local wantSide = which == "passenger" and -side or side
  local best, bestD
  local eyeF = dot(eyeRel, ax.fwd)
  if which == "rear" then
    -- the rearmost glass near the centre line, behind the eye
    for name, pane in pairs(panes) do
      if pane.kind == "glass" and pane.used ~= false then
        local c = centreOf(pane)
        if c and math.abs(dot(c, ax.right)) <= M.REAR_MAX_LATERAL and dot(c, ax.fwd) < eyeF then
          local d = dot(c, ax.fwd)
          if not bestD or d < bestD or (d == bestD and name < best) then best, bestD = name, d end
        end
      end
    end
    return best
  end
  for name, pane in pairs(panes) do
    if pane.kind == "glass" and pane.used ~= false then
      local c = centreOf(pane)
      if c then
        if (dot(c, ax.right) >= 0 and 1 or -1) == wantSide then
          local d = math.abs(dot(c, ax.fwd) - eyeF)
          local n = name:lower()
          if n:find("door", 1, true) and (n:find("_f", 1, true) or n:find("front", 1, true)) then
            d = d - M.FRONT_BONUS
          end
          if not bestD or d < bestD or (d == bestD and name < best) then best, bestD = name, d end
        end
      end
    end
  end
  return best
end

-- The driver's or passenger's side window pane (name, pane) on this car, or nil.
findPane = function(which, p)
  local e = eye()
  local ax = (e and e.axes) or axes()
  if not ax then return nil end
  -- no internal camera: assume a left-hand-drive driver
  local eyeRel = e and e.rel or { x = -ax.right.x * 0.4, y = -ax.right.y * 0.4, z = -ax.right.z * 0.4 }
  local name = M.choosePane(model.glass or {}, function(pane)
    local c = H.centreAndRadius(pane.nodes, posOf, 0, math.huge)
    return c and { x = c.x - p.x, y = c.y - p.y, z = c.z - p.z }
  end, eyeRel, e and e.side or -1, ax, which)
  if not name then return nil end
  return name, model.glass[name]
end

-- Who hears about a window: the player's gun, or the police gunfight (a cop car rolling a window down).
local WINDOW_REPLY = { gun = "pog_weapons_gun", police = "pog_chase_gunfight" }

local function windowCall(which, id, fnName, act, replyTo)
  local reply = { id = id, vehId = obj:getID(), which = which, found = false, action = fnName }
  if ensureModel() then
    local p = refreshBase()
    local ok, err = pcall(function()
      local name, pane = findPane(which, p)
      if not name then return end
      reply.found, reply.pane, reply.meshes = true, name, pane.meshes
      if paneBroken(name, pane) then
        reply.broken = true
        openPanes[name] = nil
        return
      end
      act(name, pane, reply)
    end)
    if not ok then
      fail(fnName, err)
      reply.error = tostring(err)
    end
  else
    reply.error = loadError or "no model"
  end
  local target = WINDOW_REPLY[replyTo] or WINDOW_REPLY.gun
  sendGE(string.format("if %s then %s.onWindow(%s) end", target, target, B and B.encode(reply) or "{}"))
end

--- Driver / passenger window down or up (the car decides which pane and whether it can).
-- Replies pog_weapons_gun.onWindow({ id, vehId, which, found, pane, open, broken, meshes }).
function M.toggleWindow(which, id)
  windowCall(which, id, "toggleWindow", function(name, _, reply)
    openPanes[name] = (not openPanes[name]) or nil
    reply.open = openPanes[name] == true
  end)
end

--- Driver / passenger window down (open = true) or up, whatever it was (a police officer about to fire, or
-- putting it back). replyTo: "police" | "gun" (default) gets onWindow({ id, vehId, which, found, pane, open,
-- broken, meshes }). An open pane lets rounds through like the player's own open window.
function M.setWindow(which, open, id, replyTo)
  windowCall(which, id, "setWindow", function(name, _, reply)
    openPanes[name] = open and true or nil
    reply.open = open == true
  end, replyTo)
end

--- Break the driver / passenger window the vanilla way (the player fires through it, closed): its glass
-- breakGroup (shards on the frame, glass sound and particles) and its damaged material. An open window
-- closes first so the broken glass shows. Replies onWindow({ ..., broken = true, broke = true }).
function M.breakWindow(which, id)
  windowCall(which, id, "breakWindow", function(name, pane, reply)
    openPanes[name] = nil
    glassDamage[name] = 1
    shatterPane({ pane = name, breakGroup = pane.brittle and pane.breakGroup or nil })
    reply.broken, reply.broke = true, true
  end)
end

--- Which side windows this car has, for the gun's crosshair (a convertible or a car without door glass shoots
-- clear on that side). Replies pog_weapons_gun.onWindowInfo({ id, vehId, driver = { found, broken },
-- passenger = { found, broken } }); error = text when the hit model is unavailable (GE asks again later).
function M.windowInfo(id)
  local reply = { id = id, vehId = obj:getID() }
  if ensureModel() then
    local p = refreshBase()
    local ok, err = pcall(function()
      for _, which in ipairs({ "driver", "passenger", "rear" }) do
        local name, pane = findPane(which, p)
        reply[which] = { found = name ~= nil, broken = name ~= nil and paneBroken(name, pane) or false }
      end
    end)
    if not ok then
      fail("windowInfo", err)
      reply.error = tostring(err)
    end
  else
    reply.error = loadError or "no model"
  end
  sendGE(string.format("if pog_weapons_gun then pog_weapons_gun.onWindowInfo(%s) end", B and B.encode(reply) or "{}"))
end

-- Self-test (GE pog_selftest_main) -----------------------------------------------------------------------

local function listOf(x)
  if x == nil then return {} end
  if type(x) == "table" then return x end
  return { x }
end

--- Rays the self-test should fire at this car, one per part (pog_lib/selftest_targets.pick: each ray is
-- confirmed by a dry trace on the hit model, nothing is damaged). Replies
-- pog_selftest_main.onPlan({ reqId, vehId, ok, targets, carPos, ms, error }).
function M.selfTestPlan(reqId)
  local reply = { reqId = reqId, vehId = obj:getID(), ok = false }
  local ok, err = pcall(function()
    if not ensureModel() then error(loadError or stats.lastError or "no hit model") end
    local T = require("pog_lib/selftest_targets")
    local ax = axes()
    if not ax then error("no car axes") end
    reply.carPos = refreshBase()
    local t0 = clock()
    reply.targets = T.pick(model, posOf, ax)
    reply.ms = (clock() - t0) * 1000
    reply.ok = true
  end)
  if not ok then
    fail("selfTestPlan", err)
    reply.error = tostring(err)
  end
  sendGE(string.format("if pog_selftest_main then pog_selftest_main.onPlan(%s) end", B and B.encode(reply)
    or string.format("{reqId=%d,vehId=%d,ok=false,error=%q}", tonumber(reqId) or 0, obj:getID(),
      tostring(reply.error))))
end

--- What the game itself says about this car's damage, for the self-test's before / after comparison:
-- tyre gauge pressures (obj:getGroupPressure, as vanilla wheels.lua reads them), how many beams of each
-- named breakGroup are broken (obj:beamIsBroken, as vanilla beamstate.lua asks), plus our own records.
-- groups: list of breakGroup names to count. Replies pog_selftest_main.onState({ reqId, vehId, ok,
-- wheels = { {wheelId, name, gaugePa, leaking} }, groups = { {name, beams, broken, vanilla} },
-- triggered = { deformGroup... }, glass = { {pane, damage} }, effects = { {type, n} }, errors, lastError }).
function M.selfTestState(reqId, groups)
  local reply = { reqId = reqId, vehId = obj:getID(), ok = false }
  local ok, err = pcall(function()
    if not requireAll() then error(loadError or "shared modules did not load") end
    reply.wheels = {}
    for wid, w in pairs(v.data.wheels or {}) do
      local pg = pressureGroupOf(wid)
      if pg ~= nil then
        local p = guard("getGroupPressure", function() return obj:getGroupPressure(pg) end)
        reply.wheels[#reply.wheels + 1] = { wheelId = wid, name = w.name, gaugePa = p and (p - ATMOSPHERE) or nil,
          leaking = leaks[wid] ~= nil }
      end
    end
    table.sort(reply.wheels, function(a, b) return a.wheelId < b.wheelId end)
    local wanted, counts = {}, {}
    for _, name in ipairs(listOf(groups)) do
      wanted[name] = true
      counts[name] = { name = name, beams = 0, broken = 0 }
    end
    if next(wanted) then
      for _, b in pairs(v.data.beams or {}) do
        for _, g in ipairs(listOf(b.breakGroup)) do
          local c = wanted[g] and counts[g]
          if c and b.cid then
            c.beams = c.beams + 1
            local isBroken = guard("beamIsBroken", function() return obj:beamIsBroken(b.cid) end)
            if isBroken then c.broken = c.broken + 1 end
          end
        end
      end
    end
    local vanilla = beamstate and beamstate.brokenBreakGroups
    reply.groups = {}
    for _, name in ipairs(listOf(groups)) do
      local c = counts[name]
      c.vanilla = type(vanilla) == "table" and vanilla[name] == true or false
      reply.groups[#reply.groups + 1] = c
    end
    reply.triggered = {}
    for g in pairs(triggered) do reply.triggered[#reply.triggered + 1] = g end
    table.sort(reply.triggered)
    reply.glass = {}
    for pane, dmg in pairs(glassDamage) do reply.glass[#reply.glass + 1] = { pane = pane, damage = dmg } end
    table.sort(reply.glass, function(a, b) return a.pane < b.pane end)
    reply.effects = {}
    for kind, n in pairs(stats.effects) do reply.effects[#reply.effects + 1] = { type = kind, n = n } end
    table.sort(reply.effects, function(a, b) return a.type < b.type end)
    reply.errors, reply.lastError = stats.errors, stats.lastError
    reply.impactSounds, reply.soundFailures = stats.impactSounds or 0, stats.soundFailures or 0
    reply.ok = true
  end)
  if not ok then
    fail("selfTestState", err)
    reply.error = tostring(err)
  end
  sendGE(string.format("if pog_selftest_main then pog_selftest_main.onState(%s) end", B and B.encode(reply)
    or string.format("{reqId=%d,vehId=%d,ok=false,error=%q}", tonumber(reqId) or 0, obj:getID(),
      tostring(reply.error))))
end

function M.onReset()
  M.repair()
  sendGE(string.format("if pog_weapons_main then pog_weapons_main.onVehicleReset(%d) end", obj:getID()))
end

function M.onExtensionLoaded()
  requireAll()
end

return M
