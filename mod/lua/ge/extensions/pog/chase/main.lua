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
  "pog_chase_gunfight", "pog_chase_dismount", "pog_chase_straggler", "pog_chase_arrest" }

M.SETTINGS = {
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
local SPAWN_RETRY_S = 2.0
local PENDING_TIMEOUT_S = 3.0      -- s for a materialize to report back
local RESPAWN_MIN_M, RESPAWN_MAX_M = 120, 250 -- m from the last known position after a stuck unit
local RESPAWN_FALLBACK_FAILS = 4   -- failed respawns near the last known position before trying near the player
local SPAWN_RING_GROWTH = 0.5      -- each failed try widens the ring by this fraction ...
local SPAWN_RING_GROWTH_STEPS = 4  -- ... up to this many times (3x)
local SPAWN_FAIL_LOG_EVERY = 5
local LIMIT_LOOKUP_S = 0.5         -- s between speed-limit lookups at the player
local GOTO_MIN_INTERVAL_S = 3.0    -- s between route changes (M0: routing must be rate-limited)
local GOTO_REACHED_M = 20          -- m: a search waypoint this close is reached
local SEARCH_WAYPOINT_MIN_M, SEARCH_WAYPOINT_MAX_M = 60, 250
local SEARCH_WAYPOINT_MAX_S = 40   -- s: pick a new waypoint after this long anyway
local GAP_RESEND_M = 2.0           -- m: trail follow gap change worth a new command
local GAP_RESEND_S = 1.0
local STUCK_SPEED = 1.0            -- m/s
local STUCK_S = 8.0                -- s below STUCK_SPEED while it should be driving
local STUCK_MIN_DIST_M = 25        -- m: not stuck if the goal is this close
local RELOCATE_AFTER_S = 15        -- s beyond chase.relocateM before a patrol unit is moved
local VIEW_MARGIN_DEG = 15         -- extra angle outside the camera's field of view
local SPOT_EYE_HEIGHT_M = 1.5
local HISTORY_KEEP = 20
local NIGHT_CHECK_S = 2.0          -- s between day/night checks
local PREDICT_S = 0.5              -- s between road predictions (graph walk and intercept point)
local PREDICT_HORIZON_S = 8        -- s of suspect travel predicted
local UNIT_ROAD_LOOKUP_S = 0.5     -- s between closest-road lookups at the unit
local PIT_STRAIGHT_M = 80          -- m of road ahead of the suspect that must be straight for a PIT ...
local PIT_MAX_CURVATURE = 1 / 150  -- 1/m: ... gentler than a 150 m radius
local YAW_MIN_DT = 0.05            -- s: shorter steps give no usable yaw rate
local ROUTE_HORIZON_S = 16         -- s of suspect travel covered by the routes the commander splits
local CUTOFF_SPEED_CAP = 32        -- m/s (~72 mph): cutoffs drive fast but in lane, not flat out through town
local CUTOFF_AGGRESSION = 0.7
local SECONDARY_AGGRESSION = 0.6   -- followers drive calmer than the lead unit
local SECONDARY_TRAIL_GAP = 30     -- m: a follower behind an off-road suspect keeps this far back on its tracks
local HANDOFF_M = 20               -- m: a new player vehicle this close to the old one is the same suspect (on foot)
-- One-on-one test car: right behind the player, in line with the player's car (same road, same heading).
-- Steps are reference point to reference point along the player's heading: 8 m leaves about a 3 m bumper gap
-- between two ~5 m cars; the later steps are tried when a car or wall is in the way. Last resort: any road
-- spot within FALLBACK_M of the player (in view is fine; it is a test button).
local SOLO = { STEPS_M = { 8, 10, 13, 17, 22 }, LIFT_M = 1.0, FALLBACK_MIN_M = 6, FALLBACK_M = 40 }
local POST_DIST_M = 300            -- m along each route out of the search area where a unit is posted
local BACKUP_AHEAD_M = 300         -- m along the predicted road where backup is placed (ahead of the suspect)
local BACKUP_MIN_M, BACKUP_MAX_M = 40, 180    -- m around that point
local BACKUP_FALLBACK_MIN_M, BACKUP_FALLBACK_MAX_M = 200, 350 -- m from the suspect when no prediction fits
local BACKUP_LEAVE_MAX_S = 60      -- s a released backup may drive away in view before it is removed anyway
local BACKUP_LEAVE_HIDE_M = 120    -- m: a leaving backup this far away and out of view is removed
local BOX_SIDE_ALONG = 4.5         -- m: side unit's front bumper ahead of the suspect's rear bumper
local BOX_REAR_GAP = 5.0           -- m behind the suspect in the box
local PARK_SPEED = 1.5             -- m/s: a suspect slower than this is pulled over ...
local PARK_RESUME_SPEED = 4.0      -- m/s: ... until it is faster than this again
local PARK_RANGE_M = 60            -- m: the unit pulls in behind when this close
local PARK_GAP_M = 7.0             -- m behind the stopped car
local PARK_OFFSET_M = 1.0          -- m to the left of its centre line (officer safety, US practice)
local WRECK_HIDE_M = 80            -- m: a shot-up unit this far away and out of view goes back to the pool ...
local WRECK_MAX_S = 180            -- s: ... or after this long anyway (a pool car is too precious to keep)
local WITNESS_CONFIDENCE = 0.3     -- a 911 caller's location in the police picture
local WITNESS_EYE_M = 1.2          -- m: a driver's eye above the car position
local CALLSIGN_NAMES = { "Adam", "Lincoln", "Mary", "King", "Edward", "Tom" }
local ACK_KEYS = { radarHit = true, noPlates = true, failToYield = true, lostSight = true, searching = true,
  disabled = true }
local DISPATCH = "Dispatch"
local OWNER = "chase"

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
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function events() return g("pog_core_events") end
local function K() return g("pog_chase_knowledge") end
local function H() return g("pog_chase_heat") end
local function P() return g("pog_chase_perception") end
local function R() return g("pog_chase_radio") end
local function B() return g("pog_chase_brain") end
local function Roads() return g("pog_chase_roads") end
local function Pred() return g("pog_chase_predict") end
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
local function pool() return g("pog_police_pool") end
local function drivers() return g("pog_police_drivers") end

local function cfg(key) return state.ctx.config.get(key) end
local function now() return state.ctx.scheduler.time() end

local function dist2d(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

local function ray(from, to)
  return adapter().castRay(from, to)
end

-- Police state ---------------------------------------------------------------------------------

local CALLSIGN_TRIES = 20

-- A random callsign ("Adam-12") that no unit on the map uses.
local function newCallsign()
  local rng = state.ctx.rng
  local used = {}
  if state.brain then used[state.brain.callsign] = true end
  for _, b in ipairs(state.backups or {}) do used[b.callsign] = true end
  local name
  for _ = 1, CALLSIGN_TRIES do
    name = string.format("%s-%d", rng:pick(CALLSIGN_NAMES), rng:int(10, 39))
    if not used[name] then break end
  end
  return name
end

local function resetChase()
  state.brain = B().new({ callsign = newCallsign() })
  state.track = K().new()
  state.heat = H().new()
  state.straggle = g("pog_chase_straggler").new()
  state.arrest = g("pog_chase_arrest").new()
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
  if ok and type(loadout) == "table" and loadout.plate == "none" then return true end
  -- Flip plates turned away count as no plates (pog_parts_flip).
  local flip = rawget(_G, "pog_parts_flip")
  if type(flip) ~= "table" or type(flip.platesHidden) ~= "function" then return false end
  local okF, hidden = pcall(flip.platesHidden)
  return okF and hidden == true
end

local function vehicleLabel(id)
  local setup = id and adapter().vehicleSetup(id)
  local model = setup and type(setup.model) == "string" and setup.model or nil
  if not model or model == "" then
    return "the vehicle"
  end
  return "the " .. model:sub(1, 1):upper() .. model:sub(2)
end

-- Radio ----------------------------------------------------------------------------------------

local function say(speaker, key, fields, priority)
  local text = R().phrase(key, fields)
  R().say(state.channel, now(), { speaker = speaker, text = text, priority = priority, key = speaker .. ":" .. key })
end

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

-- Spawning -------------------------------------------------------------------------------------

-- Is `pos` out of the player's sight? Outside the camera's field of view (plus a margin),
-- or behind something static.
local function hiddenFromPlayer(pos)
  local cam = adapter().camera()
  if not cam then
    return true
  end
  local dx, dy, dz = pos.x - cam.pos.x, pos.y - cam.pos.y, (pos.z + SPOT_EYE_HEIGHT_M) - cam.pos.z
  local len = math.sqrt(dx * dx + dy * dy + dz * dz)
  local fl = math.sqrt(cam.fwd.x ^ 2 + cam.fwd.y ^ 2 + cam.fwd.z ^ 2)
  if len < 1e-3 or fl < 1e-6 then
    return false
  end
  local cosA = (dx * cam.fwd.x + dy * cam.fwd.y + dz * cam.fwd.z) / (len * fl)
  local angle = math.deg(math.acos(math.max(-1, math.min(1, cosA))))
  if angle > (cam.fovDeg or 60) / 2 + VIEW_MARGIN_DEG then
    return true
  end
  return ray(cam.pos, { x = pos.x, y = pos.y, z = pos.z + SPOT_EYE_HEIGHT_M }) ~= nil
end

-- Pool tiers a new unit may come from now (pog_police_configs.tiersFor the heat level), best first; the
-- one-on-one test always gets a patrol car. Nil without the configs extension (any parked car).
local function tierPrefs()
  local c = rawget(_G, "pog_police_configs")
  if not c or not c.tiersFor then return nil end
  if state.solo then return { "patrol" } end
  return c.tiersFor(state.heat and H().level(state.heat) or 0)
end

-- Bring a parked pool car onto a road near `center`. Returns true if a car is on its way.
-- `tiers`: pool tiers in order of preference (default tierPrefs()).
local function spawnNear(center, minR, maxR, purpose, tiers)
  local p = pool()
  if not p then
    state.lastSpawnError = "no pool"
    return false
  end
  if (p.counts().parked or 0) == 0 then
    state.lastSpawnError = "no parked pool car"
    return false
  end
  local why
  local spot = Roads().sampleSpawn(state.index, center, minR, maxR, state.ctx.rng, function(s)
    if not hiddenFromPlayer(s.pos) then
      why = "in view"
      return false
    end
    local slot, err = p.materialize(s.pos, s.dir, 0, tiers or tierPrefs())
    if not slot then
      why = err
      return false
    end
    state.pending = { slot = slot, t = now(), purpose = purpose, spot = s }
    return true
  end)
  if not spot then
    state.lastSpawnError = why or "no road in range"
    return false
  end
  state.lastSpawnError = nil
  log().info("chase", "%s: unit placed %.0f m from %s (%s)", purpose, dist2d(spot.pos, center),
    purpose == "respawn" and "the last known position" or "the player", spot.node)
  return true
end

-- Back to the pool; a car our rounds hit is reset first so it comes back undamaged.
-- [unverified in game: reset right before parking, the same order as the self-test]
local function returnToPool(vehId)
  if state.gunfire and state.gunfire.damage[vehId] then
    adapter().resetVehicle(vehId)
  end
  if state.gunfight then Gf().release(state.gunfight, vehId) end -- the officers leave the seats
  if state.straggle then g("pog_chase_straggler").forget(state.straggle, vehId) end
  if pool() then pool().dematerialize(vehId) end
end

local function releaseUnit()
  local u = state.unit
  state.unit, state.lastLights = nil, nil
  state.lastHeadlights = nil
  if u then
    returnToPool(u.vehId)
  end
end

-- Each car's crew (pog_chase_gunfight): a driver with a duty pistol, in some cars a partner and a patrol
-- rifle; always both in backup sent once guns are out. The one-on-one test cop always has a partner.
local function crewUp(vehId, partner)
  if not state.gunfight then return end
  local rng = state.ctx.rng
  Gf().crew(state.gunfight, vehId, { rand = function() return rng:next() end,
    figures = cfg("chase.officerFigures") == true, partner = partner })
end

local function onMaterialized(p)
  local pend = state.pending
  if not pend or p.slot ~= pend.slot then
    return
  end
  state.pending = nil
  if state.straggle then g("pog_chase_straggler").forget(state.straggle, p.vehId) end -- a fresh start
  log().info("chase", "%s: %s car on its way (slot %d)", pend.purpose,
    tostring(pool() and pool().tierOf(p.vehId) or "untiered"), p.slot)
  if pend.purpose == "backup" then
    local n = #state.backups + 1
    local b = { vehId = p.vehId, slot = p.slot, eye = P().newEye(), applied = {}, spawnedAt = now(), slowFor = 0,
      tactics = T().new(), callsign = newCallsign(), leaving = false, pinned = pend.pinned == true }
    crewUp(p.vehId)
    state.backups[n] = b
    state.spawns = state.spawns + 1
    say(b.callsign, "backupResponding", { unit = b.callsign }, 2)
    return
  end
  state.unit = { vehId = p.vehId, slot = p.slot, eye = P().newEye(), applied = {}, spawnedAt = now(),
    slowFor = 0, farFor = 0 }
  crewUp(p.vehId, state.solo and true or nil)
  state.lastLights, state.searchWp, state.pendingAbort = nil, nil, nil
  state.lastHeadlights = nil
  if pend.purpose == "respawn" then
    state.respawns = state.respawns + 1
  elseif pend.purpose == "relocate" then
    state.relocations = state.relocations + 1
  else
    state.spawns = state.spawns + 1
  end
end

local function onDematerialized(p)
  for i = #state.backups, 1, -1 do
    if state.backups[i].vehId == p.vehId then table.remove(state.backups, i) end
  end
  for i = #state.wrecks, 1, -1 do
    if state.wrecks[i].vehId == p.vehId then table.remove(state.wrecks, i) end
  end
  if state.gunfire then G().forgetUnit(state.gunfire, p.vehId) end
  if state.gunfight then Gf().release(state.gunfight, p.vehId) end
  if state.unit and p.vehId == state.unit.vehId then
    state.unit, state.lastLights = nil, nil
    state.lastHeadlights = nil
  end
end

-- Driving --------------------------------------------------------------------------------------

local function commandUnit(u, cmd)
  local ok, err = drivers().command(u.vehId, cmd)
  if not ok then
    log().warn("chase", "driver command %s refused: %s", cmd.mode, tostring(err))
    return false
  end
  u.applied = { mode = cmd.mode, node = cmd.node, gap = cmd.gap, side = cmd.side, squeeze = cmd.squeeze,
    offset = cmd.offset, targetId = cmd.targetId, box = cmd.box and true or nil, goal = cmd.goal, t = now() }
  return true
end

local function command(cmd)
  return commandUnit(state.unit, cmd)
end

-- Road node nearest to `pos` (the closer end of the closest road), or nil.
local function nodeNear(pos)
  local n1, n2 = adapter().closestRoad(pos)
  if not n1 then
    return nil
  end
  local a, b = state.index.byName[n1], state.index.byName[n2]
  if a and b and (b.x - pos.x) ^ 2 + (b.y - pos.y) ^ 2 < (a.x - pos.x) ^ 2 + (a.y - pos.y) ^ 2 then
    return n2, b
  end
  return n1, a
end

-- Search: roam waypoints around the last sighting.
local function searchGoal(center, unitPos)
  local wp = state.searchWp
  local t = now()
  if wp and dist2d(unitPos, wp.pos) > GOTO_REACHED_M and t - wp.t < SEARCH_WAYPOINT_MAX_S then
    return wp.pos
  end
  local spot = Roads().sampleSpawn(state.index, center, SEARCH_WAYPOINT_MIN_M, SEARCH_WAYPOINT_MAX_M,
    state.ctx.rng)
  state.searchWp = spot and { pos = spot.pos, t = t } or { pos = center, t = t }
  return state.searchWp.pos
end

-- Drive a unit to `pos` (or straight to road node `node`): with the race driver on a road corridor when it can
-- build one (pog_chase_racing.driveTo), else with the game's aiGoto. In-game run 2026-12-11: far-off units on
-- aiGoto crashed, ended in ditches or could not find the player.
local function gotoUnit(u, pos, speedCap, node, aggression)
  if not pos then
    if u.applied.mode ~= "stop" then commandUnit(u, { mode = "stop" }) end
    return
  end
  local t = now()
  if not node then
    -- the closest road node to the goal, looked up once per corridor feed
    if u.gotoAt and Rc() and t - u.gotoAt < Rc().FEED_S and dist2d(u.gotoFor, pos) < GOTO_REACHED_M then
      node = u.gotoNode
    else
      node = nodeNear(pos)
      u.gotoAt, u.gotoFor, u.gotoNode = t, pos, node
    end
  end
  if not node then
    return
  end
  if cfg("chase.raceDriver") and Rc() and state.index and state.index.done then
    local up = adapter().pose(u.vehId)
    local police = {}
    if state.unit then police[#police + 1] = state.unit.vehId end
    for _, b in ipairs(state.backups) do police[#police + 1] = b.vehId end
    for _, w in ipairs(state.wrecks) do police[#police + 1] = w.vehId end
    if up and up.valid and Rc().driveTo(state.racing, u, up, { t = t, index = state.index, node = node,
        playerId = state.playerId, police = police, speedCap = speedCap,
        aggression = cfg("chase.pursuitAggression"), command = commandUnit }) then
      return
    end
  end
  if u.applied.mode == "aiGoto" and t - u.applied.t < GOTO_MIN_INTERVAL_S then
    return
  end
  if u.applied.mode ~= "aiGoto" or node ~= u.applied.node then
    commandUnit(u, { mode = "aiGoto", node = node, speedCap = speedCap, aggression = aggression })
  end
end

local function driveGoto(pos, speedCap)
  gotoUnit(state.unit, pos, speedCap)
end

-- Pursuit tactics ------------------------------------------------------------------------------

-- How far the unit is outside the closest road (m, nil if unknown), refreshed every UNIT_ROAD_LOOKUP_S.
local function unitRoadDist(u, pos)
  local t, c = now(), u.road
  if not c or t - c.t >= UNIT_ROAD_LOOKUP_S then
    local n1, n2 = adapter().closestRoad(pos)
    c = { t = t, dist = n1 and Roads().offRoadDistance(state.index, n1, n2, pos) or nil }
    u.road = c
  end
  return c.dist
end

-- Suspect yaw rate (rad/s) from its heading between ticks.
local function updatePlayerYaw(pp)
  local t, y = now(), state.playerYaw
  local h = math.atan2(pp.dir.y, pp.dir.x)
  if not y then
    state.playerYaw = { t = t, h = h, rate = 0 }
    return
  end
  local dt = t - y.t
  if dt >= YAW_MIN_DT then
    local dh = h - y.h
    while dh > math.pi do dh = dh - 2 * math.pi end
    while dh < -math.pi do dh = dh + 2 * math.pi end
    y.rate, y.t, y.h = dh / dt, t, h
  end
end

-- Where the suspect is heading on the road graph, refreshed every PREDICT_S:
-- { intercept = pog_chase_predict.intercept(...) or nil, straight = road ahead fit for a PIT }.
local function predictAhead(pp, up)
  local t, pr = now(), state.prediction
  if pr and t - pr.t < PREDICT_S then
    return pr
  end
  pr = { t = t }
  local road = state.playerRoad
  if road and road.n1 and state.index and state.index.done then
    local path = Pred().path(state.index, pp.pos, pp.vel, road.n1, road.n2,
      { horizonS = PREDICT_HORIZON_S, yawRate = state.playerYaw and state.playerYaw.rate or 0 })
    if not path.standing and #path.points > 1 then
      local unitSpeed = math.max(up.speed, cfg("chase.responseSpeed"))
      pr.path, pr.suspectSpeed = path, pp.speed
      pr.intercept = Pred().intercept(path, pp.speed, up.pos, unitSpeed)
      pr.straight = path.length >= PIT_STRAIGHT_M and Pred().maxCurvature(path, 0, PIT_STRAIGHT_M) < PIT_MAX_CURVATURE
    end
  end
  state.prediction = pr
  return pr
end

local function tacticInputs(u, tac, up, pp, pitAllowed)
  local pr = predictAhead(pp, up)
  local intercept = pr.intercept
  if u ~= state.unit and pr.path then
    -- The shared prediction's intercept is for the primary; each backup gets its own.
    intercept = Pred().intercept(pr.path, pr.suspectSpeed, up.pos, math.max(up.speed, cfg("chase.responseSpeed")))
  end
  local along, lateral = T().frame(pp.pos, pp.dir, up.pos)
  local tel, telAt = drivers().telemetry(u.vehId)
  local started = tac.pit.startedAt
  local fresh = tel and started and telAt and telAt > started and tel.mode == "pit"
  local abort = u.controllerAbort
  u.controllerAbort = nil
  -- pog_chase_pit: is a PIT realistic here (room, bystanders, backup, speed for the force justified)?
  local pit = { allowed = false }
  if pitAllowed and state.pit and cfg("chase.pitEnabled") == true then
    local police, backupDist = { u.vehId }, nil
    for _, b in ipairs(state.backups) do
      police[#police + 1] = b.vehId
      if b ~= u and b.pose and not b.leaving then
        backupDist = math.min(backupDist or math.huge, dist2d(b.pose.pos, pp.pos))
      end
    end
    pit = g("pog_chase_pit").update(state.pit, {
      t = now(), enabled = true, boxActive = state.boxState ~= nil,
      containActive = state.blockade ~= nil and state.blockade.ct.active == true,
      violent = state.heat.violent == true, pursuitAge = state.pursuitSince and now() - state.pursuitSince or 0,
      pp = pp, playerId = state.playerId, police = police, lateral = lateral, backupDist = backupDist,
      suspectYawRate = state.playerYaw and state.playerYaw.rate or 0,
      needsBackup = cfg("chase.pitNeedsBackup") == true, activeSide = started and tac.pit.side or nil,
      bystanderMode = cfg("chase.pitBystanders"),
    })
  end
  return {
    t = now(), seen = state.seen, dist = dist2d(up.pos, pp.pos),
    suspectSpeed = math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2),
    suspectRoadDist = state.playerRoad and state.playerRoad.dist, unitRoadDist = unitRoadDist(u, up.pos),
    intercept = intercept, along = along, lateral = lateral,
    relHeading = T().headingDiff(up.dir, pp.dir), straightAhead = pr.straight == true,
    heatLevel = H().level(state.heat), pursuitAge = state.pursuitSince and now() - state.pursuitSince or 0,
    pitEnabled = pit.allowed == true, pitSide = pit.side, pitMaxSpeed = pit.maxSpeed, pitWhy = pit.why,
    pitPhase = fresh and tel.pitPhase or nil, pitResult = fresh and tel.pitResult or nil,
    controllerFailed = abort ~= nil,
  }
end

local function trailCommand(u, gap)
  local stale = u.applied.mode ~= "follow" or u.applied.offset ~= nil
    or (gap and math.abs(gap - (u.applied.gap or 0)) > GAP_RESEND_M and now() - u.applied.t >= GAP_RESEND_S)
  if stale then commandUnit(u, { mode = "follow", targetId = state.playerId, gap = gap }) end
end

local function aiFollowCommand(u)
  if u.applied.mode ~= "aiFollow" then
    local cap = cfg("chase.pursuitSpeedCap")
    commandUnit(u, { mode = "aiFollow", targetId = state.playerId, speedCap = cap > 0 and cap or nil,
      aggression = cfg("chase.pursuitAggression") })
  end
end

-- Radio lines for tactic changes worth hearing.
local function tacticRadio(unitName, dec)
  if dec.mode == "pit" and dec.changed then
    say(unitName, "pitAttempt", { unit = unitName }, 2)
  elseif dec.pitEnded == "spun" then
    say(unitName, "pitSpun", { unit = unitName }, 3)
  elseif dec.pitEnded == "pushed" or dec.pitEnded == "alignTimeout" then
    say(unitName, "pitMissed", { unit = unitName }, 2)
  elseif dec.mode == "trail" and dec.changed and dec.reason == "suspect off-road"
    and unitName == state.brain.callsign then
    say(unitName, "offroad", { unit = unitName }, 2)
  end
end

-- Race driver: a racing unit drives a corridor on its own racing line (pog_chase_racing builds and sends
-- it). Returns true when unit u is racing after the suspect, false when it must be driven another way
-- (no corridor: the way starts behind it, no road, the driver gave up; then the game's AI drives).
-- blind: out of sight, it races to where the police believe the suspect is (pog_chase_knowledge), not to pp.
local function raceDrive(u, up, pp, lead, intercept, blind)
  if not cfg("chase.raceDriver") or not Rc() or not (state.index and state.index.done) then
    return false
  end
  if blind then
    local est = K().estimate(state.track, now())
    if not (est.pos and est.vel) then return false end
    local v = math.sqrt(est.vel.x ^ 2 + est.vel.y ^ 2)
    local dx, dy = est.pos.x - up.pos.x, est.pos.y - up.pos.y
    local dl = math.max(1e-6, math.sqrt(dx * dx + dy * dy))
    pp = { pos = est.pos, vel = { x = est.vel.x, y = est.vel.y, z = 0 }, speed = v,
      dir = v > 0.5 and { x = est.vel.x / v, y = est.vel.y / v, z = 0 } or { x = dx / dl, y = dy / dl, z = 0 } }
  end
  local police = {}
  if state.unit then police[#police + 1] = state.unit.vehId end
  for _, b in ipairs(state.backups) do police[#police + 1] = b.vehId end
  for _, w in ipairs(state.wrecks) do police[#police + 1] = w.vehId end
  return Rc().drive(state.racing, u, up, pp, {
    t = now(), index = state.index, playerId = state.playerId, playerRoad = state.playerRoad,
    path = not blind and predictAhead(pp, up).path or nil, police = police, lead = lead, intercept = intercept,
    blind = blind,
    standOff = H().standsOff(state.heat, cfg("chase.armedResponse")),
    aggression = cfg("chase.pursuitAggression"), wallCheck = cfg("chase.raceWallCheck"),
    command = commandUnit,
  })
end

-- Pro pursuit: pog_chase_tactics picks intercept / follow / trail / pit; this turns it into driver commands.
-- Lead unit close behind the suspect: vanilla chase mode presses it (follow mode only matches its speed).
local function chaseCommand(u)
  if u.applied.mode ~= "aiChase" then
    commandUnit(u, { mode = "aiChase", targetId = state.playerId, aggression = cfg("chase.pursuitAggression") })
  end
end

local function applyPro(u, tac, callsign, gap, up, pp, pitAllowed, press)
  local dec = T().decide(tac, tacticInputs(u, tac, up, pp, pitAllowed))
  if dec.changed then
    log().info("chase", "%s tactic: %s (%s)", callsign, dec.mode, tostring(dec.reason))
    tacticRadio(callsign, dec)
  end
  u.lastTactic = dec
  if dec.pitEnded then -- for reading a run afterwards: how it ended, the speeds, where the unit was
    log().info("chase", "%s %s", callsign, g("pog_chase_pit").report(dec.pitEnded, up.speed,
      math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2), (drivers().telemetry(u.vehId))))
  end
  if dec.pitEnded == "spun" then -- the others box it in while it is still sliding (pog_chase_blockade)
    state.spunUntil = now() + g("pog_chase_pit").SPUN_PIN_S
  end
  if dec.mode ~= "pit" and raceDrive(u, up, pp, press, dec.mode == "intercept") then
    return
  end
  if dec.mode == "intercept" then
    local t = now()
    local wantNew = u.applied.mode ~= "aiGoto" or dec.node ~= u.applied.node
    if wantNew and (u.applied.mode ~= "aiGoto" or t - u.applied.t >= GOTO_MIN_INTERVAL_S) then
      commandUnit(u, { mode = "aiGoto", node = dec.node, hot = true, aggression = cfg("chase.pursuitAggression") })
    end
  elseif dec.mode == "trail" and (pp.speed or 0) <= cfg("drivers.maxSpeed") - 3 then
    -- (Our follow controller is capped at drivers.maxSpeed: behind a faster suspect the game's AI below.)
    trailCommand(u, gap)
  elseif dec.mode == "pit" then
    if u.applied.mode ~= "pit" or u.applied.side ~= dec.side then
      commandUnit(u, { mode = "pit", targetId = state.playerId, side = dec.side })
    end
  elseif press and cfg("chase.pressMode") == "chase"
    and not H().standsOff(state.heat, cfg("chase.armedResponse")) then
    chaseCommand(u) -- not while standing off from a shooter: the game's chase mode drives into it
  else
    aiFollowCommand(u)
  end
end

-- Rolling box slot for a unit: lead (in front, squeezing once formed), side, rear.
local function boxCommand(u, role, phase)
  local a = u.applied
  if role.role == "lead" then
    local squeeze = phase ~= "form"
    if a.mode ~= "boxLead" or (a.squeeze == true) ~= squeeze then
      commandUnit(u, { mode = "boxLead", targetId = state.playerId, box = true, squeeze = squeeze })
    end
  elseif role.role == "side" then
    if a.mode ~= "holdBeside" or a.side ~= role.side then
      commandUnit(u, { mode = "holdBeside", targetId = state.playerId, side = role.side, along = BOX_SIDE_ALONG,
        box = true })
    end
  elseif a.mode ~= "follow" or a.gap ~= BOX_REAR_GAP then
    commandUnit(u, { mode = "follow", targetId = state.playerId, gap = BOX_REAR_GAP, box = true })
  end
end

-- Pull in behind a stopped car, offset to the left, with our precise driver.
local function parkCommand(u)
  local a = u.applied
  if a.mode ~= "follow" or a.offset ~= PARK_OFFSET_M then
    commandUnit(u, { mode = "follow", targetId = state.playerId, gap = PARK_GAP_M, offset = PARK_OFFSET_M })
  end
end

-- Is the suspect stopped close to the unit (pull in behind it)? Hysteresis on its speed.
local function updateParking(pp, up)
  local v = math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2)
  local near = dist2d(up.pos, pp.pos) < PARK_RANGE_M
  state.parking = near and v < (state.parking and PARK_RESUME_SPEED or PARK_SPEED)
  return state.parking
end

-- Pursuit commander ----------------------------------------------------------------------------

local function nodePos(name)
  local n = name and state.index and state.index.byName[name]
  return n and { x = n.x, y = n.y, z = n.z } or nil
end

-- Drive one unit by its commander role (pog_chase_command). searchPos: where a searching unit roams.
local function driveRole(u, r, up, pp, tac, callsign, gap, searchPos)
  local role = r.role
  if role == "primary" then
    applyPro(u, tac, callsign, gap, up, pp, state.boxState == nil, true)
  elseif role == "secondary" then
    local leader = (r.followId and adapter().exists(r.followId)) and r.followId or state.playerId
    if raceDrive(u, up, pp, false, false) then
      return
    elseif (state.playerRoad and state.playerRoad.dist or 0) > T().DEFAULTS.offroadEnterM then
      trailCommand(u, SECONDARY_TRAIL_GAP)
    elseif u.applied.mode ~= "aiFollow" or u.applied.targetId ~= leader then
      commandUnit(u, { mode = "aiFollow", targetId = leader, aggression = SECONDARY_AGGRESSION })
    end
  elseif role == "cutoff" or role == "post" then
    local cutoff = role == "cutoff"
    gotoUnit(u, nodePos(r.node), cutoff and CUTOFF_SPEED_CAP or cfg("chase.responseSpeed"), r.node,
      cutoff and CUTOFF_AGGRESSION or nil)
  elseif role == "search" then
    gotoUnit(u, searchPos, cfg("chase.searchSpeed"))
  else -- respond
    gotoUnit(u, searchPos, cfg("chase.responseSpeed"))
  end
end

-- Where a unit with this role is heading (stuck watchdog goal).
local function roleGoal(r, pp, est)
  if r and (r.role == "cutoff" or r.role == "post") then return nodePos(r.node) end
  if r and (r.role == "respond" or r.role == "search") then return est and (est.pos or est.lastPos) end
  return pp and pp.pos
end

local function applyDriver(d, unitPose, playerPose)
  local u = state.unit
  local mode = d and d.mode or "hold"
  if mode == "patrol" then
    if u.applied.mode ~= "aiTraffic" then command({ mode = "aiTraffic" }) end
  elseif mode == "pursue" then
    local role = S().roleOf(state.squad, u.vehId)
    if role then
      boxCommand(u, role, state.boxState)
    elseif state.contained[u.vehId] then -- luacheck: ignore 542
      -- in its slot around a slow or stopped car: pog_chase_blockade drives it
    elseif updateParking(playerPose, unitPose) then
      parkCommand(u)
    elseif state.brain.state ~= "pursuit" then
      aiFollowCommand(u) -- a traffic stop is a plain follow: no intercepts, no PIT
    elseif state.roles[u.vehId] then
      driveRole(u, state.roles[u.vehId], unitPose, playerPose, state.tactics, state.brain.callsign, d.gap, d.pos)
    else
      applyPro(u, state.tactics, state.brain.callsign, d.gap, unitPose, playerPose, state.boxState == nil, true)
    end
  elseif mode == "goto" then
    local r = state.roles[u.vehId]
    if r and (r.role == "cutoff" or r.role == "post") then
      driveRole(u, r, unitPose, playerPose, state.tactics, state.brain.callsign, nil, d.pos)
    elseif state.brain.state == "lost" and state.racing and state.racing.seenOffRoad
        and raceDrive(u, unitPose, playerPose, false, false, true) then -- luacheck: ignore 542
      -- Off the road and out of sight (in-game run 2026-12-11: the cop drove to the nearest road and gave up):
      -- on along the suspect's tracks to where it was last seen, and the way it was going.
    elseif state.brain.state == "search" and d.pos then
      driveGoto(searchGoal(d.pos, unitPose.pos), cfg("chase.searchSpeed"))
    else
      driveGoto(d.pos, cfg("chase.responseSpeed"))
    end
  elseif u.applied.mode ~= "stop" then
    command({ mode = "stop" })
  end
end

-- Night: refreshed every NIGHT_CHECK_S. Headlights low on patrol at night, high beams in an active
-- chase (stop, pursuit, lost, search), off by day.
local function isNight()
  local t = now()
  if state.nightAt == nil or t - state.nightAt >= NIGHT_CHECK_S then
    state.nightAt = t
    state.night = adapter().isNight() == true
  end
  return state.night
end

-- The player's blackout switch (POG item, pog_parts_lights): at night a car with every light off is
-- seen from closer (pog_chase_perception NIGHT_DARK_RANGE_M).
local function playerLightsOff()
  local lights = rawget(_G, "pog_parts_lights")
  if type(lights) ~= "table" or type(lights.effects) ~= "function" then return false end
  local ok, fx = pcall(lights.effects)
  return ok and type(fx) == "table" and fx.blackout == true
end

local HIGH_BEAM_STATES = { stop = true, pursuit = true, lost = true, search = true }

local function applyHeadlights()
  local want = 0
  if isNight() then
    want = HIGH_BEAM_STATES[state.brain.state] and 2 or 1
  end
  if want ~= state.lastHeadlights and drivers().setHeadlights(state.unit.vehId, want) then
    state.lastHeadlights = want
  end
end

-- What the light bar of `vehId` may show now: reaction delay and silent approach (pog_chase_lightbar).
local function gateLights(vehId, n, sees, pos, fresh)
  if not state.lightbar then return n end
  if fresh then Lb().forget(state.lightbar, vehId) end -- a car new to this job starts dark
  local est = K().estimate(state.track, now())
  local at = est.pos or est.lastPos
  local d = (pos and at) and dist2d(pos, at) or nil
  local rng = state.ctx.rng
  return Lb().lights(state.lightbar, vehId, now(), n, { sees = sees, dist = d,
    rand = function() return rng:next() end })
end

local function applyLights(n, up)
  n = gateLights(state.unit.vehId, n, state.unitSeesPlayer, up and up.pos, state.lastLights == nil)
  if n ~= state.lastLights and drivers().setLights(state.unit.vehId, n) then
    -- Logged: the first M2 run showed no lights on the car although stops and pursuits happened.
    log().info("chase", "%s light bar %d", state.brain.callsign, n)
    state.lastLights = n
  end
end

-- GE-side stuck watchdog: vanilla AI modes have no abort of their own.
local function watchStuck(dt, unitPose, d, est)
  local u = state.unit
  local driving = d and (d.mode == "pursue" or d.mode == "goto") and state.brain.state ~= "stop"
  local goal = d and (d.mode == "goto" and (state.searchWp and state.brain.state == "search"
    and state.searchWp.pos or d.pos) or (est and est.pos))
  local r = state.roles[u.vehId]
  if r and (r.role == "cutoff" or r.role == "post") then
    goal = nodePos(r.node) -- waiting at its node is not being stuck
  end
  local far = goal and dist2d(unitPose.pos, goal) > STUCK_MIN_DIST_M
  if state.contained[u.vehId] then
    far = false -- standing in its slot around a stopped car (cover is further away than the limit) is the job
  end
  if driving and far and unitPose.speed < STUCK_SPEED then
    u.slowFor = u.slowFor + dt
  else
    u.slowFor = 0
  end
  if u.slowFor >= STUCK_S then
    u.slowFor = 0
    return "stuck"
  end
  return nil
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
  state.ctx.scheduler.nextFrame(saveHistory, { owner = OWNER, name = "chase.save" })
  K().clear(state.track)
  if outcome.kind == "arrest" then
    state.heat = H().new() -- booked: the record is dealt with
    if state.gunfight then Gf().newRecord(state.gunfight) end -- and the force ladder starts over
    state.force = nil
  end
  state.episode, state.searchWp = nil, nil
end

-- Backup units and the rolling box ------------------------------------------------------------

local function canSpawn()
  local p = pool()
  return state.index and state.index.done and p and not state.pending
end


local CHASE_ACTIVE = { pursuit = true, lost = true, search = true }
local CONTROLLER_MODES = { follow = true, pit = true, boxLead = true, holdBeside = true, race = true }

local function releaseBackup(i)
  local b = table.remove(state.backups, i)
  if b then returnToPool(b.vehId) end
end

local function releaseAllBackups()
  for i = #state.backups, 1, -1 do releaseBackup(i) end
end

local function backupById(vehId)
  for _, b in ipairs(state.backups) do
    if b.vehId == vehId then return b end
  end
  return nil
end

local function unitLights(b, n)
  n = gateLights(b.vehId, n, b.seen, b.pose and b.pose.pos, b.lastLights == nil)
  if n ~= b.lastLights and drivers().setLights(b.vehId, n) then b.lastLights = n end
end

local function unitHeadlights(b, n)
  if n ~= b.lastHeadlights and drivers().setHeadlights(b.vehId, n) then b.lastHeadlights = n end
end

-- Ask the pool for one more backup car: ahead of the suspect on its predicted road if possible.
-- One-on-one test (POG Cops "1 cop behind me"): a fast sedan right behind the player's car, facing the same
-- way at the player's speed. Tries the SOLO steps straight back (no wall between), then any nearby road spot.
-- (The squad test places its backups the same way, further back: steps, tiers and purpose.) `tiers`: pool tiers or
-- "model/config" to take the car from (default a patrol car); `pinned`: the car joins as a backup the backup count
-- does not send home (test: POG Cops "behind me" buttons).
local function placeSolo(pp, steps, tiers, purpose, pinned)
  purpose = purpose or (pinned and "backup") or "solo"
  local p = pool()
  if not p or (p.counts().parked or 0) == 0 then
    state.lastSpawnError = p and "no parked pool car" or "no pool"
    return false
  end
  local fl = math.sqrt(pp.dir.x * pp.dir.x + pp.dir.y * pp.dir.y)
  if fl < 1e-6 then
    state.lastSpawnError = "player heading is vertical"
    return false
  end
  local f = { x = pp.dir.x / fl, y = pp.dir.y / fl, z = 0 }
  local fwdSpeed = math.max(0, (pp.vel.x or 0) * f.x + (pp.vel.y or 0) * f.y)
  local eye = { x = pp.pos.x, y = pp.pos.y, z = pp.pos.z + SOLO.LIFT_M }
  local function place(pos, dir, speed, how)
    local slot, err = p.materialize(pos, dir, speed, tiers or { "patrol" })
    if not slot then return false, err end
    state.pending = { slot = slot, t = now(), purpose = purpose, pinned = pinned,
      spot = { pos = pos, dir = dir, node = how } }
    state.lastSpawnError = nil
    log().info("chase", "%s: unit placed %.1f m behind the player (%s)", purpose, dist2d(pos, pp.pos), how)
    return true
  end
  local why
  for _, back in ipairs(steps or SOLO.STEPS_M) do
    local pos = { x = pp.pos.x - f.x * back, y = pp.pos.y - f.y * back, z = pp.pos.z }
    if ray(eye, { x = pos.x, y = pos.y, z = pos.z + SOLO.LIFT_M }) then
      why = "wall behind the player"
      break -- further back is behind the same wall
    end
    local ok, err = place(pos, f, fwdSpeed, "in line")
    if ok then return true end
    why = err
  end
  -- Nearest road nodes first (a random sample rarely lands in so small a circle), facing the player's way.
  local near = {}
  for _, node in ipairs(state.index and state.index.list or {}) do
    local d = dist2d(node, pp.pos)
    if d >= SOLO.FALLBACK_MIN_M and d <= SOLO.FALLBACK_M then near[#near + 1] = { node = node, d = d } end
  end
  table.sort(near, function(a, b) return a.d < b.d end)
  for _, c in ipairs(near) do
    local ok, err = place({ x = c.node.x, y = c.node.y, z = c.node.z }, f, 0, c.node.name)
    if ok then return true end
    why = err
  end
  state.lastSpawnError = why or "no road in range"
  return false
end

local function requestBackup(pp)
  local t = now()
  if not canSpawn() or t - state.lastBackupTry < SPAWN_RETRY_S then
    return
  end
  state.lastBackupTry = t
  if state.solo then
    -- Squad test (POG Cops "several cops behind me"): in line behind the player, each further back than the last.
    local base = 18 + 11 * #state.backups
    placeSolo(pp, { base, base + 3, base + 7, base + 12 }, state.soloTiers or tierPrefs(), "backup")
    return
  end
  if not state.backupCalled then
    state.backupCalled = true
    local unitName = state.brain.callsign
    say(unitName, "backupRequest", { unit = unitName, dir = R().compass(pp.vel.x, pp.vel.y) }, 2)
  end
  local pr = state.prediction
  local ok = false
  if pr and pr.path and pr.path.length > BACKUP_MIN_M then
    local ahead = Pred().pointAt(pr.path, math.min(BACKUP_AHEAD_M, pr.path.length))
    ok = spawnNear(ahead, BACKUP_MIN_M, BACKUP_MAX_M, "backup")
  end
  if not ok then
    spawnNear(pp.pos, BACKUP_FALLBACK_MIN_M, BACKUP_FALLBACK_MAX_M, "backup")
  end
end

-- Backup perception (before the brain ticks): any unit that sees the suspect keeps the pursuit alive.
-- Returns seen, distance of the closest seeing unit.
local function lookBackups(dt, pp)
  local seenAny, minDist = false, nil
  for _, b in ipairs(state.backups) do
    local bp = adapter().exists(b.vehId) and adapter().pose(b.vehId) or nil
    b.pose = bp and bp.valid and bp or nil
    b.seen = false
    if b.pose and not b.leaving then
      local seen, _, dist = P().look(b.eye, dt, b.pose, pp, { ray = ray, night = isNight(),
        targetLightsOff = playerLightsOff() })
      b.seen = seen
      if seen then
        seenAny = true
        minDist = math.min(minDist or math.huge, dist or dist2d(b.pose.pos, pp.pos))
      end
    end
  end
  return seenAny, minDist
end

local function boxUnits(pp, up)
  local list = {}
  local function add(u, pose)
    if u and pose then
      local along, lateral = T().frame(pp.pos, pp.dir, pose.pos)
      list[#list + 1] = { id = u.vehId, along = along, lateral = lateral, dist = dist2d(pose.pos, pp.pos) }
    end
  end
  add(state.unit, up)
  for _, b in ipairs(state.backups) do
    if not b.leaving then add(b, b.pose) end
  end
  return list
end

local BOX_RADIO = { form = "boxForm", squeeze = "boxSqueeze", pinned = "boxPinned" }

-- Plan the rolling box for this tick (pursuit only).
local function updateBox(dt, pp, up)
  local sq = state.squad
  if state.brain.state ~= "pursuit" then
    if sq.box then
      sq.box = nil
      state.boxState = nil
    end
    return
  end
  if up then predictAhead(pp, up) end
  local abort = state.boxAbort
  state.boxAbort = false
  local before = sq.box and sq.box.roles
  local box = S().box(sq, {
    t = now(), dt = dt, enabled = cfg("chase.boxEnabled") == true, heatLevel = H().level(state.heat),
    pursuitAge = state.pursuitSince and now() - state.pursuitSince or 0,
    suspectSpeed = math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2),
    suspectOffroad = (state.playerRoad and state.playerRoad.dist or 0) > T().DEFAULTS.offroadEnterM,
    straightAhead = state.prediction and state.prediction.straight == true,
    pitActive = state.tactics.pit.startedAt ~= nil, driverAbort = abort, units = boxUnits(pp, up),
    standOff = H().standsOff(state.heat, cfg("chase.armedResponse")),
  })
  state.boxState = box.phase
  local lead = state.brain.callsign
  if box.changed and box.phase then
    log().info("chase", "rolling box: %s", box.phase)
    say(lead, BOX_RADIO[box.phase], { unit = lead }, 2)
  elseif box.ended then
    log().info("chase", "rolling box ended: %s", box.ended)
    say(lead, "boxBroken", { unit = lead }, 2)
    -- The slot commands are replaced by each unit's tactics on the next tick.
    for id in pairs(before or {}) do
      local u = (state.unit and state.unit.vehId == id) and state.unit or backupById(id)
      if u then u.applied = { mode = "boxEnded", t = now() } end
    end
  end
end

-- Backup driving (after the brain ticks): dispatch more, drive each, send them away when it is over.
local function driveBackups(dt, pp)
  local bstate = state.brain.state
  local want = S().backupsWanted(state.squad, { state = bstate, heatLevel = H().level(state.heat),
    pursuitAge = state.pursuitSince and now() - state.pursuitSince or 0, maxBackups = cfg("chase.maxBackups"),
    -- an armed suspect, or one officers are cleared to fire on, gets more units at once
    violent = state.heat.violent == true or (state.force ~= nil and state.force.level == 2) })
  if state.solo then want = state.soloBackups or 0 end -- one-on-one test: nobody joins (squad test: its backups)
  local active = 0
  for i = #state.backups, 1, -1 do
    local b = state.backups[i]
    if not adapter().exists(b.vehId) then
      table.remove(state.backups, i)
    elseif not b.leaving then
      active = active + 1
    end
  end
  for _, b in ipairs(state.backups) do
    if not b.leaving and (not CHASE_ACTIVE[bstate] or (active > want and not b.pinned)) then
      b.leaving, b.leftAt, active = true, now(), active - 1
      commandUnit(b, { mode = "aiTraffic" })
      unitLights(b, 0)
    end
  end
  if active < want then
    requestBackup(pp)
  end
  local est = K().estimate(state.track, now())
  local night = isNight()
  for i = #state.backups, 1, -1 do
    local b = state.backups[i]
    local bp = b.pose
    -- Fallen far behind and losing ground, out of the player's view: back to the pool (frees the slot).
    local straggler = not b.leaving and bp and bstate == "pursuit" and g("pog_chase_straggler").update(
      state.straggle, b.vehId, now(), dist2d(bp.pos, pp.pos), hiddenFromPlayer(bp.pos))
    if straggler then
      log().info("chase", "backup %s (%s) %.0f m behind and losing ground; back to the pool", b.callsign,
        tostring(pool() and pool().tierOf(b.vehId)), dist2d(bp.pos, pp.pos))
      state.stragglers = (state.stragglers or 0) + 1
      releaseBackup(i)
    elseif b.leaving then
      unitHeadlights(b, night and 1 or 0)
      local gone = bp and dist2d(bp.pos, pp.pos) > BACKUP_LEAVE_HIDE_M or now() - b.leftAt > BACKUP_LEAVE_MAX_S
      if not bp or (gone and hiddenFromPlayer(bp.pos)) then releaseBackup(i) end
    elseif bp then
      unitLights(b, 2)
      unitHeadlights(b, night and 2 or 0)
      local role = S().roleOf(state.squad, b.vehId)
      local cr = state.roles[b.vehId]
      local goal
      if role then
        boxCommand(b, role, state.boxState)
        goal = pp.pos
      elseif state.contained[b.vehId] then
        goal = nil -- pog_chase_blockade drives it into its slot; standing there is not being stuck
      elseif cr then
        driveRole(b, cr, bp, pp, b.tactics, b.callsign, nil, est.pos or est.lastPos)
        goal = roleGoal(cr, pp, est)
      elseif bstate == "pursuit" then
        applyPro(b, b.tactics, b.callsign, nil, bp, pp, false, false)
        goal = pp.pos
      else
        goal = est.pos
        gotoUnit(b, goal, cfg("chase.responseSpeed"))
      end
      local far = goal and dist2d(bp.pos, goal) > STUCK_MIN_DIST_M
      b.slowFor = (far and bp.speed < STUCK_SPEED) and b.slowFor + dt or 0
      if b.slowFor >= STUCK_S then
        log().warn("chase", "backup %s not moving for %.0f s; releasing it", b.callsign, STUCK_S)
        releaseBackup(i)
      end
    end
  end
end

-- Gunfire -------------------------------------------------------------------------------------

-- Every police car on the map, for pog_chase_gunfire: { id, callsign, pos, seesShooter, siren }.
local function policeUnits()
  local list = {}
  local function add(u, callsign, sees, lights)
    local p = u and adapter().exists(u.vehId) and adapter().pose(u.vehId)
    if p and p.valid then
      list[#list + 1] = { id = u.vehId, callsign = callsign, pos = p.pos, seesShooter = sees == true,
        siren = lights == 2 }
    end
  end
  if state.unit then add(state.unit, state.brain.callsign, state.unitSeesPlayer, state.lastLights) end
  for _, b in ipairs(state.backups) do
    if not b.leaving then add(b, b.callsign, b.seen, b.lastLights) end
  end
  return list
end

local function callsignOf(vehId)
  if state.unit and state.unit.vehId == vehId then return state.brain.callsign end
  local b = backupById(vehId)
  return b and b.callsign or nil
end

-- A unit shot out of the pursuit: it pulls over, lights on, and stays until the player cannot see it go;
-- the chase goes on and a replacement comes (the primary's brain gets a new car and a new callsign,
-- a backup slot is refilled by dispatch).
local function disableUnit(vehId)
  local callsign
  if state.unit and state.unit.vehId == vehId then
    callsign = state.brain.callsign
    state.unit, state.lastLights, state.lastHeadlights = nil, nil, nil
    state.brain.callsign = newCallsign()
  else
    for i, b in ipairs(state.backups) do
      if b.vehId == vehId then
        callsign = b.callsign
        table.remove(state.backups, i)
        break
      end
    end
  end
  if not callsign then return end
  drivers().command(vehId, { mode = "stop" })
  drivers().setLights(vehId, 1)
  state.wrecks[#state.wrecks + 1] = { vehId = vehId, since = now(), callsign = callsign }
  say(DISPATCH, "unitReplaced", { unit = callsign }, 3)
  log().info("chase", "%s shot out of the pursuit (%d damage points)", callsign,
    state.gunfire.damage[vehId] or 0)
end

local function updateWrecks(pp)
  for i = #state.wrecks, 1, -1 do
    local w = state.wrecks[i]
    local wp = adapter().exists(w.vehId) and adapter().pose(w.vehId) or nil
    local release = not wp or now() - w.since > WRECK_MAX_S
      or (dist2d(wp.pos, pp.pos) > WRECK_HIDE_M and hiddenFromPlayer(wp.pos))
    if release then
      table.remove(state.wrecks, i)
      if wp then returnToPool(w.vehId) end
      if state.gunfire then G().forgetUnit(state.gunfire, w.vehId) end
    end
  end
end

local function releaseAllWrecks()
  for i = #state.wrecks, 1, -1 do
    local w = table.remove(state.wrecks, i)
    if adapter().exists(w.vehId) then returnToPool(w.vehId) end
  end
end

-- Gunfire nobody saw (heard, 911) starts a silent approach when no stop or chase is running;
-- eyes on the shooter ends it (Greyson's pick, 2026-12-09).
local QUIET_STATES = { patrol = true, clear = true }
local function silentResponse(saw)
  if not state.lightbar then return end
  if saw then
    Lb().setSilent(state.lightbar, false)
  elseif QUIET_STATES[state.brain.state] then
    Lb().setSilent(state.lightbar, true)
    log().info("chase", "silent approach: units respond dark until contact")
  end
end

-- What the police learned from a shot or hit: book it, put the position in the picture, say it.
local function applyGunfire(r, what)
  if not r then return end
  local t = now()
  for _, name in ipairs(r.offenses) do
    H().offense(state.heat, name, t)
  end
  local a = r.alert
  if a then
    -- A heard position is worse than eyes on or a fresh dead reckoning: only fill a gap with it.
    local est = K().estimate(state.track, t)
    if not a.saw and est.status ~= "visual" and est.status ~= "recent" then
      K().report(state.track, { t = t, pos = a.pos, vel = { x = 0, y = 0 }, speed = 0, confidence = a.confidence,
        source = a.source })
    end
    state.pendingAlert = { saw = a.saw, why = what }
    silentResponse(a.saw)
  end
  local pp = state.playerId and adapter().pose(state.playerId)
  local dir = (pp and pp.valid) and R().compass(pp.vel.x, pp.vel.y) or "direction unknown"
  for _, m in ipairs(r.radio) do
    say(m.speaker, m.key, { unit = m.speaker, vehicle = state.vehicleLabel or "the vehicle", dir = dir }, m.priority)
  end
  if r.disabled then disableUnit(r.hitUnit) end
  log().info("chase", "%s: seen by %d unit(s), heard by %d; level %d%s", what, #r.sawBy, #r.heardBy,
    H().level(state.heat), state.heat.violent and ", armed suspect" or "")
  events().emit("chase.gunfire", { what = what, sawBy = r.sawBy, heardBy = r.heardBy, hitUnit = r.hitUnit,
    level = H().level(state.heat), callsign = r.hitUnit and callsignOf(r.hitUnit) or nil })
end

-- Traffic cars near `origin` (not the player, not police) for pog_chase_witness: { id, pos, sees }.
local function civilians(origin, range)
  local list = {}
  local playerId = state.playerId
  for _, id in ipairs(adapter().trafficIds()) do
    if id ~= playerId and not (pool() and pool().isPoolVehicle(id)) then
      local p = adapter().pose(id)
      if p and p.valid and dist2d(p.pos, origin) <= range then
        local eye = { x = p.pos.x, y = p.pos.y, z = p.pos.z + WITNESS_EYE_M }
        local sees = dist2d(p.pos, origin) <= W().DESCRIBE_M and not adapter().castRay(eye, origin)
        list[#list + 1] = { id = id, pos = p.pos, sees = sees }
      end
    end
  end
  return list
end

local function applyReactions(reactions, playerId)
  for _, r in ipairs(reactions) do
    local ok, err = adapter().trafficReact(r.id, r.action, playerId, r.honkS)
    if not ok then
      state.reactFailures = (state.reactFailures or 0) + 1
      if state.reactFailures == 1 then log().warn("chase", "traffic reaction failed: %s", tostring(err)) end
    end
  end
end

local function playerDir()
  local pp = state.playerId and adapter().pose(state.playerId)
  return (pp and pp.valid) and R().compass(pp.vel.x, pp.vel.y) or "direction unknown"
end

-- A 911 call reached dispatch. A described car books the offense and sends units; a vague call is only
-- radio (nobody to look for).
local function applyWitnessCall(call)
  local t = now()
  local key = call.victim and "victimCall" or (call.described and "witnessCall" or "witnessCallVague")
  say(DISPATCH, key, { unit = DISPATCH, vehicle = state.vehicleLabel or "a car", dir = call.dir or "unknown" }, 3)
  log().info("chase", "911 call: %s (%d shot(s), %.0f s after the first)", key, call.shots or 0,
    t - (call.incidentT or t))
  events().emit("chase.witnessCall", { described = call.described, victim = call.victim, pos = call.pos })
  if not call.described then return end
  H().offense(state.heat, call.victim and "shootingAtCivilians" or "shotsFired", t)
  local est = K().estimate(state.track, t)
  if est.status ~= "visual" and est.status ~= "recent" then
    K().report(state.track, { t = t, pos = call.pos, vel = { x = 0, y = 0 }, speed = 0,
      confidence = WITNESS_CONFIDENCE, source = "911 caller" })
  end
  state.pendingAlert = { saw = false, why = "911 call" }
  silentResponse(false)
end

local function gunfireLive()
  return state.levelReady and state.heat ~= nil and cfg("chase.enabled") and cfg("chase.gunfireReactions")
end

local function onShot(shot)
  if not gunfireLive() then return end
  local playerId = adapter().playerVehicleId()
  if not G().counts(shot, playerId) then return end
  state.playerId = state.playerId or playerId
  local rng = state.ctx.rng
  local rand = function() return rng:next() end
  if not state.vehicleLabel then state.vehicleLabel = vehicleLabel(playerId) end
  local r = G().shot(state.gunfire, now(), shot, policeUnits(), { rand = rand })
  applyGunfire(r, "shots fired")
  if cfg("chase.witnesses") and type(shot.origin) == "table" then
    local hear = G().hearRange(shot.weapon)
    local range = math.max(W().REACT_M, W().witnessRange(hear))
    applyReactions(W().shot(state.witness, now(), shot, civilians(shot.origin, range),
      { rand = rand, policePerceived = r ~= nil, hearRange = hear, dir = playerDir() }), playerId)
  end
end

local function onHit(hit)
  if not gunfireLive() or type(hit) ~= "table" or hit.kind ~= "vehicle" then return end
  local playerId = adapter().playerVehicleId()
  if not G().counts(hit, playerId) then return end
  local pp = adapter().pose(playerId)
  local r = G().hit(state.gunfire, now(), hit, policeUnits(), { shooterPos = pp and pp.pos,
    toughness = cfg("chase.unitToughness"), dropOut = cfg("chase.shotUnitsDropOut") })
  if r then
    applyGunfire(r, "shots at police")
    W().policeAware(state.witness)
  elseif cfg("chase.witnesses") and pp then
    local rng = state.ctx.rng
    local victims = civilians(pp.pos, math.huge)
    applyReactions(W().hit(state.witness, now(), hit, victims, { rand = function() return rng:next() end,
      dir = playerDir() }), playerId)
  end
end

-- Police fire ---------------------------------------------------------------------------------

local CONTACT_MODES = { pit = true, boxLead = true }

-- The force ladder, every officer's fire and the pass alongside (pog_chase_gunfight). Runs after the
-- blockade and before the units are driven: a unit it sends alongside joins state.contained, so the normal
-- driving leaves it alone.
local function policeGunfight(dt, pp, up, bstate, seen)
  if not state.gunfight then return end
  local pitOn = state.tactics.pit.startedAt ~= nil
  local list = {}
  local function add(u, callsign, pose, sees, primary)
    local id = u.vehId
    local busy = state.contained[id] ~= nil or S().roleOf(state.squad, id) ~= nil or (primary and pitOn)
    list[#list + 1] = { u = u, callsign = callsign, pose = pose, sees = sees, primary = primary, busy = busy,
      expected = busy or u.applied.box == true or CONTACT_MODES[u.applied.mode] == true }
  end
  if state.unit and up then add(state.unit, state.brain.callsign, up, state.unitSeesPlayer, true) end
  for _, b in ipairs(state.backups) do
    if not b.leaving and b.pose then add(b, b.callsign, b.pose, b.seen, false) end
  end
  -- police cars that are not units any more (leaving, shot-up at the roadside): rounds pass them too
  local others = {}
  for _, b in ipairs(state.backups) do
    if b.leaving then others[#others + 1] = b.vehId end
  end
  for _, w in ipairs(state.wrecks) do others[#others + 1] = w.vehId end
  local rng = state.ctx.rng
  local out = Gf().update(state.gunfight, {
    t = now(), dt = dt, playerId = state.playerId, pp = pp,
    active = bstate == "pursuit" or bstate == "lost" or bstate == "search",
    engaged = bstate == "pursuit" or bstate == "lost" or bstate == "search" or bstate == "stop",
    pursuit = bstate == "pursuit" and seen == true,
    heatLevel = H().level(state.heat), armed = state.heat.violent == true,
    lastThreatT = state.gunfire and state.gunfire.lastThreatT, night = isNight(),
    targetLit = not playerLightsOff(), lead = state.brain.callsign, dispatch = DISPATCH,
    vehicle = state.vehicleLabel, units = list, others = others,
    settings = { shoot = cfg("chase.policeShoot") and cfg("chase.gunfireReactions"),
      mode = cfg("chase.policeFireMode"), accuracy = cfg("chase.policeAccuracy"),
      team = cfg("chase.policeFireTeam"), freeLevel = cfg("chase.weaponsFreeLevel"),
      ramForce = cfg("chase.forceOnRam"), alongside = cfg("chase.alongsideShooter"),
      fireDelay = cfg("chase.openFireDelayS") },
    command = commandUnit, say = say,
    offense = function(name) H().offense(state.heat, name, now()) end,
    rand = function() return rng:next() end,
  })
  state.force = out.force
  state.policeShots = (state.policeShots or 0) + out.fired
  if next(out.contained) then
    local merged = {}
    for id, role in pairs(state.contained) do merged[id] = role end
    for id, role in pairs(out.contained) do merged[id] = role end
    state.contained = merged
  end
end

-- Tick -----------------------------------------------------------------------------------------

-- Routes the suspect could take, refreshed every PREDICT_S: from its real pose while seen in a pursuit,
-- from the police picture otherwise. A search also looks back the way it came.
local function refreshRoutes(pos, vel)
  local t = now()
  if state.routes and t - state.routes.t < PREDICT_S then
    return state.routes
  end
  local r = { t = t, list = {} }
  if pos and vel and state.index and state.index.done then
    local n1, n2 = adapter().closestRoad(pos)
    if n1 then
      local opts = { horizonS = ROUTE_HORIZON_S, yawRate = state.playerYaw and state.playerYaw.rate or 0 }
      -- Off the road: the roads it is heading for across country, so the cutoffs wait where it comes out.
      local off = (Roads().offRoadDistance(state.index, n1, n2, pos) or 0) > g("pog_chase_corridor").OFFROAD_SUSPECT_M
      r.list = off and Pred().exits(state.index, pos, vel, opts) or {}
      if #r.list == 0 then
        for _, route in ipairs(Pred().routes(state.index, pos, vel, n1, n2, opts)) do
          if not route.standing then r.list[#r.list + 1] = route end
        end
      end
      if state.brain.state == "search" then
        local back = { x = -vel.x, y = -vel.y, z = 0 }
        for _, route in ipairs(Pred().routes(state.index, pos, back, n1, n2, { horizonS = ROUTE_HORIZON_S })) do
          if not route.standing then r.list[#r.list + 1] = route end
        end
      end
    end
  end
  state.routes = r
  return r
end

local ROLE_RADIO = { cutoff = "cutoff", post = "posted" }

-- Give every unit its role for this tick (pog_chase_command).
local function updateCommand(pp, up)
  local bstate = state.brain.state
  local est = K().estimate(state.track, now())
  local pos, vel
  if bstate == "pursuit" and state.seen then
    pos, vel = pp.pos, pp.vel
  else
    pos, vel = est.pos or est.lastPos, est.vel or { x = 0, y = 0, z = 0 }
  end
  local units = {}
  local function add(u, pose)
    if u and pose and pos then
      units[#units + 1] = { id = u.vehId, pos = pose.pos, speed = pose.speed, dist = dist2d(pose.pos, pos) }
    end
  end
  add(state.unit, up)
  for _, b in ipairs(state.backups) do
    if not b.leaving then add(b, b.pose) end
  end
  local options, posts = {}, {}
  local cache = state.commandCache
  if CHASE_ACTIVE[bstate] and #units > 1 and cache and state.routes and cache.t == state.routes.t
      and cache.n == #units and now() - state.routes.t < PREDICT_S then
    -- Intercepts are worked out once per route refresh (every PREDICT_S), not every tick: with several
    -- units and routes that is most of the commander's cost.
    options, posts = cache.options, cache.posts
  elseif CHASE_ACTIVE[bstate] and #units > 1 then
    local routes = refreshRoutes(pos, vel).list
    local speed = math.sqrt(vel.x ^ 2 + vel.y ^ 2)
    for _, u in ipairs(units) do
      local o = {}
      for i, route in ipairs(routes) do
        local ic = Pred().intercept(route, speed, u.pos, math.max(u.speed, CUTOFF_SPEED_CAP * 0.8))
        o[i] = ic and { node = ic.node, reachable = ic.reachable, x = ic.x, y = ic.y } or { reachable = false }
      end
      options[u.id] = o
    end
    if bstate == "search" then
      for _, route in ipairs(routes) do
        local pt = Pred().pointAt(route, math.min(POST_DIST_M, route.length))
        if pt.node then posts[#posts + 1] = { node = pt.node, x = pt.x, y = pt.y } end
      end
    end
    state.commandCache = { t = state.routes.t, n = #units, options = options, posts = posts }
  end
  local roles, changed = Cmd().assign(state.command, { t = now(), state = bstate, units = units, options = options,
    posts = posts })
  state.roles = roles
  for _, id in ipairs(changed) do
    local r, name = roles[id], callsignOf(id) or tostring(id)
    log().info("chase", "%s role: %s%s%s", name, r.role, r.node and (" at " .. r.node) or "",
      r.followId and (" behind " .. tostring(callsignOf(r.followId) or r.followId)) or "")
    if ROLE_RADIO[r.role] then say(name, ROLE_RADIO[r.role], { unit = name }, 1) end
  end
end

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

local function maintainUnit(playerPose)
  local t = now()
  if state.pending and t - state.pending.t > PENDING_TIMEOUT_S then
    log().warn("chase", "materialize of slot %s never reported back", tostring(state.pending.slot))
    state.pending = nil
  end
  if state.unit and not adapter().exists(state.unit.vehId) then
    state.unit, state.lastLights = nil, nil
    state.lastHeadlights = nil
  end
  if state.soloSpawn and not state.unit and canSpawn() and t - state.lastSpawnTry >= SPAWN_RETRY_S then
    state.lastSpawnTry = t
    if placeSolo(playerPose, nil, state.soloTiers) then state.soloSpawn = nil end
    return
  end
  if state.held then return end -- cops removed from the test app: none until one is asked for
  if not state.unit and canSpawn() and t - state.lastSpawnTry >= SPAWN_RETRY_S then
    state.lastSpawnTry = t
    local est = K().estimate(state.track, t)
    local last = est.lastPos or est.pos
    -- After a few failures near the last known position (every spot in view, no road), fall back to the player.
    local chasing = state.brain.state ~= "patrol" and state.brain.state ~= "clear" and last ~= nil
    local respawn = chasing and state.spawnFails < RESPAWN_FALLBACK_FAILS
    local tries = (chasing and not respawn) and state.spawnFails - RESPAWN_FALLBACK_FAILS or state.spawnFails
    local grow = 1 + SPAWN_RING_GROWTH * math.min(tries, SPAWN_RING_GROWTH_STEPS)
    local ok, purpose
    if respawn then
      purpose = "respawn"
      ok = spawnNear(last, RESPAWN_MIN_M * grow, RESPAWN_MAX_M * grow, purpose)
    else
      local minR = cfg("chase.spawnMinM")
      purpose = (state.relocating and "relocate") or (state.brain.state ~= "patrol" and "respawn") or "spawn"
      ok = spawnNear(playerPose.pos, minR * grow, math.max(cfg("chase.spawnMaxM"), minR + 30) * grow, purpose)
    end
    if ok then
      state.spawnFails = 0
    else
      state.spawnFails = state.spawnFails + 1
      if state.spawnFails == 1 or state.spawnFails % SPAWN_FAIL_LOG_EVERY == 0 then
        log().warn("chase", "%s failed %d time(s): %s", purpose, state.spawnFails, tostring(state.lastSpawnError))
      end
    end
    state.relocating = nil
  end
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
    local near = state.lastPlayerPos and pp and pp.valid and dist2d(pp.pos, state.lastPlayerPos) <= HANDOFF_M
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
  maintainUnit(pp)
  updateWrecks(pp)
  if state.witness then
    local rng = state.ctx.rng
    for _, call in ipairs(W().update(state.witness, now(), { rand = function() return rng:next() end })) do
      applyWitnessCall(call)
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
      lookBackups(dt, pp)
      driveBackups(dt, pp)
    end
    return
  end
  local t = now()
  local seen, dist = false, nil
  if u then
    local why
    seen, why, dist = P().look(u.eye, dt, up, pp, { ray = ray, night = isNight(),
        targetLightsOff = playerLightsOff() })
    state.lastSightReason = why
  end
  local unitSeen, unitDist = seen, dist
  state.unitSeesPlayer = seen
  mark("look")
  local backupSeen, backupDist = lookBackups(dt, pp)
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
        dist = dist2d(b.pose.pos, pp.pos) }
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
        tostring(callsignOf(e.id)), e.fromMps / 0.44704, (e.fromMps - e.lostMps) / 0.44704,
        tostring(g("pog_chase_arrest").damage(state.arrest, e.id)))
    else
      log().info("chase", "%s drives on after its crash", tostring(callsignOf(e.id)))
    end
  end
  state.custodyId = ableId
  local limit = speedLimitAt(pp.pos)
  updatePlayerYaw(pp)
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
    est = est, radar = u and bstate == "patrol" and P().radar(up, pp, { ray = ray }) or nil, limit = limit,
    heatLevel = H().level(state.heat), verdict = verdict, driverAbort = abort,
    vehicle = state.vehicleLabel, alert = state.pendingAlert, noPlates = seen and noPlates() or nil,
    threat = F().threat(state.gunfire and state.gunfire.lastThreatT, t),
  }
  state.pendingAlert = nil
  if seen and not state.vehicleLabel then
    state.vehicleLabel = vehicleLabel(playerId)
    inp.vehicle = state.vehicleLabel
  end
  mark("picture")
  local out = B().tick(state.brain, inp)
  local from = out.from or bstate -- out.from: forced since the last tick (test buttons, wanted level)
  for _, name in ipairs(out.offenses) do
    H().offense(state.heat, name, t)
  end
  for _, r in ipairs(out.radio) do
    local speaker = r.key == "terminated" and DISPATCH or state.brain.callsign
    say(speaker, r.key, r.fields, r.priority)
    if ACK_KEYS[r.key] then
      say(DISPATCH, "ack", { unit = state.brain.callsign }, math.max(1, r.priority - 1))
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
      log().info("chase", "%s by %s (damage %s)", out.outcome.kind, tostring(callsignOf(state.custodyId)),
        tostring(g("pog_chase_arrest").damage(state.arrest, state.custodyId)))
    end
    finishEpisode(out.outcome)
  end
  if out.state == "pursuit" then
    state.parking = false
  end
  if QUIET_STATES[out.state] and state.lightbar then Lb().setSilent(state.lightbar, false) end
  mark("brain")
  updateBox(dt, pp, (not out.respawn) and up or nil)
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
      command = commandUnit, say = function(key) say(lead, key, { unit = lead }, 2) end,
    })
  end
  if not state.blockade then state.contained = {} end
  mark("blockade")
  policeGunfight(dt, pp, (not out.respawn) and up or nil, out.state, seen)
  mark("fire")
  updateCommand(pp, (not out.respawn) and up or nil)
  mark("command")
  driveBackups(dt, pp)
  mark("backups")
  if out.respawn or not u then
    releaseUnit() -- the replacement is counted when it arrives (no-op while there is no car)
    return
  end
  applyDriver(out.driver, up, pp)
  mark("driver")
  applyLights(out.lights, up)
  applyHeadlights()
  local stuck = watchStuck(dt, up, out.driver, est)
  if stuck then
    log().warn("chase", "%s not moving for %.0f s; treating it as stuck", state.brain.callsign, STUCK_S)
    state.pendingAbort = stuck
  end
  -- In a pursuit, a unit fallen far behind and losing ground goes back to the pool out of view; the next
  -- spawn brings the best car the wanted level allows (pog_chase_straggler).
  if out.state == "pursuit" and g("pog_chase_straggler").update(state.straggle, u.vehId, now(),
      dist2d(up.pos, pp.pos), hiddenFromPlayer(up.pos)) then
    log().info("chase", "%s (%s) %.0f m behind and losing ground; back to the pool", state.brain.callsign,
      tostring(pool() and pool().tierOf(u.vehId)), dist2d(up.pos, pp.pos))
    state.stragglers = (state.stragglers or 0) + 1
    releaseUnit()
    state.lastSpawnTry = -math.huge
    return
  end
  -- A patrol unit left far behind is moved up (out of view) so the world stays alive.
  local farAway = dist2d(up.pos, pp.pos) > cfg("chase.relocateM")
  if (out.state == "patrol" or out.state == "clear") and farAway then
    u.farFor = u.farFor + dt
    if u.farFor >= RELOCATE_AFTER_S and hiddenFromPlayer(up.pos) then
      log().info("chase", "patrol unit %.0f m away; moving it closer", dist2d(up.pos, pp.pos))
      releaseUnit()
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
    log().info("chase", "road index ready: %d nodes, %d roads between them (%d stored on one side only)",
      #state.index.list, state.index.edges, state.index.mirrored or 0)
    state.ctx.scheduler.cancelOwner("chase.index")
  end
end

local function uiState()
  local b = state.brain
  local est = state.track and K().estimate(state.track, now()) or { status = "none" }
  return {
    enabled = cfg("chase.enabled"), state = b and b.state or "off", callsign = b and b.callsign,
    level = state.heat and H().level(state.heat) or 0, points = state.heat and state.heat.points or 0,
    risk = state.heat and math.floor(state.heat.risk * 100 + 0.5) / 100 or 0, seen = state.seen,
    picture = est.status, unit = state.unit ~= nil, backups = #state.backups,
    box = state.boxState, armed = state.heat and state.heat.violent == true or false,
    force = state.force and state.force.name or "holstered",
  }
end

local function pushUi()
  local s = uiState()
  adapter().uiTrigger(M.STATE_EVENT, s)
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
  say(speaker, key, fields, priority or 2)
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
  releaseUnit()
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
  releaseAllBackups()
  releaseAllWrecks()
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
  releaseUnit()
  state.pending, state.held = nil, true
  log().info("chase", "test: all police cars removed")
  return true
end

--- Test (POG Cops app): one car on the road behind the player, chasing at once (wanted, level 3), with no
-- backup for the rest of this chase. `choice`: a pool tier ("patrol" | "fast" | "pursuit") or "model/config"
-- (default patrol). `reset` ends the one-on-one mode.
function M.solo(choice)
  if not M.reset() then return false end
  releaseUnit()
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
  if not CHASE_ACTIVE[state.brain.state] then
    local tier = choice:find("/", 1, true) and nil or choice
    local want = math.max(1, tierMinLevel(tier) or 1, H().level(state.heat))
    M.setStars(want)
  end
  local ok = placeSolo(pp, nil, { choice }, nil, state.unit ~= nil)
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
      local d = dist2d(pose.pos, pp.pos)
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

local TEST_UI_EVENT = "PogCops"
local MPS_TO_MPH = 2.23694

--- Test (POG Cops app): push the chase and every police car to the app as the "PogCops" event.
function M.pushTestUi()
  local data = { running = state.ctx ~= nil and state.levelReady == true, units = {} }
  if state.ctx and state.heat then
    local pp = state.playerId and adapter().pose(state.playerId)
    data.state = state.brain and state.brain.state or "patrol"
    data.level = H().level(state.heat)
    data.solo, data.held = state.solo == true, state.held == true
    data.spawnError = state.lastSpawnError -- why the last "behind me" car could not be placed
    data.silent = state.lightbar ~= nil and state.lightbar.silent or false
    data.settings = { maxBackups = cfg("chase.maxBackups"), pit = cfg("chase.pitEnabled"),
      box = cfg("chase.boxEnabled"), aggression = cfg("chase.pursuitAggression"), press = cfg("chase.pressMode") }
    -- Our own race driver (Fable thread, PR 30): shown in the app only where that setting exists.
    local okRace, race = pcall(cfg, "chase.raceDriver")
    if okRace then data.settings.raceDriver = race end
    local okPit, pitBackup = pcall(cfg, "chase.pitNeedsBackup")
    if okPit then data.settings.pitNeedsBackup = pitBackup end
    local okArmed, armed = pcall(cfg, "chase.armedResponse")
    if okArmed then data.settings.armedResponse = armed end
    -- police gunfire: the ladder, the switches and the officer on foot (test)
    data.settings.shoot = cfg("chase.policeShoot")
    data.settings.alongside = cfg("chase.alongsideShooter")
    data.settings.figures = cfg("chase.officerFigures")
    data.settings.freeLevel = cfg("chase.weaponsFreeLevel")
    data.force = state.force and state.force.name or "holstered"
    data.forceReason = state.force and state.force.reason or nil
    local foot = state.gunfight and Gf().status(state.gunfight).onFoot
    data.onFoot = foot and foot.out[1] and foot.out[1].phase or nil
    local function add(vehId, callsign, lights)
      local up = adapter().exists(vehId) and adapter().pose(vehId)
      local r = state.roles[vehId]
      local slot = pool() and pool().slotOf and pool().slotOf(vehId)
      data.units[#data.units + 1] = { callsign = callsign, role = r and r.role or "-",
        car = slot and (slot.model .. "/" .. slot.config) or nil, tier = slot and slot.tier or nil,
        dist = (up and pp) and math.floor(dist2d(up.pos, pp.pos) + 0.5) or nil,
        mph = up and math.floor(up.speed * MPS_TO_MPH + 0.5) or nil, lights = lights or 0 }
    end
    if state.unit then add(state.unit.vehId, state.brain.callsign, state.lastLights) end
    for _, bk in ipairs(state.backups) do
      if not bk.leaving then add(bk.vehId, bk.callsign, bk.lastLights) end
    end
  end
  -- The pool's cars for the "behind me" picker: one row per car, with its tier and how many are parked.
  local ps = pool() and pool().pogStatus and pool().pogStatus()
  if ps and ps.slots then
    local rows, byCar = {}, {}
    for _, sl in ipairs(ps.slots) do
      if sl.model and sl.config then
        local key = sl.model .. "/" .. sl.config
        local row = byCar[key]
        if not row then
          row = { car = key, tier = sl.tier, parked = 0, total = 0 }
          byCar[key] = row
          rows[#rows + 1] = row
        end
        row.total = row.total + 1
        if sl.state == "parked" then row.parked = row.parked + 1 end
      end
    end
    data.fleet = rows
  end
  local heli = g("pog_police_heli")
  if heli and heli.uiStatus then data.heli = heli.uiStatus() end
  adapter().uiTrigger(TEST_UI_EVENT, data)
  return data
end

-- Subsystem ------------------------------------------------------------------------------------

function M.onExtensionLoaded()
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
  state.ctx = ctx
  if not ctx.config.isDefined("chase.enabled") then
    ctx.config.defineAll(M.SETTINGS)
  end
  resetChase()
  ctx.scheduler.every("chase.tick", TICK_HZ, tick, { owner = OWNER, budgetMs = TICK_BUDGET_MS })
  ctx.scheduler.every("chase.ui", UI_HZ, pushUi, { owner = OWNER })
  ctx.events.on("pool.materialized", onMaterialized, OWNER)
  ctx.events.on("pool.dematerialized", onDematerialized, OWNER)
  ctx.events.on("weapons.shot", onShot, OWNER)
  ctx.events.on("weapons.hit", onHit, OWNER)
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
      local b = backupById(p.vehId)
      local reason = tostring(p.reason)
      if b and reason:sub(1, 5) == "stuck" then
        log().warn("chase", "backup %s stuck; releasing it", b.callsign)
        for i, x in ipairs(state.backups) do
          if x == b then releaseBackup(i) break end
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
  end, OWNER)
  ctx.events.on("config.changed", function(change)
    if change.key == "chase.enabled" and not change.value then
      releaseAllBackups()
      releaseUnit()
      resetChase()
    end
  end, OWNER)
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
  releaseAllBackups()
  releaseAllWrecks()
  releaseUnit()
  M.pogLevelEnd(ctx)
  ctx.scheduler.cancelOwner(OWNER)
  ctx.events.offOwner(OWNER)
  state.ctx = nil
end

function M.pogStatus()
  if not state.ctx then
    return { running = false }
  end
  local b = state.brain
  local hist = {}
  for i = math.max(1, #b.history - 9), #b.history do hist[#hist + 1] = b.history[i] end
  local radioLog = {}
  local chLog = state.channel.log
  for i = math.max(1, #chLog - 9), #chLog do radioLog[#radioLog + 1] = chLog[i] end
  local s = uiState()
  s.running = true
  s.unitVehId = state.unit and state.unit.vehId or nil
  s.driverMode = state.unit and state.unit.applied.mode or nil
  s.pending = state.pending ~= nil
  s.indexNodes = state.index and #state.index.list or 0
  s.indexReady = state.index and state.index.done or false
  s.spawns, s.respawns, s.relocations = state.spawns, state.respawns, state.relocations
  s.stragglers = state.stragglers or 0
  s.lastSpawnError, s.lastAbortReason, s.spawnFails = state.lastSpawnError, state.lastAbortReason, state.spawnFails
  s.speedLimit, s.sightReason = state.limit, state.lastSightReason
  s.offenses = state.heat and H().offenseLabels(state.heat) or {}
  s.history, s.radio = hist, radioLog
  s.radioDropped = state.channel.dropped
  s.scorecards = state.scorecards
  s.tactics = state.tactics and T().status(state.tactics) or nil
  s.squad = state.squad and S().status(state.squad) or nil
  s.silentApproach = state.lightbar ~= nil and state.lightbar.silent or false
  s.solo, s.held = state.solo == true, state.held == true
  s.tickProfile = state.profile and Prof().status(state.profile) or nil
  s.framePerf = state.framePerf
  s.roles = {}
  for _, r in ipairs(state.command and Cmd().status(state.command) or {}) do
    s.roles[#s.roles + 1] = { callsign = callsignOf(r.id), vehId = r.id, role = r.role, node = r.node,
      follows = r.followId and callsignOf(r.followId) or nil }
  end
  s.gunfire = state.gunfire and G().status(state.gunfire) or nil
  s.armedSuspect = state.heat and state.heat.violent == true or false
  s.wrecks = #state.wrecks
  s.policeShots = state.policeShots or 0
  s.witness = state.witness and W().status(state.witness) or nil
  s.trafficReactFailures = state.reactFailures or 0
  -- officer: the lead unit's driver (as before the crews); crew: both seats; force: the ladder and the pass
  s.crew = (state.unit and state.gunfight) and Gf().crewStatus(state.gunfight, state.unit.vehId) or nil
  s.officer = s.crew and s.crew.driver or nil
  s.force = state.gunfight and Gf().status(state.gunfight) or nil
  s.race = (state.racing and Rc()) and Rc().status(state.racing, state.unit) or {}
  s.race.on = cfg("chase.raceDriver") == true
  s.contain = state.blockade and g("pog_chase_blockade").status(state.blockade) or { active = false }
  s.pit = state.pit and g("pog_chase_pit").status(state.pit) or {}
  s.backupUnits = {}
  for _, bu in ipairs(state.backups) do
    local role = state.squad and S().roleOf(state.squad, bu.vehId)
    s.backupUnits[#s.backupUnits + 1] = { vehId = bu.vehId, callsign = bu.callsign, leaving = bu.leaving,
      driverMode = bu.applied.mode, tactic = bu.lastTactic and bu.lastTactic.mode, role = role and role.role }
  end
  s.prediction = state.prediction and {
    interceptNode = state.prediction.intercept and state.prediction.intercept.node,
    interceptReachable = state.prediction.intercept and state.prediction.intercept.reachable or false,
    straightAhead = state.prediction.straight == true } or nil
  return s
end

-- Test hook.
function M._state() return state end

return M
