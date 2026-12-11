-- pog_chase_racing: keeps racing units fed. Engine glue between the chase and the race driver.
--
-- A unit in driver mode "race" drives a corridor on its own racing line (pog_lib/race_driver, in the
-- car). This module builds that corridor about twice a second per unit (pog_chase_corridor), adds the
-- cars on its road and sends both (pog_police_drivers.setCorridor). It also keeps what corridors need
-- between calls: the suspect's tracks, walls found inside road widths, the cars around the chase.
--
-- When there is no corridor (the way starts behind the unit, no road near it, no tracks, the driver
-- gave up), drive() returns false for a few seconds and the chase drives the unit with the game's AI,
-- which can turn a car round in the road; then it is tried again.
--
--   local rs = pog_chase_racing.new()                      -- per level
--   pog_chase_racing.recordTrail(rs, pos, speed)           -- every tick the suspect is seen in a chase
--   if not pog_chase_racing.drive(rs, unit, unitPose, suspectPose, env) then ... game AI ... end
--
-- Engine calls (through pog_adapter): closestRoad [verified], pose [verified], trafficIds [verified],
-- castRay [verified, 7 us per ray]. Everything here is unit-tested only; no in-game run yet.

local M = {}

M.dependencies = { "pog_adapter", "pog_core_log", "pog_chase_corridor", "pog_chase_roads", "pog_police_drivers" }

M.FEED_S = 0.5              -- s between corridors for a racing unit
M.GOAL_ARRIVED_M = 25.0     -- m: a unit driving to a road node this close to it has arrived
M.BUILDS_PER_TICK = 2       -- corridors built per chase tick at most; a racing unit over it keeps its corridor a
                            -- tick longer (his log 2026-12-11: five units re-planned in one tick, 10.4 ms)
M.ROAD_LOOKUP_S = 0.1       -- s between lookups of the suspect's road in a pursuit (pog_chase_main; 0.5 s before:
                            -- that long a suspect that had turned off still counted as on the road)
M.RETRY_S = 3.0             -- s with the game's AI after no corridor could be built
M.SKIP_S = 1.0              -- s before the next try when the intercept logic keeps the unit for now
M.PACE_S = 3.0              -- s between two looks at whether a unit is dropping back ...
M.PACE_MIN_GAP_M = 40.0     -- ... m behind the suspect from which it is worth a log line ...
M.PACE_GROW_M = 15.0        -- ... when it lost this much in that time
M.BACKOFF_S = 8.0           -- s with the game's AI after the race driver gave up
M.U_TURN_MAX_S = 12.0       -- s a U-turn in the road (pog_chase_corridor.uTurn) is kept at most ...
M.U_TURN_DONE_COS = 0.7     -- ... or until the unit points within 45 degrees of the way back
M.CATCH_UP_ON_M = 80.0      -- m behind the suspect from which a unit drives in catch-up mode (all of its grip) ...
M.CATCH_UP_OFF_M = 50.0     -- ... until it is this close again
M.K_TURN_MAX_S = 35.0       -- s a three-point turn (pog_lib/kturn on the car) is given at most
M.K_TURN_SETTLE_S = 0.5     -- s before the car's report about the turn counts (telemetry from before the command)
M.TURN_WAIT_MAX_S = 10.0    -- s a unit holds in its lane for traffic before turning round anyway
M.TURN_WAIT_CHECK_S = 0.5   -- s between two looks for traffic while it holds
M.BACK_M = 8.0              -- m of corridor behind the unit
M.LEAD_GAP_M = 4.5          -- m the lead unit keeps behind the suspect (plus the driver's headway by speed):
                            -- about 15 ft, close enough to PIT from, with room to react to a brake check
M.SUPPORT_GAP_M = 25.0      -- m for every other unit
-- Only under the "cautious" armed response (chase.armedResponse; the default keeps the gaps above):
M.ARMED_LEAD_GAP_M = 30.0   -- m the lead keeps from a suspect who has been shooting (officers do not shoot from
M.ARMED_SUPPORT_GAP_M = 45.0 -- a moving car, so they stay out of easy pistol range until it stops), and the rest
M.MAX_CHASE_M = 700         -- m of road to the suspect beyond which the intercept logic keeps a unit
M.HORIZON_MIN_M, M.HORIZON_MAX_M = 120, 400
M.HORIZON_DECEL = 8.0       -- m/s^2: the corridor reaches past the distance to stop at this, ...
M.HORIZON_MARGIN = 1.2      -- ... times this, ...
M.HORIZON_EXTRA_M = 80      -- ... plus this
M.CARS_S = 0.25             -- s the list of cars around the chase is reused
M.CARS_RANGE_M = 450        -- m from the suspect within which cars are listed
M.TRAIL_SPACING_M = 6.0     -- m between crumbs of the suspect's tracks
M.CLEAR_HEIGHT_M = 0.5      -- m above the ground for the ray that checks the way across to the tracks
M.TRAIL_MAX = 120           -- crumbs kept (720 m)
M.WALL_HEADING_BINS = 8     -- a node's walls are remembered per direction of travel, in 1/8 turns
M.GROUND_RAYS_PER_BUILD = 60 -- downward rays one corridor over the suspect's tracks may cast (7 us each); ground
                            -- already sampled is remembered per 1 m cell, so most corridors cast few or none
M.GROUND_ABOVE_M = 3.0      -- m above the height it starts from that a ground ray starts ...
M.GROUND_DEPTH_M = 10.0     -- ... and how far down it looks (no ground within it: a drop)
M.GROUND_CELLS_MAX = 20000  -- 1 m cells of ground remembered before the memory starts over
M.GROUND_LOG_S = 10.0       -- s between two "steep ground" lines for one unit

local RB = require("pog_lib/rubber_band")

local function g(name) return rawget(_G, name) end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function Cor() return g("pog_chase_corridor") end
local function Roads() return g("pog_chase_roads") end
local function drivers() return g("pog_police_drivers") end
local function pool() return g("pog_police_pool") end

local function dist2d(a, b)
  return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end

--- State for one level: { trail, walls, wallsProbed, cars, ground (cell -> height or false), groundCells,
-- groundRays }.
function M.new()
  return { trail = {}, walls = {}, wallsProbed = 0, cars = nil, ground = {}, groundCells = 0, groundRays = 0 }
end

--- A new chase: the last suspect's tracks are no use (walls stay: the world has not changed).
function M.newChase(rs)
  rs.trail, rs.cars = {}, nil
end

--- The suspect's tracks: one crumb every TRAIL_SPACING_M, with the speed it drove there. Call it only
-- while a unit sees the suspect: police know its tracks only where they watched it drive.
function M.recordTrail(rs, pos, speed)
  local trail = rs.trail
  local last = trail[#trail]
  if last and dist2d(last, pos) < M.TRAIL_SPACING_M then
    return false
  end
  trail[#trail + 1] = { x = pos.x, y = pos.y, z = pos.z, v = speed }
  if #trail > M.TRAIL_MAX then table.remove(trail, 1) end
  return true
end

-- Walls inside a road node's width: probed once per direction of travel, then remembered.
local function wallRoom(rs, node, tx, ty)
  local bins = M.WALL_HEADING_BINS
  local bin = math.floor(math.atan2(ty, tx) / (2 * math.pi) * bins + 0.5) % bins
  local key = node.name .. "#" .. bin
  local w = rs.walls[key]
  if not w then
    local l, r = Cor().probeRoom(adapter().castRay, node, tx, ty)
    w = { l, r }
    rs.walls[key] = w
    rs.wallsProbed = rs.wallsProbed + 1
  end
  return w[1], w[2]
end

-- The ground height at (x, y) for pog_chase_corridor.groundRoom: remembered per 1 m cell, at most `budget.left`
-- new rays (nil once they are spent: not sampled). False where a ray found no ground.
local function groundAt(rs, budget, x, y, z)
  local key = math.floor(x) * 131072 + math.floor(y) -- exact in a double for any map (|y| < 65536 m)
  local h = rs.ground[key]
  if h ~= nil then return h end
  if budget.left <= 0 then return nil end
  budget.left = budget.left - 1
  rs.groundRays = rs.groundRays + 1
  h = adapter().groundZ({ x = x, y = y, z = z or 0 }, M.GROUND_ABOVE_M, M.GROUND_DEPTH_M) or false
  if rs.groundCells >= M.GROUND_CELLS_MAX then
    rs.ground, rs.groundCells = {}, 0
  end
  rs.ground[key] = h
  rs.groundCells = rs.groundCells + 1
  return h
end

-- Ditches, drops and steep banks beside the suspect's tracks narrow the room the race driver may use there.
local function checkGround(rs, u, r, flat, reach, t)
  local budget = { left = M.GROUND_RAYS_PER_BUILD }
  local narrowed = Cor().groundRoom(flat, function(x, y, z) return groundAt(rs, budget, x, y, z) end, reach)
  if narrowed > 0 and t - (r.groundLoggedAt or -math.huge) >= M.GROUND_LOG_S then
    r.groundLoggedAt = t
    log().info("chase", "unit %d: steep ground beside the suspect's tracks at %d points ahead (ditch, drop or"
      .. " bank); it keeps off it", u.vehId, narrowed)
  end
end

-- Every car near the chase that a racing unit may meet: police units and wrecks (env.police), traffic.
-- Shared by all racing units for CARS_S. Entries: { id, x, y, vx, vy, hx, hy (heading), length, width }.
local function carsAround(rs, pp, env)
  local cache = rs.cars
  if cache and env.t - cache.t < M.CARS_S then
    return cache.list
  end
  local a, list, seen = adapter(), {}, {}
  local p = pool()
  local function add(id, dims)
    if seen[id] or id == env.playerId then return end
    seen[id] = true
    local pose = a.pose(id)
    if pose and pose.valid and dist2d(pose.pos, pp.pos) <= M.CARS_RANGE_M then
      list[#list + 1] = { id = id, x = pose.pos.x, y = pose.pos.y, vx = pose.vel.x, vy = pose.vel.y,
        hx = pose.dir and pose.dir.x, hy = pose.dir and pose.dir.y,
        length = dims and dims.length, width = dims and dims.width }
    end
  end
  for _, id in ipairs(env.police or {}) do
    add(id, p and p.dimsOf and p.dimsOf(id) or nil)
  end
  for _, id in ipairs(a.trafficIds()) do
    if not (p and p.isPoolVehicle(id)) then add(id) end
  end
  rs.cars = { t = env.t, list = list }
  return list
end

-- `detail` (optional) = function() -> text for the log line: where the cars were (built only when logged).
local function off(u, t, seconds, reason, detail)
  local r = u.race
  r.offUntil, r.reason, r.kind, r.fallback = t + seconds, reason, nil, nil
  if r.logged ~= reason then
    r.logged = reason
    log().info("chase", "unit %d: no race corridor (%s%s); the game's AI drives", u.vehId, tostring(reason),
      detail and ("; " .. detail()) or "")
  end
  return false, reason
end

-- May one more corridor be built this tick? A unit that has a corridor waits when the tick's budget is spent.
local function mayBuild(rs, t, racing)
  if rs.buildT ~= t then rs.buildT, rs.builds = t, 0 end
  if racing and rs.builds >= M.BUILDS_PER_TICK then return false end
  rs.builds = rs.builds + 1
  return true
end

-- For the log: how far the suspect and its tracks are from a unit, and the road stretches both are on.
local function whereabouts(rs, up, pp, n1, n2, road)
  local nearest = math.huge
  for i = #rs.trail, 1, -1 do
    nearest = math.min(nearest, dist2d(rs.trail[i], up.pos))
  end
  return string.format("suspect %.0f m away, unit on %s-%s, suspect on %s-%s, tracks %s", dist2d(up.pos, pp.pos),
    tostring(n1), tostring(n2), tostring(road and road.n1), tostring(road and road.n2),
    nearest < math.huge and string.format("%.0f m away", nearest) or "none")
end

-- Still turning round in the road: the U-turn corridor stays (a new plan halfway round would be another U-turn
-- from where the unit is, across the road again).
local function turning(r, up, t)
  return r.kind == "uTurn" and t < (r.turnUntil or -math.huge)
    and up.dir.x * r.back.x + up.dir.y * r.back.y < M.U_TURN_DONE_COS
end

local function noteUTurn(u, r, t, meta)
  r.back, r.turnUntil = meta.back, t + M.U_TURN_MAX_S
  log().info("chase", "unit %d: turning round in the road (%.1f m circle)", u.vehId, meta.radius or 0)
end

-- Look both ways before turning round. A unit that turns round pulls across the road; in Greyson's run of
-- 2026-12-11 teammates at 30-36 m/s hit units doing that three times (tape 384, 547, 674). While a moving car
-- will be within TURN_CLEAR_M of it in under TURN_CLEAR_S, the unit stops in its lane and waits, at most
-- TURN_WAIT_MAX_S. Returns true while it holds (the caller keeps it stopped), false when it may turn now.
local function holdForTraffic(u, r, t, env, unit, cars)
  local others = {}
  for _, car in ipairs(cars) do
    if car.id ~= u.vehId then others[#others + 1] = car end
  end
  local car, eta = Cor().turnTraffic(unit, others)
  if r.kind ~= "waitTurn" then r.waitSince, r.waitFor = t, nil end
  if not car or t - r.waitSince >= M.TURN_WAIT_MAX_S then
    if car then
      log().info("chase", "unit %d: turning round after %.0f s although car %s is %.1f s away", u.vehId,
        t - r.waitSince, tostring(car.id), eta)
    end
    r.waitSince, r.waitFor = nil, nil
    return false
  end
  if u.applied.mode ~= "stop" and not env.command(u, { mode = "stop" }) then
    r.waitSince = nil
    return false
  end
  if r.waitFor ~= car.id then
    r.waitFor = car.id
    log().info("chase", "unit %d: waiting for car %s (%.0f m, %.1f s away) to pass before turning round",
      u.vehId, tostring(car.id), math.sqrt((car.x - unit.pos.x) ^ 2 + (car.y - unit.pos.y) ^ 2), eta)
  end
  r.kind, r.fedAt, r.reason, r.fallback = "waitTurn", t, nil, nil
  return true
end

-- Holding for traffic before turning round and looked less than TURN_WAIT_CHECK_S ago: stay stopped.
local function waiting(u, r, t)
  return r.kind == "waitTurn" and u.applied.mode == "stop" and t - (r.fedAt or -math.huge) < M.TURN_WAIT_CHECK_S
end

-- A three-point turn where the road is too narrow for one sweep (Greyson 2026-12-11: never hand a turn-round to
-- the game's AI). Returns true when the car was told to turn, or false and why not.
local function startKTurn(u, r, t, env, unit)
  local road, why = Cor().kTurnRoad(env.index, unit)
  if not road then return false, why end
  if not env.command(u, { mode = "kturn", ax = road.ax, ay = road.ay, ex = road.ex, ey = road.ey,
      halfWidth = road.halfWidth }) then
    return false, "command"
  end
  r.kind, r.kturnAt, r.reason, r.logged, r.fallback = "kturn", t, nil, nil, nil
  log().info("chase", "unit %d: three-point turn (road %.1f m wide, %.0f mph)", u.vehId, 2 * road.halfWidth,
    (unit.speed or 0) / 0.44704)
  return true
end

-- A unit in a three-point turn: true while it turns; false when it is done (race on) or nil, reason when it
-- failed (the game's AI takes over).
local function kTurning(u, r, t)
  if not (r.kind == "kturn" and u.applied.mode == "kturn") then return false end
  local tel = drivers().telemetry(u.vehId)
  local fresh = tel and tel.mode == "kturn" and t - r.kturnAt >= M.K_TURN_SETTLE_S
  if fresh and tel.kturnResult == "done" then
    log().info("chase", "unit %d: turned round in %d legs (%.1f s)", u.vehId, tel.kturnLegs or 0, t - r.kturnAt)
    r.kind, r.fedAt = nil, nil
    return false
  end
  if fresh and tel.kturnResult == "failed" then
    return nil, "kturn, " .. tostring(tel.kturnWhy)
  end
  if t - r.kturnAt > M.K_TURN_MAX_S then
    return nil, "kturn, time"
  end
  return true
end

--- Keep unit u racing after the suspect.
--   u   = the chase's unit record ({ vehId, applied, ... }; this module keeps its notes in u.race)
--   up, pp = poses of the unit and the suspect ({ pos, dir, vel, speed })
--   env = { t, index (pog_chase_roads), playerId, playerRoad = { n1, n2, dist }, path = predicted road
--     ahead of the suspect (pog_chase_predict.path) or nil, police = ids of every police car and wreck,
--     lead (true: the lead unit's short gap), intercept (true: the tactic is an intercept, so an oncoming
--     or far-away suspect is left to it), standOff (cautious response to a suspect who has been shooting:
--     a long gap), blind (out of sight: pp is the believed pose, its road is looked up here and the unit
--     races there without a target or gap), aggression, wallCheck, groundCheck (ditches beside the tracks),
--     rubberBand (0..1: hidden help far behind, pog_lib/rubber_band), command = function(u, cmd) -> ok }
-- Returns true when the unit is racing (command and corridor sent, or the last corridor is still
-- fresh); false and a reason when the caller must drive it another way for now.
function M.drive(rs, u, up, pp, env)
  local t = env.t
  u.race = u.race or {}
  local r = u.race
  local line = M.pace(u, t, dist2d(up.pos, pp.pos), up.speed or 0, math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2),
    drivers() and drivers().telemetry(u.vehId))
  if line then log().info("chase", "%s", line) end
  if t < (r.offUntil or -math.huge) then
    return false, r.reason
  end
  local kt, ktWhy = kTurning(u, r, t)
  if kt then return true end
  if kt == nil then return off(u, t, M.RETRY_S, ktWhy) end
  if waiting(u, r, t) then return true end
  local racing = u.applied.mode == "race"
  if racing and turning(r, up, t) then return true end
  local road = env.playerRoad
  local suspect = { pos = pp.pos, dir = pp.dir, vel = pp.vel, speed = math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2),
    n1 = road and road.n1, n2 = road and road.n2, roadDist = road and road.dist, ahead = env.path }
  if racing and t - (r.fedAt or -math.huge) < M.FEED_S then
    -- The suspect has just left the road and this unit still has the road as its corridor: a new one now.
    -- (Half a second later a unit right behind it is past the place where it turned off.)
    if env.blind or not (r.kind == "road" and #rs.trail > 0 and Cor().leftRoad(env.index, suspect)) then
      return true
    end
  end
  if not mayBuild(rs, t, racing and not u.applied.goal) then return true end
  if env.blind then
    -- Out of sight: pp is where the police believe the suspect is; its road is looked up here, once per corridor.
    local b1, b2 = adapter().closestRoad(pp.pos)
    road = b1 and { n1 = b1, n2 = b2, dist = Roads().offRoadDistance(env.index, b1, b2, pp.pos) } or nil
    suspect.n1, suspect.n2, suspect.roadDist = road and road.n1, road and road.n2, road and road.dist
  end
  local n1, n2 = adapter().closestRoad(up.pos)
  local speed = up.speed or 0
  local horizon = math.max(M.HORIZON_MIN_M, math.min(M.HORIZON_MAX_M,
    speed * speed / (2 * M.HORIZON_DECEL) * M.HORIZON_MARGIN + M.HORIZON_EXTRA_M))
  local unit = { pos = up.pos, dir = up.dir, speed = speed, n1 = n1, n2 = n2,
    roadDist = n1 and Roads().offRoadDistance(env.index, n1, n2, up.pos) or nil }
  local flat, meta = Cor().build(env.index, {
    unit = unit,
    suspect = suspect,
    trail = rs.trail, horizon = horizon, back = M.BACK_M,
    closestRoad = function(pos) return adapter().closestRoad(pos) end,
    clear = function(from, to) -- no wall between two points, at bumper height
      return adapter().castRay({ x = from.x, y = from.y, z = (from.z or 0) + M.CLEAR_HEIGHT_M },
        { x = to.x, y = to.y, z = (to.z or 0) + M.CLEAR_HEIGHT_M }) == nil
    end,
    room = env.wallCheck and function(node, tx, ty) return wallRoom(rs, node, tx, ty) end or nil,
  })
  if not flat and meta == "uTurn" then
    if holdForTraffic(u, r, t, env, unit, carsAround(rs, pp, env)) then return true end
    -- The way starts behind it: round in the road in one sweep where it is wide enough (no target and no gap
    -- while it turns: the suspect is behind it), else the game's AI turns it.
    local turn, why = Cor().uTurn(env.index, unit)
    if turn then
      if not (racing and u.applied.goal == "uTurn")
          and not env.command(u, { mode = "race", aggression = env.aggression, goal = "uTurn" }) then
        return off(u, t, M.RETRY_S, "command")
      end
      local ok, err = drivers().setCorridor(u.vehId, turn, { vEnd = why.vEnd })
      if not ok then
        return off(u, t, M.RETRY_S, err)
      end
      r.fedAt, r.kind, r.reason, r.logged, r.length, r.fallback = t, "uTurn", nil, nil, why.length, nil
      noteUTurn(u, r, t, why)
      return true
    end
    if why == "narrow" then
      local started, kwhy = startKTurn(u, r, t, env, unit)
      if started then return true end
      why = "narrow, " .. tostring(kwhy)
    end
    meta = "uTurn, " .. tostring(why)
  end
  if not flat then
    return off(u, t, M.RETRY_S, meta, function() return whereabouts(rs, up, pp, n1, n2, road) end)
  end
  if meta.kind == "trail" and env.groundCheck then
    checkGround(rs, u, r, flat, horizon + M.BACK_M, t)
  end
  if meta.fallback and r.fallback ~= meta.fallback then
    log().info("chase", "unit %d: no way by road (%s); following the suspect's tracks (%s)", u.vehId,
      tostring(meta.fallback), whereabouts(rs, up, pp, n1, n2, road))
  end
  if meta.inLine and not r.inLine then
    log().info("chase", "unit %d: in the suspect's wheel tracks; it drives beside the map's road (%s)", u.vehId,
      whereabouts(rs, up, pp, n1, n2, road))
  end
  r.inLine = meta.inLine
  if env.intercept and (meta.headOn or (meta.toSuspect or 0) > M.MAX_CHASE_M) then
    return off(u, t, M.SKIP_S, meta.headOn and "headOn" or "far")
  end
  local boost = 0
  local gap = env.lead and M.LEAD_GAP_M or M.SUPPORT_GAP_M
  if env.standOff then gap = env.lead and M.ARMED_LEAD_GAP_M or M.ARMED_SUPPORT_GAP_M end
  if env.blind then
    -- No target and no gap: it drives on to where the suspect is believed to be, and stops there.
    if not (racing and u.applied.goal == "tracks")
        and not env.command(u, { mode = "race", aggression = env.aggression, goal = "tracks" }) then
      return off(u, t, M.RETRY_S, "command")
    end
  else
    -- Far behind: catch-up mode (no stand-off: a cautious unit keeps its distance on purpose).
    local far = dist2d(up.pos, pp.pos)
    boost = not env.standOff and RB.boost(far, env.rubberBand) or 0
    if (boost > 0) ~= ((r.boost or 0) > 0) then
      log().info("chase", "unit %d: rubber band %s (%.0f m behind, %.0f%% of the setting's %.0f%%)", u.vehId,
        boost > 0 and "on" or "off", far, 100 * boost / math.max(1e-9, env.rubberBand or 0),
        100 * (env.rubberBand or 0))
    end
    local catchUp = not env.standOff and far > (u.applied.catchUp and M.CATCH_UP_OFF_M or M.CATCH_UP_ON_M)
    if catchUp ~= (u.applied.catchUp == true) and racing then
      log().info("chase", "unit %d: catch-up mode %s (%.0f m behind)", u.vehId, catchUp and "on" or "off", far)
    end
    if not racing or u.applied.gap ~= gap or u.applied.goal or u.applied.targetId ~= env.playerId
        or catchUp ~= (u.applied.catchUp == true) then
      if not env.command(u, { mode = "race", targetId = env.playerId, gap = gap, aggression = env.aggression,
          catchUp = catchUp or nil }) then
        return off(u, t, M.RETRY_S, "command")
      end
    end
  end
  local cars = {}
  for _, car in ipairs(carsAround(rs, pp, env)) do
    if car.id ~= u.vehId then cars[#cars + 1] = car end
  end
  local ok, why = drivers().setCorridor(u.vehId, flat, { vEnd = meta.vEnd, boost = boost,
    obstacles = Cor().obstacles(flat, cars, up.pos) })
  if not ok then
    return off(u, t, M.RETRY_S, why)
  end
  r.fedAt, r.kind, r.reason, r.logged, r.length = t, meta.kind, nil, nil, meta.length
  r.fallback, r.boost = meta.fallback, boost
  r.corridors = (r.corridors or 0) + 1
  return true
end

-- Every car within CARS_RANGE_M of `center` (for units far from the chase: responders, cutoffs). Uses one
-- list of all cars on the map, shared for CARS_S.
local function carsNear(rs, center, env)
  local cache = rs.allCars
  if not (cache and env.t - cache.t < M.CARS_S) then
    local a, list, seen = adapter(), {}, {}
    local p = pool()
    local function add(id, dims)
      if seen[id] or id == env.playerId then return end
      seen[id] = true
      local pose = a.pose(id)
      if pose and pose.valid then
        list[#list + 1] = { id = id, x = pose.pos.x, y = pose.pos.y, vx = pose.vel.x, vy = pose.vel.y,
          hx = pose.dir and pose.dir.x, hy = pose.dir and pose.dir.y,
          length = dims and dims.length, width = dims and dims.width }
      end
    end
    for _, id in ipairs(env.police or {}) do add(id, p and p.dimsOf and p.dimsOf(id) or nil) end
    for _, id in ipairs(a.trafficIds()) do
      if not (p and p.isPoolVehicle(id)) then add(id) end
    end
    cache = { t = env.t, list = list }
    rs.allCars = cache
  end
  local out = {}
  for _, car in ipairs(cache.list) do
    if (car.x - center.x) ^ 2 + (car.y - center.y) ^ 2 <= M.CARS_RANGE_M ^ 2 then out[#out + 1] = car end
  end
  return out
end

--- Drive a unit to a road node with the race driver (responding to the believed position, cutting off a
-- route, holding a post): a corridor along the road route to it, re-planned every FEED_S, ending at the node.
-- In-game run 2026-12-11 (Greyson: far-off cops "all crash or get in ditches or dont know how to get to me";
-- they were on the game's aiGoto). Returns false (the game's AI drives) when no corridor can be built.
--   env = { t, index, node (road node name), playerId, police, speedCap (m/s, optional), aggression, command }
function M.driveTo(rs, u, up, env)
  local t = env.t
  u.race = u.race or {}
  local r = u.race
  if t < (r.offUntil or -math.huge) then
    return false, r.reason
  end
  local kt, ktWhy = kTurning(u, r, t)
  if kt then return true end
  if kt == nil then return off(u, t, M.RETRY_S, ktWhy) end
  if r.goal == env.node and waiting(u, r, t) then return true end
  local racing = u.applied.mode == "race"
  if racing and r.goal == env.node and turning(r, up, t) then return true end
  if racing and r.goal == env.node and t - (r.fedAt or -math.huge) < M.FEED_S then
    return true
  end
  if r.kind == "arrived" and r.goal == env.node and u.applied.mode == "stop" then
    local goal = env.index.byName[env.node]
    if goal and (goal.x - up.pos.x) ^ 2 + (goal.y - up.pos.y) ^ 2 <= (2 * M.GOAL_ARRIVED_M) ^ 2 then
      return true
    end
  end
  if not mayBuild(rs, t, racing and r.goal == env.node) then return true end
  local n1, n2 = adapter().closestRoad(up.pos)
  local speed = up.speed or 0
  local horizon = math.max(M.HORIZON_MIN_M, math.min(M.HORIZON_MAX_M,
    speed * speed / (2 * M.HORIZON_DECEL) * M.HORIZON_MARGIN + M.HORIZON_EXTRA_M))
  local unit = { pos = up.pos, dir = up.dir, speed = speed, n1 = n1, n2 = n2,
    roadDist = n1 and Roads().offRoadDistance(env.index, n1, n2, up.pos) or nil }
  local flat, meta = Cor().build(env.index, { unit = unit, goalNode = env.node, horizon = horizon, back = M.BACK_M })
  if not flat and meta == "uTurn" then
    if holdForTraffic(u, r, t, env, unit, carsNear(rs, up.pos, env)) then
      r.goal = env.node
      return true
    end
    local why
    flat, why = Cor().uTurn(env.index, unit)
    if not flat and why == "narrow" then
      local started, kwhy = startKTurn(u, r, t, env, unit)
      if started then
        r.goal = env.node
        return true
      end
      why = "narrow, " .. tostring(kwhy)
    end
    meta = flat and why or ("uTurn, " .. tostring(why))
  end
  if not flat then
    local goal = env.index.byName[env.node]
    if goal and (goal.x - up.pos.x) ^ 2 + (goal.y - up.pos.y) ^ 2 <= M.GOAL_ARRIVED_M ^ 2 then
      -- There: no way left to drive. It waits here (a cutoff blocks its node; a responder looks around).
      if u.applied.mode ~= "stop" then env.command(u, { mode = "stop" }) end
      r.goal, r.kind = env.node, "arrived"
      return true
    end
    return off(u, t, M.RETRY_S, meta)
  end
  if env.speedCap and env.speedCap > 0 then
    for i = 6, #flat, 6 do
      if flat[i] <= 0 or flat[i] > env.speedCap then flat[i] = env.speedCap end
    end
  end
  if not racing or u.applied.goal ~= env.node then
    -- No target and no gap: the race driver stops a car that is ordered a gap and told nothing about the suspect.
    if not env.command(u, { mode = "race", aggression = env.aggression, goal = env.node }) then
      return off(u, t, M.RETRY_S, "command")
    end
  end
  local cars = {}
  for _, car in ipairs(carsNear(rs, up.pos, env)) do
    if car.id ~= u.vehId then cars[#cars + 1] = car end
  end
  local ok, why = drivers().setCorridor(u.vehId, flat, { vEnd = meta.vEnd or 0,
    obstacles = Cor().obstacles(flat, cars, up.pos) })
  if not ok then
    return off(u, t, M.RETRY_S, why)
  end
  r.fedAt, r.kind, r.reason, r.logged, r.length, r.goal = t, meta.kind, nil, nil, meta.length, env.node
  r.fallback = nil
  if meta.kind == "uTurn" then noteUTurn(u, r, t, meta) end
  r.corridors = (r.corridors or 0) + 1
  return true
end

--- The car's race driver gave up (off its line, overspeed): the game's AI drives for BACKOFF_S.
function M.gaveUp(u, t)
  u.race = u.race or {}
  u.race.offUntil, u.race.reason, u.race.kind = t + M.BACKOFF_S, "driver", nil
end

--- Why is a unit dropping back? Call every tick of a pursuit; returns a log line when the unit is more
-- than PACE_MIN_GAP_M behind and lost PACE_GROW_M or more over the last PACE_S, else nil.
--   gapM = m to the suspect, speed / suspectSpeed in m/s, tel = the car's telemetry (throttle, speedCmd,
--   gripScale; may be nil)
-- (Greyson, 2026-12-10: "The cop always falls super far behind. I don't know why." Nor did the log.)
function M.pace(u, t, gapM, speed, suspectSpeed, tel)
  u.race = u.race or {}
  local r = u.race
  if not r.paceT or t < r.paceT then
    r.paceT, r.paceGap = t, gapM
    return nil
  end
  if t - r.paceT < M.PACE_S - 1e-6 then return nil end
  local grew, span = gapM - r.paceGap, t - r.paceT
  r.paceT, r.paceGap = t, gapM
  if gapM < M.PACE_MIN_GAP_M or grew < M.PACE_GROW_M then return nil end
  local mode = tostring(u.applied and u.applied.mode)
  local driving
  if mode == "race" then
    driving = string.format("race driver on a %s corridor", tostring(r.kind or "?"))
  elseif mode:sub(1, 2) == "ai" then
    local why = t < (r.offUntil or -math.huge) and r.reason
    driving = string.format("the game's AI (%s%s)", mode, why and ("; no race corridor: " .. tostring(why)) or "")
  else
    driving = "our " .. mode .. " controller"
  end
  local MPH = 1 / 0.44704
  local line = string.format("unit %d dropping back: %.0f m behind (+%.0f m in %.0f s) at %.0f mph, suspect %.0f mph;"
    .. " driving: %s", u.vehId, gapM, grew, span, speed * MPH, suspectSpeed * MPH, driving)
  if tel and tel.throttle then
    line = line .. string.format("; throttle %.2f, wants %.0f mph, grip scale %.2f", tel.throttle,
      (tel.speedCmd or 0) * MPH, tel.gripScale or 1)
  end
  return line
end

--- For status pages: { kind, reason, fallback (why the tracks stand in for a road route), corridors, length,
-- wallsProbed, trail, groundRays, boost (rubber band 0..1) } of a unit (may be nil).
function M.status(rs, u)
  local r = u and u.race
  return { kind = r and r.kind, reason = r and r.reason, fallback = r and r.fallback,
    corridors = r and r.corridors or 0,
    length = r and r.length, wallsProbed = rs.wallsProbed, trail = #rs.trail, groundRays = rs.groundRays,
    boost = r and r.boost or 0 }
end

return M
