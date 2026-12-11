-- pog_lib/heli_crew: what the police helicopter crew decides. Pure logic, no engine calls.
--
-- Life of a call-out (Greyson 2026-12-10): at heat level 4 dispatch launches "Air-1"; it reports en route with
-- an ETA under a minute and appears out of the player's view a short flight away, flies in, locks on and
-- follows from the side. While it has eyes on, it relays the car's direction and speed to the ground units
-- (they keep the pursuit even when no car sees the suspect), lights the car with its searchlight at night and
-- now and then calls "pull over" on the loudspeaker. Cover (tunnels, bridges, garages) breaks its view: after
-- GRACE_S it reports lost visual and searches round the last sighting; after loseAfterS it has lost the car and
-- sweeps the area with the light, and only finds it again where it is looking or when a ground unit spots it.
-- It goes home when the chase is over or after fuelS on station.
--
--   local C = require("pog_lib/heli_crew")
--   local crew = C.new(opts, rand)
--   local out = C.tick(crew, { t, dt, wanted, sees, groundSees, player = {pos, vel}, heliPos, spawned })
--   -- out.events: { kind = "radio", speaker, key, fields, priority } | { kind = "megaphone", line }
--   --             | { kind = "spawn" } | { kind = "despawn" }
--   -- out.relay: true while ground units may treat the car as seen (the crew has it)
--   -- out.look: the point the crew is looking at (searchlight aim, search orbit centre)
--   -- out.fly: "follow" (station beside the car) | "orbit" (round out.look) | "leave" | "none"

local M = {}

M.CALLSIGN = "Air-1"
M.DISPATCH = "Dispatch"

M.DEFAULTS = {
  launchLevel = 4,            -- heat level that launches the helicopter
  etaMinS = 35, etaMaxS = 55, -- s from launch to arrival over the car (Greyson: under a minute)
  approachS = 14,             -- s of that spent flying in, visible (it appears this long before the ETA)
  onSceneM = 320,             -- m from the car: arrived
  graceS = 3.0,               -- s out of view before the crew calls lost visual (relay continues meanwhile)
  coverBreaksSight = true,    -- false: the crew always sees the car once on station (no hiding)
  loseAfterS = 25,            -- s hidden before the car is lost and the crew sweeps the area
  searchRadiusM = 60,         -- m round the last sighting where the crew re-spots the car, at first ...
  searchGrowMps = 45,         -- ... growing as fast as a car can leave (100 mph): until the car is lost, coming
                              -- out from behind a building or the far end of a tunnel is seen at once
  lostCallGapS = 20,          -- s between "lost visual" calls (a street of tall buildings must not fill the radio)
  sweepViewM = 90,            -- m round the sweep point where a lost car is re-spotted
  sweepGrowMps = 6,           -- m/s the sweep spiral widens
  sweepMaxM = 650,            -- m largest sweep radius
  sweepPeriodS = 22,          -- s per turn of the sweep spiral
  fuelS = 480,                -- s on station before it must go home (0 = no limit)
  relayMinS = 12, relayMaxS = 18,            -- s between position updates on the radio
  megaphone = true,
  megaphoneRangeM = 300,      -- m: only within this slant range (a 700 W airborne PA carries a few hundred m)
  megaphoneFirstMinS = 5, megaphoneFirstMaxS = 9,  -- s after the crew first has eyes on
  megaphoneMinS = 30, megaphoneMaxS = 50,          -- s between calls (Greyson: not so often it's annoying)
  stoppedMps = 2.0,           -- m/s: slower than this the car counts as stopped
  leaveTimeoutS = 60,         -- s: a leaving helicopter is removed after this even if it is still in view
  endGraceS = 6,              -- s the chase must stay over before the helicopter is called off: the test
                              -- buttons, a respawned lead car or a one-tick state change must not cancel it
}

-- Loudspeaker lines (sound file stems in art/sound/pog/heli/, text for the subtitles).
M.LINES = {
  pullOver = "Driver, pull over now!",
  pullRight = "Pull over to the right and stop your vehicle!",
  stopVehicle = "Police! Stop the vehicle!",
  cantOutrun = "You cannot outrun the helicopter. Pull over!",
  stayInCar = "Stay in the vehicle! Do not get out!",
  handsOut = "Driver, put your hands out the window!",
  engineOff = "Turn off the engine now!",
  dropWeapon = "Drop the weapon! Drop it now!",
}
M.MOVING_LINES = { "pullOver", "pullRight", "stopVehicle", "cantOutrun" }
M.STOPPED_LINES = { "stayInCar", "handsOut", "engineOff" }
M.ARMED_LINES = { "dropWeapon" }

-- Brain states in which the helicopter keeps flying. "disabled" (the lead car is stuck or wrecked) is part of the
-- chase: the brain goes back to lost a few seconds later and asks for a new car (in game 2026-12-10 it called the
-- helicopter off and launched it again with a new ETA).
local ACTIVE_CHASE = { pursuit = true, lost = true, search = true, stop = true, disabled = true }

local function between(rand, lo, hi) return lo + (hi - lo) * rand() end
local function dist2(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end
local function speedOf(v) return v and math.sqrt((v.x or 0) ^ 2 + (v.y or 0) ^ 2) or 0 end

--- New crew. opts override M.DEFAULTS; rand() returns 0..1 (seeded by the caller).
function M.new(opts, rand)
  local o = {}
  for k, v in pairs(M.DEFAULTS) do o[k] = v end
  for k, v in pairs(opts or {}) do o[k] = v end
  return { opts = o, rand = rand or math.random, phase = "idle", spent = false, history = {} }
end

--- Is a chase on that the helicopter should fly in (wanted = pog_chase_main.wanted() or nil)?
function M.chaseActive(wanted)
  return type(wanted) == "table" and ACTIVE_CHASE[wanted.state] == true
end

local function radio(out, speaker, key, fields, priority)
  out.events[#out.events + 1] = { kind = "radio", speaker = speaker, key = key, fields = fields or {},
    priority = priority or 2 }
end

local function setPhase(crew, phase, t, why)
  if crew.phase == phase then return end
  crew.history[#crew.history + 1] = { from = crew.phase, to = phase, t = t, why = why }
  if #crew.history > 20 then table.remove(crew.history, 1) end
  crew.phase, crew.phaseT = phase, t
end

local function situation(player)
  local speed = speedOf(player and player.vel)
  return { speed = speed, dir = player and player.dir or "direction unknown" }
end

local function pickLine(crew, armed, stopped)
  local pool = {}
  for _, k in ipairs(stopped and M.STOPPED_LINES or M.MOVING_LINES) do pool[#pool + 1] = k end
  if armed then for _, k in ipairs(M.ARMED_LINES) do pool[#pool + 1] = k end end
  local choices = {}
  for _, k in ipairs(pool) do
    if k ~= crew.lastLine then choices[#choices + 1] = k end
  end
  if #choices == 0 then choices = pool end
  local k = choices[math.min(#choices, math.floor(crew.rand() * #choices) + 1)]
  crew.lastLine = k
  return k
end

-- Start leaving (chase over, fuel, cancelled). Before the helicopter is in the air there is nothing to fly.
local function goHome(crew, out, t, why, key)
  if crew.phase == "launched" then
    radio(out, M.DISPATCH, "heliCancel", { unit = M.CALLSIGN }, 2)
    setPhase(crew, "idle", t, why)
    return
  end
  if key then radio(out, M.CALLSIGN, key, { unit = M.CALLSIGN }, 2) end
  setPhase(crew, "leaving", t, why)
end

local function relayFields(sit, player)
  return { unit = M.CALLSIGN, dir = sit.dir, speed = player and player.mph or "unknown" }
end

-- Eyes on (again): reset the hidden clock and schedule the radio and the loudspeaker.
local function acquire(crew, t, player)
  crew.track = "tracking"
  crew.hiddenS, crew.lostT = 0, nil
  crew.lastSeen = { x = player.pos.x, y = player.pos.y, z = player.pos.z }
  crew.lastVel = { x = player.vel and player.vel.x or 0, y = player.vel and player.vel.y or 0 }
  local o = crew.opts
  crew.nextRelay = t + between(crew.rand, o.relayMinS, o.relayMaxS)
  crew.nextMegaphone = math.max(crew.nextMegaphone or 0, t + between(crew.rand, o.megaphoneFirstMinS,
    o.megaphoneFirstMaxS))
end

local function sweepPoint(crew, t)
  local o = crew.opts
  local age = t - (crew.lostT or t)
  local r = math.min(o.sweepMaxM, 40 + o.sweepGrowMps * age)
  local a = age * 2 * math.pi / o.sweepPeriodS
  return { x = crew.lastSeen.x + math.cos(a) * r, y = crew.lastSeen.y + math.sin(a) * r, z = crew.lastSeen.z }
end

-- Searching centre: the last sighting dead-reckoned a few seconds (like the police picture does).
local function searchCentre(crew)
  local drift = math.min(crew.hiddenS or 0, 4)
  return { x = crew.lastSeen.x + crew.lastVel.x * drift, y = crew.lastSeen.y + crew.lastVel.y * drift,
    z = crew.lastSeen.z }
end

-- On station: track, search, sweep; relay, loudspeaker, fuel.
local function onStation(crew, inp, out)
  local o, t, player = crew.opts, inp.t, inp.player
  local sees = inp.sees or not o.coverBreaksSight
  local sit = situation(player)
  crew.onStationS = (crew.onStationS or 0) + inp.dt
  if crew.track == "tracking" then
    if sees then
      crew.hiddenS = 0
      crew.lastSeen = { x = player.pos.x, y = player.pos.y, z = player.pos.z }
      crew.lastVel = { x = player.vel and player.vel.x or 0, y = player.vel and player.vel.y or 0 }
    else
      crew.hiddenS = (crew.hiddenS or 0) + inp.dt
      if crew.hiddenS >= o.graceS then
        crew.track = "searching"
        crew.lostCalled = t - (crew.lastLostCallT or -math.huge) >= o.lostCallGapS
        if crew.lostCalled then
          crew.lastLostCallT = t
          radio(out, M.CALLSIGN, "heliLostVisual", relayFields(sit, player), 3)
        end
      end
    end
  elseif crew.track == "searching" or crew.track == "lost" then
    crew.hiddenS = (crew.hiddenS or 0) + inp.dt
    local found = false
    if inp.groundSees then
      found = true
    elseif sees and crew.track == "searching" then
      found = dist2(player.pos, crew.lastSeen) <= o.searchRadiusM + o.searchGrowMps * crew.hiddenS
    elseif sees then
      found = dist2(player.pos, sweepPoint(crew, t)) <= o.sweepViewM
    end
    if found then
      local announce = crew.lostCalled or crew.track == "lost"
      acquire(crew, t, player)
      if announce then radio(out, M.CALLSIGN, "heliReacquired", relayFields(sit, player), 3) end
    elseif crew.track == "searching" and crew.hiddenS >= o.loseAfterS then
      crew.track, crew.lostT = "lost", t
      radio(out, M.CALLSIGN, "heliLost", { unit = M.CALLSIGN }, 3)
    end
  end
  out.relay = crew.track == "tracking"
  if crew.track == "tracking" then
    out.look, out.fly = { x = player.pos.x, y = player.pos.y, z = player.pos.z }, "follow"
    if sees and t >= (crew.nextRelay or math.huge) then
      radio(out, M.CALLSIGN, sit.speed < o.stoppedMps and "heliRelayStopped" or "heliRelay",
        relayFields(sit, player), 2)
      crew.nextRelay = t + between(crew.rand, o.relayMinS, o.relayMaxS)
    end
    local slant = inp.heliPos and math.sqrt((inp.heliPos.x - player.pos.x) ^ 2 + (inp.heliPos.y - player.pos.y) ^ 2
      + (inp.heliPos.z - player.pos.z) ^ 2) or math.huge
    if o.megaphone and sees and slant <= o.megaphoneRangeM and t >= (crew.nextMegaphone or math.huge) then
      local armed = type(inp.wanted) == "table" and inp.wanted.armed == true
      out.events[#out.events + 1] = { kind = "megaphone", line = pickLine(crew, armed, sit.speed < o.stoppedMps) }
      crew.nextMegaphone = t + between(crew.rand, o.megaphoneMinS, o.megaphoneMaxS)
    end
  elseif crew.track == "searching" then
    out.look, out.fly = searchCentre(crew), "orbit"
  else
    out.look, out.fly = sweepPoint(crew, t), "orbit"
  end
  if o.fuelS > 0 and crew.onStationS >= o.fuelS then
    crew.spent = true
    goHome(crew, out, t, "fuel", "heliBingo")
  end
end

--- One tick. inp = { t, dt, wanted (pog_chase_main.wanted() or nil), sees (line of sight from the helicopter
-- to the car), groundSees (a ground unit sees the car), player = { pos, vel, dir (compass), mph },
-- heliPos (nil until spawned), spawned (the helicopter is in the world) }. Returns { events, relay, look, fly }.
function M.tick(crew, inp)
  local o, t = crew.opts, inp.t
  local out = { events = {}, relay = false, look = nil, fly = "none" }
  local active = M.chaseActive(inp.wanted)
  if active or crew.activeT == nil then crew.activeT = t end
  -- over: no chase for endGraceS. Launching still needs a chase right now.
  local over = not active and t - crew.activeT >= o.endGraceS
  if over then crew.spent = false end
  local phase = crew.phase
  if phase == "idle" then
    if active and not crew.spent and (inp.wanted.level or 0) >= o.launchLevel then
      crew.eta = between(crew.rand, o.etaMinS, o.etaMaxS)
      crew.launchT, crew.spawnT = t, t + math.max(0, crew.eta - o.approachS)
      crew.onStationS, crew.track, crew.nextMegaphone = 0, nil, nil
      setPhase(crew, "launched", t, "heat " .. tostring(inp.wanted.level))
      radio(out, M.DISPATCH, "heliLaunch", { unit = M.CALLSIGN }, 3)
      radio(out, M.CALLSIGN, "heliEnroute", { unit = M.CALLSIGN, eta = math.floor(crew.eta / 5 + 0.5) * 5 }, 3)
    end
  elseif phase == "launched" then
    if over then
      goHome(crew, out, t, "chase over")
    elseif active and t >= crew.spawnT then
      out.events[#out.events + 1] = { kind = "spawn" }
      setPhase(crew, "inbound", t, "airborne")
    end
  elseif phase == "inbound" then
    out.fly = "follow"
    out.look = inp.player and inp.player.pos or nil
    if over then
      goHome(crew, out, t, "chase over", "heliClear")
    elseif inp.heliPos and inp.player and dist2(inp.heliPos, inp.player.pos) <= o.onSceneM then
      setPhase(crew, "onStation", t, "on scene")
      local sit = situation(inp.player)
      if inp.sees or inp.groundSees or not o.coverBreaksSight then
        acquire(crew, t, inp.player)
        radio(out, M.CALLSIGN, "heliOnScene", relayFields(sit, inp.player), 3)
      else
        crew.track, crew.hiddenS = "searching", o.graceS
        crew.lastSeen = { x = inp.player.pos.x, y = inp.player.pos.y, z = inp.player.pos.z }
        crew.lastVel = { x = 0, y = 0 }
        radio(out, M.CALLSIGN, "heliOnSceneNoVisual", { unit = M.CALLSIGN }, 3)
      end
    end
  elseif phase == "onStation" then
    if over then
      goHome(crew, out, t, "chase over", "heliClear")
    else
      onStation(crew, inp, out)
    end
  elseif phase == "leaving" then
    out.fly = "leave"
    if not inp.spawned or inp.outOfView or t - (crew.phaseT or t) >= o.leaveTimeoutS then
      if inp.spawned then out.events[#out.events + 1] = { kind = "despawn" } end
      setPhase(crew, "idle", t, "gone")
    end
  end
  return out
end

--- Plain status for pogStatus / the HUD.
function M.status(crew)
  return { phase = crew.phase, track = crew.track, eta = crew.eta, onStationS = crew.onStationS,
    hiddenS = crew.hiddenS, spent = crew.spent, lastLine = crew.lastLine,
    lastChange = crew.history[#crew.history] }
end

return M
