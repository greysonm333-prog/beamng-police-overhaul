-- pog_chase_main: the chase director. Senses for the police, runs their brains, drives the cars.
--
-- M2 first slice: one patrol unit at a time.
--   * When the pool is ready and the road index is built, one pool car is brought onto a
--     paved road chase.spawnMinM..chase.spawnMaxM from the player, out of the player's view,
--     and patrols in vanilla traffic mode.
--   * 10 Hz: the unit looks (pog_chase_perception, line-of-sight rays) and runs its moving
--     radar; sightings go into the police picture (pog_chase_knowledge). The brain
--     (pog_chase_brain) only gets the true position while the unit sees the player.
--   * The brain's decisions become driver commands (pog_police_drivers), light bar changes,
--     offenses and risk (pog_chase_heat), radio calls (pog_chase_radio) and outcomes.
--   * Lost: vanilla AI drives hot to the road node nearest the believed position.
--     Search: the unit roams road nodes around the last sighting until it times out.
--   * A unit that is stuck (driver abort, or not moving for STUCK_S while it should) is put
--     back on a road near the action, out of view; a patrol unit left far behind is moved up.
--
-- Events emitted: "chase.stateChanged" { from, to, why, callsign }, "chase.radio" { speaker,
-- text, priority, t, duration }, "chase.outcome" (scorecard).
-- UI events: PogChase (2 Hz state), PogRadio (each transmission), PogChaseOutcome (scorecard).
--
-- Split into modules (2026-12-11, behaviour unchanged): main keeps the tick, the brain's inputs and outputs, the
-- outcomes, the radio pump, the test API and the lifecycle. The state table below is the one state object;
-- pog_chase_ctx shares it and the small helpers with the glue modules:
--   pog_chase_fleet   pool cars in and out: spawning, backup requests, solo tests, wrecks, stragglers
--   pog_chase_drive   one unit's driving: tactics, race driver, roles, box/park/trail commands, lights, stuck
--   pog_chase_team    the backups and the commander: their eyes, the rolling box, roles, police fire
--   pog_chase_shots   the player's gunfire and 911 calls as the police perceive them
--   pog_chase_report  HUD state, the POG Cops test app push, pogStatus
-- No glue module names a function on*: the game calls every extension's on* functions as hooks.
--
-- Console:
--   pog_chase_main.spawn()            -- (re)place the unit near the player now
--   pog_chase_main.force("pursuit")   -- force a brain state
--   pog_chase_main.offense("stolen")  -- book an offense (makes the player wanted at level >= 2)
--   pog_chase_main.reset()            -- forget the chase, back to patrol
--   pog_chase_main.pogStatus()

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_chase_knowledge", "pog_chase_heat", "pog_chase_perception", "pog_chase_radio", "pog_chase_brain",
  "pog_chase_roads", "pog_chase_predict", "pog_chase_tactics", "pog_chase_squad",
  "pog_chase_command", "pog_chase_gunfire", "pog_chase_lightbar", "pog_chase_profile",
  "pog_chase_shooting", "pog_chase_witness", "pog_chase_corridor", "pog_chase_racing", "pog_chase_contain",
  "pog_chase_blockade", "pog_chase_pit", "pog_chase_force", "pog_chase_marksman", "pog_chase_firepos",
  "pog_chase_gunfight", "pog_chase_dismount", "pog_chase_straggler", "pog_chase_arrest",
  "pog_chase_ctx", "pog_chase_fleet", "pog_chase_drive", "pog_chase_team", "pog_chase_shots", "pog_chase_report",
  "pog_chase_recorder" }

M.SETTINGS = {
  ["chase.swapAhead"] = { type = "boolean", default = true,
    description = "A fresh police car (backup, or the replacement for one left far behind) joins ahead of you on "
      .. "the road you are on, or from a side road, out of your view, instead of somewhere around you." },
  ["chase.swapLeadS"] = { type = "number", default = 7, min = 3, max = 15,
    description = "How far ahead a fresh police car joins, in seconds of your driving (150-450 m)." },
  ["chase.enabled"] = { type = "boolean", default = true,
    description = "Police patrol and chase you (M2). Off removes the patrol unit." },
  ["chase.pursuitAggression"] = { type = "number", default = 0.75, min = 0.3, max = 1.0,
    description = "How hard the lead unit drives in a pursuit (0.3 normal traffic .. 1 limit of grip)." },
  ["chase.pressMode"] = { type = "enum", values = { "chase", "follow" }, default = "chase",
    description = "How the lead unit drives close behind you: vanilla chase mode (presses you) or follow mode." },
  ["chase.raceDriver"] = { type = "boolean", default = true,
    description = "Units chasing you drive with our race driver (racing line through corners, late braking, "
      .. "around traffic, on your tracks off-road). Off: the game's AI drives them." },
  ["chase.raceWallCheck"] = { type = "boolean", default = true,
    description = "The race driver's road is checked for walls and barriers inside the road's width." },
  ["chase.rubberBand"] = { type = "integer", default = 50, min = 0, max = 100, slider = true,
    description = "Hidden help for a cop that has fallen far behind you (from 60 m, all of it by 160 m): a little "
      .. "extra power on the throttle and extra grip. 0 = off (strict physics), 50 = medium, 100 = strong." },
  ["chase.raceGroundCheck"] = { type = "boolean", default = true,
    description = "Off-road, the ground beside your tracks is checked for ditches, steep drops and banks; "
      .. "the race driver keeps off them." },
  ["chase.pitEnabled"] = { type = "boolean", default = true,
    description = "Units may PIT you in realistic situations (serious chase, moderate speed, straight road)." },
  ["chase.pitNeedsBackup"] = { type = "boolean", default = false,
    description = "On: a PIT waits for a second unit close enough to pin you (not in a long chase or after "
      .. "shots). Off (default): a lone unit PITs too." },
  ["chase.pitBystanders"] = { type = "enum", values = { "loose", "strict", "off" }, default = "loose",
    description = "Traffic that stops a PIT. Loose: only a car in your lane or the next one about a second "
      .. "ahead (a push under way stops only for a car right in front or beside you). Strict: any car within "
      .. "3 s ahead across the whole road. Off: traffic never stops a PIT." },
  ["chase.maxBackups"] = { type = "integer", default = 2, min = 0, max = 3,
    description = "Backup units dispatch sends into a serious pursuit (on top of the first unit)." },
  ["chase.supervisorCallOff"] = { type = "boolean", default = true,
    description = "A supervisor may call off a low-level chase (1-2 stars) that stays reckless for long. "
      .. "Off: the police never call a chase off." },
  ["chase.arrestMaxDamage"] = { type = "number", default = 0, min = 0, max = 1000000,
    description = "A unit with more crash damage than this (the game's damage number, logged at every "
      .. "arrest and crash) cannot arrest you. 0: off; crashed and flipped units still cannot." },
  ["chase.containEnabled"] = { type = "boolean", default = true,
    description = "Units box in a slow or stopped car (front, rear, side, cover) instead of driving into it." },
  ["chase.boxEnabled"] = { type = "boolean", default = true,
    description = "Three units may box you in at moderate speed and slow you to a stop (rolling box)." },
  ["chase.spawnMinM"] = { type = "number", default = 150, min = 50, max = 1000,
    description = "Closest a unit is placed to the player, m." },
  ["chase.spawnMaxM"] = { type = "number", default = 300, min = 80, max = 1500,
    description = "Farthest a unit is placed from the player, m." },
  ["chase.relocateM"] = { type = "number", default = 700, min = 200, max = 3000,
    description = "A patrol unit farther than this from the player for a while is moved closer, m." },
  ["chase.responseSpeed"] = { type = "number", default = 30, min = 10, max = 70,
    description = "Speed cap when driving hot to the last known position, m/s." },
  ["chase.searchSpeed"] = { type = "number", default = 16, min = 5, max = 40,
    description = "Speed cap while searching the area, m/s." },
  ["chase.pursuitSpeedCap"] = { type = "number", default = 0, min = 0, max = 90,
    description = "Speed cap for vanilla AI in a pursuit, m/s (0 = AI decides)." },
  ["chase.gunfireReactions"] = { type = "boolean", default = true,
    description = "Police react to your gunfire: units that see or hear it respond, heat jumps, more backup, "
      .. "and the pursuit of an armed suspect is never called off." },
  ["chase.shotUnitsDropOut"] = { type = "boolean", default = true,
    description = "A police car you shoot up badly enough pulls over and drops out; another unit replaces it." },
  ["chase.unitToughness"] = { type = "number", default = 1, min = 0.25, max = 4,
    description = "How much it takes to shoot a unit out (1: about four rounds in the engine bay, never tyres "
      .. "alone; 2: twice that)." },
  ["chase.policeShoot"] = { type = "boolean", default = true,
    description = "Officers may shoot, by a use-of-force ladder: never for traffic offenses; guns come out in a "
      .. "serious chase; they fire once you shoot, ram a unit or reach a high heat level, with eyes on you, in "
      .. "range and with no one else in the line of fire." },
  ["chase.policeFireMode"] = { type = "enum", values = { "realistic", "action" }, default = "realistic",
    description = "realistic: a driving officer never fires, his partner in the right seat may, and both fire "
      .. "from a stopped car; action: drivers fire on the move too." },
  ["chase.weaponsFreeLevel"] = { type = "integer", default = 5, min = 3, max = 6,
    description = "Heat level from which officers fire to stop your car even if you never fired "
      .. "(6 = never by heat alone)." },
  ["chase.openFireDelayS"] = { type = "number", default = 4, min = 0, max = 10,
    description = "Seconds (plus or minus one) the officers wait after they are cleared to fire at you for "
      .. "your heat or your rams before the first shot. Not when you shot first." },
  ["chase.forceOnRam"] = { type = "boolean", default = true,
    description = "Ramming a police car (one hard ram, or two within a minute) clears officers to fire for a "
      .. "while." },
  ["chase.alongsideShooter"] = { type = "boolean", default = true,
    description = "When officers are cleared to fire, a unit with a second officer pulls alongside you so the "
      .. "partner can shoot from his window, then drops back." },
  ["chase.officerFigures"] = { type = "boolean", default = true,
    description = "Show the officers (driver and partner) as figures in the seats of police cars that come "
      .. "out from now on." },
  ["chase.armedResponse"] = { type = "enum", values = { "aggressive", "cautious" }, default = "aggressive",
    description = "After you have fired shots. aggressive: units stay on your bumper, PIT sooner and faster and "
      .. "may still box you in. cautious: they keep 30-45 m back while you drive and never come alongside." },
  ["chase.policeAccuracy"] = { type = "number", default = 1, min = 0.25, max = 3,
    description = "How well officers shoot (1 default; 2 = half the spread, 0.5 = twice the spread)." },
  ["chase.policeFireTeam"] = { type = "number", default = 2, min = 1, max = 6,
    description = "How many police cars' crews shoot at once when deadly force is justified; the others "
      .. "cover." },
  ["chase.noPlateStops"] = { type = "boolean", default = true,
    description = "Police who get within plate-reading distance of your car pull you over when it has no "
      .. "license plates (POG parts: License plates > No plates)." },
  ["chase.witnesses"] = { type = "boolean", default = true,
    description = "Traffic reacts to your gunfire (flees, pulls over, honks) and witnesses may call 911: "
      .. "late and rough, but the police come even when no unit heard it." },
  ["chase.radioToasts"] = { type = "boolean", default = true,
    description = "Show police radio calls as on-screen messages." },
}

M.STATE_EVENT = "PogChase"
M.RADIO_EVENT = "PogRadio"
M.OUTCOME_EVENT = "PogChaseOutcome"
M.HISTORY_FILE = "settings/pog/chase/history.json"

local TICK_HZ = 10
local TICK_BUDGET_MS = 1.0
local INDEX_HZ = 30                -- road index steps (1,500 nodes each) until done
local UI_HZ = 2
local MAX_DT = 0.5                 -- s: a longer gap (pause, hitch) counts as this much
local LIMIT_LOOKUP_S = 0.5         -- s between speed-limit lookups at the player
local RELOCATE_AFTER_S = 15        -- s beyond chase.relocateM before a patrol unit is moved
local HISTORY_KEEP = 20
local HANDOFF_M = 20               -- m: a new player vehicle this close to the old one is the same suspect (on foot)
local ACK_KEYS = { radarHit = true, noPlates = true, failToYield = true, lostSight = true, searching = true,
  disabled = true }
local CONTROLLER_MODES = { follow = true, pit = true, boxLead = true, holdBeside = true, race = true }

-- The chase's state object. The glue modules reach it through pog_chase_ctx (bound at load and at pogStart).
local state = {
  ctx = nil, levelReady = false,
  index = nil, graphNodes = nil,
  unit = nil,          -- { vehId, slot, eye, applied, spawnedAt, slowFor, farFor }
  pending = nil,       -- { slot, t, purpose }
  brain = nil, track = nil, heat = nil, channel = nil,
  playerId = nil, limit = nil, limitAt = -math.huge, lastSpawnTry = -math.huge, spawnFails = 0,
  pendingAbort = nil, lastAbortReason = nil, searchWp = nil,
  episode = nil, scorecards = {}, spawns = 0, respawns = 0, relocations = 0, lastSpawnError = nil,
  lastUi = nil, seen = false, lastLights = nil,
  tactics = nil, playerRoad = nil, unitRoad = nil, prediction = nil, pursuitSince = nil,
  playerYaw = nil, controllerAbort = nil, lastTactic = nil,
  backups = {},        -- { vehId, slot, eye, applied, tactics, callsign, slowFor, lastLights, lastHeadlights, leaving }
  squad = nil, boxState = nil, boxAbort = false, parking = false, lastBackupTry = -math.huge,
  backupCalled = false, unitSeen = {},
  command = nil, roles = {}, routes = nil,
  gunfire = nil, pendingAlert = nil, unitSeesPlayer = false,
  wrecks = {},         -- shot-up units pulled over: { vehId, since, callsign }
  racing = nil,        -- pog_chase_racing state: the suspect's tracks, walls found, cars around the chase
  blockade = nil,      -- pog_chase_blockade state (boxing in a slow or stopped car)
  pit = nil,           -- pog_chase_pit state (when a PIT is realistic, and from which side)
  spunUntil = nil,     -- s: until then a car a PIT has spun is boxed in at once, even while it slides
  contained = {},      -- [vehId] = role: units the blockade drives this tick
}

local function g(name) return rawget(_G, name) end
local function C() return g("pog_chase_ctx") end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function events() return g("pog_core_events") end
local function K() return g("pog_chase_knowledge") end
local function H() return g("pog_chase_heat") end
local function P() return g("pog_chase_perception") end
local function R() return g("pog_chase_radio") end
local function B() return g("pog_chase_brain") end
local function Roads() return g("pog_chase_roads") end
local function T() return g("pog_chase_tactics") end
local function S() return g("pog_chase_squad") end
local function Cmd() return g("pog_chase_command") end
local function Lb() return g("pog_chase_lightbar") end
local function Prof() return g("pog_chase_profile") end
local function G() return g("pog_chase_gunfire") end
local function F() return g("pog_chase_shooting") end
local function Gf() return g("pog_chase_gunfight") end
local function W() return g("pog_chase_witness") end
local function Rc() return g("pog_chase_racing") end
local function Fleet() return g("pog_chase_fleet") end
local function Drive() return g("pog_chase_drive") end
local function Team() return g("pog_chase_team") end
local function Shots() return g("pog_chase_shots") end
local function Report() return g("pog_chase_report") end
local function Recorder() return g("pog_chase_recorder") end
local function pool() return g("pog_police_pool") end

local function cfg(key) return state.ctx.config.get(key) end
local function now() return state.ctx.scheduler.time() end

-- Police state ---------------------------------------------------------------------------------

local function resetChase()
  state.brain = B().new({ callsign = C().newCallsign() })
  state.track = K().new()
  state.heat = H().new()
  state.straggle = g("pog_chase_straggler").new()
  state.arrest = g("pog_chase_arrest").new()
  state.pitContact = nil
  state.channel = R().newChannel()
  state.episode, state.searchWp, state.pendingAbort = nil, nil, nil
  state.tactics = T().new()
  state.prediction, state.pursuitSince, state.lastTactic = nil, nil, nil
  state.squad = S().new()
  state.command, state.roles, state.routes = Cmd().new(), {}, nil
  state.lightbar = Lb().new()
  state.profile = state.profile or Prof().new()
  state.boxState, state.boxAbort, state.parking, state.backupCalled = nil, false, false, false
  state.gunfire, state.pendingAlert = G().new(), nil
  state.witness = W().new()
  if state.racing and Rc() then Rc().newChase(state.racing) end
  if state.blockade then g("pog_chase_blockade").newChase(state.blockade) end
  if state.pit then g("pog_chase_pit").reset(state.pit) end
  state.spunUntil = nil
  state.contained = {}
  -- the force ladder starts over with the record; the crews of the cars on the map stay
  state.gunfight = state.gunfight or (Gf() and Gf().new()) or nil
  if state.gunfight then
    Gf().newRecord(state.gunfight)
    Gf().newChase(state.gunfight)
  end
  state.force = nil
end

-- The player's car has no license plates (pog_parts_main, POG parts kit; absent before that mod part is in).
local function noPlates()
  if not cfg("chase.noPlateStops") then return false end
  local parts = rawget(_G, "pog_parts_main")
  if type(parts) ~= "table" or type(parts.loadout) ~= "function" then return false end
  local ok, loadout = pcall(parts.loadout)
  -- "No plates" is the only POG item that gives a stop reason (flip plates removed, Greyson 2026-12-11).
  return ok and type(loadout) == "table" and loadout.plate == "none"
end

-- Radio ----------------------------------------------------------------------------------------

local function broadcast(msg)
  log().info("radio", "[%s] %s", msg.speaker, msg.text)
  events().emit("chase.radio", msg)
  adapter().uiTrigger(M.RADIO_EVENT, msg)
  if cfg("chase.radioToasts") then
    adapter().uiMessage(string.format("%s: %s", msg.speaker, msg.text), msg.duration + 1.5, "pogRadio")
  end
end

local function pumpRadio()
  for _, msg in ipairs(R().update(state.channel, now())) do
    broadcast(msg)
  end
end

-- Outcomes -------------------------------------------------------------------------------------

local function saveHistory()
  local ok, err = adapter().writeJson(M.HISTORY_FILE, { version = 1, scorecards = state.scorecards })
  if not ok then
    log().warn("chase", "could not save %s: %s", M.HISTORY_FILE, tostring(err))
  end
end

local function finishEpisode(outcome)
  local ep = state.episode or { start = now(), maxSpeed = 0 }
  local card = {
    kind = outcome.kind, reason = outcome.reason, callsign = state.brain.callsign,
    durationS = math.floor((now() - ep.start) * 10 + 0.5) / 10,
    topSpeedMph = math.floor(ep.maxSpeed / 0.44704 + 0.5),
    offenses = H().offenseLabels(state.heat), points = state.heat.points, level = H().level(state.heat),
    at = os.date("%Y-%m-%d %H:%M:%S"),
  }
  state.scorecards[#state.scorecards + 1] = card
  while #state.scorecards > HISTORY_KEEP do table.remove(state.scorecards, 1) end
  log().info("chase", "outcome %s after %.1f s (%s); level %d", card.kind, card.durationS, tostring(card.reason),
    card.level)
  events().emit("chase.outcome", card)
  adapter().uiTrigger(M.OUTCOME_EVENT, card)
  if cfg("chase.radioToasts") then
    adapter().uiMessage(string.format("Chase over: %s (%s)", card.kind, card.reason or ""), 8, "pogChase")
  end
  state.ctx.scheduler.nextFrame(saveHistory, { owner = C().OWNER, name = "chase.save" })
  K().clear(state.track)
  if outcome.kind == "arrest" then
    state.heat = H().new() -- booked: the record is dealt with
    if state.gunfight then Gf().newRecord(state.gunfight) end -- and the force ladder starts over
    state.force = nil
  end
  state.episode, state.searchWp = nil, nil
end

-- Tick -----------------------------------------------------------------------------------------

local function speedLimitAt(pos)
  local t = now()
  -- (In a pursuit the racing units need to know at once when the player leaves the road: every tick.)
  local chasing = state.brain and (state.brain.state == "pursuit" or state.brain.state == "lost")
  if t - state.limitAt >= (chasing and Rc().ROAD_LOOKUP_S or LIMIT_LOOKUP_S) - 1e-6 or not state.limit then
    state.limitAt = t
    local n1, n2 = adapter().closestRoad(pos)
    state.limit = n1 and Roads().speedLimit(state.index, n1, n2) or Roads().DEFAULT_LIMIT
    state.playerRoad = n1 and { n1 = n1, n2 = n2, dist = Roads().offRoadDistance(state.index, n1, n2, pos) } or nil
  end
  return state.limit
end

local function mark(name)
  if state.profile then Prof().mark(state.profile, name, adapter().clock()) end
end

local function tickInner(dt)
  if not state.levelReady or not cfg("chase.enabled") then
    return
  end
  dt = math.min(dt or 0, MAX_DT)
  local a = adapter()
  local playerId = a.playerVehicleId()
  if not playerId or (pool() and pool().isPoolVehicle(playerId)) then
    return
  end
  local pp = a.pose(playerId)
  if playerId ~= state.playerId then
    -- Getting out to walk, or into a car next to the old one, is the same suspect: keep the picture.
    -- Switching to a car far away (vehicle switch, teleport) starts a clean one.
    local near = state.lastPlayerPos and pp and pp.valid and C().dist2d(pp.pos, state.lastPlayerPos) <= HANDOFF_M
    if state.playerId and not near then
      K().clear(state.track)
      -- Eyes forget the old car too (sight hysteresis would otherwise "see" the new one at once).
      if state.unit then state.unit.eye = P().newEye() end
      for _, bk in ipairs(state.backups) do bk.eye = P().newEye() end
    end
    if state.playerId then
      log().info("chase", "player vehicle changed (%s); police picture %s", tostring(playerId),
        near and "kept" or "cleared")
    end
    state.playerId = playerId
  end
  if not pp or not pp.valid then
    return
  end
  state.lastPlayerPos = pp.pos
  mark("setup")
  Fleet().maintainUnit(pp)
  Fleet().updateWrecks(pp)
  if state.witness then
    local rng = state.ctx.rng
    for _, call in ipairs(W().update(state.witness, now(), { rand = function() return rng:next() end })) do
      Shots().applyWitnessCall(call)
    end
  end
  pumpRadio()
  mark("spawn/radio")
  local u = state.unit
  local up = u and a.pose(u.vehId)
  if u and (not up or not up.valid) then
    return
  end
  -- No car on the map (being replaced): the brain still runs, blind, so a chase moves on to search and
  -- escape instead of freezing.
  if not u and (state.brain.state == "patrol" or state.brain.state == "clear") then
    if #state.backups > 0 then
      Team().lookBackups(dt, pp)
      Team().driveBackups(dt, pp)
    end
    return
  end
  local t = now()
  local seen, dist = false, nil
  if u then
    local why
    seen, why, dist = P().look(u.eye, dt, up, pp, { ray = C().ray, night = C().isNight(),
        targetLightsOff = C().playerLightsOff() })
    state.lastSightReason = why
  end
  local unitSeen, unitDist = seen, dist
  state.unitSeesPlayer = seen
  mark("look")
  local backupSeen, backupDist = Team().lookBackups(dt, pp)
  mark("lookBackups")
  if backupSeen then
    -- The brain is the primary's, but any unit's eyes count: the closest seeing unit gives the distance.
    dist = (seen and dist) and math.min(dist, backupDist or dist) or backupDist
    seen = true
  end
  state.seen = seen
  -- Who can arrest (pog_chase_arrest): not a crashed, flipped or wrecked car (Greyson, 2026-12-11).
  local custody = {}
  if u then custody[1] = { id = u.vehId, speed = up.speed, seen = unitSeen, dist = unitDist } end
  for _, b in ipairs(state.backups) do
    if b.pose and not b.leaving then
      custody[#custody + 1] = { id = b.vehId, speed = b.pose.speed, seen = b.seen,
        dist = C().dist2d(b.pose.pos, pp.pos) }
    end
  end
  for _, it in ipairs(custody) do
    it.up, it.damage = adapter().vehicleUp(it.id), adapter().vehicleDamage(it.id)
  end
  local ableDist, ableId, crashes = g("pog_chase_arrest").update(state.arrest, t, custody,
    { maxDamage = cfg("chase.arrestMaxDamage") })
  for _, e in ipairs(crashes) do
    if e.kind == "crashed" then
      log().info("chase", "%s crashed (%.0f -> %.0f mph, damage %s); it cannot arrest until it drives on",
        tostring(C().callsignOf(e.id)), e.fromMps / 0.44704, (e.fromMps - e.lostMps) / 0.44704,
        tostring(g("pog_chase_arrest").damage(state.arrest, e.id)))
    else
      log().info("chase", "%s drives on after its crash", tostring(C().callsignOf(e.id)))
    end
  end
  state.custodyId = ableId
  local limit = speedLimitAt(pp.pos)
  Drive().updatePlayerYaw(pp)
  local speed = math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2)
  if seen then
    K().report(state.track, { t = t, pos = pp.pos, vel = pp.vel, source = state.brain.callsign, speed = speed })
  end
  local est = K().estimate(state.track, t)
  local bstate = state.brain.state
  if seen and state.racing and (bstate == "pursuit" or bstate == "lost") then
    Rc().recordTrail(state.racing, pp.pos, speed) -- police know the suspect's tracks only where they saw it drive
    -- Last seen off the road: once out of sight, the lead goes on along its tracks (applyDriver), not to a road.
    state.racing.seenOffRoad = (state.playerRoad and state.playerRoad.dist or 0) > T().DEFAULTS.offroadEnterM
  end
  local active = bstate == "pursuit" or bstate == "lost"
  local verdict
  if active then
    if seen then H().observeRisk(state.heat, t, { speed = speed, limit = limit }) end
    verdict = H().supervisor(state.heat, t, cfg("chase.supervisorCallOff"))
  end
  if state.episode and seen then
    state.episode.maxSpeed = math.max(state.episode.maxSpeed, speed)
  end
  local abort = state.pendingAbort
  state.pendingAbort = nil
  local inp = {
    t = t, dt = dt, seen = seen, dist = seen and dist or nil, suspectSpeed = seen and speed or nil,
    ableDist = seen and (ableDist or math.huge) or nil,
    suspectDir = R().compass(seen and pp.vel.x or (est.vel and est.vel.x) or 0,
      seen and pp.vel.y or (est.vel and est.vel.y) or 0),
    est = est, radar = u and bstate == "patrol" and P().radar(up, pp, { ray = C().ray }) or nil, limit = limit,
    heatLevel = H().level(state.heat), verdict = verdict, driverAbort = abort,
    vehicle = state.vehicleLabel, alert = state.pendingAlert, noPlates = seen and noPlates() or nil,
    threat = F().threat(state.gunfire and state.gunfire.lastThreatT, t),
  }
  state.pendingAlert = nil
  if seen and not state.vehicleLabel then
    state.vehicleLabel = C().vehicleLabel(playerId)
    inp.vehicle = state.vehicleLabel
  end
  mark("picture")
  local out = B().tick(state.brain, inp)
  local from = out.from or bstate -- out.from: forced since the last tick (test buttons, wanted level)
  for _, name in ipairs(out.offenses) do
    H().offense(state.heat, name, t)
  end
  for _, r in ipairs(out.radio) do
    local speaker = r.key == "terminated" and C().DISPATCH or state.brain.callsign
    C().say(speaker, r.key, r.fields, r.priority)
    if ACK_KEYS[r.key] then
      C().say(C().DISPATCH, "ack", { unit = state.brain.callsign }, math.max(1, r.priority - 1))
    end
  end
  if out.changed then
    log().info("chase", "%s: %s -> %s", state.brain.callsign, from, out.state)
    events().emit("chase.stateChanged", { from = from, to = out.state, callsign = state.brain.callsign,
      why = state.brain.history[#state.brain.history] and state.brain.history[#state.brain.history].why })
    local fromQuiet = from == "patrol" or from == "clear"
    if fromQuiet and (out.state == "stop" or out.state == "pursuit" or out.state == "lost") then
      state.episode = { start = t, maxSpeed = speed }
    end
    -- a new pursuit: from anything but lost, or a unit sent hot to gunfire it did not see (lost)
    local responding = out.state == "lost" and (fromQuiet or from == "stop")
    if (out.state == "pursuit" and from ~= "lost") or responding then
      H().newEpisode(state.heat)
      state.pursuitSince = t
      log().info("chase", "pursuit: aggression %.2f, PIT %s, box %s, backups %d",
        cfg("chase.pursuitAggression"), tostring(cfg("chase.pitEnabled")),
        tostring(cfg("chase.boxEnabled")), cfg("chase.maxBackups"))
      T().reset(state.tactics)
      Cmd().reset(state.command)
      for _, b in ipairs(state.backups) do T().reset(b.tactics) end
    end
    if out.state ~= "search" then
      state.searchWp = nil
    end
  end
  if out.outcome then
    if out.outcome.kind == "arrest" or out.outcome.kind == "surrender" then
      log().info("chase", "%s by %s (damage %s)", out.outcome.kind, tostring(C().callsignOf(state.custodyId)),
        tostring(g("pog_chase_arrest").damage(state.arrest, state.custodyId)))
    end
    finishEpisode(out.outcome)
  end
  if out.state == "pursuit" then
    state.parking = false
  end
  if C().QUIET_STATES[out.state] and state.lightbar then Lb().setSilent(state.lightbar, false) end
  mark("brain")
  Team().updateBox(dt, pp, (not out.respawn) and up or nil)
  mark("box")
  if state.blockade then -- boxing in a slow or stopped car; units with a slot are driven by the blockade
    local list = {}
    if u and up and not out.respawn then list[1] = { u = u, pose = up } end
    for _, b in ipairs(state.backups) do
      if not b.leaving and b.pose then list[#list + 1] = { u = b, pose = b.pose } end
    end
    local lead = state.brain.callsign
    state.contained = g("pog_chase_blockade").update(state.blockade, {
      t = now(), dt = dt, enabled = cfg("chase.containEnabled") == true, pursuit = out.state == "pursuit",
      seen = seen, standOff = H().standsOff(state.heat, cfg("chase.armedResponse")),
      boxActive = state.boxState ~= nil,
      pitActive = state.tactics.pit.startedAt ~= nil, spun = state.spunUntil ~= nil and now() < state.spunUntil,
      playerId = state.playerId, pp = pp, units = list,
      command = C().commandUnit, say = function(key) C().say(lead, key, { unit = lead }, 2) end,
    })
  end
  if not state.blockade then state.contained = {} end
  mark("blockade")
  Team().policeGunfight(dt, pp, (not out.respawn) and up or nil, out.state, seen)
  mark("fire")
  Team().updateCommand(pp, (not out.respawn) and up or nil)
  mark("command")
  Team().driveBackups(dt, pp)
  mark("backups")
  if out.respawn or not u then
    Fleet().releaseUnit() -- the replacement is counted when it arrives (no-op while there is no car)
    return
  end
  Drive().applyDriver(out.driver, up, pp)
  mark("driver")
  Drive().applyLights(out.lights, up)
  Drive().applyHeadlights()
  local stuck = Drive().watchStuck(dt, up, out.driver, est)
  if stuck then
    log().warn("chase", "%s not moving for %.0f s; treating it as stuck", state.brain.callsign, Drive().STUCK_S)
    state.pendingAbort = stuck
  end
  -- In a pursuit, a unit fallen far behind and losing ground goes back to the pool out of view; the next
  -- spawn brings the best car the wanted level allows (pog_chase_straggler).
  if out.state == "pursuit" and g("pog_chase_straggler").update(state.straggle, u.vehId, now(),
      C().dist2d(up.pos, pp.pos), C().hiddenFromPlayer(up.pos)) then
    log().info("chase", "%s (%s) %.0f m behind and losing ground; back to the pool", state.brain.callsign,
      tostring(pool() and pool().tierOf(u.vehId)), C().dist2d(up.pos, pp.pos))
    state.stragglers = (state.stragglers or 0) + 1
    Fleet().releaseUnit()
    state.lastSpawnTry = -math.huge
    return
  end
  -- A patrol unit left far behind is moved up (out of view) so the world stays alive.
  local farAway = C().dist2d(up.pos, pp.pos) > cfg("chase.relocateM")
  if (out.state == "patrol" or out.state == "clear") and farAway then
    u.farFor = u.farFor + dt
    if u.farFor >= RELOCATE_AFTER_S and C().hiddenFromPlayer(up.pos) then
      log().info("chase", "patrol unit %.0f m away; moving it closer", C().dist2d(up.pos, pp.pos))
      Fleet().releaseUnit()
      state.relocating = true
      state.lastSpawnTry = -math.huge
    end
  else
    u.farFor = 0
  end
end

local function indexStep()
  if state.index.done then
    state.ctx.scheduler.cancelOwner("chase.index")
    return
  end
  if not state.graphNodes then
    local graph = adapter().roadGraph()
    if not graph or type(graph.nodes) ~= "table" or next(graph.nodes) == nil then
      return -- road graph not loaded yet (pool waits for it the same way)
    end
    state.graphNodes = graph.nodes
  end
  if Roads().indexStep(state.index, state.graphNodes) then
    log().info("chase", "road index ready: %d nodes, %d roads between them (%d stored on one side only); "
      .. "%d one-way (%d of them with lanes both ways)", #state.index.list, state.index.edges,
      state.index.mirrored or 0, state.index.oneWay or 0, state.index.oneWayBothLanes or 0)
    state.ctx.scheduler.cancelOwner("chase.index")
  end
end

-- Console helpers ------------------------------------------------------------------------------

--- What the HUD shows of the police's view of the player: { level 0..5, armed, state, seen,
-- force ("holstered" | "drawn" | "free"), forceReason ("shots" | "ram" | "heat") }, or nil.
function M.wanted()
  if not state.ctx or not state.heat or not cfg("chase.enabled") then return nil end
  return { level = H().level(state.heat), armed = state.heat.violent == true,
    state = state.brain and state.brain.state or "patrol", seen = state.seen == true,
    force = state.force and state.force.name or "holstered", forceReason = state.force and state.force.reason }
end

--- A radio call from another police system (the helicopter): same channel and queue as the units' calls.
function M.radioSay(speaker, key, fields, priority)
  if not state.ctx or not state.channel then return false end
  C().say(speaker, key, fields, priority or 2)
  return true
end

--- A sighting from the air (pog_police_heli, while its crew has eyes on the car). It goes into the police
-- picture like a ground unit's sighting, so units that cannot see the car keep driving at it instead of
-- searching; a search that had already begun turns back into a response. r = { pos, vel, speed, source }.
-- Returns true if it was used (only in a pursuit, lost or search state).
function M.airSighting(r)
  if not state.ctx or not state.track or not state.brain or type(r) ~= "table" or type(r.pos) ~= "table" then
    return false
  end
  local s = state.brain.state
  if s ~= "pursuit" and s ~= "lost" and s ~= "search" then return false end
  local t = now()
  K().report(state.track, { t = t, pos = r.pos, vel = r.vel, speed = r.speed, source = r.source or "Air-1" })
  if s == "search" then state.pendingAlert = { saw = false, why = "air unit has the vehicle" } end
  state.airSightingT = t
  return true
end

--- Put the unit on a road near the player now (replaces the current one).
function M.spawn()
  if not state.ctx then return false, "chase not started" end
  state.held = nil
  Fleet().releaseUnit()
  state.pending, state.lastSpawnTry = nil, -math.huge
  return true
end

--- Force the unit's brain into a state (debug).
function M.force(name)
  if not state.brain then return false end
  return B().force(state.brain, name, now())
end

--- Book an offense on the player's record (debug, or future triggers such as a stolen car).
function M.offense(name)
  if not state.heat then return false end
  return H().offense(state.heat, name, now())
end

--- Forget the chase and the record; the unit goes back to patrol.
function M.reset()
  if not state.ctx then return false end
  state.solo, state.soloSpawn, state.held, state.soloTiers, state.soloBackups = nil, nil, nil, nil, nil
  state.soloPlaced = nil
  Fleet().releaseAllBackups()
  Fleet().releaseAllWrecks()
  resetChase()
  if state.unit then state.unit.applied = {} end
  state.lastLights = nil
  state.lastHeadlights = nil
  return true
end

--- Test (POG Cops app): every police car goes back to the pool, the record is cleared, and no unit is
-- placed until `spawn` or `solo` is called.
function M.clearCops()
  if not M.reset() then return false end
  Fleet().releaseUnit()
  state.pending, state.held = nil, true
  log().info("chase", "test: all police cars removed")
  return true
end

--- Test (POG Cops app): one car on the road behind the player, chasing at once (wanted, level 3), with no
-- backup for the rest of this chase. `choice`: a pool tier ("patrol" | "fast" | "pursuit") or "model/config"
-- (default patrol). `reset` ends the one-on-one mode.
function M.solo(choice)
  if not M.reset() then return false end
  Fleet().releaseUnit()
  state.pending, state.lastSpawnTry = nil, -math.huge
  state.solo, state.soloSpawn = true, true
  state.soloTiers = type(choice) == "string" and { choice } or nil
  H().offense(state.heat, "stolen", now())
  log().info("chase", "test: one-on-one with a sedan behind the player, no backup")
  return true
end

--- Test (POG Cops app, "several cops behind me"): like solo, with n units in all (2..6, clamped), every one in line
-- behind the player's car, so a rolling box or a PIT with backup can be tried at once. Greyson, 2026-12-11: "spawn 1
-- cop behind me only does 1 and thats not enough to test rolling box". Returns true, or false when the chase is
-- not running.
function M.soloSquad(n)
  n = math.max(2, math.min(6, math.floor(tonumber(n) or 4)))
  if not M.solo() then return false end
  state.soloBackups = n - 1
  log().info("chase", "test: %d police cars in line behind the player", n)
  return true
end

--- Test (POG Cops app): set the wanted level (stars) to exactly `level` 0..5. A level of 1 or more starts a
-- pursuit when the police were only patrolling; 0 leaves the chase where it is. Returns the new level.
function M.setStars(level)
  if not state.heat or not state.brain then return false end
  local lvl = H().setLevel(state.heat, level, now())
  if lvl > 0 and (state.brain.state == "patrol" or state.brain.state == "clear") then
    B().force(state.brain, "pursuit", now())
  end
  log().info("chase", "test: wanted level set to %d", lvl)
  return lvl
end

-- Lowest wanted level of pool tier `name` (pog_police_configs.TIERS), or nil.
local function tierMinLevel(name)
  local c = rawget(_G, "pog_police_configs")
  for _, tier in ipairs(c and c.TIERS or {}) do
    if tier.name == name then return tier.minLevel end
  end
  return nil
end

--- Test (POG Cops app): one more police car on the road right behind the player, from pool tier `choice`
-- ("patrol" | "fast" | "pursuit") or car "model/config". With a unit already out it joins as a backup that
-- stays in the chase whatever the backup count (several of them test the rolling box); otherwise it becomes
-- the unit. With no chase on, the player becomes wanted at that tier's stars (at least 1) so the car chases.
-- Returns true, or false and the reason.
function M.spawnBehind(choice)
  if not state.ctx or not state.playerId or not state.brain then return false, "chase not running" end
  if type(choice) ~= "string" or choice == "" then return false, "no tier or car given" end
  if state.pending then return false, "a car is already on its way" end
  local pp = adapter().pose(state.playerId)
  if not pp then return false, "no player vehicle" end
  state.held = nil
  if not C().CHASE_ACTIVE[state.brain.state] then
    local tier = choice:find("/", 1, true) and nil or choice
    local want = math.max(1, tierMinLevel(tier) or 1, H().level(state.heat))
    M.setStars(want)
  end
  local ok = Fleet().placeSolo(pp, nil, { choice }, nil, state.unit ~= nil)
  log().info("chase", "test: %s car behind the player: %s", choice, ok and "placed" or tostring(state.lastSpawnError))
  return ok, not ok and state.lastSpawnError or nil
end

--- Test (POG Cops app): the driver of the nearest stopped police car steps out, takes cover behind his car
-- on the side away from the player and fires from there once officers are cleared to fire. Called again
-- while an officer is out, it sends him back to his seat. Returns true and "out" | "back", or false and
-- the reason.
function M.officerStepOut()
  if not state.ctx or not state.gunfight or not state.playerId then return false, "chase not running" end
  local gf = state.gunfight
  local onFoot = Gf().status(gf).onFoot
  local out = onFoot and onFoot.out[1]
  if out then
    return Gf().toggleDismount(gf, { vehId = out.vehId, seat = out.seat, t = now() })
  end
  local pp = adapter().pose(state.playerId)
  if not pp then return false, "no player vehicle" end
  local tbox = adapter().objectBox(state.playerId)
  local dm = g("pog_chase_dismount")
  local maxSpeed = dm and dm.CAR_MOVES_SPEED or 2.5
  local best, bestPose, bestDist
  local function consider(u)
    local pose = u and adapter().exists(u.vehId) and adapter().pose(u.vehId)
    if pose and pose.speed <= maxSpeed then
      local d = C().dist2d(pose.pos, pp.pos)
      if not bestDist or d < bestDist then best, bestPose, bestDist = u, pose, d end
    end
  end
  consider(state.unit)
  for _, b in ipairs(state.backups) do
    if not b.leaving then consider(b) end
  end
  if not best then
    log().info("chase", "test: no stopped police car for an officer to step out of")
    return false, "no stopped police car"
  end
  local ok, why = Gf().toggleDismount(gf, { vehId = best.vehId, pose = bestPose, seat = "driver",
    target = tbox and tbox.center or pp.pos, t = now() })
  log().info("chase", "test: officer steps out of the unit %.0f m away: %s", bestDist, tostring(why))
  return ok, why
end

-- The scheduled tick: the work, timed section by section (pog_chase_profile).
local function tick(dt)
  local prof = state.profile
  if not prof then return tickInner(dt) end
  Prof().start(prof, adapter().clock())
  tickInner(dt)
  mark("rest")
  local slow = Prof().finish(prof, adapter().clock())
  if slow then
    log().info("chase", "slow tick with %d unit(s) out, %s", (state.unit and 1 or 0) + #state.backups,
      Prof().describe(slow))
  end
  -- During a chase, one "perf:" line every PERF_LOG_S from the scheduler's frame window (Greyson 2026-12-11:
  -- long chases lose fps fast). The window restarts when a chase starts, so it covers chase time only.
  local sc = state.ctx.scheduler
  local brainState = state.brain and state.brain.state
  if not sc.frameWindow then return end
  if brainState == nil or brainState == "patrol" or brainState == "clear" then
    state.perf = nil
  elseif not state.perf then
    sc.frameWindow(true)
    state.perf = { at = now(), ticks = prof.ticks, totalMs = prof.totalMs }
  elseif now() - state.perf.at >= Prof().PERF_LOG_S then
    local w = sc.frameWindow(true)
    local ticks = prof.ticks - state.perf.ticks
    local c = { vehicles = #adapter().vehicleIds(), units = (state.unit and 1 or 0) + #state.backups,
      tickAvgMs = ticks > 0 and (prof.totalMs - state.perf.totalMs) / ticks or 0 }
    log().info("chase", "perf: %s", Prof().describePerf(w, c))
    state.framePerf = { fps = w.fps, worstMs = w.worstMs, slowFrames = w.slowFrames, ourAvgMs = w.ourAvgMs,
      ourMaxMs = w.ourMaxMs, memMB = w.memKB / 1024, vehicles = c.vehicles, units = c.units,
      tickAvgMs = c.tickAvgMs }
    state.perf = { at = now(), ticks = prof.ticks, totalMs = prof.totalMs }
  end
end

--- Test (POG Cops app): push the chase and every police car to the app as the "PogCops" event.
function M.pushTestUi()
  return Report().testUi()
end

-- Subsystem ------------------------------------------------------------------------------------

function M.onExtensionLoaded()
  if C() then C().bind(state) end
  local config = g("pog_core_config")
  if config then
    config.defineAll(M.SETTINGS)
  end
end

local function startLevel(ctx)
  state.levelReady = true
  state.index, state.graphNodes = Roads().newIndex(), nil
  state.racing = Rc() and Rc().new() or nil
  state.blockade = g("pog_chase_blockade") and g("pog_chase_blockade").new() or nil
  state.gunfight = Gf() and Gf().new() or nil
  state.contained = {}
  state.pit = g("pog_chase_pit") and g("pog_chase_pit").new() or nil
  ctx.scheduler.cancelOwner("chase.index")
  ctx.scheduler.every("chase.index", INDEX_HZ, indexStep, { owner = "chase.index", immediate = true })
end

function M.pogStart(ctx)
  C().bind(state)
  state.ctx = ctx
  if not ctx.config.isDefined("chase.enabled") then
    ctx.config.defineAll(M.SETTINGS)
  end
  resetChase()
  ctx.scheduler.every("chase.tick", TICK_HZ, tick, { owner = C().OWNER, budgetMs = TICK_BUDGET_MS })
  ctx.scheduler.every("chase.ui", UI_HZ, Report().pushUi, { owner = C().OWNER })
  ctx.events.on("pool.materialized", Fleet().poolMaterialized, C().OWNER)
  ctx.events.on("pool.dematerialized", Fleet().poolDematerialized, C().OWNER)
  ctx.events.on("weapons.shot", Shots().playerShot, C().OWNER)
  ctx.events.on("weapons.hit", Shots().playerHit, C().OWNER)
  ctx.events.on("drivers.aborted", function(p)
    if state.unit and p.vehId == state.unit.vehId then
      state.lastAbortReason = p.reason
      -- Our controller giving up in a pro pursuit (trail, PIT) is not the car being stuck: vanilla AI takes
      -- over for a while. Any other driver abort takes the unit out until it is replaced.
      local applied = state.unit.applied.mode
      local reason = tostring(p.reason)
      local pro = CONTROLLER_MODES[applied]
      if pro and state.brain.state == "pursuit" and reason:sub(1, 5) ~= "stuck" then
        log().info("chase", "%s driver gave up in %s (%s); vanilla AI follows", state.brain.callsign, applied, reason)
        if applied == "race" then
          Rc().gaveUp(state.unit, now())
        else
          state.unit.controllerAbort = reason
        end
        state.unit.applied = { mode = "abortedController", t = now() }
        if S().roleOf(state.squad, state.unit.vehId) then state.boxAbort = true end
      else
        state.pendingAbort = "stuck"
      end
    else
      local b = C().backupById(p.vehId)
      local reason = tostring(p.reason)
      if b and reason:sub(1, 5) == "stuck" then
        log().warn("chase", "backup %s stuck; releasing it", b.callsign)
        for i, x in ipairs(state.backups) do
          if x == b then Fleet().releaseBackup(i) break end
        end
      elseif b and b.applied.mode == "race" then
        Rc().gaveUp(b, now())
        b.applied = { mode = "abortedController", t = now() }
      elseif b then
        b.controllerAbort = reason
        b.applied = { mode = "abortedController", t = now() }
        if S().roleOf(state.squad, b.vehId) then state.boxAbort = true end
      end
    end
  end, C().OWNER)
  ctx.events.on("config.changed", function(change)
    if change.key == "chase.enabled" and not change.value then
      Fleet().releaseAllBackups()
      Fleet().releaseUnit()
      resetChase()
    end
  end, C().OWNER)
  if Recorder() then Recorder().start(ctx) end -- chase tapes (its task and listeners have our owner)
  local hist = ctx.adapter.readJson(M.HISTORY_FILE)
  state.scorecards = type(hist) == "table" and type(hist.scorecards) == "table" and hist.scorecards or {}
  if ctx.levelName then
    startLevel(ctx)
  end
end

function M.pogLevelReady(ctx)
  startLevel(ctx)
end

function M.pogLevelEnd(ctx)
  if Recorder() then Recorder().levelEnd() end -- writes a tape still open while the roads are known
  state.levelReady = false
  ctx.scheduler.cancelOwner("chase.index")
  state.unit, state.pending, state.lastLights, state.playerId, state.vehicleLabel = nil, nil, nil, nil, nil
  state.lastHeadlights = nil
  state.index, state.graphNodes = nil, nil
  state.backups, state.wrecks = {}, {}
  if state.gunfight then Gf().releaseAll(state.gunfight) end -- the crews leave with the level's cars
  state.gunfight = nil
  resetChase()
end

function M.pogStop(ctx)
  Fleet().releaseAllBackups()
  Fleet().releaseAllWrecks()
  Fleet().releaseUnit()
  M.pogLevelEnd(ctx)
  ctx.scheduler.cancelOwner(C().OWNER)
  ctx.events.offOwner(C().OWNER)
  if Recorder() then Recorder().stop() end
  state.ctx = nil
end

function M.pogStatus()
  return Report().status()
end

-- Test hook.
function M._state() return state end

return M
