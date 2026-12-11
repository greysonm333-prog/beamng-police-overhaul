-- pog_police_news: the TV news helicopter ("Sky 24 News"), for atmosphere only.
--
-- Greyson 2026-12-11: "A news helicopter at high heat that never helps the police, just for atmosphere." A long,
-- high-heat chase draws a news crew: it arrives later than the police unit, out of view, then circles high and
-- wide off the car's other side so its camera has the whole scene, and goes home when the story is over.
-- It never relays anything: no sightings, no searchlight, no loudspeaker. The only radio call is dispatch
-- telling the units it is there.
--
--   * pog_lib/news_crew    when it comes and goes (pure)
--   * pog_police_aircraft  the aircraft in the world (model, rotors, position lights, 3D rotor sound), shared with
--                          the police helicopter; same settings for the sound (heli.rotorSound, heli.volume)
--
-- Events: "news.arrived" {}, "news.left" { why }.
--
-- Console:
--   pog_police_news.launch(10)   -- test: bring it now (ETA in seconds), chase or no chase
--   pog_police_news.dismiss()    -- send it home
--   pog_police_news.pogStatus()

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_chase_main", "pog_police_aircraft" }

local Crew = require("pog_lib/news_crew")
local Flight = require("pog_lib/heli_flight")
local Model = require("pog_lib/heli_model_data")

M.SETTINGS = {
  ["news.enabled"] = { type = "boolean", default = true,
    description = "A TV news helicopter comes to film long, high-heat chases. Atmosphere only: it never helps "
      .. "the police." },
  ["news.launchLevel"] = { type = "integer", default = 5, min = 3, max = 5,
    description = "Heat level (stars) that brings the news helicopter, once it has lasted a while." },
  ["news.altitudeM"] = { type = "number", default = 230, min = 120, max = 500,
    description = "How high above you the news helicopter flies, m (above the police helicopter)." },
  ["news.sideM"] = { type = "number", default = 240, min = 100, max = 600,
    description = "How far off your side it flies, m (the other side from the police helicopter)." },
}

local OWNER = "news"
local CREW_HZ = 4
local FLY_HZ = 240                  -- every frame (the scheduler runs a task at most once per frame)
local CREW_BUDGET_MS, FLY_BUDGET_MS = 0.5, 0.8
local RADIO_PRIORITY = 1            -- the lowest: chase calls go first
local MPS_TO_MPH = 2.23694
local PREWARM_S = 4                 -- s after the level is ready: build the model, hidden

-- Flight: a camera platform, not a pursuit unit. It keeps off the car's LEFT (the police unit flies on its
-- right), well behind, and circles a stopped car wide and slow.
local FLIGHT = {
  behindM = 120, orbitRadiusM = 320, orbitPeriodS = 110, maxSpeedMps = 72, leadS = 0.5,
}

local state = { ctx = nil, levelReady = false }

local function g(name) return rawget(_G, name) end
local function air() return g("pog_police_aircraft") end
local function adapter() return state.ctx.adapter end
local function cfg(key) return state.ctx.config.get(key) end
local function now() return state.ctx.scheduler.time() end
local function log() return state.ctx.log end
local function chase() return g("pog_chase_main") end

local function crewOptions()
  return { launchLevel = cfg("news.launchLevel") }
end

local function flightOptions()
  local o = { altitudeM = cfg("news.altitudeM"), sideM = -cfg("news.sideM") }
  for k, v in pairs(FLIGHT) do o[k] = v end
  return o
end

local function newCrew()
  local rng = state.ctx.rng
  return Crew.new(crewOptions(), function() return rng:next() end)
end

local function aircraftSpec()
  return {
    tag = "news", name = "pog_news_heli", body = Model.newsBody,
    nav = function() return cfg("heli.navLights") end,
    lightsOn = function() return state.night == true end,
    volume = function() return cfg("heli.volume") end,
    soundMode = function() return cfg("heli.rotorSound") end,
  }
end

local function despawn(why)
  local wasUp = state.craft and state.craft.heli ~= nil
  if state.craft then
    -- kept hidden for the next story (a deleted model is imported from its .dae again: about 80 ms)
    if why == "level end" or why == "model gone" then air().remove(state.craft) else air().park(state.craft) end
  end
  if wasUp then
    log().info("news", "news helicopter removed (%s)", tostring(why))
    state.ctx.events.emit("news.left", { why = why })
  end
end

local function spawn(playerPos)
  local craft = state.craft
  if craft.heli then return true end
  local ok, l = air().spawnInbound(craft, playerPos, state.crew.opts.approachS, cfg("news.altitudeM"),
    flightOptions())
  if ok then log().info("news", "news helicopter in the air %.0f m out", l) end
  return ok
end

-- Every frame: fly and sound.
local function fly(dt)
  local craft = state.craft
  local heli = craft and craft.heli
  if not heli then return end
  dt = math.min(dt or 0, 0.1)
  if dt <= 0 then return end
  local pp = state.player
  local st
  if state.flyMode == "leave" then
    local away = state.leaveDir or { x = 0, y = 1 }
    st = Flight.waypoint(heli.pos.x + away.x * air().LEAVE_M, heli.pos.y + away.y * air().LEAVE_M,
      heli.pos.z + air().SPAWN_EXTRA_ALT_M)
  elseif pp then
    st = Flight.station(heli, { pos = pp.pos, vel = pp.vel, groundZ = pp.pos.z }, dt)
  else
    st = Flight.waypoint(heli.pos.x, heli.pos.y, heli.pos.z)
  end
  Flight.step(heli, dt, st, { groundZ = state.groundZ, faceX = pp and pp.pos.x, faceY = pp and pp.pos.y })
  if not air().place(craft, dt) then
    despawn("model gone")
    state.crew = newCrew()
    return
  end
  air().sound(craft, dt, state.flyMode == "leave")
end

-- A few times a second: is there a story, where is the car.
local function crewTick(dt)
  if not state.levelReady then return end
  local a = adapter()
  local crew = state.crew
  for k, v in pairs(crewOptions()) do crew.opts[k] = v end
  local wanted = cfg("news.enabled") and chase() and chase().wanted and chase().wanted() or nil
  if state.test then wanted = { level = 5, state = "pursuit" } end
  local playerId = a.playerVehicleId()
  local pose = playerId and a.pose(playerId)
  local player = (pose and pose.valid) and { pos = pose.pos, vel = pose.vel } or nil
  state.player = player
  state.night = a.isNight() == true
  local craft = state.craft
  local heli = craft.heli
  if heli then
    for k, v in pairs(flightOptions()) do heli.opts[k] = v end
    state.groundZ = a.groundZ(heli.pos, 0, 600)
  end
  if not player and crew.phase ~= "idle" and crew.phase ~= "leaving" then wanted = nil end
  local out = Crew.tick(crew, {
    t = now(), dt = dt, wanted = wanted, playerPos = player and player.pos, heliPos = heli and heli.pos,
    spawned = heli ~= nil,
    outOfView = heli ~= nil and air().quiet(craft) and air().gone(craft, heli.pos),
  })
  for _, e in ipairs(out.events) do
    if e.kind == "spawn" then
      if not (player and spawn(player.pos)) then
        state.crew = newCrew()
        state.crew.covered = true -- no model: not this chase
        state.test = nil
        return
      end
    elseif e.kind == "radio" then
      state.ctx.events.emit("news.arrived", {})
      if chase() and chase().radioSay then chase().radioSay("Dispatch", e.key, {}, RADIO_PRIORITY) end
      log().info("news", "%s over the chase", Crew.CALLSIGN)
    elseif e.kind == "despawn" then
      despawn("left")
    end
  end
  if out.fly == "leave" and state.flyMode ~= "leave" and heli and player then
    local dx, dy = heli.pos.x - player.pos.x, heli.pos.y - player.pos.y
    local l = math.max(math.sqrt(dx * dx + dy * dy), 1e-6)
    state.leaveDir = { x = dx / l, y = dy / l }
  end
  state.flyMode = out.fly
  if crew.phase == "waiting" then
    air().prepare(craft) -- build the model ahead of time (hidden), not in the second it appears
  elseif crew.phase == "idle" then
    state.test = nil
  end
end

-- Console / test ---------------------------------------------------------------------------------

--- Test: bring the news helicopter now, with or without a chase. etaS = seconds until it is over the car.
function M.launch(etaS)
  if not state.ctx or not state.levelReady then return false, "news helicopter not started" end
  if state.crew.phase ~= "idle" then return false, "already " .. state.crew.phase end
  etaS = math.max(tonumber(etaS) or 12, 1)
  state.test = true
  state.crew = newCrew()
  local o = state.crew.opts
  o.holdS, o.etaMinS, o.etaMaxS = 0, etaS, etaS
  o.approachS = math.min(Crew.DEFAULTS.approachS, etaS)
  return true
end

--- Send it home now.
function M.dismiss()
  if not state.ctx or not state.crew then return false end
  state.test = nil
  local crew = state.crew
  if crew.phase == "idle" then return false end
  crew.covered = true
  if state.craft.heli then
    crew.phase, crew.phaseT = "leaving", now()
  else
    crew.phase = "idle"
  end
  return true
end

-- Subsystem --------------------------------------------------------------------------------------

function M.onExtensionLoaded()
  local config = g("pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

function M.pogStart(ctx)
  state.ctx = ctx
  if not ctx.config.isDefined("news.enabled") then ctx.config.defineAll(M.SETTINGS) end
  state.crew = newCrew()
  state.craft = air().new(ctx, aircraftSpec())
  ctx.scheduler.every("news.crew", CREW_HZ, crewTick, { owner = OWNER, budgetMs = CREW_BUDGET_MS })
  ctx.scheduler.every("news.fly", FLY_HZ, fly, { owner = OWNER, budgetMs = FLY_BUDGET_MS })
  ctx.events.on("config.changed", function(change)
    if type(change) == "table" and change.key == "news.enabled" and change.value == false then M.dismiss() end
  end, OWNER)
end

function M.pogLevelReady()
  state.levelReady = true
  air().resetMaterials()
  -- build the model now, hidden, so its import is part of loading the level, not of a chase
  state.ctx.scheduler.after(PREWARM_S, function()
    if state.levelReady and not state.craft.heli and cfg("news.enabled") then air().prepare(state.craft) end
  end, { owner = OWNER, name = "news.prewarm" })
end

function M.pogLevelEnd()
  state.levelReady = false
  despawn("level end")
  state.test, state.player, state.flyMode = nil, nil, nil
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
  local heli = state.craft.heli
  local s = {
    running = true, enabled = cfg("news.enabled"), crew = Crew.status(state.crew), test = state.test == true,
    spawned = heli ~= nil, flyMode = state.flyMode, rotorSound = air().soundStatus(state.craft),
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
