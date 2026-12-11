-- pog_chase_drive: how one unit drives (glue). Turns the brain's driving request, the unit's tactic
-- (pog_chase_tactics) and its commander role (pog_chase_command) into driver commands: the race driver
-- (pog_chase_racing), the game's AI modes, our follow / PIT / box / park controllers; also the unit's light bar,
-- headlights and the GE-side stuck watchdog.
-- State: pog_chase_ctx.state (pog_chase_main's). Split out of pog_chase_main 2026-12-11, behaviour unchanged.

local M = {}

local GOTO_MIN_INTERVAL_S = 3.0    -- s between route changes (M0: routing must be rate-limited)
local GOTO_REACHED_M = 20          -- m: a search waypoint this close is reached
local SEARCH_WAYPOINT_MIN_M, SEARCH_WAYPOINT_MAX_M = 60, 250
local SEARCH_WAYPOINT_MAX_S = 40   -- s: pick a new waypoint after this long anyway
local GAP_RESEND_M = 2.0           -- m: trail follow gap change worth a new command
local GAP_RESEND_S = 1.0
M.STUCK_SPEED = 1.0            -- m/s
M.STUCK_S = 8.0                -- s below STUCK_SPEED while it should be driving
M.STUCK_MIN_DIST_M = 25        -- m: not stuck if the goal is this close
local PREDICT_HORIZON_S = 8        -- s of suspect travel predicted
local UNIT_ROAD_LOOKUP_S = 0.5     -- s between closest-road lookups at the unit
local PIT_STRAIGHT_M = 80          -- m of road ahead of the suspect that must be straight for a PIT ...
local PIT_MAX_CURVATURE = 1 / 150  -- 1/m: ... gentler than a 150 m radius
local YAW_MIN_DT = 0.05            -- s: shorter steps give no usable yaw rate
M.CUTOFF_SPEED_CAP = 32        -- m/s (~72 mph): cutoffs drive fast but in lane, not flat out through town
local CUTOFF_AGGRESSION = 0.7
-- A fresh car placed ahead of the suspect on his road (pog_chase_fleet.placeAhead) leads: it drives on ahead in its
-- lane, a little slower than him, until he catches it. His 2026-12-11 evening run: one given a cutoff stopped in his
-- lane round a bend and he hit it at 80 mph.
local LEAD_MAX_S = 30              -- s a fresh car leads at most
local LEAD_RELEASE_M = 30          -- m: once he is this close behind it (or past it), it chases as usual
local LEAD_GOAL_M = 150            -- m along his predicted road beyond the car that it drives to
local LEAD_MIN_ROAD_M = 60         -- m of his predicted road needed beyond the car, else it chases as usual
local LEAD_SPEED_FRACTION = 0.8    -- of his speed: he closes in, gently
local LEAD_MIN_SPEED = 8           -- m/s
local LEAD_SUSPECT_MIN_SPEED = 5   -- m/s: a slower suspect is pulled over or boxed the usual way
local LEAD_PATH_S = 0.5            -- s between his predicted road refreshes for a leading car
local SECONDARY_AGGRESSION = 0.6   -- followers drive calmer than the lead unit
local SECONDARY_TRAIL_GAP = 30     -- m: a follower behind an off-road suspect keeps this far back on its tracks
local BOX_SIDE_ALONG = 4.5         -- m: side unit's front bumper ahead of the suspect's rear bumper
local BOX_REAR_GAP = 5.0           -- m behind the suspect in the box
local PARK_SPEED = 1.5             -- m/s: a suspect slower than this is pulled over ...
local PARK_RESUME_SPEED = 4.0      -- m/s: ... until it is faster than this again
local PARK_RANGE_M = 60            -- m: the unit pulls in behind when this close
local PARK_GAP_M = 7.0             -- m behind the stopped car
local PARK_OFFSET_M = 1.0          -- m to the left of its centre line (officer safety, US practice)

local function g(name) return rawget(_G, name) end
local function C() return g("pog_chase_ctx") end
local function adapter() return g("pog_adapter") end
local function pool() return g("pog_police_pool") end
local function log() return g("pog_core_log") end
local function K() return g("pog_chase_knowledge") end
local function H() return g("pog_chase_heat") end
local function Roads() return g("pog_chase_roads") end
local function Pred() return g("pog_chase_predict") end
local function T() return g("pog_chase_tactics") end
local function S() return g("pog_chase_squad") end
local function Lb() return g("pog_chase_lightbar") end
local function Rc() return g("pog_chase_racing") end
local function drivers() return g("pog_police_drivers") end

local function cfg(key) return C().cfg(key) end
local function now() return C().now() end
local function dist2d(...) return C().dist2d(...) end
local function say(...) return C().say(...) end
local function commandUnit(...) return C().commandUnit(...) end
local function nodeNear(...) return C().nodeNear(...) end
local function nodePos(...) return C().nodePos(...) end
local function isNight(...) return C().isNight(...) end

function M.command(cmd)
  local state = C().state
  return commandUnit(state.unit, cmd)
end

-- Search: roam waypoints around the last sighting.
function M.searchGoal(center, unitPos)
  local state = C().state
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
function M.gotoUnit(u, pos, speedCap, node, aggression)
  local state = C().state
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

function M.driveGoto(pos, speedCap)
  local state = C().state
  M.gotoUnit(state.unit, pos, speedCap)
end

-- How far the unit is outside the closest road (m, nil if unknown), refreshed every UNIT_ROAD_LOOKUP_S.
function M.unitRoadDist(u, pos)
  local state = C().state
  local t, c = now(), u.road
  if not c or t - c.t >= UNIT_ROAD_LOOKUP_S then
    local n1, n2 = adapter().closestRoad(pos)
    c = { t = t, dist = n1 and Roads().offRoadDistance(state.index, n1, n2, pos) or nil }
    u.road = c
  end
  return c.dist
end

-- Suspect yaw rate (rad/s) from its heading between ticks.
function M.updatePlayerYaw(pp)
  local state = C().state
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
function M.predictAhead(pp, up)
  local state = C().state
  local t, pr = now(), state.prediction
  if pr and t - pr.t < C().PREDICT_S then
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

function M.tacticInputs(u, tac, up, pp, pitAllowed)
  local state = C().state
  local pr = M.predictAhead(pp, up)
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
    suspectRoadDist = state.playerRoad and state.playerRoad.dist, unitRoadDist = M.unitRoadDist(u, up.pos),
    intercept = intercept, along = along, lateral = lateral,
    relHeading = T().headingDiff(up.dir, pp.dir), straightAhead = pr.straight == true,
    heatLevel = H().level(state.heat), pursuitAge = state.pursuitSince and now() - state.pursuitSince or 0,
    pitEnabled = pit.allowed == true, pitSide = pit.side, pitMaxSpeed = pit.maxSpeed, pitWhy = pit.why,
    pitPhase = fresh and tel.pitPhase or nil, pitResult = fresh and tel.pitResult or nil,
    controllerFailed = abort ~= nil,
  }
end

function M.trailCommand(u, gap)
  local state = C().state
  local stale = u.applied.mode ~= "follow" or u.applied.offset ~= nil
    or (gap and math.abs(gap - (u.applied.gap or 0)) > GAP_RESEND_M and now() - u.applied.t >= GAP_RESEND_S)
  if stale then commandUnit(u, { mode = "follow", targetId = state.playerId, gap = gap }) end
end

function M.aiFollowCommand(u)
  local state = C().state
  if u.applied.mode ~= "aiFollow" then
    local cap = cfg("chase.pursuitSpeedCap")
    commandUnit(u, { mode = "aiFollow", targetId = state.playerId, speedCap = cap > 0 and cap or nil,
      aggression = cfg("chase.pursuitAggression") })
  end
end

-- Radio lines for tactic changes worth hearing.
function M.tacticRadio(unitName, dec)
  local state = C().state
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
function M.raceDrive(u, up, pp, lead, intercept, blind)
  local state = C().state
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
    path = not blind and M.predictAhead(pp, up).path or nil, police = police, lead = lead, intercept = intercept,
    blind = blind,
    standOff = H().standsOff(state.heat, cfg("chase.armedResponse")),
    aggression = cfg("chase.pursuitAggression"), wallCheck = cfg("chase.raceWallCheck"),
    groundCheck = cfg("chase.raceGroundCheck"), rubberBand = cfg("chase.rubberBand") / 100,
    command = commandUnit,
  })
end

-- Pro pursuit: pog_chase_tactics picks intercept / follow / trail / pit; this turns it into driver commands.
-- Lead unit close behind the suspect: vanilla chase mode presses it (follow mode only matches its speed).
function M.chaseCommand(u)
  local state = C().state
  if u.applied.mode ~= "aiChase" then
    commandUnit(u, { mode = "aiChase", targetId = state.playerId, aggression = cfg("chase.pursuitAggression") })
  end
end

-- The PIT contact log (pog_chase_pit.contactTrack): fed while this unit's PIT runs and for a while after.
function M.trackPitContact(u, tac, up, pp)
  local state, Pit = C().state, g("pog_chase_pit")
  local cs = state.pitContact
  local active = tac.pit.startedAt ~= nil
  if not cs then
    if not active then return end
    cs = Pit.contactNew()
    state.pitContact = cs
  end
  if not (active or (cs.rec and cs.unit == u.vehId)) then return end
  if active and not cs.rec then cs.unit = u.vehId end
  if cs.unit ~= u.vehId then return end
  local dims = pool() and pool().dimsOf and pool().dimsOf(u.vehId)
  local front = dims and dims.front or Pit.DEFAULT_SIZE.length / 2
  local box = adapter().liveBox(state.playerId)
  local rec = Pit.contactTrack(cs, {
    t = now(), active = active,
    unitNose = { x = up.pos.x + up.dir.x * front, y = up.pos.y + up.dir.y * front }, unitDir = up.dir,
    unitVel = up.vel,
    suspect = { center = box and box.center or pp.pos, dir = pp.dir, vel = pp.vel, length = box and box.length,
      width = box and box.width },
    suspectYawRate = state.playerYaw and state.playerYaw.rate or 0,
  })
  if rec then log().info("chase", "%s", Pit.contactLine(rec)) end
end

function M.applyPro(u, tac, callsign, gap, up, pp, pitAllowed, press)
  local state = C().state
  if M.leadDrive(u, up, pp) then return end
  local dec = T().decide(tac, M.tacticInputs(u, tac, up, pp, pitAllowed))
  if dec.changed then
    log().info("chase", "%s tactic: %s (%s)", callsign, dec.mode, tostring(dec.reason))
    M.tacticRadio(callsign, dec)
  end
  u.lastTactic = dec
  if dec.pitEnded then -- for reading a run afterwards: how it ended, the speeds, where the unit was
    log().info("chase", "%s %s", callsign, g("pog_chase_pit").report(dec.pitEnded, up.speed,
      math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2), (drivers().telemetry(u.vehId))))
  end
  M.trackPitContact(u, tac, up, pp)
  if dec.pitEnded == "spun" then -- the others box it in while it is still sliding (pog_chase_blockade)
    state.spunUntil = now() + g("pog_chase_pit").SPUN_PIN_S
  end
  if dec.mode ~= "pit" and M.raceDrive(u, up, pp, press, dec.mode == "intercept") then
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
    M.trailCommand(u, gap)
  elseif dec.mode == "pit" then
    if u.applied.mode ~= "pit" or u.applied.side ~= dec.side then
      commandUnit(u, { mode = "pit", targetId = state.playerId, side = dec.side })
    end
  elseif press and cfg("chase.pressMode") == "chase"
    and not H().standsOff(state.heat, cfg("chase.armedResponse")) then
    M.chaseCommand(u) -- not while standing off from a shooter: the game's chase mode drives into it
  else
    M.aiFollowCommand(u)
  end
end

-- Rolling box slot for a unit: lead (in front, squeezing once formed), side, rear.
function M.boxCommand(u, role, phase)
  local state = C().state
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
function M.parkCommand(u)
  local state = C().state
  local a = u.applied
  if a.mode ~= "follow" or a.offset ~= PARK_OFFSET_M then
    commandUnit(u, { mode = "follow", targetId = state.playerId, gap = PARK_GAP_M, offset = PARK_OFFSET_M })
  end
end

-- Is the suspect stopped close to the unit (pull in behind it)? Hysteresis on its speed.
function M.updateParking(pp, up)
  local state = C().state
  local v = math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2)
  local near = dist2d(up.pos, pp.pos) < PARK_RANGE_M
  state.parking = near and v < (state.parking and PARK_RESUME_SPEED or PARK_SPEED)
  return state.parking
end

--- A fresh car placed ahead of the suspect (u.lead, set by pog_chase_fleet): while he has not caught it, drive on
-- ahead along his predicted road at LEAD_SPEED_FRACTION of his speed, whatever its role, so it never stops or turns
-- round in his road. Returns true while it leads; false (and u.lead cleared) once he is close, past it, slow, off
-- its road, or after LEAD_MAX_S.
function M.leadDrive(u, up, pp)
  local lead = u.lead
  if not lead then return false end
  local state = C().state
  local t = now()
  local sx, sy = pp.vel.x or 0, pp.vel.y or 0
  local speed = math.sqrt(sx * sx + sy * sy)
  local why
  if state.brain.state ~= "pursuit" then
    why = "no pursuit"
  elseif t - lead.since > LEAD_MAX_S then
    why = "time"
  elseif speed < LEAD_SUSPECT_MIN_SPEED then
    why = "suspect slow"
  elseif ((up.pos.x - pp.pos.x) * sx + (up.pos.y - pp.pos.y) * sy) / speed < LEAD_RELEASE_M then
    why = "suspect caught up"
  end
  local road = state.playerRoad
  if not why and not (lead.path and t - lead.pathT < LEAD_PATH_S) then
    if road and road.n1 and state.index and state.index.done then
      local horizon = (dist2d(up.pos, pp.pos) + LEAD_GOAL_M) / speed + 2
      lead.path = Pred().path(state.index, pp.pos, pp.vel, road.n1, road.n2,
        { horizonS = horizon, yawRate = state.playerYaw and state.playerYaw.rate or 0 })
      lead.pathT = t
    else
      lead.path = nil
    end
  end
  local path = not why and lead.path
  local along
  if path and path.points and #path.points > 1 then
    local best = math.huge
    for _, q in ipairs(path.points) do
      local d2 = (q.x - up.pos.x) ^ 2 + (q.y - up.pos.y) ^ 2
      if d2 < best then best, along = d2, q.d end
    end
  end
  if not why and not (along and path.length >= along + LEAD_MIN_ROAD_M) then
    why = "not on his road ahead"
  end
  if why then
    u.lead = nil
    log().info("chase", "unit %d: fresh car stops leading (%s)", u.vehId, why)
    return false
  end
  local goal = Pred().pointAt(path, math.min(path.length, along + LEAD_GOAL_M))
  M.gotoUnit(u, goal, math.max(LEAD_MIN_SPEED, speed * LEAD_SPEED_FRACTION), goal.node)
  return true
end

-- Drive one unit by its commander role (pog_chase_command). searchPos: where a searching unit roams.
function M.driveRole(u, r, up, pp, tac, callsign, gap, searchPos)
  local state = C().state
  if M.leadDrive(u, up, pp) then return end
  local role = r.role
  if role == "primary" then
    M.applyPro(u, tac, callsign, gap, up, pp, state.boxState == nil, true)
  elseif role == "secondary" then
    local leader = (r.followId and adapter().exists(r.followId)) and r.followId or state.playerId
    if M.raceDrive(u, up, pp, false, false) then
      return
    elseif (state.playerRoad and state.playerRoad.dist or 0) > T().DEFAULTS.offroadEnterM then
      M.trailCommand(u, SECONDARY_TRAIL_GAP)
    elseif u.applied.mode ~= "aiFollow" or u.applied.targetId ~= leader then
      commandUnit(u, { mode = "aiFollow", targetId = leader, aggression = SECONDARY_AGGRESSION })
    end
  elseif role == "cutoff" or role == "post" then
    local cutoff = role == "cutoff"
    M.gotoUnit(u, nodePos(r.node), cutoff and M.CUTOFF_SPEED_CAP or cfg("chase.responseSpeed"), r.node,
      cutoff and CUTOFF_AGGRESSION or nil)
  elseif role == "search" then
    M.gotoUnit(u, searchPos, cfg("chase.searchSpeed"))
  else -- respond
    M.gotoUnit(u, searchPos, cfg("chase.responseSpeed"))
  end
end

-- Where a unit with this role is heading (stuck watchdog goal).
function M.roleGoal(r, pp, est)
  if r and (r.role == "cutoff" or r.role == "post") then return nodePos(r.node) end
  if r and (r.role == "respond" or r.role == "search") then return est and (est.pos or est.lastPos) end
  return pp and pp.pos
end

function M.applyDriver(d, unitPose, playerPose)
  local state = C().state
  local u = state.unit
  local mode = d and d.mode or "hold"
  if mode == "patrol" then
    if u.applied.mode ~= "aiTraffic" then M.command({ mode = "aiTraffic" }) end
  elseif mode == "pursue" then
    local role = S().roleOf(state.squad, u.vehId)
    if role then
      M.boxCommand(u, role, state.boxState)
    elseif state.contained[u.vehId] then -- luacheck: ignore 542
      -- in its slot around a slow or stopped car: pog_chase_blockade drives it
    elseif M.updateParking(playerPose, unitPose) then
      M.parkCommand(u)
    elseif state.brain.state ~= "pursuit" then
      M.aiFollowCommand(u) -- a traffic stop is a plain follow: no intercepts, no PIT
    elseif state.roles[u.vehId] then
      M.driveRole(u, state.roles[u.vehId], unitPose, playerPose, state.tactics, state.brain.callsign, d.gap, d.pos)
    else
      M.applyPro(u, state.tactics, state.brain.callsign, d.gap, unitPose, playerPose, state.boxState == nil, true)
    end
  elseif mode == "goto" then
    local r = state.roles[u.vehId]
    if r and (r.role == "cutoff" or r.role == "post") then
      M.driveRole(u, r, unitPose, playerPose, state.tactics, state.brain.callsign, nil, d.pos)
    elseif state.brain.state == "lost" and state.racing and state.racing.seenOffRoad
        and M.raceDrive(u, unitPose, playerPose, false, false, true) then -- luacheck: ignore 542
      -- Off the road and out of sight (in-game run 2026-12-11: the cop drove to the nearest road and gave up):
      -- on along the suspect's tracks to where it was last seen, and the way it was going.
    elseif state.brain.state == "search" and d.pos then
      M.driveGoto(M.searchGoal(d.pos, unitPose.pos), cfg("chase.searchSpeed"))
    else
      M.driveGoto(d.pos, cfg("chase.responseSpeed"))
    end
  elseif u.applied.mode ~= "stop" then
    M.command({ mode = "stop" })
  end
end

local HIGH_BEAM_STATES = { stop = true, pursuit = true, lost = true, search = true }

function M.applyHeadlights()
  local state = C().state
  local want = 0
  if isNight() then
    want = HIGH_BEAM_STATES[state.brain.state] and 2 or 1
  end
  if want ~= state.lastHeadlights and drivers().setHeadlights(state.unit.vehId, want) then
    state.lastHeadlights = want
  end
end

-- What the light bar of `vehId` may show now: reaction delay and silent approach (pog_chase_lightbar).
function M.gateLights(vehId, n, sees, pos, fresh)
  local state = C().state
  if not state.lightbar then return n end
  if fresh then Lb().forget(state.lightbar, vehId) end -- a car new to this job starts dark
  local est = K().estimate(state.track, now())
  local at = est.pos or est.lastPos
  local d = (pos and at) and dist2d(pos, at) or nil
  local rng = state.ctx.rng
  return Lb().lights(state.lightbar, vehId, now(), n, { sees = sees, dist = d,
    rand = function() return rng:next() end })
end

function M.applyLights(n, up)
  local state = C().state
  n = M.gateLights(state.unit.vehId, n, state.unitSeesPlayer, up and up.pos, state.lastLights == nil)
  if n ~= state.lastLights and drivers().setLights(state.unit.vehId, n) then
    -- Logged: the first M2 run showed no lights on the car although stops and pursuits happened.
    log().info("chase", "%s light bar %d", state.brain.callsign, n)
    state.lastLights = n
  end
end

-- GE-side stuck watchdog: vanilla AI modes have no abort of their own.
function M.watchStuck(dt, unitPose, d, est)
  local state = C().state
  local u = state.unit
  local driving = d and (d.mode == "pursue" or d.mode == "goto") and state.brain.state ~= "stop"
  local goal = d and (d.mode == "goto" and (state.searchWp and state.brain.state == "search"
    and state.searchWp.pos or d.pos) or (est and est.pos))
  local r = state.roles[u.vehId]
  if r and (r.role == "cutoff" or r.role == "post") then
    goal = nodePos(r.node) -- waiting at its node is not being stuck
  end
  local far = goal and dist2d(unitPose.pos, goal) > M.STUCK_MIN_DIST_M
  if state.contained[u.vehId] then
    far = false -- standing in its slot around a stopped car (cover is further away than the limit) is the job
  end
  if driving and far and unitPose.speed < M.STUCK_SPEED then
    u.slowFor = u.slowFor + dt
  else
    u.slowFor = 0
  end
  if u.slowFor >= M.STUCK_S then
    u.slowFor = 0
    return "stuck"
  end
  return nil
end

function M.unitLights(b, n)
  n = M.gateLights(b.vehId, n, b.seen, b.pose and b.pose.pos, b.lastLights == nil)
  if n ~= b.lastLights and drivers().setLights(b.vehId, n) then b.lastLights = n end
end

function M.unitHeadlights(b, n)
  if n ~= b.lastHeadlights and drivers().setHeadlights(b.vehId, n) then b.lastHeadlights = n end
end

return M
