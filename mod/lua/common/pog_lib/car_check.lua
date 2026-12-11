-- pog_lib/car_check: pure logic of the self-test's car check (no engine calls; GE and vehicle VM).
--
-- Greyson 2026-12-11: "a car check self-test row that spawns each pool config once and reports its 0-60 and top
-- speed in game, so the tier order is measured instead of read from files". This module holds:
--   * the route: the longest near-straight paved road of the level, found on pog_chase_roads' index in steps
--     (newSearch / searchStep), so every car runs the same road and the numbers compare;
--   * the driver: full throttle along that route, pure-pursuit steering, lifting for a curve only when the
--     road demands it, braking to a stop before the route ends (newDriver / drive). Runs in the car's VM;
--   * the verdicts: top speed and whether it was reached, and the tier order (topSpeed, tierOrder).
--
-- Units: metres, seconds, m/s, radians. Points are { x, y, z } tables.

local M = {}

M.MPH = 0.44704                -- m/s per mph

-- Route search ------------------------------------------------------------------------------------------------
M.ROUTE_MAX_M = 3500           -- m; longer roads are cut here (time per car)
M.ROUTE_GOOD_M = 1500          -- m; a strict-radius route this long is used without trying the loose radius
M.ROUTE_MIN_M = 600            -- m; shorter routes are refused (no room for a top speed)
M.MIN_RADIUS_STRICT_M = 800    -- m; curves this gentle can be taken flat out at 75+ m/s
M.MIN_RADIUS_LOOSE_M = 350     -- m; second try: the driver lifts for these curves (top speed may be road-limited)
M.CURVE_WINDOW_M = 80          -- m of road over which a heading change is measured (node spacing is noisy)
M.MAX_TURN_PER_NODE = math.rad(25) -- rad; a sharper bend at one node ends the route (a junction turn)
M.MAX_GRADE = 0.08             -- rise per metre between nodes; steeper roads end the route
M.MIN_ROAD_RADIUS_M = 2.5      -- m; the road's half width at a node (narrower: lane, ramp or track)
M.MIN_DRIVABILITY = 0.6        -- paved roads only (pog_chase_roads.MIN_DRIVABILITY)
M.STARTS_PER_STEP = 20         -- start nodes traced per searchStep call (a highway trace walks 100s of nodes)

-- Driver ----------------------------------------------------------------------------------------------------
M.V_MAX = 95                   -- m/s; the driver never asks for more (212 mph)
M.A_LAT = 6.0                  -- m/s^2 lateral acceleration allowed in a curve
M.A_BRAKE = 6.0                -- m/s^2 planned braking (a car brakes at 8-10; the margin covers fade and slope)
M.STOP_MARGIN_M = 60           -- m of road left over after the planned stop
M.LOOK_K = 0.9                 -- s; pure-pursuit lookahead distance = speed * LOOK_K ...
M.LOOK_MIN, M.LOOK_MAX = 8, 70 -- ... within these limits (m)
M.WHEELBASE_M = 2.8            -- m; a sedan's (the steering law only needs it roughly)
M.MAX_WHEEL_ANGLE = 0.55       -- rad at full steering input (about 31 degrees)
M.SPEED_MARGIN = 1.0           -- m/s; within this of the allowed speed the driver coasts (no hunting)
M.BRAKE_GAIN = 0.2             -- brake per m/s over the allowed speed
M.MAX_LATERAL_M = 6            -- m off the route: give up and stop (wrong steering, a crash)
M.DONE_SPEED = 0.5             -- m/s; stopped
M.INPUT_FOR_LEFT = -1          -- raw steering input that turns left (vanilla input.lua: steering = right - left)
M.SIGN_MIN_SPEED = 5           -- m/s; steering sign evidence is only gathered above this
M.SIGN_MIN_STEER = 0.02        -- |steer| below this says nothing about the sign
M.SIGN_EVIDENCE = 0.05         -- accumulated yaw rate * steer * dt against the command that flips the sign once

-- Verdicts --------------------------------------------------------------------------------------------------
M.PLATEAU_ACCEL = 0.15         -- m/s^2; slower gain at full throttle = top speed reached
M.PLATEAU_WINDOW_S = 3         -- s of full throttle the gain is measured over
M.PLATEAU_MIN_SPEED = 25       -- m/s; a plateau below this is a car that cannot pull (or a slope), not a top speed

local function finite(v) return type(v) == "number" and v == v and math.abs(v) ~= math.huge end
local function clamp(v, lo, hi) return v < lo and lo or (v > hi and hi or v) end
local function wrap(a)
  a = a % (2 * math.pi)
  if a > math.pi then a = a - 2 * math.pi end
  return a
end
local function heading(dx, dy) return math.atan2(dy, dx) end

-- Route search ------------------------------------------------------------------------------------------------

local function paved(l) return (l.drivability or 1) >= M.MIN_DRIVABILITY end
local function allowed(l, from) return not l.oneWay or l.inNode == nil or l.inNode == from end

--- A new search over a finished pog_chase_roads index. opts = { minRadius, maxLength }.
function M.newSearch(index, opts)
  opts = opts or {}
  local starts = {}
  for _, n in ipairs(index.list) do
    local pavedLinks = 0
    for _, l in ipairs(n.links) do if paved(l) then pavedLinks = pavedLinks + 1 end end
    -- a route starts at a junction or a dead end (a node in the middle of a road would only trace a piece of
    -- the same road again)
    if pavedLinks > 0 and pavedLinks ~= 2 and n.radius >= M.MIN_ROAD_RADIUS_M then starts[#starts + 1] = n end
  end
  if #starts == 0 then starts = index.list end
  return { index = index, starts = starts, cursor = 0, best = nil, traced = 0,
    minRadius = opts.minRadius or M.MIN_RADIUS_STRICT_M, maxLength = opts.maxLength or M.ROUTE_MAX_M }
end

-- Follow the straightest road from a -> b. Returns { nodes, points, length, minRadius }.
local function trace(search, a, b)
  local index = search.index
  local nodes, visited = { a, b }, { [a.name] = true, [b.name] = true }
  local cum = { 0, math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2) }
  local heads = { heading(b.x - a.x, b.y - a.y) }
  local minR = math.huge
  if cum[2] < 1e-3 or math.abs(b.z - a.z) / cum[2] > M.MAX_GRADE then return nil end
  while cum[#cum] < search.maxLength do
    local prev, cur = nodes[#nodes - 1], nodes[#nodes]
    local h = heads[#heads]
    local best, bestTurn, bestLen
    for _, l in ipairs(cur.links) do
      local nxt = index.byName[l.to]
      if nxt and nxt ~= prev and not visited[nxt.name] and paved(l) and allowed(l, cur.name)
        and nxt.radius >= M.MIN_ROAD_RADIUS_M then
        local dx, dy = nxt.x - cur.x, nxt.y - cur.y
        local segLen = math.sqrt(dx * dx + dy * dy)
        if segLen > 1e-3 then
          local turn = math.abs(wrap(heading(dx, dy) - h))
          if not bestTurn or turn < bestTurn then best, bestTurn, bestLen = nxt, turn, segLen end
        end
      end
    end
    if not best or bestTurn > M.MAX_TURN_PER_NODE or math.abs(best.z - cur.z) / bestLen > M.MAX_GRADE then break end
    local newHead = heading(best.x - cur.x, best.y - cur.y)
    local newCum = cum[#cum] + bestLen
    -- curvature over the last CURVE_WINDOW_M of road: heading change between two segments / the road between
    -- their midpoints (a segment's heading belongs to its middle)
    local j = #heads
    while j > 1 and newCum - cum[j] < M.CURVE_WINDOW_M do j = j - 1 end
    local span = newCum - cum[j] - ((cum[j + 1] - cum[j]) + bestLen) / 2
    if newCum - cum[j] >= M.CURVE_WINDOW_M * 0.5 and span > 0 then
      local dh = math.abs(wrap(newHead - heads[j]))
      local r = dh > 1e-6 and span / dh or math.huge
      if r < search.minRadius then break end
      minR = math.min(minR, r)
    end
    nodes[#nodes + 1], visited[best.name] = best, true
    cum[#cum + 1], heads[#heads + 1] = newCum, newHead
  end
  local points = {}
  for i, n in ipairs(nodes) do points[i] = { x = n.x, y = n.y, z = n.z } end
  return { nodes = nodes, points = points, length = cum[#cum], minRadius = minR }
end

--- Trace up to STARTS_PER_STEP (or `max`) more start nodes. Returns true when the search is complete;
-- search.best is then the longest route (or nil).
function M.searchStep(search, max)
  max = max or M.STARTS_PER_STEP
  local n = 0
  while search.cursor < #search.starts and n < max do
    search.cursor = search.cursor + 1
    local a = search.starts[search.cursor]
    for _, l in ipairs(a.links) do
      local b = search.index.byName[l.to]
      if b and paved(l) and allowed(l, a.name) and b.radius >= M.MIN_ROAD_RADIUS_M then
        local r = trace(search, a, b)
        search.traced = search.traced + 1
        if r and (not search.best or r.length > search.best.length + 1e-6
          or (math.abs(r.length - search.best.length) <= 1e-6 and r.minRadius > search.best.minRadius)) then
          search.best = r
        end
      end
    end
    n = n + 1
  end
  return search.cursor >= #search.starts
end

--- Grade (rise / run) and height change of a route, for the report.
function M.routeGrade(points)
  local first, last = points[1], points[#points]
  local run = 0
  for i = 2, #points do
    run = run + math.sqrt((points[i].x - points[i - 1].x) ^ 2 + (points[i].y - points[i - 1].y) ^ 2)
  end
  return run > 0 and (last.z - first.z) / run or 0, last.z - first.z
end

--- Route points as a flat list x1, y1, z1, x2, ... (for the vehicle VM).
function M.flatten(points)
  local out = {}
  for _, p in ipairs(points) do
    out[#out + 1], out[#out + 2], out[#out + 3] = p.x, p.y, p.z
  end
  return out
end

-- Driver ------------------------------------------------------------------------------------------------------

-- Allowed speed at each point: curves (A_LAT), the stop before the end (A_BRAKE, STOP_MARGIN_M), and braking
-- into whatever comes next (a backward pass).
local function speedProfile(d)
  local pts, s, n = d.pts, d.s, #d.pts
  local v = {}
  for i = 1, n do
    local r = math.huge
    -- radius from the heading change across the neighbours, over at least CURVE_WINDOW_M / 2
    local a, b = i, i
    while a > 1 and s[i] - s[a] < M.CURVE_WINDOW_M / 2 do a = a - 1 end
    while b < n and s[b] - s[i] < M.CURVE_WINDOW_M / 2 do b = b + 1 end
    if a < i and b > i then
      local h1 = heading(pts[i].x - pts[a].x, pts[i].y - pts[a].y)
      local h2 = heading(pts[b].x - pts[i].x, pts[b].y - pts[i].y)
      local dh = math.abs(wrap(h2 - h1))
      -- the two chords' headings belong to their midpoints, half the window apart
      if dh > 1e-6 then r = (s[b] - s[a]) / 2 / dh end
    end
    v[i] = math.min(d.vMax, math.sqrt(M.A_LAT * r))
  end
  local stopAt = math.max(0, s[n] - M.STOP_MARGIN_M)
  for i = 1, n do
    v[i] = math.min(v[i], math.sqrt(2 * d.aBrake * math.max(0, stopAt - s[i])))
  end
  for i = n - 1, 1, -1 do
    v[i] = math.min(v[i], math.sqrt(v[i + 1] ^ 2 + 2 * d.aBrake * (s[i + 1] - s[i])))
  end
  return v, stopAt
end

--- A driver for a route. flat = x1, y1, z1, x2, ... opts = { vMax, aBrake, wheelbase, maxWheelAngle,
-- inputForLeft }. Returns the driver, or nil and a reason.
function M.newDriver(flat, opts)
  opts = opts or {}
  if type(flat) ~= "table" or #flat < 6 or #flat % 3 ~= 0 then return nil, "route needs 2+ points" end
  local pts, s = {}, { 0 }
  for i = 1, #flat, 3 do
    if not (finite(flat[i]) and finite(flat[i + 1]) and finite(flat[i + 2])) then return nil, "bad route point" end
    pts[#pts + 1] = { x = flat[i], y = flat[i + 1], z = flat[i + 2] }
    if #pts > 1 then
      local p, q = pts[#pts - 1], pts[#pts]
      s[#pts] = s[#pts - 1] + math.sqrt((q.x - p.x) ^ 2 + (q.y - p.y) ^ 2)
    end
  end
  local d = { pts = pts, s = s, seg = 1, vMax = opts.vMax or M.V_MAX, aBrake = opts.aBrake or M.A_BRAKE,
    wheelbase = opts.wheelbase or M.WHEELBASE_M, maxWheel = opts.maxWheelAngle or M.MAX_WHEEL_ANGLE,
    sign = opts.inputForLeft or M.INPUT_FOR_LEFT, flipped = false, evidence = 0, state = "run",
    prevHeading = nil, length = s[#s] }
  d.vAllowed, d.stopAt = speedProfile(d)
  return d
end

-- Project (x, y) on the route near the last segment: along-route distance, signed lateral offset (+ = left of
-- the route), segment index.
local function project(d, x, y)
  local pts, s = d.pts, d.s
  local bestI, bestD2, bestT
  local from, to = math.max(1, d.seg - 2), math.min(#pts - 1, d.seg + 6)
  for i = from, to do
    local p, q = pts[i], pts[i + 1]
    local ex, ey = q.x - p.x, q.y - p.y
    local l2 = ex * ex + ey * ey
    local t = l2 > 0 and clamp(((x - p.x) * ex + (y - p.y) * ey) / l2, 0, 1) or 0
    local cx, cy = p.x + ex * t, p.y + ey * t
    local d2 = (x - cx) ^ 2 + (y - cy) ^ 2
    if not bestD2 or d2 < bestD2 then bestI, bestD2, bestT = i, d2, t end
  end
  local p, q = pts[bestI], pts[bestI + 1]
  local ex, ey = q.x - p.x, q.y - p.y
  local segLen = math.sqrt(ex * ex + ey * ey)
  local lat = segLen > 0 and (ex * (y - p.y) - ey * (x - p.x)) / segLen or 0
  d.seg = bestI
  return s[bestI] + bestT * (s[bestI + 1] - s[bestI]), lat, bestI
end

-- Point on the route at distance `at` (clamped to its end), and the allowed speed there.
local function pointAt(d, at)
  local pts, s = d.pts, d.s
  at = clamp(at, 0, d.length)
  local i = d.seg
  while i < #pts - 1 and s[i + 1] < at do i = i + 1 end
  local span = s[i + 1] - s[i]
  local t = span > 0 and (at - s[i]) / span or 0
  local p, q = pts[i], pts[i + 1]
  return p.x + (q.x - p.x) * t, p.y + (q.y - p.y) * t, d.vAllowed[i] + (d.vAllowed[i + 1] - d.vAllowed[i]) * t
end

--- One control step. pose = { pos = {x,y,z}, dir = {x,y,z}, speed (m/s, horizontal) }, dt (s).
-- Returns { steer (raw input), throttle, brake, parkingbrake, s, lat, vAllowed, full (throttle 1), state }.
-- state: "run" -> "stopping" (the route's end, or off the route) -> "done" (stopped).
function M.drive(d, pose, dt)
  local v = pose.speed or 0
  local s, lat = project(d, pose.pos.x, pose.pos.y)
  local h = heading(pose.dir.x, pose.dir.y)
  -- steering sign from how the car answered the last command (once)
  if d.prevHeading and dt > 0 and v > M.SIGN_MIN_SPEED and math.abs(d.lastLeft or 0) > M.SIGN_MIN_STEER then
    local yawRate = wrap(h - d.prevHeading) / dt
    d.evidence = d.evidence + yawRate * d.lastLeft * dt
    if not d.flipped and d.evidence < -M.SIGN_EVIDENCE then
      d.sign, d.flipped, d.evidence = -d.sign, true, 0
    end
  end
  d.prevHeading = h
  if d.state == "run" and (s >= d.stopAt or math.abs(lat) > M.MAX_LATERAL_M) then
    d.state = "stopping"
    d.stopReason = math.abs(lat) > M.MAX_LATERAL_M and "offRoute" or "routeEnd"
  end
  if d.state == "stopping" and v < M.DONE_SPEED then d.state = "done" end
  local look = clamp(v * M.LOOK_K, M.LOOK_MIN, M.LOOK_MAX)
  local tx, ty, vAllowed = pointAt(d, s + look)
  local _, _, vHere = pointAt(d, s)
  vAllowed = math.min(vAllowed, vHere)
  local alpha = wrap(heading(tx - pose.pos.x, ty - pose.pos.y) - h)
  local curvature = 2 * math.sin(alpha) / look
  local left = clamp(math.atan(curvature * d.wheelbase) / d.maxWheel, -1, 1)
  d.lastLeft = left
  local out = { steer = left * d.sign, s = s, lat = lat, vAllowed = vAllowed, state = d.state, throttle = 0,
    brake = 0, parkingbrake = 0 }
  if d.state ~= "run" then
    out.brake, out.parkingbrake = 1, d.state == "done" and 1 or 0
  elseif v < vAllowed - M.SPEED_MARGIN then
    out.throttle = 1
  elseif v > vAllowed + M.SPEED_MARGIN then
    out.brake = clamp((v - vAllowed) * M.BRAKE_GAIN, 0, 1)
  end
  out.full = out.throttle >= 1
  return out
end

--- Stop now (GE asked, or the run is over). The next drive() steps brake to a stop.
function M.stop(d, reason)
  if d.state == "run" then
    d.state = "stopping"
    d.stopReason = reason or "asked"
  end
end

-- Verdicts ----------------------------------------------------------------------------------------------------

--- Top speed from samples { t, v, full } (full = throttle at 1). Returns { mps, reached, gain (m/s^2 at the
-- end of the last full-throttle stretch), limitedBy }: reached = speed stopped rising at full throttle;
-- limitedBy = "road" when the highest speed came while the driver lifted for a curve or the stop.
function M.topSpeed(samples)
  local best, bestFull = 0, 0
  for _, sm in ipairs(samples) do
    if sm.v > best then best = sm.v end
    if sm.full and sm.v > bestFull then bestFull = sm.v end
  end
  -- gain over the last PLATEAU_WINDOW_S of full throttle before the highest full-throttle speed
  local iTop
  for i, sm in ipairs(samples) do
    if sm.full and sm.v >= bestFull then iTop = i end
  end
  local gain
  if iTop then
    local tEnd, vEnd = samples[iTop].t, samples[iTop].v
    local j = iTop
    while j > 1 and samples[j - 1].full and tEnd - samples[j - 1].t <= M.PLATEAU_WINDOW_S do j = j - 1 end
    local span = tEnd - samples[j].t
    if span >= M.PLATEAU_WINDOW_S * 0.8 then gain = (vEnd - samples[j].v) / span end
  end
  local reached = gain ~= nil and gain < M.PLATEAU_ACCEL and bestFull >= M.PLATEAU_MIN_SPEED
  return { mps = best, fullMps = bestFull, reached = reached, gain = gain,
    limitedBy = (not reached) and (best > bestFull + M.SPEED_MARGIN and "road" or "distance") or nil }
end

--- Did the run reach its top speed by now? (GE ends a run early once it has.)
function M.plateaued(samples)
  local n = #samples
  if n < 2 or not samples[n].full then return false end
  local last = samples[n]
  local j = n
  while j > 1 and samples[j - 1].full and last.t - samples[j - 1].t <= M.PLATEAU_WINDOW_S do j = j - 1 end
  local span = last.t - samples[j].t
  return span >= M.PLATEAU_WINDOW_S * 0.95 and last.v >= M.PLATEAU_MIN_SPEED
    and (last.v - samples[j].v) / span < M.PLATEAU_ACCEL
end

-- Tier order ----------------------------------------------------------------------------------------------------

--- Check the measured order against the tiers. cars = { { label, tier, tierRank (1 = slowest tier),
-- zeroTo60 (s or nil), topMps (or nil), topReached } }. A faster tier must not be beaten by a slower one:
-- every car of a higher tier gets to 60 mph no later and reaches at least the same top speed.
-- Returns { ok, violations = { text }, unsure = { text: a faster tier behind, but still accelerating when the
-- road ran out }, by60 = { labels, quickest first }, byTop = { labels, fastest first } }.
function M.tierOrder(cars)
  local out = { ok = true, violations = {}, unsure = {}, by60 = {}, byTop = {} }
  local with60, withTop = {}, {}
  for _, c in ipairs(cars) do
    if finite(c.zeroTo60) then with60[#with60 + 1] = c end
    if finite(c.topMps) then withTop[#withTop + 1] = c end
  end
  table.sort(with60, function(a, b) return a.zeroTo60 < b.zeroTo60 end)
  table.sort(withTop, function(a, b) return a.topMps > b.topMps end)
  for _, c in ipairs(with60) do out.by60[#out.by60 + 1] = c.label end
  for _, c in ipairs(withTop) do out.byTop[#out.byTop + 1] = c.label end
  local tolerance60 = 0.05 -- s; closer than this is a tie
  local toleranceTop = 0.5 -- m/s
  for _, hi in ipairs(cars) do
    for _, lo in ipairs(cars) do
      if hi.tierRank > lo.tierRank then
        if finite(hi.zeroTo60) and finite(lo.zeroTo60) and hi.zeroTo60 > lo.zeroTo60 + tolerance60 then
          out.violations[#out.violations + 1] = string.format("0-60: %s (%s) %.2f s is slower than %s (%s) %.2f s",
            hi.label, hi.tier, hi.zeroTo60, lo.label, lo.tier, lo.zeroTo60)
        end
        if finite(hi.topMps) and finite(lo.topMps) and hi.topMps + toleranceTop < lo.topMps then
          local text = string.format("top speed: %s (%s) %.0f mph%s is below %s (%s) %.0f mph", hi.label, hi.tier,
            hi.topMps / M.MPH, hi.topReached and "" or " (still rising at the end of the road)", lo.label, lo.tier,
            lo.topMps / M.MPH)
          -- a top speed still rising is only a lower bound: on a longer road the faster tier might still win
          local list = hi.topReached and out.violations or out.unsure
          list[#list + 1] = text
        end
      end
    end
  end
  out.ok = #out.violations == 0
  return out
end

return M
