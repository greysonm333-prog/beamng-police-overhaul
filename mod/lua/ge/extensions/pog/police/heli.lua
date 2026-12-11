-- pog_police_heli: the police helicopter ("Air-1").
--
-- Greyson 2026-12-10: at four stars a helicopter is launched (you hear it on the radio), arrives in under a
-- minute from out of view, follows from the side like a real pursuit helicopter, tells the ground units where
-- the car is going and how fast, lights it with a searchlight of real size, and now and then orders the driver
-- to pull over on its loudspeaker. It is only something to see and hear: a model with no collision and no
-- damage (a TSStatic), not a vehicle.
--
--   * pog_lib/heli_crew    what the crew decides (launch, ETA, tracking, cover, fuel, radio, loudspeaker)
--   * pog_lib/heli_flight  where it flies and how it banks
--   * this file            the glue: reads the chase, moves the model, light and sounds through pog_adapter,
--                          and feeds the crew's sightings to the chase (pog_chase_main.airSighting)
--
-- How to shake it (Greyson's pick): cover breaks its view. Stay hidden heli.loseAfterS and it has lost you;
-- it also goes home after heli.fuelMin minutes on station. See docs/heli.md for the real-world numbers.
--
-- Events: "heli.launched" { eta }, "heli.arrived" {}, "heli.megaphone" { line, text }, "heli.left" { why }.
-- UI event: PogHeli (2 Hz) { phase, track, etaS, fuelS, spotlight }.
--
-- Console:
--   pog_police_heli.launch(10)     -- test: bring it now (ETA in seconds), chase or no chase
--   pog_police_heli.dismiss()      -- send it home
--   pog_police_heli.megaphone()    -- test: one loudspeaker line now (a sound check if none is in the air)
--   pog_police_heli.pogStatus()

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_chase_main", "pog_chase_radio" }

local Crew = require("pog_lib/heli_crew")
local Flight = require("pog_lib/heli_flight")
local Model = require("pog_lib/heli_model_data")
local Sound = require("pog_lib/heli_sound_data")

M.SETTINGS = {
  ["heli.enabled"] = { type = "boolean", default = true,
    description = "A police helicopter joins a serious chase: it follows from the air, tells the ground units "
      .. "where you are, lights you up at night and calls on its loudspeaker." },
  ["heli.launchLevel"] = { type = "integer", default = 4, min = 2, max = 5,
    description = "Heat level (stars) at which the helicopter is launched." },
  ["heli.altitudeM"] = { type = "number", default = 110, min = 60, max = 400,
    description = "How high above you it flies, m (real crews work at 150-600 m; lower reads better on screen)." },
  ["heli.sideM"] = { type = "number", default = 95, min = 0, max = 300,
    description = "How far to your side it flies, m (0 = straight overhead)." },
  ["heli.spotlight"] = { type = "enum", values = { "night", "always", "off" }, default = "night",
    description = "When the searchlight is on: at night (like real crews), always, or never." },
  ["heli.beamDeg"] = { type = "number", default = 8, min = 4, max = 20,
    description = "Searchlight beam width, degrees. A real Nightsun SX-16 focuses from 4 (spot) to 20 (flood); "
      .. "8 lights a circle about 21 m across from where the helicopter flies." },
  ["heli.lightPower"] = { type = "number", default = 1, min = 0.02, max = 4,
    description = "Searchlight brightness against the real lamp (1 = 30 million candela at its 4 degree focus, "
      .. "less as the beam is widened)." },
  ["heli.lightShadows"] = { type = "boolean", default = false,
    description = "The searchlight casts shadows (buildings and trees block it). Costs a lot of frame rate: "
      .. "in game it halved fps at night (2026-12-11)." },
  ["heli.navLights"] = { type = "boolean", default = true,
    description = "Red, green and flashing white position lights on the helicopter." },
  ["heli.megaphone"] = { type = "boolean", default = true,
    description = "The crew calls out on the loudspeaker (\"pull over\")." },
  ["heli.megaphoneGapS"] = { type = "number", default = 40, min = 15, max = 600,
    description = "About how many seconds pass between loudspeaker calls." },
  ["heli.coverBreaksSight"] = { type = "boolean", default = true,
    description = "Tunnels, bridges and garages hide you from the helicopter. Off: it always sees you." },
  ["heli.loseAfterS"] = { type = "number", default = 25, min = 5, max = 300,
    description = "Seconds you must stay hidden from the helicopter before it has lost you." },
  ["heli.fuelMin"] = { type = "number", default = 8, min = 0, max = 60,
    description = "Minutes the helicopter can stay with a chase before it goes home (0 = no limit)." },
  ["heli.volume"] = { type = "number", default = 1, min = 0, max = 2,
    description = "Loudness of the rotor and the loudspeaker (above 1 is untested: the game may cap it)." },
  ["heli.rotorSound"] = { type = "enum", values = { "chunks", "emitter", "off" }, default = "chunks",
    description = "How the rotor sound is played. chunks: the proven way (not directional). emitter: a looping "
      .. "3D sound source at the helicopter (untested engine mode). off: silent." },
}

local OWNER = "heli"
local CREW_HZ = 10
local FLY_HZ = 240                  -- the scheduler runs a task at most once per frame, i.e. every frame
local UI_HZ = 2
local UI_EVENT = "PogHeli"
local CREW_BUDGET_MS, FLY_BUDGET_MS = 1.0, 1.0

local SPAWN_SPEED_MPS = 62          -- m/s it is flying when it appears (about 120 kt, a fast cruise)
local SPAWN_EXTRA_ALT_M = 70        -- m above its working height when it appears (it descends as it arrives)
local VIEW_HALF_ANGLE_DEG = 68      -- deg off the camera's forward that still counts as "in view"
local GONE_M = 1900                 -- m from the camera: a leaving helicopter this far is removed
local GONE_UNSEEN_M = 700           -- m: ... or this far, when it is not on screen
local LEAVE_M = 6000                -- m: how far away the point it leaves for is
local EYE_HEIGHT_M = 1.3            -- m above the car's origin the crew must see
local SIGHT_START_M = 3             -- m below the helicopter's origin the sight line starts (the camera turret)
local GROUND_PROBE_M = 600          -- m the helicopter looks down for ground or roofs

-- Searchlight: Spectrolab Nightsun SX-16 (docs/heli.md): 1600 W xenon, 30 million candela minimum at the
-- 4 degree spot focus, beam adjustable 4-20 degrees, about 1 km useful range.
local LIGHT_PEAK_CD = 30e6          -- candela at LIGHT_SPOT_DEG
local LIGHT_SPOT_DEG = 4
-- m: the light's reach. The engine fades a light out towards its range, and lights every pixel inside its cone up
-- to it, so a long range costs frame rate; the crew works 110-250 m from the car (night run 2026-12-11: 1500 m
-- with shadows took the game from about 55 to 27 fps the moment the light came on).
local LIGHT_RANGE_M = 450           -- at the default height and side distance (152 m from the car) ...
local LIGHT_RANGE_PER_STANDOFF = 2.5 -- ... and 2.5 x the distance it keeps when heli.altitudeM / sideM are raised
local LIGHT_INNER_SHARE = 0.6       -- inner cone as a share of the beam (the editor's own ratio)
local LIGHT_COLOR = "1 0.97 0.92 1" -- xenon white, slightly warm
local LIGHT_FLARE, LIGHT_FLARE_SCALE = "BNG_LightFlare_1", 3
local LIGHT_SHADOW_TEX = 1024
local LIGHT_LAG_S = 0.35            -- s: the operator's hand follows the car this fast
-- The operator aims where the car will be: its position (sampled at 10 Hz, carried forward every frame) plus its
-- velocity times the hand's lag (a first-order follow trails a steady car by speed x lag) and a little more, so
-- the car sits just behind the middle of the spot. Without it the spot trailed by 12 m at 75 mph and the car
-- drove at its front edge (Greyson, in game 2026-12-10).
local LIGHT_LEAD_S = 0.1
local LIGHT_LIVE_M = 20             -- m: the crew's eyes are on the car itself (not a last sighting) within this
local LIGHT_ON_WITHIN_SHARE = 0.9  -- the light comes on once the helicopter is this share of its range from the car
local NAV_LUMENS, NAV_RANGE_M, NAV_FLARE_SCALE = 400, 10, 1
local STROBE_PERIOD_S, STROBE_ON_S = 1.1, 0.09
local NAV_LIGHTS = {                -- model space
  { name = "red", pos = { x = -1.0, y = 0.2, z = -0.25 }, color = "1 0.05 0.03 1" },
  { name = "green", pos = { x = 1.0, y = 0.2, z = -0.25 }, color = "0.05 1 0.15 1" },
  { name = "strobe", pos = { x = 0, y = -8.1, z = 1.85 }, color = "1 1 1 1", strobe = true },
}

-- Sound: our own distance model for the non-positional playback (gain = ref / distance, capped at 1).
-- Greyson 2026-12-11: "police heli sound too quiet". The files are about 6 dB louder now, the default volume went
-- from 0.7 to 1, and the distances below put it at full volume where it flies beside the car (about 150 m away).
local ROTOR_REF_M = 220             -- m within which the rotor plays at full volume
local ROTOR_FADE_IN_S = 4           -- s: the rotor swells in after the helicopter appears ...
local ROTOR_FADE_OUT_S = 6          -- s: ... and fades away as it leaves; it is not removed before it is quiet
local ROTOR_FADE_QUIET = 0.02
local PA_REF_M = 260
local CABIN_GAIN = 0.85             -- inside the car with the windows up
local VOLUME_HZ = 10
local EMITTER_REF_M, EMITTER_MAX_M = 60, 2000
local SUBTITLE_S = 4.5
local ALERT_S = 6
local PROBE_HEIGHT_M = 60          -- m over the car where the self-test probe puts the model for a moment
local MPS_TO_MPH = 2.23694

local state = { ctx = nil, levelReady = false }

local function g(name) return rawget(_G, name) end
local function adapter() return state.ctx.adapter end
local function cfg(key) return state.ctx.config.get(key) end
local function now() return state.ctx.scheduler.time() end
local function log() return state.ctx.log end
local function chase() return g("pog_chase_main") end

local function crewOptions()
  local gap = cfg("heli.megaphoneGapS")
  return {
    launchLevel = cfg("heli.launchLevel"), megaphone = cfg("heli.megaphone"),
    megaphoneMinS = gap * 0.75, megaphoneMaxS = gap * 1.25,
    coverBreaksSight = cfg("heli.coverBreaksSight"), loseAfterS = cfg("heli.loseAfterS"),
    fuelS = cfg("heli.fuelMin") * 60,
  }
end

local function flightOptions()
  return { altitudeM = cfg("heli.altitudeM"), sideM = cfg("heli.sideM") }
end

local function newCrew()
  local rng = state.ctx.rng
  return Crew.new(crewOptions(), function() return rng:next() end)
end

-- Sounds ---------------------------------------------------------------------------------------

local function listenerGain(pos, refM)
  local cam = adapter().camera()
  if not cam then return 0, math.huge end
  local d = math.sqrt((pos.x - cam.pos.x) ^ 2 + (pos.y - cam.pos.y) ^ 2 + (pos.z - cam.pos.z) ^ 2)
  local gain = math.min(1, refM / math.max(d, 1)) * cfg("heli.volume")
  if adapter().firstPersonView and adapter().firstPersonView(cam.pos) then gain = gain * CABIN_GAIN end
  return gain, d
end

local function stopRotorSound()
  local snd = state.sound
  if not snd then return end
  for _, src in ipairs(snd.sources) do adapter().soundStop(src.id) end
  if snd.emitter then adapter().deleteProp(snd.emitter) end
  state.sound = nil
end

-- Rotor sound. "chunks": the loop is a sound file that overlaps itself exactly when it is started again every
-- chunkPeriodS (playOnce on a file is how vanilla plays .ogg paths); its volume follows the distance.
-- "emitter": one looping 3D emitter that the engine attenuates itself.
local function updateRotorSound(dt, pos, fade)
  local mode = cfg("heli.rotorSound")
  local snd = state.sound
  if snd and snd.mode ~= mode then
    stopRotorSound()
    snd = nil
  end
  if mode == "off" then return end
  if not snd then
    snd = { mode = mode, sources = {}, t = 0, nextChunk = 0, nextVolume = 0, failures = 0 }
    state.sound = snd
    if mode == "emitter" then
      local handle, err = adapter().spawnSoundEmitter(Sound.dir .. Sound.rotorLoop,
        { pos = pos, referenceDistance = EMITTER_REF_M, maxDistance = EMITTER_MAX_M, volume = cfg("heli.volume") },
        "pog_heli_rotor_sound")
      snd.emitter = handle
      if not handle then log().warn("heli", "rotor emitter failed: %s", tostring(err)) end
    end
  end
  if mode == "emitter" then
    if snd.emitter then adapter().moveSoundEmitter(snd.emitter, pos) end
    return
  end
  snd.t = snd.t + dt
  local gain = listenerGain(pos, ROTOR_REF_M) * (fade or 1)
  if snd.t >= snd.nextChunk then
    local id, err = adapter().playSoundFile(Sound.dir .. Sound.rotorChunk, gain, 1)
    if id ~= nil then
      snd.sources[#snd.sources + 1] = { id = id, endT = snd.t + Sound.chunkLengthS }
    elseif err then
      snd.failures = snd.failures + 1
      if snd.failures == 1 then log().warn("heli", "rotor sound failed: %s", tostring(err)) end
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
        adapter().soundVolume(src.id, gain)
      end
    end
  end
end

-- One loudspeaker line. With no helicopter in the air (the POG Cops test button) it plays at full volume as a
-- sound check. Every line is logged, so a run's log shows whether the sound started.
local function playMegaphone(line)
  local text = Crew.LINES[line]
  if not text then return false, "unknown line " .. tostring(line) end
  local gain = state.heli and listenerGain(state.heli.pos, PA_REF_M) or cfg("heli.volume")
  local file = Sound.dir .. "heli_pa_" .. line .. ".ogg"
  -- playSoundFile returns sourceId, length on success and nil, err on failure: the second value is not an error
  local id, lenOrErr = adapter().playSoundFile(file, gain, 1)
  if id == nil then
    log().warn("heli", "loudspeaker sound failed: %s (%s)", tostring(lenOrErr), file)
  else
    log().info("heli", "loudspeaker: %s (volume %.2f, %.1f s, source %s%s)", line, gain, tonumber(lenOrErr) or 0,
      tostring(id), state.heli and "" or ", sound check without a helicopter")
  end
  adapter().uiMessage(string.format("%s loudspeaker: \"%s\"", Crew.CALLSIGN, text), SUBTITLE_S, "pogHeli")
  state.ctx.events.emit("heli.megaphone", { line = line, text = text })
  state.megaphoneCalls = (state.megaphoneCalls or 0) + 1
  return true
end

-- The helicopter in the world --------------------------------------------------------------------

local function removeProps()
  local p = state.props
  if not p then return end
  for _, handle in ipairs({ p.body, p.rotor, p.tail, p.light }) do
    if handle then adapter().deleteProp(handle) end
  end
  for _, nav in ipairs(p.nav or {}) do adapter().deleteProp(nav.handle) end
  state.props = nil
end

local function despawn(why)
  stopRotorSound()
  removeProps()
  if state.heli then
    log().info("heli", "helicopter removed (%s)", tostring(why))
    state.ctx.events.emit("heli.left", { why = why })
  end
  state.heli, state.aim, state.lightOn = nil, nil, nil
end

local function lightIntensity()
  local beam = cfg("heli.beamDeg")
  return LIGHT_PEAK_CD * (LIGHT_SPOT_DEG / beam) ^ 2 * cfg("heli.lightPower")
end

-- The searchlight's range for the current height and side distance (m).
local function lightRange()
  local standoff = math.sqrt(cfg("heli.altitudeM") ^ 2 + cfg("heli.sideM") ^ 2)
  return math.max(LIGHT_RANGE_M, LIGHT_RANGE_PER_STANDOFF * standoff)
end

local function lightFields(on)
  local beam = cfg("heli.beamDeg")
  return {
    range = lightRange(), outerAngle = beam, innerAngle = beam * LIGHT_INNER_SHARE, color = LIGHT_COLOR,
    useColorTemperature = false, castShadows = cfg("heli.lightShadows"), texSize = LIGHT_SHADOW_TEX,
    isEnabled = on, intensity = on and lightIntensity() or 0, flareType = LIGHT_FLARE,
    flareScale = LIGHT_FLARE_SCALE,
  }
end

local function createProps()
  local a = adapter()
  if not state.materialsLoaded then
    local ok, err = a.loadMaterials(Model.dir .. "main.materials.json")
    if not ok then log().warn("heli", "materials not loaded: %s", tostring(err)) end
    state.materialsLoaded = true
    state.materialsResult = ok and true or tostring(err) -- for the self-test's engine-call check
  end
  local body, err = a.spawnModel(Model.dir .. Model.body, "pog_heli")
  if not body then
    return nil, err
  end
  local p = { body = body, nav = {} }
  p.rotor = a.spawnModel(Model.dir .. Model.rotor, "pog_heli_rotor")
  p.tail = a.spawnModel(Model.dir .. Model.tailRotor, "pog_heli_tailrotor")
  local lightErr
  p.light, lightErr = a.spawnLight("SpotLight", lightFields(false), "pog_heli_searchlight")
  if not p.light then log().warn("heli", "searchlight failed: %s", tostring(lightErr)) end
  if cfg("heli.navLights") then
    for _, def in ipairs(NAV_LIGHTS) do
      local handle = a.spawnLight("PointLight", { range = NAV_RANGE_M, color = def.color, intensity = NAV_LUMENS,
        castShadows = false, isEnabled = false, flareType = LIGHT_FLARE, flareScale = NAV_FLARE_SCALE },
        "pog_heli_nav_" .. def.name)
      if handle then p.nav[#p.nav + 1] = { handle = handle, def = def, on = false } end
    end
  end
  return p
end

local function horizontalAngleDeg(a, b)
  local la, lb = math.sqrt(a.x * a.x + a.y * a.y), math.sqrt(b.x * b.x + b.y * b.y)
  if la < 1e-6 or lb < 1e-6 then return 0 end
  local c = (a.x * b.x + a.y * b.y) / (la * lb)
  return math.deg(math.acos(math.max(-1, math.min(1, c))))
end

-- May a leaving helicopter at `pos` be removed? Far enough that its sound has faded, and not on screen (off to
-- the side or behind the camera, or behind something solid); or simply very far away.
local function gone(pos)
  local cam = adapter().camera()
  if not cam then return true end
  local to = { x = pos.x - cam.pos.x, y = pos.y - cam.pos.y, z = pos.z - cam.pos.z }
  local d = math.sqrt(to.x ^ 2 + to.y ^ 2 + to.z ^ 2)
  if d > GONE_M then return true end
  if d < GONE_UNSEEN_M then return false end
  local fd = math.sqrt(cam.fwd.x ^ 2 + cam.fwd.y ^ 2 + cam.fwd.z ^ 2)
  local c = (to.x * cam.fwd.x + to.y * cam.fwd.y + to.z * cam.fwd.z) / math.max(d * fd, 1e-6)
  if math.deg(math.acos(math.max(-1, math.min(1, c)))) > VIEW_HALF_ANGLE_DEG then return true end
  return adapter().castRay(cam.pos, pos) ~= nil
end

-- A point in the sky a short flight from the player, at a random bearing the camera is not looking at.
local function spawnPoint(playerPos)
  local rng = state.ctx.rng
  local cam = adapter().camera()
  local dist = SPAWN_SPEED_MPS * state.crew.opts.approachS
  local z = playerPos.z + cfg("heli.altitudeM") + SPAWN_EXTRA_ALT_M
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

-- Build the model, lights and materials ahead of time (hidden, dark): the first load of a model can take a
-- moment, and that moment belongs to the launch call, not to the second the helicopter appears.
local function prepare()
  if state.props then return true end
  local props, err = createProps()
  if not props then
    if not state.propsFailed then log().warn("heli", "helicopter model could not be created: %s", tostring(err)) end
    state.propsFailed = true
    return false
  end
  state.props, state.propsFailed = props, nil
  return true
end

local function spawn(pp)
  if state.heli then return true end
  if not prepare() then return false end
  for _, nav in ipairs(state.props.nav) do
    if not nav.def.strobe then
      nav.on = true
      adapter().setPropFields(nav.handle, { isEnabled = true })
    end
  end
  local at = spawnPoint(pp.pos)
  local heli = Flight.new(at, flightOptions())
  local dx, dy = pp.pos.x - at.x, pp.pos.y - at.y
  local l = math.max(math.sqrt(dx * dx + dy * dy), 1e-6)
  heli.vel.x, heli.vel.y = dx / l * SPAWN_SPEED_MPS, dy / l * SPAWN_SPEED_MPS
  heli.yaw = Flight.yawOf(dx, dy)
  state.heli, state.rotorAngle, state.tailAngle, state.strobeT = heli, 0, 0, 0
  state.rotorFade = 0
  state.aim = { x = pp.pos.x, y = pp.pos.y, z = pp.pos.z }
  log().info("heli", "helicopter in the air %.0f m out, bearing %.0f deg from the car", l,
    math.deg(math.atan2(at.y - pp.pos.y, at.x - pp.pos.x)) % 360)
  return true
end

local function wantSpotlight()
  local mode = cfg("heli.spotlight")
  if mode == "off" then return false end
  if mode == "always" then return true end
  return state.night == true
end

local function add3(a, b) return { x = a.x + b.x, y = a.y + b.y, z = a.z + b.z } end

-- Place the model, the rotors and the lights for this frame.
local function place(dt)
  local heli, p, a = state.heli, state.props, adapter()
  local q = Flight.quat(heli.yaw, heli.pitch, heli.roll)
  local fwd = Flight.rotate(q, { x = 0, y = 1, z = 0 })
  local up = Flight.rotate(q, { x = 0, y = 0, z = 1 })
  local okBody = a.moveModel(p.body, heli.pos, fwd, up)
  if not okBody and not a.propAlive(p.body) then
    return false -- the level took the model away
  end
  state.rotorAngle = (state.rotorAngle + Model.mainRotorRpm / 60 * 2 * math.pi * dt) % (2 * math.pi)
  state.tailAngle = (state.tailAngle + Model.tailRotorRpm / 60 * 2 * math.pi * dt) % (2 * math.pi)
  if p.rotor then
    local ra = state.rotorAngle
    a.moveModel(p.rotor, add3(heli.pos, Flight.rotate(q, Model.rotorHub)),
      Flight.rotate(q, { x = -math.sin(ra), y = math.cos(ra), z = 0 }), up)
  end
  if p.tail then
    local ta = state.tailAngle
    a.moveModel(p.tail, add3(heli.pos, Flight.rotate(q, Model.tailHub)),
      Flight.rotate(q, { x = 0, y = math.cos(ta), z = math.sin(ta) }),
      Flight.rotate(q, { x = 0, y = -math.sin(ta), z = math.cos(ta) }))
  end
  -- searchlight: follows the crew's eyes with a little lag
  if p.light then
    local look = state.look
    local nearEnough = look and Flight.dist2(heli.pos, look) <= LIGHT_ON_WITHIN_SHARE * lightRange()
    local on = look ~= nil and nearEnough and wantSpotlight() and state.crew.phase ~= "leaving"
    local changed = on ~= state.lightOn or state.lightDirty
    if changed then
      state.lightOn, state.lightDirty = on, nil
      a.setPropFields(p.light, lightFields(on))
    end
    local lightPos = add3(heli.pos, Flight.rotate(q, Model.lightPod))
    local target = look
    local pp = state.player
    if look and pp and Flight.dist2(look, pp.pos) <= LIGHT_LIVE_M then
      local ahead = (state.playerAgeS or 0) + LIGHT_LAG_S + LIGHT_LEAD_S
      target = { x = pp.pos.x + (pp.vel.x or 0) * ahead, y = pp.pos.y + (pp.vel.y or 0) * ahead,
        z = pp.pos.z + (pp.vel.z or 0) * ahead }
    end
    if target then
      local k = math.min(1, dt / LIGHT_LAG_S)
      state.aim.x = state.aim.x + (target.x - state.aim.x) * k
      state.aim.y = state.aim.y + (target.y - state.aim.y) * k
      state.aim.z = state.aim.z + (target.z - state.aim.z) * k
    end
    local _, dir = Flight.lookQuat(state.aim.x - lightPos.x, state.aim.y - lightPos.y, state.aim.z - lightPos.z)
    a.aimLight(p.light, lightPos, dir)
  end
  state.strobeT = (state.strobeT + dt) % STROBE_PERIOD_S
  for _, nav in ipairs(p.nav) do
    a.aimLight(nav.handle, add3(heli.pos, Flight.rotate(q, nav.def.pos)))
    if nav.def.strobe then
      local on = state.strobeT < STROBE_ON_S
      if on ~= nav.on then
        nav.on = on
        a.setPropFields(nav.handle, { isEnabled = on })
      end
    end
  end
  return true
end

-- Every frame: fly, place, sound.
local function fly(dt)
  local heli = state.heli
  if not heli or not state.props then return end
  dt = math.min(dt or 0, 0.1)
  if dt <= 0 then return end
  local pp = state.player
  state.playerAgeS = (state.playerAgeS or 0) + dt
  local st
  local mode = state.flyMode
  if mode == "leave" then
    local away = state.leaveDir or { x = 0, y = 1 }
    st = Flight.waypoint(heli.pos.x + away.x * LEAVE_M, heli.pos.y + away.y * LEAVE_M,
      heli.pos.z + SPAWN_EXTRA_ALT_M)
  elseif mode == "orbit" and state.look then
    st = Flight.station(heli, { pos = state.look, vel = { x = 0, y = 0 }, groundZ = state.look.z }, dt)
  elseif pp then
    st = Flight.station(heli, { pos = pp.pos, vel = pp.vel, groundZ = pp.pos.z }, dt)
  else
    st = Flight.waypoint(heli.pos.x, heli.pos.y, heli.pos.z)
  end
  local face = state.look or (pp and pp.pos)
  Flight.step(heli, dt, st, { groundZ = state.groundZ, faceX = face and face.x, faceY = face and face.y })
  if not place(dt) then
    despawn("model gone")
    state.crew = newCrew()
    return
  end
  local fadeS = mode == "leave" and -ROTOR_FADE_OUT_S or ROTOR_FADE_IN_S
  state.rotorFade = math.max(0, math.min(1, (state.rotorFade or 1) + dt / fadeS))
  updateRotorSound(dt, heli.pos, state.rotorFade)
end

-- 10 Hz: what the crew sees and decides.
local function crewTick(dt)
  if not state.levelReady then return end
  local a = adapter()
  local crew = state.crew
  local opts = crewOptions()
  for k, v in pairs(opts) do crew.opts[k] = v end
  local wanted = cfg("heli.enabled") and chase() and chase().wanted and chase().wanted() or nil
  if state.test then
    wanted = { level = 5, state = "pursuit", armed = wanted and wanted.armed or false,
      seen = wanted and wanted.seen or false }
  end
  local playerId = a.playerVehicleId()
  local pose = playerId and a.pose(playerId)
  local player
  if pose and pose.valid then
    local speed = math.sqrt(pose.vel.x ^ 2 + pose.vel.y ^ 2)
    player = { pos = pose.pos, vel = pose.vel, speed = speed,
      dir = g("pog_chase_radio").compass(pose.vel.x, pose.vel.y),
      mph = g("pog_chase_radio").mph(speed) }
  end
  state.player, state.playerAgeS = player, 0
  state.night = a.isNight() == true -- unknown (nil) counts as day, like real crews: the light is for the dark
  local heli = state.heli
  local sees = false
  if heli and player then
    for k, v in pairs(flightOptions()) do heli.opts[k] = v end
    local from = { x = heli.pos.x, y = heli.pos.y, z = heli.pos.z - SIGHT_START_M }
    local to = { x = player.pos.x, y = player.pos.y, z = player.pos.z + EYE_HEIGHT_M }
    sees = a.castRay(from, to) == nil
    state.groundZ = a.groundZ(heli.pos, 0, GROUND_PROBE_M)
  end
  if not player and crew.phase ~= "idle" and crew.phase ~= "leaving" then
    wanted = nil -- no car to follow: go home
  end
  local out = Crew.tick(crew, {
    t = now(), dt = dt or 1 / CREW_HZ, wanted = wanted, sees = sees,
    groundSees = wanted ~= nil and wanted.seen == true, player = player or { pos = { x = 0, y = 0, z = 0 } },
    heliPos = heli and heli.pos or nil, spawned = heli ~= nil,
    outOfView = heli ~= nil and (state.rotorFade or 0) <= ROTOR_FADE_QUIET and gone(heli.pos),
  })
  state.sees = sees
  for _, e in ipairs(out.events) do
    if e.kind == "radio" then
      if e.key == "heliLaunch" then
        a.uiMessage(string.format("POLICE HELICOPTER LAUNCHED - ETA %d s", math.floor(crew.eta + 0.5)), ALERT_S,
          "pogHeliAlert")
        state.ctx.events.emit("heli.launched", { eta = crew.eta })
        log().info("heli", "launched (heat %s), ETA %.0f s", tostring(wanted and wanted.level), crew.eta)
      elseif e.key == "heliOnScene" or e.key == "heliOnSceneNoVisual" then
        state.ctx.events.emit("heli.arrived", {})
      end
      if chase() and chase().radioSay then chase().radioSay(e.speaker, e.key, e.fields, e.priority) end
      log().info("heli", "%s: %s", e.speaker, e.key)
    elseif e.kind == "megaphone" then
      playMegaphone(e.line)
    elseif e.kind == "spawn" then
      if not (player and spawn(player)) then
        -- no model (or no car): the crew is called off rather than relaying from an aircraft nobody can see
        state.crew = newCrew()
        state.crew.spent = true
        state.test = nil
        return
      end
    elseif e.kind == "despawn" then
      despawn("left")
    end
  end
  if out.fly == "leave" and state.flyMode ~= "leave" and state.heli and player then
    local dx, dy = state.heli.pos.x - player.pos.x, state.heli.pos.y - player.pos.y
    local l = math.max(math.sqrt(dx * dx + dy * dy), 1e-6)
    state.leaveDir = { x = dx / l, y = dy / l }
  end
  state.flyMode, state.look = out.fly, out.look
  if crew.phase == "launched" then
    prepare()
  elseif crew.phase == "idle" then
    if state.props and not state.heli then removeProps() end -- called off before it appeared
    state.test = nil
  end
  if out.relay and player and chase() and chase().airSighting and not state.test then
    chase().airSighting({ pos = player.pos, vel = player.vel, speed = player.speed, source = Crew.CALLSIGN })
    state.relays = (state.relays or 0) + 1
  end
end

--- For the HUD and the POG Cops app.
function M.uiStatus()
  if not state.ctx or not state.crew then return { phase = "off" } end
  local crew = state.crew
  local t = now()
  local fuel = cfg("heli.fuelMin") * 60
  return {
    enabled = cfg("heli.enabled"), phase = crew.phase, track = crew.track, test = state.test == true,
    etaS = crew.phase == "launched" and math.max(0, math.floor(crew.launchT + crew.eta - t + 0.5)) or nil,
    fuelS = (crew.phase == "onStation" and fuel > 0) and math.max(0, math.floor(fuel - (crew.onStationS or 0))) or nil,
    spotlight = state.lightOn == true, sees = state.sees == true,
  }
end

local function pushUi()
  adapter().uiTrigger(UI_EVENT, M.uiStatus())
end

-- Console / test ---------------------------------------------------------------------------------

--- Test: bring the helicopter now, with or without a chase. etaS = seconds until it arrives (default 12).
function M.launch(etaS)
  if not state.ctx or not state.levelReady then return false, "helicopter not started" end
  if state.crew.phase ~= "idle" then return false, "already " .. state.crew.phase end
  etaS = math.max(tonumber(etaS) or 12, 1)
  state.test = true
  state.crew = newCrew()
  state.crew.opts.etaMinS, state.crew.opts.etaMaxS = etaS, etaS
  state.crew.opts.approachS = math.min(Crew.DEFAULTS.approachS, etaS)
  return true
end

--- Send the helicopter home now.
function M.dismiss()
  if not state.ctx or not state.crew then return false end
  state.test = nil
  local crew = state.crew
  if crew.phase == "idle" then return false end
  crew.spent = true
  if state.heli then
    crew.phase, crew.phaseT = "leaving", now()
  else
    crew.phase = "idle"
  end
  return true
end

--- Test: one loudspeaker line now (a given line key of pog_lib/heli_crew.LINES, or the next in turn).
function M.megaphone(line)
  if not state.ctx then return false, "helicopter not started" end
  if not Crew.LINES[line or ""] then
    state.testLine = (state.testLine or 0) % #Crew.MOVING_LINES + 1
    line = Crew.MOVING_LINES[state.testLine]
  end
  return playMegaphone(line)
end

--- Self-test: can the engine make the model, the light and the sound? Creates them 60 m over the player's car
-- for a moment and removes them again. Returns { model, rotor, tail, light, sound } (true or an error text).
function M.probe()
  if not state.ctx then return nil, "helicopter not started" end
  if state.heli or state.props then return { busy = true } end
  local a = adapter()
  local out = {}
  local props, err = createProps()
  out.model = props and true or tostring(err)
  if props then
    out.rotor, out.tail, out.light = props.rotor ~= nil, props.tail ~= nil, props.light ~= nil
    out.navLights = #props.nav
    local id = a.playerVehicleId()
    local pose = id and a.pose(id)
    local pos = { x = 0, y = 0, z = PROBE_HEIGHT_M }
    if pose and pose.valid then pos = { x = pose.pos.x, y = pose.pos.y, z = pose.pos.z + PROBE_HEIGHT_M } end
    local okMove, moveErr = a.moveModel(props.body, pos, { x = 0, y = 1, z = 0 }, { x = 0, y = 0, z = 1 })
    out.move = okMove and true or tostring(moveErr)
    if props.light then
      local okAim, aimErr = a.aimLight(props.light, pos, { x = 0, y = 0, z = -1 })
      out.aim = okAim and true or tostring(aimErr)
    end
    state.props = props
    removeProps()
  end
  out.materials = state.materialsResult -- true, the error, or nil when this level has not loaded them yet
  local sid, sErr = a.playSoundFile(Sound.dir .. Sound.rotorChunk, 0.0001, 1)
  out.sound = sid ~= nil and true or tostring(sErr)
  if sid ~= nil then
    out.soundVolume = a.soundVolume(sid, 0.0001) == true
    a.soundStop(sid)
  end
  return out
end

-- Subsystem --------------------------------------------------------------------------------------

function M.onExtensionLoaded()
  local config = g("pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

function M.pogStart(ctx)
  state.ctx = ctx
  if not ctx.config.isDefined("heli.enabled") then ctx.config.defineAll(M.SETTINGS) end
  state.crew = newCrew()
  state.relays, state.megaphoneCalls = 0, 0
  ctx.scheduler.every("heli.crew", CREW_HZ, crewTick, { owner = OWNER, budgetMs = CREW_BUDGET_MS })
  ctx.scheduler.every("heli.fly", FLY_HZ, fly, { owner = OWNER, budgetMs = FLY_BUDGET_MS })
  ctx.scheduler.every("heli.ui", UI_HZ, pushUi, { owner = OWNER })
  ctx.events.on("config.changed", function(change)
    if type(change) == "table" and type(change.key) == "string" and change.key:sub(1, 5) == "heli." then
      state.lightDirty = true
      if change.key == "heli.enabled" and change.value == false then M.dismiss() end
    end
  end, OWNER)
end

function M.pogLevelReady()
  state.levelReady = true
  state.materialsLoaded, state.materialsResult = nil, nil
end

function M.pogLevelEnd()
  state.levelReady = false
  despawn("level end")
  state.test, state.player, state.look, state.flyMode = nil, nil, nil, nil
  if state.ctx then state.crew = newCrew() end
end

function M.pogStop(ctx)
  M.pogLevelEnd()
  ctx.scheduler.cancelOwner(OWNER)
  ctx.events.offOwner(OWNER)
  state.ctx, state.crew = nil, nil
end

function M.pogStatus()
  if not state.ctx then return { running = false } end
  local heli = state.heli
  local s = {
    running = true, enabled = cfg("heli.enabled"), crew = Crew.status(state.crew), test = state.test == true,
    spawned = heli ~= nil, sees = state.sees == true, flyMode = state.flyMode, spotlight = state.lightOn == true,
    relays = state.relays, megaphoneCalls = state.megaphoneCalls,
    rotorSound = state.sound and { mode = state.sound.mode, playing = #state.sound.sources,
      emitter = state.sound.emitter ~= nil, failures = state.sound.failures } or nil,
    lightCandela = lightIntensity(), beamDeg = cfg("heli.beamDeg"),
  }
  if heli then
    s.pos = { x = heli.pos.x, y = heli.pos.y, z = heli.pos.z }
    s.speedMph = math.sqrt(heli.vel.x ^ 2 + heli.vel.y ^ 2) * MPS_TO_MPH
    s.distToPlayerM = state.player and Flight.dist2(heli.pos, state.player.pos) or nil
    s.heightOverPlayerM = state.player and (heli.pos.z - state.player.pos.z) or nil
  end
  return s
end

function M._state() return state end

return M
