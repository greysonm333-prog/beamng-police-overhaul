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
--   * pog_police_aircraft  the aircraft in the world (model, rotors, position lights, rotor sound with a
--                          direction), shared with the TV news helicopter (pog_police_news)
--   * this file            the glue: reads the chase, flies the aircraft, aims the searchlight, plays the
--                          loudspeaker and feeds the crew's sightings to the chase (pog_chase_main.airSighting)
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
  "pog_chase_main", "pog_chase_radio", "pog_police_aircraft" }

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
    description = "Red, green and flashing white position lights on the helicopters (police and news)." },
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
    description = "Loudness of the rotors (police and news helicopter) and the loudspeaker (above 1 is untested: "
      .. "the game may cap it)." },
  ["heli.rotorSound"] = { type = "enum", values = { "auto", "source", "emitter", "chunks", "off" },
    default = "auto",
    description = "How the rotor sound is played (both helicopters). auto: 3D (you hear where it is), and the "
      .. "older sound without direction if the game will not play the 3D one. source: 3D only (to test). "
      .. "emitter: the first 3D try (silent in game 2026-12-11). chunks: no direction, proven. off: silent." },
}

local OWNER = "heli"
local CREW_HZ = 10
local FLY_HZ = 240                  -- the scheduler runs a task at most once per frame, i.e. every frame
local UI_HZ = 2
local UI_EVENT = "PogHeli"
local CREW_BUDGET_MS, FLY_BUDGET_MS = 1.0, 1.0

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

-- Sound: our own distance model for the 2D sounds (gain = ref / distance, capped at 1). Greyson 2026-12-11:
-- "police heli sound too quiet". The files are about 6 dB louder now, the default volume went from 0.7 to 1, and
-- the distances below put it at full volume where it flies beside the car (about 150 m away).
local ROTOR_REF_M = 220             -- m within which the rotor plays at full volume
local PA_REF_M = 260
local SUBTITLE_S = 4.5
local ALERT_S = 6
local PROBE_HEIGHT_M = 60          -- m over the car where the self-test probe puts the model for a moment
local MPS_TO_MPH = 2.23694
local PREWARM_S = 3                 -- s after the level is ready: build the model, hidden

local state = { ctx = nil, levelReady = false }

local function g(name) return rawget(_G, name) end
local function air() return g("pog_police_aircraft") end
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
  return air().listenerGain(state.craft, pos, refM)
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

local function removeLight()
  if state.light then adapter().deleteProp(state.light) end
  state.light = nil
end

-- Remove the aircraft and the searchlight (also when the aircraft was only prepared, not yet in the air).
local function removeProps()
  if state.craft then air().remove(state.craft) end
  removeLight()
  state.heli = nil
end

-- Out of the sky. The model and searchlight stay (hidden, dark) for the next flight, except at the end of a
-- level or when the model is gone.
local function despawn(why)
  local wasUp = state.heli ~= nil
  if why == "level end" or why == "model gone" then
    removeProps()
  else
    if state.craft then air().park(state.craft) end
    if state.light and state.lightOn ~= false then
      adapter().setPropFields(state.light, { isEnabled = false, intensity = 0 })
    end
    state.heli = nil
  end
  if wasUp then
    log().info("heli", "helicopter removed (%s)", tostring(why))
    state.ctx.events.emit("heli.left", { why = why })
  end
  state.aim, state.lightOn = nil, nil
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

local function spawnSearchlight()
  local handle, err = adapter().spawnLight("SpotLight", lightFields(false), "pog_heli_searchlight")
  if not handle then log().warn("heli", "searchlight failed: %s", tostring(err)) end
  return handle
end

-- The aircraft as pog_police_aircraft sees it.
local function aircraftSpec()
  return {
    tag = "heli", name = "pog_heli", body = Model.body, refM = ROTOR_REF_M,
    nav = function() return cfg("heli.navLights") end,
    lightsOn = function() return state.night == true end,
    volume = function() return cfg("heli.volume") end,
    soundMode = function() return cfg("heli.rotorSound") end,
  }
end

-- Build the model, lights and materials ahead of time (hidden, dark): the first load of a model can take a
-- moment, and that moment belongs to the launch call, not to the second the helicopter appears.
local function prepare()
  if not air().prepare(state.craft) then return false end
  if not state.light then state.light = spawnSearchlight() end
  return true
end

local function spawn(pp)
  if state.heli then return true end
  if not prepare() then return false end
  local ok, l, at = air().spawnInbound(state.craft, pp.pos, state.crew.opts.approachS, cfg("heli.altitudeM"),
    flightOptions())
  if not ok then return false end
  state.heli = state.craft.heli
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

-- Place the aircraft and aim the searchlight for this frame. False when the level took the model away.
local function place(dt)
  local heli, a = state.heli, adapter()
  local q = air().place(state.craft, dt)
  if not q then return false end
  -- searchlight: follows the crew's eyes with a little lag
  if state.light then
    local look = state.look
    local nearEnough = look and Flight.dist2(heli.pos, look) <= LIGHT_ON_WITHIN_SHARE * lightRange()
    local on = look ~= nil and nearEnough and wantSpotlight() and state.crew.phase ~= "leaving"
    local changed = on ~= state.lightOn or state.lightDirty
    if changed then
      state.lightOn, state.lightDirty = on, nil
      a.setPropFields(state.light, lightFields(on))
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
    a.aimLight(state.light, lightPos, dir)
  end
  return true
end

-- Every frame: fly, place, sound.
local function fly(dt)
  local heli = state.heli
  if not heli or not state.craft.props then return end
  dt = math.min(dt or 0, 0.1)
  if dt <= 0 then return end
  local pp = state.player
  state.playerAgeS = (state.playerAgeS or 0) + dt
  local st
  local mode = state.flyMode
  if mode == "leave" then
    local away = state.leaveDir or { x = 0, y = 1 }
    st = Flight.waypoint(heli.pos.x + away.x * air().LEAVE_M, heli.pos.y + away.y * air().LEAVE_M,
      heli.pos.z + air().SPAWN_EXTRA_ALT_M)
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
  air().sound(state.craft, dt, mode == "leave")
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
    outOfView = heli ~= nil and air().quiet(state.craft) and air().gone(state.craft, heli.pos),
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
-- for a moment and removes them again. Returns { model, rotor, tail, light, move, aim, sound, soundVolume,
-- emitter, emitterMove } (true or an error text); emitter = the 3D rotor sound source.
function M.probe()
  if not state.ctx then return nil, "helicopter not started" end
  if state.heli then return { busy = true } end
  local a = adapter()
  local out = {}
  local craft = air().new(state.ctx, aircraftSpec())
  local okModel, err = air().prepare(craft)
  out.model = okModel and true or tostring(err)
  local id = a.playerVehicleId()
  local pose = id and a.pose(id)
  local pos = { x = 0, y = 0, z = PROBE_HEIGHT_M }
  if pose and pose.valid then pos = { x = pose.pos.x, y = pose.pos.y, z = pose.pos.z + PROBE_HEIGHT_M } end
  if okModel then
    local props = craft.props
    out.rotor, out.tail, out.navLights = props.rotor ~= nil, props.tail ~= nil, #props.nav
    local okMove, moveErr = a.moveModel(props.body, pos, { x = 0, y = 1, z = 0 }, { x = 0, y = 0, z = 1 })
    out.move = okMove and true or tostring(moveErr)
    local light = spawnSearchlight()
    out.light = light ~= nil
    if light then
      local okAim, aimErr = a.aimLight(light, pos, { x = 0, y = 0, z = -1 })
      out.aim = okAim and true or tostring(aimErr)
      a.deleteProp(light)
    end
    air().remove(craft)
  end
  out.materials = air().materialsResult() -- true, the error, or nil when this level has not loaded them yet
  local sid, sErr = a.playSoundFile(Sound.dir .. Sound.rotorChunk, 0.0001, 1)
  out.sound = sid ~= nil and true or tostring(sErr)
  if sid ~= nil then
    out.soundVolume = a.soundVolume(sid, 0.0001) == true
    a.soundStop(sid)
  end
  -- the 3D rotor sound (the source auto mode uses): made silent, moved once, removed. Whether the game plays it
  -- is checked by the engine-call check (soundPlaying) and in flight (auto falls back); hearing it is for the run
  -- sheet. Kept under the field names "emitter" / "emitterMove" that the self-test row reads.
  local src, srcErr = a.createSoundSource(Sound.dir .. Sound.rotorLoop, "AudioDefaultLoop3D", 0.0001)
  out.emitter = src ~= nil and true or tostring(srcErr)
  if src then
    local okMove, moveSrcErr = a.moveSoundSource(src, pos)
    out.emitterMove = okMove and true or tostring(moveSrcErr)
    a.deleteSoundSource(src)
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
  state.craft = air().new(ctx, aircraftSpec())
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
  air().resetMaterials()
  -- build the model now, hidden, so the shape import (about 80 ms) is part of loading the level, not of a chase
  state.ctx.scheduler.after(PREWARM_S, function()
    if not state.levelReady or state.heli or not cfg("heli.enabled") then return end
    local t0 = os.clock()
    if prepare() then log().info("heli", "helicopter model ready (%.0f ms, hidden until it is launched)",
      (os.clock() - t0) * 1000) end
  end, { owner = OWNER, name = "heli.prewarm" })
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
  state.ctx, state.crew, state.craft = nil, nil, nil
end

function M.pogStatus()
  if not state.ctx then return { running = false } end
  local heli = state.heli
  local s = {
    running = true, enabled = cfg("heli.enabled"), crew = Crew.status(state.crew), test = state.test == true,
    spawned = heli ~= nil, sees = state.sees == true, flyMode = state.flyMode, spotlight = state.lightOn == true,
    relays = state.relays, megaphoneCalls = state.megaphoneCalls,
    rotorSound = air().soundStatus(state.craft),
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
