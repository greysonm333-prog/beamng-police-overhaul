-- pog_police_aircraft: one helicopter in the world (model, rotors, position lights, rotor sound), shared by the
-- police helicopter (pog_police_heli) and the TV news helicopter (pog_police_news). Not a subsystem: a small
-- library that the two subsystems drive; all engine calls go through the adapter they pass in.
--
--   local craft = Air.new(ctx, spec)       -- spec: see below
--   Air.prepare(craft)                     -- build the model and lights ahead of time (hidden, dark)
--   Air.spawn(craft, at, vel, yaw, opts)   -- in the air: craft.heli is a pog_lib/heli_flight state
--   local q = Air.place(craft, dt)         -- every frame after Flight.step: move the parts (nil: model gone)
--   Air.sound(craft, dt, leaving)          -- every frame: the rotor (3D source, 3D emitter or 2D chunks), fading
--   Air.remove(craft)
--
-- spec = { tag = "heli", name = "pog_heli", body = file, nav = function() -> bool (position lights made),
--          lightsOn = function() -> bool (they are switched on: at night), volume = function() -> 0..2,
--          soundMode = function() -> "auto" | "source" | "emitter" | "chunks" | "off",
--          refM = metres within which the rotor plays at full volume }
--
-- Rotor sound with a direction (Greyson 2026-12-11, high priority). In game (2026-12-11 evening) the first try,
-- an SFXEmitter in its fileName mode (PR 76), was created without any error and stayed SILENT. Modes now:
--   source   a looping 3D SFXSource made from our file (Engine.Audio.createSource with the description vehicle
--            Lua plays .ogg loops with), moved every frame with setTransform. It is not put at the helicopter
--            but a few metres from the camera in the helicopter's direction: the engine pans it (the direction)
--            and our own distance model sets its volume (the engine's rolloff for that description is unknown).
--   emitter  the SFXEmitter of PR 76 (silent in game), kept to try with a source group.
--   chunks   the proven 2D rotor: no direction, our own distance volume.
--   auto     (default) source; if it cannot be made, cannot be moved or the game says it is not playing after
--            SOURCE_CHECK_S, chunks, with one line in the log saying why.
local M = {}

M.dependencies = { "pog_adapter" }

local Flight = require("pog_lib/heli_flight")
local Model = require("pog_lib/heli_model_data")
local Sound = require("pog_lib/heli_sound_data")

M.SPAWN_SPEED_MPS = 62          -- m/s it is flying when it appears (about 120 kt, a fast cruise)
M.SPAWN_EXTRA_ALT_M = 70        -- m above its working height when it appears (it descends as it arrives)
M.LEAVE_M = 6000                -- m: how far away the point it leaves for is

local VIEW_HALF_ANGLE_DEG = 68  -- deg off the camera's forward that still counts as "in view"
local GONE_M = 1900             -- m from the camera: a leaving helicopter this far is removed
local GONE_UNSEEN_M = 700       -- m: ... or this far, when it is not on screen
local NAV_LUMENS, NAV_RANGE_M, NAV_FLARE_SCALE = 400, 10, 1
local NAV_FLARE = "BNG_LightFlare_1"
local STROBE_PERIOD_S, STROBE_ON_S = 1.1, 0.09
M.NAV_LIGHTS = {                -- model space
  { name = "red", pos = { x = -1.0, y = 0.2, z = -0.25 }, color = "1 0.05 0.03 1" },
  { name = "green", pos = { x = 1.0, y = 0.2, z = -0.25 }, color = "0.05 1 0.15 1" },
  { name = "strobe", pos = { x = 0, y = -8.1, z = 1.85 }, color = "1 1 1 1", strobe = true },
}

-- Sound
M.FADE_IN_S = 4                 -- s: the rotor swells in after the helicopter appears ...
M.FADE_OUT_S = 6                -- s: ... and fades away as it leaves; it is not removed before it is quiet
M.FADE_QUIET = 0.02
M.CABIN_GAIN = 0.85             -- inside the car with the windows up (chunks; the engine has no such filter)
local VOLUME_HZ = 10
-- 3D emitter: full volume within EMITTER_REF_M, then falling off with distance (the engine's rolloff), the same
-- 220 m the chunks use; nothing past EMITTER_MAX_M.
local EMITTER_REF_M, EMITTER_MAX_M = 220, 2500
local EMITTER_VOLUME_STEP = 0.03 -- only push a new volume to the emitter when it moved this much
local EMITTER_GROUP = "AudioChannelEnvironment" -- a channel the engine has (an emitter left without one is silent?)
-- 3D source: the vehicle sounds' looping 3D description (vehicle/sounds.lua:110), placed PROXY_M from the camera
local SOURCE_DESCRIPTION = "AudioDefaultLoop3D"
M.PROXY_M = 6                   -- m from the camera, towards the helicopter
M.SOURCE_CHECK_S = 1.5          -- s after starting it: is the game playing it?

local function add3(a, b) return { x = a.x + b.x, y = a.y + b.y, z = a.z + b.z } end

local loadedMaterials = {}      -- per level: the mod's /art materials are not auto-loaded (docs/heli.md)

function M.new(ctx, spec)
  return { ctx = ctx, spec = spec, tag = spec.tag or "heli" }
end

local function a(craft) return craft.ctx.adapter end
local function log(craft) return craft.ctx.log end

--- Forget which material files were loaded (a new level needs them again).
function M.resetMaterials() loadedMaterials = {} end

--- Result of loading the helicopters' materials on this level: true, the error text, or nil (not loaded yet).
function M.materialsResult() return loadedMaterials[Model.dir .. "main.materials.json"] end

--- Build the model and its lights ahead of time (hidden, dark): the first load of a model can take a moment,
-- and that moment belongs to the launch, not to the second it appears. Returns true or false, err.
function M.prepare(craft)
  if craft.props then
    if a(craft).propAlive(craft.props.body) then return true end
    M.remove(craft) -- the level took the parked model away: build it again
  end
  local ad, spec = a(craft), craft.spec
  local matFile = Model.dir .. "main.materials.json"
  if not loadedMaterials[matFile] then
    local ok, err = ad.loadMaterials(matFile)
    if not ok then log(craft).warn(craft.tag, "materials not loaded: %s", tostring(err)) end
    loadedMaterials[matFile] = ok and true or tostring(err) -- kept for the self-test's engine-call check
  end
  local body, err = ad.spawnModel(Model.dir .. (spec.body or Model.body), spec.name)
  if not body then
    if not craft.propsFailed then
      log(craft).warn(craft.tag, "helicopter model could not be created: %s", tostring(err))
    end
    craft.propsFailed = true
    return false, err
  end
  local p = { body = body, nav = {} }
  p.rotor = ad.spawnModel(Model.dir .. Model.rotor, spec.name .. "_rotor")
  p.tail = ad.spawnModel(Model.dir .. Model.tailRotor, spec.name .. "_tailrotor")
  if not spec.nav or spec.nav() then
    for _, def in ipairs(M.NAV_LIGHTS) do
      local handle = ad.spawnLight("PointLight", { range = NAV_RANGE_M, color = def.color, intensity = NAV_LUMENS,
        castShadows = false, isEnabled = false, flareType = NAV_FLARE, flareScale = NAV_FLARE_SCALE },
        spec.name .. "_nav_" .. def.name)
      if handle then p.nav[#p.nav + 1] = { handle = handle, def = def, on = false } end
    end
  end
  craft.props, craft.propsFailed = p, nil
  return true
end

--- The rotor sound stops and goes.
function M.stopSound(craft)
  local snd = craft.sound
  if not snd then return end
  for _, src in ipairs(snd.sources) do a(craft).soundStop(src.id) end
  if snd.emitter then a(craft).deleteProp(snd.emitter) end
  if snd.source then a(craft).deleteSoundSource(snd.source) end
  craft.sound = nil
end

--- Out of the sky, but the model and its lights stay, hidden and dark, for the next flight (a deleted model is
-- imported from its .dae again next time: about 80 ms in the middle of a chase, Greyson's 2026-12-11 log).
-- craft.heli becomes nil.
function M.park(craft)
  M.stopSound(craft)
  local p = craft.props
  if p then
    for _, handle in ipairs({ p.body, p.rotor, p.tail }) do
      if handle then a(craft).hideModel(handle) end
    end
    for _, nav in ipairs(p.nav or {}) do
      if nav.on then
        nav.on = false
        a(craft).setPropFields(nav.handle, { isEnabled = false })
      end
    end
  end
  craft.heli = nil
end

--- Remove everything (model, lights, sound); craft.heli becomes nil. For the end of a level and of the mod.
function M.remove(craft)
  M.stopSound(craft)
  local p = craft.props
  if p then
    for _, handle in ipairs({ p.body, p.rotor, p.tail }) do
      if handle then a(craft).deleteProp(handle) end
    end
    for _, nav in ipairs(p.nav or {}) do a(craft).deleteProp(nav.handle) end
  end
  craft.props, craft.heli = nil, nil
end

--- Put it in the air at `at`, flying `vel` with heading `yaw` (radians, heli_flight convention); flight `opts`.
function M.spawn(craft, at, vel, yaw, opts)
  if craft.heli then return true end
  if not M.prepare(craft) then return false end
  local heli = Flight.new(at, opts)
  heli.vel.x, heli.vel.y = vel.x, vel.y
  heli.yaw = yaw
  craft.heli, craft.rotorAngle, craft.tailAngle, craft.strobeT, craft.fade = heli, 0, 0, 0, 0
  return true
end

--- Move the model, the rotors and the position lights for this frame. Returns the attitude quaternion, or nil
-- when the level took the model away.
function M.place(craft, dt)
  local heli, p, ad = craft.heli, craft.props, a(craft)
  local q = Flight.quat(heli.yaw, heli.pitch, heli.roll)
  local up = Flight.rotate(q, { x = 0, y = 0, z = 1 })
  local okBody = ad.moveModel(p.body, heli.pos, Flight.rotate(q, { x = 0, y = 1, z = 0 }), up)
  if not okBody and not ad.propAlive(p.body) then return nil end
  craft.rotorAngle = (craft.rotorAngle + Model.mainRotorRpm / 60 * 2 * math.pi * dt) % (2 * math.pi)
  craft.tailAngle = (craft.tailAngle + Model.tailRotorRpm / 60 * 2 * math.pi * dt) % (2 * math.pi)
  if p.rotor then
    local ra = craft.rotorAngle
    ad.moveModel(p.rotor, add3(heli.pos, Flight.rotate(q, Model.rotorHub)),
      Flight.rotate(q, { x = -math.sin(ra), y = math.cos(ra), z = 0 }), up)
  end
  if p.tail then
    local ta = craft.tailAngle
    ad.moveModel(p.tail, add3(heli.pos, Flight.rotate(q, Model.tailHub)),
      Flight.rotate(q, { x = 0, y = math.cos(ta), z = math.sin(ta) }),
      Flight.rotate(q, { x = 0, y = -math.sin(ta), z = math.cos(ta) }))
  end
  craft.strobeT = (craft.strobeT + dt) % STROBE_PERIOD_S
  -- the position lights only in the dark: by day a 400 lm light is not seen, and each light is drawn every frame
  -- (Greyson's 2026-12-11 evening run: fps fell to 30 within seconds of each helicopter arriving, by day)
  local lit = craft.spec.lightsOn == nil or craft.spec.lightsOn() == true
  for _, nav in ipairs(p.nav) do
    local on = lit and (not nav.def.strobe or craft.strobeT < STROBE_ON_S)
    if on ~= nav.on then
      nav.on = on
      ad.setPropFields(nav.handle, { isEnabled = on })
    end
    if on then ad.aimLight(nav.handle, add3(heli.pos, Flight.rotate(q, nav.def.pos))) end
  end
  return q
end

--- Volume for a sound at `pos` heard at the camera, full within refM, then 1/distance; times the volume setting
-- and the cabin damping in first person. Returns gain, distance.
function M.listenerGain(craft, pos, refM)
  local ad = a(craft)
  local cam = ad.camera()
  if not cam then return 0, math.huge end
  local d = math.sqrt((pos.x - cam.pos.x) ^ 2 + (pos.y - cam.pos.y) ^ 2 + (pos.z - cam.pos.z) ^ 2)
  local gain = math.min(1, refM / math.max(d, 1)) * craft.spec.volume()
  if ad.firstPersonView and ad.firstPersonView(cam.pos) then gain = gain * M.CABIN_GAIN end
  return gain, d
end

local function chunkSound(craft, snd, dt, pos)
  local ad = a(craft)
  snd.t = snd.t + dt
  local gain = M.listenerGain(craft, pos, craft.spec.refM or EMITTER_REF_M) * craft.fade
  if snd.t >= snd.nextChunk then
    local id, err = ad.playSoundFile(Sound.dir .. Sound.rotorChunk, gain, 1)
    if id ~= nil then
      snd.sources[#snd.sources + 1] = { id = id, endT = snd.t + Sound.chunkLengthS }
    elseif err then
      snd.failures = snd.failures + 1
      if snd.failures == 1 then log(craft).warn(craft.tag, "rotor sound failed: %s", tostring(err)) end
    end
    -- keep the rhythm: the next chunk starts one period after this one was due, unless we fell far behind
    snd.nextChunk = (snd.t - snd.nextChunk > 0.25) and (snd.t + Sound.chunkPeriodS)
      or (snd.nextChunk + Sound.chunkPeriodS)
  end
  if snd.t >= snd.nextVolume then
    snd.nextVolume = snd.t + 1 / VOLUME_HZ
    for i = #snd.sources, 1, -1 do
      local src = snd.sources[i]
      if snd.t >= src.endT then
        table.remove(snd.sources, i)
      else
        ad.soundVolume(src.id, gain)
      end
    end
  end
end

-- The 3D emitter starts at full volume (the distance already makes an arriving helicopter quiet), so it is heard
-- even if the engine ignores later volume changes; the fade-out is pushed to it as it leaves.
local function emitterSound(craft, snd, pos)
  local ad = a(craft)
  local volume = craft.spec.volume()
  if not snd.emitter and not snd.failed then
    local handle, err = ad.spawnSoundEmitter(Sound.dir .. Sound.rotorLoop,
      { pos = pos, referenceDistance = EMITTER_REF_M, maxDistance = EMITTER_MAX_M, volume = volume,
        sourceGroup = EMITTER_GROUP },
      craft.spec.name .. "_rotor_sound")
    snd.emitter, snd.volume = handle, volume
    if not handle then
      snd.failed, snd.failures = true, snd.failures + 1
      log(craft).warn(craft.tag, "rotor 3D emitter failed: %s (heli.rotorSound = auto or chunks plays the rotor)",
        tostring(err))
    else
      log(craft).info(craft.tag, "rotor sound: 3D emitter at the helicopter (volume %.2f)", volume)
    end
  end
  if not snd.emitter then return end
  ad.moveSoundEmitter(snd.emitter, pos)
  local want = volume * (craft.fadingOut and craft.fade or 1)
  if math.abs(want - (snd.volume or 0)) >= EMITTER_VOLUME_STEP or (want == 0 and snd.volume ~= 0) then
    ad.setSoundEmitterVolume(snd.emitter, want)
    snd.volume = want
  end
end

-- A point PROXY_M from the camera towards `pos` (the camera itself when it is right there).
local function proxyPos(cam, pos)
  local dx, dy, dz = pos.x - cam.pos.x, pos.y - cam.pos.y, pos.z - cam.pos.z
  local d = math.sqrt(dx * dx + dy * dy + dz * dz)
  if d < 1e-3 then return { x = cam.pos.x, y = cam.pos.y, z = cam.pos.z } end
  local k = math.min(M.PROXY_M, d) / d
  return { x = cam.pos.x + dx * k, y = cam.pos.y + dy * k, z = cam.pos.z + dz * k }
end

-- The 3D source for this frame. Returns true, or false and why it does not work (auto then uses chunks).
local function sourceSound(craft, snd, dt, pos)
  local ad = a(craft)
  snd.t = snd.t + dt
  local gain = M.listenerGain(craft, pos, craft.spec.refM or EMITTER_REF_M) * craft.fade
  local cam = ad.camera()
  if not snd.source then
    local id, err = ad.createSoundSource(Sound.dir .. Sound.rotorLoop, SOURCE_DESCRIPTION, gain)
    if not id then return false, "could not be made (" .. tostring(err) .. ")" end
    snd.source, snd.sourceT, snd.nextVolume = id, snd.t, snd.t + 1 / VOLUME_HZ
    local okMove, moveErr = ad.moveSoundSource(id, cam and proxyPos(cam, pos) or pos)
    if not okMove then return false, "could not be moved (" .. tostring(moveErr) .. ")" end
    log(craft).info(craft.tag, "rotor sound: 3D source %s following the helicopter (volume %.2f)", tostring(id),
      gain)
    return true
  end
  if cam then ad.moveSoundSource(snd.source, proxyPos(cam, pos)) end
  if snd.t >= snd.nextVolume then
    snd.nextVolume = snd.t + 1 / VOLUME_HZ
    ad.soundVolume(snd.source, gain)
  end
  if snd.sourcePlaying == nil and snd.t - snd.sourceT >= M.SOURCE_CHECK_S then
    local playing = ad.soundPlaying(snd.source)
    snd.sourcePlaying = playing == nil and "unknown" or playing
    if playing == false then return false, "is not playing" end
    log(craft).info(craft.tag, "rotor 3D source playing: %s", tostring(snd.sourcePlaying))
  end
  return true
end

local function newSound(mode)
  return { mode = mode, using = mode == "auto" and "source" or mode, sources = {}, t = 0, nextChunk = 0,
    nextVolume = 0, failures = 0 }
end

--- The rotor for this frame: fade in after it appears, out while `leaving`.
function M.sound(craft, dt, leaving)
  local heli = craft.heli
  if not heli then return end
  local fadeS = leaving and -M.FADE_OUT_S or M.FADE_IN_S
  craft.fade = math.max(0, math.min(1, (craft.fade or 1) + dt / fadeS))
  craft.fadingOut = leaving == true
  local mode = craft.spec.soundMode()
  local snd = craft.sound
  if snd and snd.mode ~= mode then
    M.stopSound(craft)
    snd = nil
  end
  if mode == "off" then return end
  if not snd then
    snd = newSound(mode)
    craft.sound = snd
  end
  if snd.using == "source" then
    local ok, why = sourceSound(craft, snd, dt, heli.pos)
    if not ok then
      snd.failures = snd.failures + 1
      if snd.source then a(craft).deleteSoundSource(snd.source) end
      snd.source = nil
      if mode == "auto" then
        snd.using, snd.fellBack = "chunks", why
        log(craft).warn(craft.tag, "rotor 3D sound %s: playing the rotor without direction instead", why)
      else
        snd.using, snd.fellBack = "none", why
        log(craft).warn(craft.tag, "rotor 3D sound %s (heli.rotorSound = auto falls back to chunks)", why)
      end
    end
  elseif snd.using == "emitter" then
    emitterSound(craft, snd, heli.pos)
  elseif snd.using == "chunks" then
    chunkSound(craft, snd, dt, heli.pos)
  end
end

--- Has the rotor faded out (a leaving helicopter is only removed then)?
function M.quiet(craft)
  return (craft.fade or 0) <= M.FADE_QUIET
end

local function horizontalAngleDeg(u, v)
  local lu, lv = math.sqrt(u.x * u.x + u.y * u.y), math.sqrt(v.x * v.x + v.y * v.y)
  if lu < 1e-6 or lv < 1e-6 then return 0 end
  local c = (u.x * v.x + u.y * v.y) / (lu * lv)
  return math.deg(math.acos(math.max(-1, math.min(1, c))))
end

--- May a leaving helicopter at `pos` be removed? Not on screen (off to the side or behind the camera, or behind
-- something solid) and far enough off; or simply very far away.
function M.gone(craft, pos)
  local ad = a(craft)
  local cam = ad.camera()
  if not cam then return true end
  local to = { x = pos.x - cam.pos.x, y = pos.y - cam.pos.y, z = pos.z - cam.pos.z }
  local d = math.sqrt(to.x ^ 2 + to.y ^ 2 + to.z ^ 2)
  if d > GONE_M then return true end
  if d < GONE_UNSEEN_M then return false end
  local fd = math.sqrt(cam.fwd.x ^ 2 + cam.fwd.y ^ 2 + cam.fwd.z ^ 2)
  local c = (to.x * cam.fwd.x + to.y * cam.fwd.y + to.z * cam.fwd.z) / math.max(d * fd, 1e-6)
  if math.deg(math.acos(math.max(-1, math.min(1, c)))) > VIEW_HALF_ANGLE_DEG then return true end
  return ad.castRay(cam.pos, pos) ~= nil
end

--- A point in the sky `dist` m from the player at height z, at a random bearing the camera is not looking at.
function M.spawnPoint(craft, playerPos, dist, z)
  local rng = craft.ctx.rng
  local cam = a(craft).camera()
  local best, bestAngle = nil, -1
  for _ = 1, 12 do
    local p = Flight.ringPoint(playerPos, rng:next() * 2 * math.pi, dist)
    p.z = z
    local off = cam and horizontalAngleDeg(cam.fwd, { x = p.x - cam.pos.x, y = p.y - cam.pos.y }) or 180
    if off > bestAngle then best, bestAngle = p, off end
    if off >= VIEW_HALF_ANGLE_DEG + 25 then break end
  end
  return best
end

--- Spawn it on a ring round the player, flying in towards the car at SPAWN_SPEED_MPS. Returns ok, distance m.
function M.spawnInbound(craft, playerPos, approachS, altitudeM, opts)
  local at = M.spawnPoint(craft, playerPos, M.SPAWN_SPEED_MPS * approachS,
    playerPos.z + altitudeM + M.SPAWN_EXTRA_ALT_M)
  local dx, dy = playerPos.x - at.x, playerPos.y - at.y
  local l = math.max(math.sqrt(dx * dx + dy * dy), 1e-6)
  local ok = M.spawn(craft, at, { x = dx / l * M.SPAWN_SPEED_MPS, y = dy / l * M.SPAWN_SPEED_MPS },
    Flight.yawOf(dx, dy), opts)
  return ok, l, at
end

--- Plain status of the rotor sound.
function M.soundStatus(craft)
  local snd = craft.sound
  if not snd then return nil end
  return { mode = snd.mode, using = snd.using, playing = #snd.sources, emitter = snd.emitter ~= nil,
    source = snd.source, sourcePlaying = snd.sourcePlaying, fellBack = snd.fellBack, failures = snd.failures }
end

return M
