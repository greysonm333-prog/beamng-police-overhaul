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
--   pog_ballistics.shot(event, volume, pitch)   gunshot sound at this car (shooter)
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
local ENGINE_MAIN_DAMAGE_MAX = 0.004          -- per hit (0.01 is the vanilla full scale)
local ENGINE_OIL_DAMAGE_PER_J = 1 / 200000    -- oil pan leak damage per joule (x10 = kg/s leak)
local ENGINE_OIL_DAMAGE_MAX = 0.005
local SOUND_VOLUME = 0.8
local GLASS_PARTICLES = 6
local SPARK_PARTICLES = 4
local SHATTER_PARTICLES = 20
local DEFAULT_NODE_MASS = 1.5      -- kg, if a node has no nodeWeight

local B, D, H = nil, nil, nil
local loadError = nil

local model = nil
local modelMs = 0
local glassDamage = {}             -- pane -> accumulated damage (1 = gives way), see vehicle_hits
local openPanes = {}               -- pane -> true while the player has that window down (rounds pass)
local leaks = {}                   -- wheelId -> { pg, tau, holes, name }
local stats = { hits = 0, lastMs = 0, maxMs = 0, errors = 0, lastError = nil, effects = {} }

local function requireAll()
  if H then return true end
  local ok, err = pcall(function()
    B = require("pog_lib/ballistics")
    D = require("pog_lib/ballistics_data")
    H = require("pog_lib/vehicle_hits")
    -- a shadowed module path returns some other table: fail loudly instead of crashing later
    assert(type(B) == "table" and B.rng and B.impact, "pog_lib/ballistics is not the ballistics module")
    assert(type(D) == "table" and D.weapon, "pog_lib/ballistics_data is not the data module")
    assert(type(H) == "table" and H.build and H.trace, "pog_lib/vehicle_hits is not the hit model")
  end)
  if not ok then
    loadError = tostring(err)
    B, D, H = nil, nil, nil
    return false
  end
  return true
end

local function clock()
  return os.clock()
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
  if settings.tireLeak == "instant" or pg == nil then
    guard("deflateTire", beamstate.deflateTire, e.wheelId)
    return
  end
  local holeArea = ((e.diameter or REFERENCE_DIAMETER) / REFERENCE_DIAMETER) ^ 2
  local leak = leaks[e.wheelId] or { pg = pg, holes = 0, name = name }
  leak.holes = leak.holes + holeArea
  leak.tau = LEAK_TAU_9MM / leak.holes * (settings.tireLeakTauScale or 1)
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
  guard("engine main damage", function()
    dev:applyDeformGroupDamage(math.min(ENGINE_MAIN_DAMAGE_MAX, j * ENGINE_MAIN_DAMAGE_PER_J), "main")
  end)
  guard("engine oil damage", function()
    dev:applyDeformGroupDamage(math.min(ENGINE_OIL_DAMAGE_MAX, j * ENGINE_OIL_DAMAGE_PER_J), "oilPan")
  end)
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
  end
end

local function feedback(res)
  -- sound + particles at the first crossing (vanilla effects; cheap, one per hit)
  local c = res.crossings[1]
  local hole = res.holes[1]
  local nodes = hole and hole.nodes
  if not c then return end
  local kind = c.kind
  local shattered = false
  for _, e in ipairs(res.effects) do
    if e.type == "glassShatter" then shattered = true end
  end
  if not nodes and c.kind == "glass" and shattered then
    -- a shattering side window leaves no hole record; use the triangle's nodes for sound + particles
    nodes = res.shatterNodes
  end
  if nodes then
    local snd = D.impactSoundFor(kind, shattered, math.random())
    if sounds and sounds.playSoundOnceAtNode then
      guard("playSoundOnceAtNode", sounds.playSoundOnceAtNode, snd, nodes[1], SOUND_VOLUME,
        D.IMPACT_PITCH[kind] or 1.4)
    end
    if kind == "steel" then
      guard("particles", function()
        obj:addParticleByNodesRelative(nodes[1], nodes[2], 0.5, D.PARTICLES.sparks, 0, SPARK_PARTICLES)
      end)
    elseif kind == "windshield" or kind == "glass" then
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
--         tireLeakTauScale, sideGlassShatterJ, windshieldBreakJ, smallDents, maxCrossings, applyDamage } }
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

--- Gunshot sound at this car (the shooter). Vanilla has no gun sounds; the default event is an exhaust
-- backfire crack as a placeholder (docs/weapons.md). Played at the camera node when the player is in
-- the car, else at the reference node.
function M.shot(event, volume, pitch)
  if not (sounds and sounds.playSoundOnceAtNode) then return end
  local node = 0
  local refs = v and v.data and v.data.refNodes and v.data.refNodes[0]
  if refs then node = refs.ref or refs.leftCorner or 0 end
  guard("shotSound", sounds.playSoundOnceAtNode, event, node, volume or 1, pitch or 1)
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
    glassDamage = glassDamage, openPanes = openPanes, sideGlassShatterJ = settings.sideGlassShatterJ,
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
    if settings.applyDamage ~= false then
      for _, e in ipairs(res.effects) do apply(e, settings) end
      local absorbed = 0
      for _, c in ipairs(res.crossings) do absorbed = absorbed + (c.absorbed or 0) end
      if beamstate and beamstate.addDamage and absorbed > 0 then guard("addDamage", beamstate.addDamage, absorbed) end
      feedback(res)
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
        glassDamage = c.glassDamage, shattered = c.shattered }
    end
    reply.holes = {}
    for i, h in ipairs(res.holes) do
      reply.holes[i] = { kind = h.kind, group = h.group, nodes = h.nodes, bary = h.bary, normal = h.normal,
        pos = h.pos, exit = h.exit, normalSign = h.normalSign }
    end
    reply.effects = {}
    for i, e in ipairs(res.effects) do
      reply.effects[i] = { type = e.type, kind = e.kind, group = e.group, wheelId = e.wheelId, device = e.device }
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
  for msc in pairs(spidered) do guard("resetMaterials", function() obj:resetMaterials(msc) end) end
  spidered = {}
  brokenGroups = {}
  glassDamage = {}
  triggered = {}
  openPanes = {}
  leaks = {}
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

function M.updateGFX(dt)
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

local function isTriBroken(cid)
  if not (beamstate and beamstate.isTriangleBroken) then return false end
  local ok, broken = pcall(beamstate.isTriangleBroken, cid)
  return ok and broken
end

--- Line-of-fire check from inside this car (the player's): which of its own surfaces lie on the aim ray.
-- req = { id, origin, dir, length }. Replies pog_weapons_gun.onProbe({ id, vehId, status, kind, dist }).
function M.probe(req)
  local reply = { id = req.id, vehId = obj:getID(), status = "clear" }
  if ensureModel() then
    refreshBase()
    local okP, st, kind, dist = pcall(H.probe, model, posOf, { origin = req.origin, dir = req.dir,
      length = req.length or 3 }, { glassDamage = glassDamage, openPanes = openPanes, isTriBroken = isTriBroken })
    if okP then
      reply.status, reply.kind, reply.dist = st, kind, dist
    else
      fail("probe", st)
      reply.error = tostring(st)
    end
  else
    reply.error = loadError or "no model"
  end
  sendGE(string.format("if pog_weapons_gun then pog_weapons_gun.onProbe(%s) end", B and B.encode(reply)
    or string.format("{id=%d,status=\"clear\"}", tonumber(req.id) or 0)))
end

--- Side windows of this car for the window keys: name, centre (world), meshes, open/broken, plus the car's
-- forward and up vectors (obj:getDirectionVector / getDirectionVectorUp) so GE can tell left from right.
function M.panes()
  local info = { vehId = obj:getID(), panes = {} }
  if ensureModel() then
    refreshBase()
    for name, pane in pairs(model.glass or {}) do
      if pane.kind == "glass" then
        local c = H.centreAndRadius(pane.nodes, posOf, 0, math.huge)
        if c then
          info.panes[#info.panes + 1] = { name = name, centre = c, meshes = pane.meshes,
            open = openPanes[name] or false, broken = (glassDamage[name] or 0) >= 1 }
        end
      end
    end
    table.sort(info.panes, function(a, b) return a.name < b.name end)
    local okD, d = pcall(function() return obj:getDirectionVector() end)
    local okU, u = pcall(function() return obj:getDirectionVectorUp() end)
    if okD and d then info.fwd = { x = d.x, y = d.y, z = d.z } end
    if okU and u then info.up = { x = u.x, y = u.y, z = u.z } end
  end
  sendGE(string.format("if pog_weapons_gun then pog_weapons_gun.onPanes(%s) end", B and B.encode(info) or "{}"))
end

--- Window down (open = true) or up: rounds pass through an open pane. Visuals are faded on the GE side.
function M.setPaneOpen(name, open)
  openPanes[name] = open and true or nil
end

function M.onReset()
  M.repair()
  sendGE(string.format("if pog_weapons_main then pog_weapons_main.onVehicleReset(%d) end", obj:getID()))
end

function M.onExtensionLoaded()
  requireAll()
end

return M
