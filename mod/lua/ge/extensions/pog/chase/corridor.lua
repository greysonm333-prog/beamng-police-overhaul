-- pog_chase_corridor: the road ahead of a police car, as its race driver wants it. Pure logic.
--
-- The race driver (pog_lib/race_driver, in the car) drives a corridor: centre points with the room to
-- their left and right and an optional speed cap. This module builds that corridor on the GE side,
-- about twice a second per racing car:
--
--   road   the shortest way over the road graph from the unit to the suspect, then on along the road
--          the suspect is predicted to take (pog_chase_predict), so the unit plans its corners and its
--          braking for where the chase is going, not for where the suspect is now;
--   trail  the suspect's own tracks (breadcrumbs with the speed it drove them at) when it has left the
--          road, or when the unit is far off the road and the tracks pass close by;
--   a unit standing beside the road (car park, verge) gets a short approach leg onto it first.
--
--   local C = pog_chase_corridor
--   local flat, meta = C.build(index, { unit = {...}, suspect = {...}, trail = {...}, horizon = 250 })
--   pog_police_drivers.setCorridor(vehId, flat, { obstacles = C.obstacles(flat, cars, unitPos) })
--
-- Road half-widths come from the road graph's node radius ([unverified in game] that the radius is the
-- drivable half-width; pog_chase_roads.offRoadDistance relies on the same reading). `room` lets the
-- caller narrow a node where a wall stands inside that radius (see probeRoom).
--
-- What this module refuses, so the caller can hand the car to the game's AI instead: a way that starts
-- behind the unit ("uTurn": the race driver does not turn round in the road), no way within the search
-- limits ("noRoute"), no road near the unit ("noRoad"), no tracks near the unit ("noTrail").

local M = {}

M.MAX_ROUTE_M = 2500           -- m: no route is searched beyond this (weighted) length
M.MAX_EXPANSIONS = 600         -- road nodes expanded per search at most
M.U_TURN_PENALTY_M = 200       -- m added to a way that starts behind the unit: on round the block if that is near
M.BEHIND_COS = -0.2            -- a first node counts as behind the unit below this cosine to its heading
M.NEAR_NODE_M = 12.0           -- m: this close to a road node the unit is "at" it and may leave by any of its roads
M.WRONG_WAY_FACTOR = 2.0       -- a one-way road against its direction counts this many times its length
M.HEAD_ON_SPEED = 2.0          -- m/s towards the unit's line of arrival: the suspect comes head-on
M.APPROACH_MARGIN_M = 2.0      -- m outside the road's half-width before a unit needs an approach leg
M.APPROACH_MIN_M = 20.0        -- m along the road before an approach leg joins it, at least
M.APPROACH_SLOPE = 2.0         -- ... and this many times the unit's distance from the road
M.APPROACH_SPEED = 12.0        -- m/s cap on the approach leg (unknown ground)
M.OFFROAD_ROOM_M = 3.0         -- m of room each side on an approach leg
M.OFFROAD_SUSPECT_M = 8.0      -- m outside the road: the suspect has left it, follow its tracks
M.OFFROAD_LEAVING_M = 2.5      -- m outside the road: ... already here when it is heading away from the road
M.OFFROAD_LEAVING_SPEED = 1.5  -- m/s away from the road that counts as heading away from it
M.OFFROAD_DART_M = 0.5         -- m outside the road: ... and already here when it darts off the road:
M.OFFROAD_DART_SPEED = 4.0     -- m/s away from the road, at least, ...
M.OFFROAD_DART_SHARE = 0.25    -- ... and this share of its speed (14.5 degrees off the road's direction)
M.OFFROAD_UNIT_M = 15.0        -- m outside the road: the unit is off it, follow the tracks if they are near
M.IN_LINE_EDGE_M = 1.5         -- m inside the road's edge: nearer to it than this (or beyond it) the suspect
                               -- drives where a unit's corridor along that road has no room for a car
M.IN_LINE_REACH_M = 45.0       -- m: a unit this close behind it ...
M.IN_LINE_TRACKS_REACH_M = 400.0 -- m: ... or this far behind it, on its unbroken tracks
M.IN_LINE_CRUMB_GAP_M = 15.0   -- m between two crumbs (or the last one and the suspect) from which tracks are broken
M.IN_LINE_SIDE_M = 3.0         -- ... and no further than this beside its line stays in its wheel tracks
M.TRAIL_ROOM_M = 3.0           -- m of room each side of the suspect's tracks
M.TRAIL_REACH_M = 60.0         -- m: tracks further than this from the unit are no use to it
M.TRAIL_TIE_M = 3.0            -- m: an older crumb must be this much nearer to be picked over a newer one
M.TRAIL_JOIN_SLOPE = 2.0       -- a unit beside the tracks joins them this many metres ahead per metre beside ...
M.TRAIL_JOIN_MAX_M = 40.0      -- ... but no further ahead than this
M.TRAIL_EASE_DECEL = 5.0       -- m/s2: a unit faster than the tracks' cap is given room to slow down at this rate
M.TRAIL_EASE_STEP_M = 8.0      -- m between the corridor points that carry the easing caps
M.TRAIL_KINK_K = 5.0           -- rad x m/s: the turn a unit can take right where it is, by its speed (5 / speed) ...
M.TRAIL_KINK_FREE_SPEED = 6.0  -- m/s: ... any turn at all below this
M.TRAIL_RUNOUT_DECEL = 7.0     -- m/s2: braking assumed for the straight run-out before a turn it is too fast for
M.TRAIL_SWEEP_REACH_M = 45.0   -- m: a unit this close behind the suspect sweeps across to its line instead ...
M.TRAIL_SWEEP_AHEAD_S = 1.5    -- s of its speed: ... and joins that line no nearer than this
M.TRAIL_SWEEP_SHORT_M = 4.0    -- m short of the suspect the wall check for the sweep ends (not its car)
M.TRAIL_ARRIVED_M = 15.0       -- m: this close to where the road passes the tracks the road corridor has done its job
M.TRAIL_CROSS_NEAR_M = 25.0    -- m: a unit this close to where the road passes the tracks leaves the road for them
M.TRAIL_CROSS_MAX_M = 200.0    -- m: ... if they are no further away than this
M.TRAIL_CROSS_SPEED = 10.0     -- m/s cap on the way across to the tracks (ground nobody has driven)
M.TRAIL_SPEED_SHARE = 1.15     -- speed cap on the tracks: this share of what the suspect drove there ...
M.TRAIL_SPEED_EXTRA = 2.0      -- ... plus this, m/s (enough to catch up, on ground nobody else has tested)
M.TRAIL_AHEAD_S = 3.0          -- s of the suspect's speed the corridor runs on beyond it, off-road ...
M.TRAIL_AHEAD_MIN_M = 40.0     -- ... and at least this far
M.JUNCTION_LOOK_S = 4.0        -- s of the suspect's speed ahead of it within which a junction counts ...
M.JUNCTION_LOOK_MIN_M = 60.0   -- ... and at least this far
M.JUNCTION_MIN_ANGLE = math.rad(25)   -- a road leaving at less than this is no turn worth slowing for
M.JUNCTION_MAX_ANGLE = math.rad(135)  -- ... and one at more than this is the way back
M.JUNCTION_CAR_WIDTH_M = 2.8   -- m of a road's width a car and its margins take up
M.JUNCTION_ALAT = 6.0          -- m/s^2 sideways for the unit through a turn it must be ready for
M.JUNCTION_LINE_FACTOR = 1.4   -- the line actually driven is this much tighter than the widest arc
M.JUNCTION_SUSPECT_ALAT = 10.0 -- m/s^2: what the suspect might manage through the turn ...
M.JUNCTION_SUSPECT_BRAKE = 11.0 -- ... and braking into it
M.JUNCTION_ZONE_M = 10.0       -- m each side of a junction over which its speed cap holds
M.MIN_POINT_GAP_M = 1.0        -- m: points closer than this to their predecessor are dropped
M.MIN_LENGTH_M = 15.0          -- m: a shorter corridor is no corridor
M.OBSTACLE_MARGIN_M = 1.0      -- m beside the corridor's edge within which a car still counts
M.OBSTACLE_BEHIND_M = 2.0      -- m behind the unit within which a car still counts
M.OBSTACLE_REACH_M = 250.0     -- m ahead of the unit (default)
M.OBSTACLE_SWEEP_S = 1.0       -- s of a car's sideways motion across the corridor counted as taken (it moves into it)
M.TURN_LOOK_M = 200.0          -- m around a unit about to turn round within which moving cars are looked at ...
M.TURN_CLEAR_S = 4.0           -- ... and one that gets this close in time stops it from starting the turn ...
M.TURN_CLEAR_M = 10.0          -- ... (counting from this far away: the room the turn takes) ...
M.TURN_MOVING_MPS = 2.0        -- ... unless it is slower than this (parked, crawling, stopping)
M.MAX_OBSTACLES = 8
M.DEFAULT_CAR = { length = 4.6, width = 1.9 }
M.PROBE_HEIGHT_M = 0.8         -- m above the road: bumper height, clear of kerbs
M.PROBE_MARGIN_M = 0.3         -- m kept from a wall the probe found
M.PROBE_MIN_ROOM_M = 1.2       -- m: never report less (a probe that starts inside something)
M.GROUND_DROP_SLOPE = 0.35     -- m of drop per m out from the tracks that is a ditch or a steep drop (~19 deg) ...
M.GROUND_RISE_SLOPE = 0.6      -- ... and of rise that is a bank too steep to drive along (~31 deg)
M.GROUND_MIN_ROOM_M = 1.0      -- m of room left on a side that falls or rises steeply right beside the tracks
M.GROUND_ABOVE_TRACK_M = 0.5   -- m: a centre ray that stops this far above the corridor point (the suspect's car
                               -- height there) hit a branch or a sign, not the ground: that point is skipped
-- Turning round in the road (uTurn below; Greyson 2026-12-11: U-turns took too long, cops backed up and made
-- three-point turns where the road was wide):
M.U_TURN_EDGE_M = 1.0          -- m beyond the road graph's half-width a U-turn may use (kerb, verge) [unverified]
M.U_TURN_BODY_M = 1.4          -- m from the car's centre to its side plus the race driver's edge margin
M.U_TURN_MIN_R = 6.0           -- m: tightest circle the race driver's car follows (2.9 m wheelbase at 0.55 rad of
                               -- lock puts the front axle on 5.6 m)
M.U_TURN_MAX_R = 9.0           -- m: no wider than this on a wide road
M.U_TURN_MAX_SPEED = 15.0      -- m/s: faster than this the unit does not turn round here
M.U_TURN_MAX_ANGLE = 0.6       -- rad between the unit's heading and its road beyond which it is not driving along it
M.U_TURN_DECEL = 5.0           -- m/s^2: the lead-in is long enough to slow down at this ...
M.U_TURN_ALAT = 5.0            -- ... to the turn's speed at this lateral acceleration
M.U_TURN_SHIFT_SLOPE = 0.25    -- m sideways per m along when the lead-in moves over to the right-hand edge
M.U_TURN_LEAD_MIN_M = 4.0      -- m of lead-in at least
M.U_TURN_TAIL_M = 30.0         -- m of road straight back after the turn
M.U_TURN_ROOM_M = 1.7          -- m of room each side of the turn's centre line (0.3 m of play for the car)
M.U_TURN_STEP_RAD = 0.2        -- rad of the circle between two corridor points
M.U_TURN_STEP_M = 4.0          -- m between corridor points on the straight parts

local sqrt, max, min = math.sqrt, math.max, math.min
local abs, cos, sin, pi = math.abs, math.cos, math.sin, math.pi

local function unit2(x, y)
  local l = sqrt(x * x + y * y)
  if l < 1e-9 then return 0, 0, 0 end
  return x / l, y / l, l
end

local function dist(a, b)
  return sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end

-- May a car legally drive along link l out of node `from`? (One-way edges only from their inNode.)
local function legal(l, from)
  return not l.oneWay or l.inNode == nil or l.inNode == from
end

local function linkBetween(a, b)
  for _, l in ipairs(a.links) do
    if l.to == b.name then return l end
  end
  return nil
end

-- Weighted length of driving a -> b (b need not be linked to a: then it is the plain distance).
local function legCost(a, b, length)
  local l = linkBetween(a, b)
  if l and not legal(l, a.name) then
    return length * M.WRONG_WAY_FACTOR
  end
  return length
end

-- Binary heap of { cost, node } ----------------------------------------------------------------------

local function heapPush(h, cost, node)
  local i = #h + 1
  h[i] = { cost, node }
  while i > 1 do
    local p = math.floor(i / 2)
    if h[p][1] <= h[i][1] then break end
    h[p], h[i] = h[i], h[p]
    i = p
  end
end

local function heapPop(h)
  local top, n = h[1], #h
  if not top then return nil end
  h[1] = h[n]
  h[n] = nil
  n = n - 1
  local i = 1
  while true do
    local l, r, s = 2 * i, 2 * i + 1, i
    if l <= n and h[l][1] < h[s][1] then s = l end
    if r <= n and h[r][1] < h[s][1] then s = r end
    if s == i then break end
    h[s], h[i] = h[i], h[s]
    i = s
  end
  return top[1], top[2]
end

-- Route --------------------------------------------------------------------------------------------

--- The shortest way over the road graph.
--   from = { pos, dir, n1, n2 }: the unit and the closest road edge to it (n2 optional)
--   to   = { pos, vel (optional), n1, n2 }: the suspect and its closest road edge, or { node = name }
--   opts = { maxLength (m, weighted), maxExpansions }
-- Returns { names = road nodes in driving order (empty: straight along the unit's own stretch),
--   length (m, real), uTurn (the way starts behind the unit), headOn (the suspect drives towards the
--   unit's line of arrival) }, or nil and "noRoad" / "noRoute".
function M.route(index, from, to, opts)
  opts = opts or {}
  local maxLength, maxExp = opts.maxLength or M.MAX_ROUTE_M, opts.maxExpansions or M.MAX_EXPANSIONS
  local a, b = from.n1 and index.byName[from.n1], from.n2 and index.byName[from.n2]
  if not a then a, b = b, nil end
  if b == a then b = nil end
  local goalNode = to.node and index.byName[to.node]
  local c, d = to.n1 and index.byName[to.n1], to.n2 and index.byName[to.n2]
  if not c then c, d = d, nil end
  if d == c then d = nil end
  if not a or not (goalNode or c) then
    return nil, "noRoad"
  end
  local pos = from.pos
  local hx, hy = unit2(from.dir.x, from.dir.y)

  -- Where the way ends: at a node, or on the suspect's stretch (from either of its ends).
  local tails = {}
  if goalNode then
    tails[goalNode.name] = { cost = 0, length = 0 }
  else
    for _, n in ipairs({ c, d }) do
      local other = n == c and d or c
      local len = dist(n, to.pos)
      -- Driving n -> suspect goes along n -> other.
      tails[n.name] = { cost = other and legCost(n, other, len) or len, length = len }
    end
  end

  local best = nil -- { cost, length, last (node name or nil), firstBehind }
  local function offer(cost, length, last, behind)
    if cost <= maxLength and (not best or cost < best.cost) then
      best = { cost = cost, length = length, last = last, behind = behind }
    end
  end

  -- Straight along the unit's own stretch (both on the same piece of road).
  local sameStretch = not goalNode and b ~= nil and ((c == a and d == b) or (c == b and d == a))
  if sameStretch then
    local len = dist(pos, to.pos)
    local ahead = (to.pos.x - pos.x) * hx + (to.pos.y - pos.y) * hy
    local behind = ahead < 0
    local toward = ((b.x - a.x) * hx + (b.y - a.y) * hy) >= 0
    local n1, n2 = toward and a or b, toward and b or a
    if behind then n1, n2 = n2, n1 end
    offer(legCost(n1, n2, len) + (behind and M.U_TURN_PENALTY_M or 0), len, nil, behind)
  end

  local cost, length, prev, behindOf, done = {}, {}, {}, {}, {}
  local heap = {}
  -- A*: the heap is ordered by cost so far plus the straight line to the goal, which no way can beat
  -- (every leg costs at least its length), so the search heads for the suspect instead of spreading
  -- over every block of a street grid.
  local goal = goalNode or to.pos
  local function toGoal(n)
    return dist(n, goal)
  end
  -- Is a point behind the unit (it would have to turn round to drive there)?
  local function behindUnit(p)
    local ex, ey, len = unit2(p.x - pos.x, p.y - pos.y)
    return len > 1 and (ex * hx + ey * hy) < M.BEHIND_COS
  end
  local function seed(n, w, len, via, behind)
    if w < (cost[n.name] or math.huge) then
      cost[n.name], length[n.name], prev[n.name], behindOf[n.name] = w, len, via, behind
      heapPush(heap, w + toGoal(n), n)
    end
  end
  local far = {} -- first nodes reached along the unit's own stretch (not through a junction it stands at)
  for _, n in ipairs({ a, b }) do
    local other = n == a and b or a
    local len = dist(n, pos)
    local w = other and legCost(other, n, len) or len
    if len > M.NEAR_NODE_M then
      local behind = behindUnit(n)
      seed(n, w + (behind and M.U_TURN_PENALTY_M or 0), len, nil, behind)
      far[n.name] = true
    else
      -- At a junction (or the end of its stretch): the closest road says little about where the unit is
      -- heading, so it may leave by any road of the node, judged by where that road leads.
      local tail = tails[n.name]
      if tail and not sameStretch then
        local behind = to.pos and behindUnit(to.pos) or false
        offer(w + tail.cost + (behind and M.U_TURN_PENALTY_M or 0), len + tail.length, n.name, behind)
      end
      cost[n.name], length[n.name], done[n.name] = math.min(cost[n.name] or math.huge, w), len, true
      for _, l in ipairs(n.links) do
        local nxt = index.byName[l.to]
        if nxt then
          local step = dist(n, nxt)
          local behind = behindUnit(nxt)
          seed(nxt, w + (legal(l, n.name) and step or step * M.WRONG_WAY_FACTOR)
            + (behind and M.U_TURN_PENALTY_M or 0), len + step, n.name, behind)
        end
      end
    end
  end
  local expansions = 0
  while true do
    local estimate, node = heapPop(heap)
    if not estimate or (best and estimate >= best.cost) or estimate > maxLength or expansions >= maxExp then
      break
    end
    if not done[node.name] then
      local w = cost[node.name]
      done[node.name] = true
      expansions = expansions + 1
      -- The first node is reached along the unit's own stretch: from there, neither back along that
      -- stretch to its other end nor back to a suspect on it (both would be turning round in the road).
      local firstNode = far[node.name] == true and prev[node.name] == nil
      local tail = tails[node.name]
      if tail and not (firstNode and sameStretch) then
        offer(w + tail.cost, length[node.name] + tail.length, node.name, behindOf[node.name])
      end
      for _, l in ipairs(node.links) do
        local nxt = index.byName[l.to]
        local back = firstNode and (nxt == a or nxt == b)
        if nxt and not done[nxt.name] and not back then
          local len = dist(node, nxt)
          local nw = w + (legal(l, node.name) and len or len * M.WRONG_WAY_FACTOR)
          if nw < (cost[nxt.name] or math.huge) then
            cost[nxt.name], length[nxt.name] = nw, length[node.name] + len
            prev[nxt.name], behindOf[nxt.name] = node.name, behindOf[node.name]
            heapPush(heap, nw + toGoal(nxt), nxt)
          end
        end
      end
    end
  end
  if not best then
    return nil, "noRoute"
  end
  local names = {}
  local name = best.last
  while name do
    table.insert(names, 1, name)
    name = prev[name]
  end
  local headOn = false
  if to.vel and to.pos then
    local lastNode = best.last and index.byName[best.last]
    local fx, fy = (lastNode or pos).x, (lastNode or pos).y
    local ax, ay, len = unit2(to.pos.x - fx, to.pos.y - fy)
    if len < 1 then ax, ay = hx, hy end
    headOn = (to.vel.x * ax + to.vel.y * ay) < -M.HEAD_ON_SPEED
  end
  return { names = names, length = best.length, uTurn = best.behind == true, headOn = headOn }
end

-- Corridor points -----------------------------------------------------------------------------------

local function push(pts, x, y, z, wl, wr, cap)
  local last = pts[#pts]
  if last and sqrt((x - last.x) ^ 2 + (y - last.y) ^ 2) < M.MIN_POINT_GAP_M then
    return false
  end
  pts[#pts + 1] = { x = x, y = y, z = z or 0, wl = wl, wr = wr, cap = cap or 0 }
  return true
end

-- Cut the point list at `limit` metres of arc and flatten it. Returns flat, length.
local function finish(pts, limit)
  local flat, arc = {}, 0
  for i, p in ipairs(pts) do
    local q = p
    if i > 1 then
      local prev = pts[i - 1]
      local seg = dist(prev, p)
      if arc + seg > limit then
        local u = (limit - arc) / seg
        q = { x = prev.x + (p.x - prev.x) * u, y = prev.y + (p.y - prev.y) * u, z = prev.z + (p.z - prev.z) * u,
          wl = prev.wl + (p.wl - prev.wl) * u, wr = prev.wr + (p.wr - prev.wr) * u, cap = p.cap }
        seg = limit - arc
      end
      arc = arc + seg
    end
    local n = #flat
    flat[n + 1], flat[n + 2], flat[n + 3], flat[n + 4], flat[n + 5], flat[n + 6] = q.x, q.y, q.z, q.wl, q.wr, q.cap
    if q ~= p then break end
  end
  return flat, arc
end

local function arcOf(pts)
  local arc = 0
  for i = 2, #pts do arc = arc + dist(pts[i - 1], pts[i]) end
  return arc
end

-- Closest point of the corridor's centre line to (x, y): arc position, distance, room on that side.
local function locate(flat, x, y)
  local bestS, bestD, bestRoom, bestEx, bestEy
  local arc = 0
  for i = 1, #flat - 6, 6 do
    local ax, ay, bx, by = flat[i], flat[i + 1], flat[i + 6], flat[i + 7]
    local ex, ey, len = unit2(bx - ax, by - ay)
    if len > 1e-6 then
      local t = max(0, min(len, (x - ax) * ex + (y - ay) * ey))
      local cx, cy = ax + ex * t, ay + ey * t
      local d = sqrt((x - cx) ^ 2 + (y - cy) ^ 2)
      if not bestD or d < bestD then
        local left = (ex * (y - ay) - ey * (x - ax)) >= 0
        local k = left and 3 or 4
        local u = t / len
        bestS, bestD, bestRoom = arc + t, d, flat[i + k] + (flat[i + 6 + k] - flat[i + k]) * u
        bestEx, bestEy = ex, ey
      end
      arc = arc + len
    end
  end
  return bestS, bestD, bestRoom, bestEx, bestEy
end

--- The speed (m/s) at which a turn of `angle` (rad) can be taken at a junction of roads `radius` m
-- wide each side: the widest arc that fits (outside edge, apex, outside edge), driven at a cautious
-- sideways acceleration. math.huge for hardly a turn.
function M.junctionSpeed(angle, radius, alat)
  if angle < M.JUNCTION_MIN_ANGLE then
    return math.huge
  end
  local usable = max(1, 2 * radius - M.JUNCTION_CAR_WIDTH_M)
  local arcRadius = usable / (1 - math.cos(angle / 2))
  return sqrt((alat or M.JUNCTION_ALAT) * arcRadius / M.JUNCTION_LINE_FACTOR)
end

-- The speed a unit should be down to at road node `node` ahead of the suspect, so that it can follow
-- whichever way the suspect goes there: the slowest turn-off (other than the predicted way on, which
-- the corridor has anyway) that the suspect is still slow enough to take. 0: no cap.
--   before = the path point before the node, nextName = the node the prediction goes on to,
--   speed = the suspect's speed, d = its distance to the node along the road
local function junctionCap(index, node, before, nextName, speed, d)
  local ix, iy, len = unit2(node.x - before.x, node.y - before.y)
  if len < 1e-6 then
    return 0
  end
  local cap = math.huge
  for _, l in ipairs(node.links) do
    local nb = index.byName[l.to]
    if nb and l.to ~= nextName then
      local ex, ey = unit2(nb.x - node.x, nb.y - node.y)
      local angle = math.acos(max(-1, min(1, ex * ix + ey * iy)))
      if angle >= M.JUNCTION_MIN_ANGLE and angle <= M.JUNCTION_MAX_ANGLE then
        local radius = min(node.radius, nb.radius)
        -- Can the suspect still slow down enough for it (braking hard, cornering on the limit)?
        local limit = M.junctionSpeed(angle, radius, M.JUNCTION_SUSPECT_ALAT * M.JUNCTION_LINE_FACTOR)
        if speed * speed - 2 * M.JUNCTION_SUSPECT_BRAKE * d <= limit * limit then
          cap = min(cap, M.junctionSpeed(angle, radius))
        end
      end
    end
  end
  return cap < math.huge and cap or 0
end

-- Distance (m) from point p to the segment a-b (2D).
local function toSegment(p, a, b)
  local ex, ey = b.x - a.x, b.y - a.y
  local len2 = ex * ex + ey * ey
  local t = len2 > 1e-9 and max(0, min(1, ((p.x - a.x) * ex + (p.y - a.y) * ey) / len2)) or 0
  return sqrt((p.x - a.x - ex * t) ^ 2 + (p.y - a.y - ey * t) ^ 2)
end

-- Is the suspect driving away from its closest road stretch (and already clear of its edge)? A car that
-- turns off the road is followed on its tracks at once; one on the verge alongside the road is not.
-- A car that darts off at a steep angle is followed from the edge on: a unit close behind it is otherwise
-- past the place where the tracks turn off before it is told, and swings wide over ground nobody has
-- driven. A car that runs wide out of a bend crosses the edge at a shallow angle and is not a dart.
local function leavingRoad(index, s)
  local out = s.roadDist or 0
  if out <= M.OFFROAD_DART_M or not s.vel then return false end
  local a, b = s.n1 and index.byName[s.n1], s.n2 and index.byName[s.n2]
  if not a or not b then return false end
  local ex, ey = b.x - a.x, b.y - a.y
  local len2 = ex * ex + ey * ey
  if len2 < 1e-9 then return false end
  local t = max(0, min(1, ((s.pos.x - a.x) * ex + (s.pos.y - a.y) * ey) / len2))
  local ox, oy = unit2(s.pos.x - (a.x + ex * t), s.pos.y - (a.y + ey * t))
  local away = s.vel.x * ox + s.vel.y * oy
  if out > M.OFFROAD_LEAVING_M then
    return away > M.OFFROAD_LEAVING_SPEED
  end
  local speed = sqrt(s.vel.x * s.vel.x + s.vel.y * s.vel.y)
  return away > M.OFFROAD_DART_SPEED and away > M.OFFROAD_DART_SHARE * speed
end

--- Has the suspect left the road, by the rules a corridor is built on (far outside it, or heading away from
-- it beyond its edge)? For the glue: a unit that is on a road corridor then needs a new one at once.
--   s = { pos, vel, n1, n2, roadDist } or nil
function M.leftRoad(index, s)
  if not s then return false end
  return (s.roadDist or 0) > M.OFFROAD_SUSPECT_M or leavingRoad(index, s)
end

-- The suspect's tracks as a corridor.
-- A unit that reaches the tracks faster than their cap cannot obey it on the spot: braking flat out while
-- it turns onto them spins it. The caps start from what it can reach at TRAIL_EASE_DECEL and come down to
-- the tracks' own over the distance that takes. pts[1] lies `back` m behind the unit.
local function easeCaps(pts, back, speed)
  local v2, a = speed * speed, M.TRAIL_EASE_DECEL
  local out = { pts[1] }
  local arc = -back
  for i = 2, #pts do
    local p, q = pts[i - 1], pts[i]
    local len = dist(p, q)
    local n = 1
    if q.cap > 0 and v2 - 2 * a * max(0, arc) > q.cap * q.cap and len > M.TRAIL_EASE_STEP_M then
      n = math.ceil(len / M.TRAIL_EASE_STEP_M)
    end
    for k = 1, n do
      local f = k / n
      local reach = sqrt(max(0, v2 - 2 * a * max(0, arc + len * f)))
      out[#out + 1] = { x = p.x + (q.x - p.x) * f, y = p.y + (q.y - p.y) * f, z = p.z + (q.z - p.z) * f,
        wl = p.wl + (q.wl - p.wl) * f, wr = p.wr + (q.wr - p.wr) * f, cap = q.cap > 0 and max(q.cap, reach) or 0 }
    end
    arc = arc + len
  end
  return out
end

-- The crumb of `trail` nearest to pos (a newer one wins a near tie) and its distance.
local function nearestCrumb(trail, pos)
  local best, bestD
  for i = #trail, 1, -1 do
    local d = dist(pos, trail[i])
    if not bestD or d < bestD - M.TRAIL_TIE_M then best, bestD = i, d end
  end
  return best, bestD
end

-- The crumb where a unit at `o`, heading (hx, hy), joins the tracks, how far the nearest crumb is and how
-- far beside the tracks it is:
-- the nearest one (the next if that lies behind it), moved on along the tracks for a unit that is beside
-- them, so that it joins at a shallow angle (a square turn onto them costs all its speed and swings it
-- wide over ground nobody has driven).
local function joinCrumb(trail, o, hx, hy)
  local best, bestD = nearestCrumb(trail, o)
  if not best then return nil end
  local c = trail[best]
  if (c.x - o.x) * hx + (c.y - o.y) * hy < 0 and best < #trail then
    best = best + 1 -- the nearest crumb is behind the unit: start with the next one
  end
  local beside = math.huge
  if best > 1 then beside = toSegment(o, trail[best - 1], trail[best]) end
  if best < #trail then beside = min(beside, toSegment(o, trail[best], trail[best + 1])) end
  -- (A unit that has not reached the start of the tracks yet goes to their first crumb: they begin there.)
  local a, b = trail[1], trail[2]
  local before = best == 1 and b ~= nil and (o.x - a.x) * (b.x - a.x) + (o.y - a.y) * (b.y - a.y) < 0
  if beside < math.huge and not before then
    local want = min(M.TRAIL_JOIN_MAX_M, M.TRAIL_JOIN_SLOPE * beside)
    while best < #trail and sqrt(max(0, dist(o, trail[best]) ^ 2 - beside * beside)) < want do
      best = best + 1
    end
  end
  return best, bestD, beside
end

-- The suspect's tracks as a corridor. `cross` = index of the crumb to drive straight to from far away
-- (slowly, over ground nobody has driven); without it the tracks must be within TRAIL_REACH_M.
-- A corridor turns towards the tracks right where the unit is, and a fast unit cannot follow a turn that
-- starts under its wheels (TRAIL_KINK_K): it gets nil, "fast"; or, with `runOut`, a corridor that first runs
-- straight on for the distance it takes to slow down and turns towards the tracks from there; or, with
-- runOut = "sweep" (a unit right behind the suspect, wrong-footed by its turn), one that runs from where it
-- is across to the suspect's line well ahead: wide of the tracks for a moment, over ground the caller has
-- checked for walls, and without losing the suspect. (No straight piece first: the race driver sets up for
-- the turn behind it by steering away from the tracks, and every new corridor would put it off again.)
local function trailCorridor(u, s, trail, horizon, back, cross, runOut)
  local hx, hy = unit2(u.dir.x, u.dir.y)
  local best = cross
  local sweep = nil
  local ox, oy = u.pos.x, u.pos.y -- where the corridor turns towards the tracks
  -- A unit close behind the suspect has passed the newest crumbs by the time it turns towards the tracks.
  -- Crumbs near that place and behind it are no way on (a corridor back to one is a hairpin): it goes for
  -- the first one ahead, or straight for the suspect (index #trail + 1). Crumbs further away are left
  -- alone: tracks that loop back are followed, not cut short.
  local function behind(p)
    return (p.x - ox) * hx + (p.y - oy) * hy < 0
  end
  local near = 0 -- m: a sweep leaves out what lies nearer to its turn than this, too
  local function skipped(p)
    return behind(p) or dist({ x = ox, y = oy }, p) < near
  end
  local function passed(from)
    local k = from
    while k <= #trail and skipped(trail[k]) and dist({ x = ox, y = oy }, trail[k]) <= M.TRAIL_JOIN_MAX_M do
      k = k + 1
    end
    if k <= #trail and behind(trail[k]) then
      return from
    end
    return k
  end
  if not cross then
    local bestD, beside
    best, bestD, beside = joinCrumb(trail, u.pos, hx, hy)
    if not best or bestD > M.TRAIL_REACH_M then
      return nil, "noTrail"
    end
    best = passed(best)
    -- (A unit on the tracks has their bends ahead of it in its corridor and brakes for them in time.)
    local speed = u.speed or 0
    local join = trail[best] or s.pos
    local jx, jy, len = unit2(join.x - ox, join.y - oy)
    if beside > M.TRAIL_ROOM_M and speed > M.TRAIL_KINK_FREE_SPEED and len > M.MIN_POINT_GAP_M
        and math.acos(max(-1, min(1, jx * hx + jy * hy))) > M.TRAIL_KINK_K / speed then
      if not runOut then
        return nil, "fast"
      end
      if runOut == "sweep" then
        near = speed * M.TRAIL_SWEEP_AHEAD_S
        sweep = true
        best = passed(best)
      else
        local run = (speed * speed - M.TRAIL_KINK_FREE_SPEED ^ 2) / (2 * M.TRAIL_RUNOUT_DECEL)
        ox, oy = ox + hx * run, oy + hy * run
        best = passed(joinCrumb(trail, { x = ox, y = oy }, hx, hy))
      end
    end
  end
  local room = M.TRAIL_ROOM_M
  local function capOf(v)
    return max(0, v or 0) * M.TRAIL_SPEED_SHARE + M.TRAIL_SPEED_EXTRA
  end
  local pts = {}
  local slow = cross and M.TRAIL_CROSS_SPEED or 0
  push(pts, u.pos.x - hx * back, u.pos.y - hy * back, u.pos.z, room, room, slow)
  if cross or ox ~= u.pos.x or oy ~= u.pos.y then push(pts, ox, oy, u.pos.z, room, room, slow) end
  for i = best, #trail do
    local p = trail[i]
    push(pts, p.x, p.y, p.z, room, room, (cross and i == best) and min(slow, capOf(p.v)) or capOf(p.v))
  end
  local toSuspect
  if best > #trail and not cross and skipped(s.pos) then
    -- Beside the suspect or past it by then: on to where it is going, not back to where it is.
    toSuspect = dist(u.pos, s.pos)
  else
    push(pts, s.pos.x, s.pos.y, s.pos.z, room, room, capOf(s.speed))
    toSuspect = arcOf(pts) - back
  end
  local dx, dy = unit2(s.dir.x, s.dir.y)
  local on = max(M.TRAIL_AHEAD_MIN_M, (s.speed or 0) * M.TRAIL_AHEAD_S)
  push(pts, s.pos.x + dx * on, s.pos.y + dy * on, s.pos.z, room, room, capOf(s.speed))
  pts = easeCaps(pts, back, u.speed or 0)
  local flat, length = finish(pts, back + horizon)
  if #flat < 12 or length < M.MIN_LENGTH_M then
    return nil, "short"
  end
  return flat, { kind = "trail", length = length, toSuspect = toSuspect, vEnd = 0, headOn = false,
    approach = false, cross = cross ~= nil or nil, sweep = sweep }
end

-- May a unit that is too fast to turn onto the tracks where it is sweep across to the suspect's line? Only
-- right behind the suspect, with the suspect ahead of it and no wall on the way across.
local function maySweep(u, s, clear)
  local gap = dist(u.pos, s.pos)
  if gap > M.TRAIL_SWEEP_REACH_M or gap < 1e-3 then return false end
  local tx, ty = (s.pos.x - u.pos.x) / gap, (s.pos.y - u.pos.y) / gap
  if tx * u.dir.x + ty * u.dir.y <= 0 then return false end
  if not clear then return true end
  local reach = max(0, gap - M.TRAIL_SWEEP_SHORT_M)
  return clear(u.pos, { x = u.pos.x + tx * reach, y = u.pos.y + ty * reach, z = s.pos.z }) == true
end

-- Is the unit right behind the suspect and in line with it, while the suspect drives beside the road as the
-- map knows it (a lane or shoulder the road graph does not cover, a verge), or along its edge?
-- Then the suspect's own line is
-- the corridor: where it drives is ground that can be driven, and the map's road may lie beyond a wall.
-- (In game, 2026-12-10: a unit placed 8 m behind the player on a highway was sent to the map's road at
-- full lock, into the wall, at every speed tried.)
-- Is the unit on the suspect's tracks, with tracks that run unbroken from there to the suspect?
local function onTracks(u, s, trail)
  if not trail or #trail < 2 or dist(trail[#trail], s.pos) > M.IN_LINE_CRUMB_GAP_M then return false end
  local best, bestD = nil, M.IN_LINE_SIDE_M
  for i = #trail - 1, 1, -1 do
    if dist(trail[i], trail[i + 1]) > M.IN_LINE_CRUMB_GAP_M then break end -- a hole: out of sight there
    local d = toSegment(u.pos, trail[i], trail[i + 1])
    if d <= bestD then best, bestD = i, d end
    if dist(trail[i], s.pos) > M.IN_LINE_TRACKS_REACH_M then break end
  end
  if not best then return false end
  local tx, ty = unit2(trail[best + 1].x - trail[best].x, trail[best + 1].y - trail[best].y)
  return tx * u.dir.x + ty * u.dir.y > 0
end

-- Beside the road as the map knows it, or within IN_LINE_EDGE_M of its edge? c = { pos, n1, n2, roadDist }.
local function besideRoad(index, c)
  if (c.roadDist or 0) > 0 then return true end
  local a, b = c.n1 and index.byName[c.n1], c.n2 and index.byName[c.n2]
  if not a or not b then return false end
  local ex, ey = b.x - a.x, b.y - a.y
  local len2 = ex * ex + ey * ey
  local t = len2 > 1e-9 and max(0, min(1, ((c.pos.x - a.x) * ex + (c.pos.y - a.y) * ey) / len2)) or 0
  local radius = a.radius + (b.radius - a.radius) * t
  return toSegment(c.pos, a, b) > radius - M.IN_LINE_EDGE_M
end

local function inItsTracks(index, u, s, trail)
  if not besideRoad(index, s) then return false end
  local dx, dy = unit2(s.dir.x, s.dir.y)
  local rx, ry = s.pos.x - u.pos.x, s.pos.y - u.pos.y
  local along, side = rx * dx + ry * dy, math.abs(rx * dy - ry * dx)
  if along > 0 and along <= M.IN_LINE_REACH_M and side <= M.IN_LINE_SIDE_M
      and dx * u.dir.x + dy * u.dir.y > 0 then
    return true
  end
  -- Further back (the suspect has pulled away): as long as it is on the suspect's tracks. Sent over to the
  -- map's road from there, it braked to walking pace on the way across and lost the suspect.
  return besideRoad(index, u) and onTracks(u, s, trail)
end

--- Build a corridor for one unit.
--   inp = {
--     unit    = { pos = {x, y, z}, dir = {x, y}, speed, n1, n2 (closest road edge), roadDist (m outside
--                 the road, optional) },
--     suspect = { pos, dir, vel = {x, y}, speed, n1, n2, roadDist, ahead = pog_chase_predict.path(...) }
--               or nil with goalNode = road node name to drive to,
--     trail   = { { x, y, z, v }, ... } the suspect's breadcrumbs, oldest first (optional),
--     horizon = m of corridor ahead of the unit, back = m of corridor behind it (default 8),
--     closestRoad = function(pos) -> n1, n2: the closest road stretch to a point (optional; with it a unit
--               far from an off-road suspect's tracks drives the road to where it passes them, then crosses),
--     clear   = function(from, to) -> false when a wall stands between two points (optional, for that crossing),
--     room    = function(node, tx, ty) -> roomLeft, roomRight (m) or nil for the node's radius; node is
--               a pog_chase_roads entry, (tx, ty) the direction of travel there (optional),
--     routeOpts = see M.route,
--   }
-- Returns flat = { x, y, z, roomLeft, roomRight, speedCap, ... } and meta = { kind = "road" | "trail",
-- length (m), toSuspect (m of corridor from the unit to the suspect, nil without one), headOn,
-- approach (starts with a leg onto the road), toTrail (a road corridor that leads to the tracks), cross (a
-- trail corridor that starts with a slow leg across to the tracks), sweep (a trail corridor straight across
-- to the suspect's line, for a unit right behind it that is past its turn-off), fallback (why a trail
-- corridor stands in for a road corridor: "noRoute" / "noRoad"), vEnd = 0 }; or nil and a reason.
function M.build(index, inp)
  local u, s = inp.unit, inp.suspect
  local horizon, back = inp.horizon or 200, inp.back or 8
  local toTrail = nil -- the road corridor leads to the suspect's tracks, not to the suspect
  if s and s.pos and s.dir and inItsTracks(index, u, s, inp.trail) then
    local tracks = (inp.trail and #inp.trail > 0) and inp.trail
      or { { x = s.pos.x, y = s.pos.y, z = s.pos.z, v = s.speed } }
    local flat, meta = trailCorridor(u, s, tracks, horizon, back)
    if flat then
      -- The corridor ends ahead of a suspect that is driving there: the unit may arrive at its speed. (With
      -- a standstill planned at the end, 3 s of the suspect's speed beyond it, the unit could not go faster
      -- than about 6 x its braking: some 40 m/s, and less than the suspect from there on.)
      meta.inLine, meta.vEnd = true, s.speed or 0
      return flat, meta
    end
  end
  if s and inp.trail and #inp.trail > 0 then
    local suspectOff = (s.roadDist or 0) > M.OFFROAD_SUSPECT_M
    if suspectOff or leavingRoad(index, s) or (u.roadDist or 0) > M.OFFROAD_UNIT_M then
      local flat, meta = trailCorridor(u, s, inp.trail, horizon, back)
      if flat then
        return flat, meta
      end
      local fast = meta == "fast"
      if fast and maySweep(u, s, inp.clear) then
        local across, how = trailCorridor(u, s, inp.trail, horizon, back, nil, "sweep")
        if across then
          return across, how
        end
      end
      local byRoad = inp.closestRoad and (u.roadDist or 0) <= M.OFFROAD_UNIT_M
      if fast and not (suspectOff and byRoad) then
        -- Too fast to turn onto them here and no road to slow down on: straight on first, then the turn.
        flat, meta = trailCorridor(u, s, inp.trail, horizon, back, nil, true)
        if flat then
          return flat, meta
        end
      end
      if suspectOff then
        if not ((meta == "noTrail" or fast) and inp.closestRoad) then
          return nil, meta
        end
        -- Too far from the tracks, or too fast to turn onto them: by road to where the road passes them
        -- (the corridor ends there, so the unit slows down); from there across to them.
        local entry = nearestCrumb(inp.trail, u.pos)
        local c = inp.trail[entry]
        local n1, n2 = inp.closestRoad(c)
        local a, b = n1 and index.byName[n1], n2 and index.byName[n2]
        if not a then a, b = b, nil end
        if not a then
          return nil, "noTrail"
        end
        local px, py = a.x, a.y
        if b then
          local ex, ey, len = unit2(b.x - a.x, b.y - a.y)
          local t = max(0, min(len, (c.x - a.x) * ex + (c.y - a.y) * ey))
          px, py = a.x + ex * t, a.y + ey * t
        end
        local hx0, hy0 = unit2(u.dir.x, u.dir.y)
        local toPlace = sqrt((u.pos.x - px) ^ 2 + (u.pos.y - py) ^ 2)
        if fast and (toPlace <= M.TRAIL_ARRIVED_M or (px - u.pos.x) * hx0 + (py - u.pos.y) * hy0 < 0) then
          -- At that place or past it: straight on for as long as it still brakes, then the turn to the tracks.
          return trailCorridor(u, s, inp.trail, horizon, back, nil, true)
        end
        local there = toPlace <= M.TRAIL_CROSS_NEAR_M
        if not fast and (there or (u.roadDist or 0) > M.OFFROAD_UNIT_M) then
          if dist(u.pos, c) > M.TRAIL_CROSS_MAX_M or (inp.clear and not inp.clear(u.pos, c)) then
            return nil, "noTrail"
          end
          return trailCorridor(u, s, inp.trail, horizon, back, entry)
        end
        s = { pos = { x = c.x, y = c.y, z = c.z }, dir = s.dir, vel = { x = 0, y = 0 }, speed = 0, n1 = n1, n2 = n2 }
        toTrail = true
      end
    end
  end

  local r, why = M.route(index, u, s or { node = inp.goalNode }, inp.routeOpts)
  if not r then
    -- No way over the road graph (it has gaps in the game, and the closest roads of two cars in line can
    -- differ): the suspect's tracks are a way too, for a unit near them with the suspect ahead of it.
    local sus = inp.suspect
    if sus and not toTrail and inp.trail and #inp.trail > 0
        and (sus.pos.x - u.pos.x) * u.dir.x + (sus.pos.y - u.pos.y) * u.dir.y > 0 then
      local flat, meta = trailCorridor(u, sus, inp.trail, horizon, back)
      if not flat and meta == "fast" and maySweep(u, sus, inp.clear) then
        flat, meta = trailCorridor(u, sus, inp.trail, horizon, back, nil, "sweep")
      end
      if flat then
        meta.fallback = why
        return flat, meta
      end
    end
    return nil, why
  end
  if r.uTurn then
    return nil, "uTurn"
  end
  local a, b = u.n1 and index.byName[u.n1], u.n2 and index.byName[u.n2]
  if not a then a, b = b, nil end
  local hx, hy = unit2(u.dir.x, u.dir.y)

  -- The road as a polyline of { x, y, z, wl, wr, cap, node }: the stretch the unit is on or came along,
  -- the route's nodes, then the suspect's end of it.
  local poly = {}
  local function addNode(node)
    local last = poly[#poly]
    if last and dist(last, node) < M.MIN_POINT_GAP_M then return end
    poly[#poly + 1] = { x = node.x, y = node.y, z = node.z, wl = node.radius, wr = node.radius, cap = 0,
      node = node }
  end
  local function addPoint(x, y, z, w)
    local last = poly[#poly]
    if last and sqrt((x - last.x) ^ 2 + (y - last.y) ^ 2) < M.MIN_POINT_GAP_M then return end
    poly[#poly + 1] = { x = x, y = y, z = z, wl = w, wr = w, cap = 0 }
  end
  local first = r.names[1] and index.byName[r.names[1]]
  local second = r.names[2] and index.byName[r.names[2]]
  local origin, toward
  local nearFirst = false
  if not first then
    -- Straight along the unit's own stretch: oriented the way the unit drives it.
    local fwd = b and ((b.x - a.x) * hx + (b.y - a.y) * hy) >= 0
    origin, toward = fwd and a or b, fwd and b or a
  elseif dist(first, u.pos) > M.NEAR_NODE_M then
    origin = (first == a) and b or a
    if origin == first then origin = nil end
  else
    -- At a junction the closest road may be any of its roads: the stretch the unit came along is the
    -- one that lies most behind it.
    nearFirst = true
  end
  -- The stretch behind the unit, far enough back for the corridor's start: with the unit just through
  -- a corner, that is the road into the corner, so the corridor keeps the corner's true shape.
  local function cameAlong(node, notNode)
    local best, bestDot = nil, 0
    for _, l in ipairs(node.links) do
      local nb = index.byName[l.to]
      if nb and nb ~= notNode then
        local ex, ey = unit2(nb.x - node.x, nb.y - node.y)
        local dot = ex * hx + ey * hy
        if dot < bestDot then best, bestDot = nb, dot end
      end
    end
    return best
  end
  if nearFirst then
    origin = cameAlong(first, second)
  end
  if origin and dist(origin, u.pos) < back + M.NEAR_NODE_M then
    local before = cameAlong(origin, first or toward)
    if before then addNode(before) end
  end
  if origin then addNode(origin) end
  local lead = #poly -- points behind the route's first node
  for _, name in ipairs(r.names) do
    addNode(index.byName[name])
  end

  local lastName = r.names[#r.names]
  if s then
    -- The suspect on the road: its position projected on the stretch it is driving.
    local c, d = s.n1 and index.byName[s.n1], s.n2 and index.byName[s.n2]
    if not c then c, d = d, nil end
    local sx, sy, sz = s.pos.x, s.pos.y, s.pos.z or 0
    if c and d then
      local gx, gy, len = unit2(d.x - c.x, d.y - c.y)
      if len > 1e-6 then
        local t = max(0, min(len, (s.pos.x - c.x) * gx + (s.pos.y - c.y) * gy))
        sx, sy, sz = c.x + gx * t, c.y + gy * t, c.z + (d.z - c.z) * t / len
      end
    end
    local ahead = s.ahead
    local moving = ahead and not ahead.standing and ahead.points and #ahead.points > 1
    if r.headOn or not moving then
      addPoint(sx, sy, sz, c and c.radius or 4)
      if not r.headOn and not toTrail then
        -- On to the end of the suspect's stretch, the way the unit arrives. (Not on the way to its tracks:
        -- that corridor ends where the road passes them, so the unit arrives there slowly.)
        local far = (c and c.name ~= lastName) and c or d
        if lastName == nil then far = toward end
        if far and far.name ~= lastName then addNode(far) end
      end
    else
      local reach = max(M.JUNCTION_LOOK_MIN_M, (s.speed or 0) * M.JUNCTION_LOOK_S)
      for i = 2, #ahead.points do
        local p = ahead.points[i]
        local node = p.node and index.byName[p.node]
        if node and p.node ~= lastName then
          addNode(node)
          local point = poly[#poly]
          if point.node == node and p.d <= reach then
            local nxt = ahead.points[i + 1]
            point.cap = junctionCap(index, node, ahead.points[i - 1], nxt and nxt.node, s.speed or 0, p.d)
          end
        end
      end
    end
  end
  if #poly < 2 then
    return nil, "short"
  end

  -- Walls: the room at each road node ahead, in the direction of travel there.
  if inp.room then
    for i = lead + 1, #poly do
      local p = poly[i]
      if p.node then
        local q, o = poly[i - 1], p
        if not q then q, o = p, poly[i + 1] end
        local tx, ty, len = unit2(o.x - q.x, o.y - q.y)
        if len > 0 then
          local l, rr = inp.room(p.node, tx, ty)
          p.wl, p.wr = l or p.wl, rr or p.wr
        end
      end
    end
  end

  -- A capped junction is capped only around itself (a cap holds for the whole stretch between two
  -- corridor points): fence it in with a free point each side.
  local fenced = {}
  for i, p in ipairs(poly) do
    local q, n = poly[i - 1], poly[i + 1]
    if p.cap > 0 and q then
      local ex, ey, len = unit2(p.x - q.x, p.y - q.y)
      if len > M.JUNCTION_ZONE_M + M.MIN_POINT_GAP_M then
        local t = (len - M.JUNCTION_ZONE_M) / len
        fenced[#fenced + 1] = { x = p.x - ex * M.JUNCTION_ZONE_M, y = p.y - ey * M.JUNCTION_ZONE_M,
          z = q.z + (p.z - q.z) * t, wl = q.wl + (p.wl - q.wl) * t, wr = q.wr + (p.wr - q.wr) * t, cap = 0 }
      end
    end
    fenced[#fenced + 1] = p
    if p.cap > 0 and n then
      local ex, ey, len = unit2(n.x - p.x, n.y - p.y)
      if len > M.JUNCTION_ZONE_M + M.MIN_POINT_GAP_M then
        local t = M.JUNCTION_ZONE_M / len
        fenced[#fenced + 1] = { x = p.x + ex * M.JUNCTION_ZONE_M, y = p.y + ey * M.JUNCTION_ZONE_M,
          z = p.z + (n.z - p.z) * t, wl = p.wl + (n.wl - p.wl) * t, wr = p.wr + (n.wr - p.wr) * t, cap = 0 }
      end
    end
  end

  -- Where the unit is on the first stretches of that road.
  local arcU, off, radius, segU = 0, math.huge, 4, 1
  local arc0 = 0
  for i = 1, min(lead + 1, #poly - 1) do
    local p, q = poly[i], poly[i + 1]
    local ex, ey, len = unit2(q.x - p.x, q.y - p.y)
    local t = (u.pos.x - p.x) * ex + (u.pos.y - p.y) * ey
    local tc = max(0, min(len, t))
    local dd = sqrt((u.pos.x - p.x - ex * tc) ^ 2 + (u.pos.y - p.y - ey * tc) ^ 2)
    if dd <= off then
      off, segU = dd, i
      arcU = arc0 + ((i == 1 and t < 0) and t or tc)
      local k = len > 0 and tc / len or 0
      radius = min(p.wl + (q.wl - p.wl) * k, p.wr + (q.wr - p.wr) * k)
    end
    arc0 = arc0 + len
  end

  -- Point of `poly` at arc position `at` (before its start: on its first stretch, extended back).
  local function polyAt(at)
    local arc = 0
    for i = 1, #poly - 1 do
      local p, q = poly[i], poly[i + 1]
      local len = dist(p, q)
      if at <= arc + len or i == #poly - 1 then
        local k = len > 0 and (at - arc) / len or 0
        local kc = max(0, min(1, k))
        return p.x + (q.x - p.x) * k, p.y + (q.y - p.y) * k, p.z + (q.z - p.z) * kc,
          p.wl + (q.wl - p.wl) * kc, p.wr + (q.wr - p.wr) * kc
      end
      arc = arc + len
    end
  end

  local pts = {}
  local approach = off > radius + M.APPROACH_MARGIN_M
  local from -- arc position after which the road's own points follow
  if approach then
    local room = M.OFFROAD_ROOM_M
    push(pts, u.pos.x - hx * back, u.pos.y - hy * back, u.pos.z, room, room, M.APPROACH_SPEED)
    push(pts, u.pos.x, u.pos.y, u.pos.z, room, room, M.APPROACH_SPEED)
    from = arcU
    -- Onto the road at a shallow angle, if that is before the stretch ends.
    local along = max(M.APPROACH_MIN_M, M.APPROACH_SLOPE * off)
    local stretchEnd = 0
    for i = 1, segU do stretchEnd = stretchEnd + dist(poly[i], poly[i + 1]) end
    if arcU + along < stretchEnd - M.MIN_POINT_GAP_M then
      local x, y, z, wl, wr = polyAt(arcU + along)
      push(pts, x, y, z, wl, wr, 0)
      from = arcU + along
    end
  else
    local x, y, z, wl, wr = polyAt(arcU - back)
    push(pts, x, y, z, wl, wr, 0)
    from = arcU - back
  end
  local arc = 0
  for i, p in ipairs(fenced) do
    if i > 1 then arc = arc + dist(fenced[i - 1], p) end
    if arc > from + M.MIN_POINT_GAP_M then
      push(pts, p.x, p.y, p.z, p.wl, p.wr, p.cap)
    end
  end

  local toSuspect
  if s then
    local flatNow = finish(pts, math.huge)
    local sSus = locate(flatNow, s.pos.x, s.pos.y)
    local sUnit = locate(flatNow, u.pos.x, u.pos.y)
    toSuspect = (sSus and sUnit) and (sSus - sUnit) or nil
  end
  local flat, length = finish(pts, back + horizon)
  if #flat < 12 or length < M.MIN_LENGTH_M then
    return nil, "short"
  end
  return flat, { kind = "road", length = length, toSuspect = toSuspect, headOn = r.headOn, approach = approach,
    vEnd = 0, nodes = #r.names, toTrail = toTrail }
end

-- Obstacles ----------------------------------------------------------------------------------------

--- Turn round in the road: for a unit whose way starts behind it (build's "uTurn") on a road wide enough to
-- turn in one sweep. A lead-in that moves over to the right-hand edge and slows down, a half circle to the
-- left across the road, then the road straight back. Returns flat, meta = { kind = "uTurn", length, vEnd,
-- back = { x, y } (the direction it drives off in), radius }, or nil and "noRoad" (no road stretch),
-- "fast" (faster than U_TURN_MAX_SPEED), "angle" (not driving along its road) or "narrow" (M.kTurnRoad: a
-- three-point turn). The road is taken as straight along the unit's stretch. A one-way road is no reason not to:
-- the route that starts behind the unit already accepted driving it the wrong way (WRONG_WAY_FACTOR), as police
-- in a pursuit do (in Greyson's 2026-12-11 run "oneWay" handed 90 turn-rounds to the game's AI).
function M.uTurn(index, u)
  local a, b = u.n1 and index.byName[u.n1], u.n2 and index.byName[u.n2]
  if not (a and b) or a == b then
    return nil, "noRoad"
  end
  local speed = u.speed or 0
  if speed > M.U_TURN_MAX_SPEED then
    return nil, "fast"
  end
  local ex, ey = unit2(b.x - a.x, b.y - a.y)
  local hx, hy = unit2(u.dir.x, u.dir.y)
  local along = ex * hx + ey * hy
  if along < 0 then ex, ey, along = -ex, -ey, -along end
  if along < cos(M.U_TURN_MAX_ANGLE) then
    return nil, "angle"
  end
  local rx, ry = ey, -ex -- right of the way it drives
  local s0 = (u.pos.x - a.x) * ex + (u.pos.y - a.y) * ey
  local l0 = (u.pos.x - a.x) * rx + (u.pos.y - a.y) * ry
  local w = min(a.radius or 0, b.radius or 0)
  local edge = w + M.U_TURN_EDGE_M - M.U_TURN_BODY_M -- furthest the car's centre may go from the road's middle
  local radius = min(M.U_TURN_MAX_R, edge)
  if radius < M.U_TURN_MIN_R then
    return nil, "narrow"
  end
  -- Start the circle where the unit is, if the far side then still fits; else further right first.
  local lStart = max(-edge + 2 * radius, min(edge, l0))
  local vTurn = sqrt(M.U_TURN_ALAT * radius)
  local lead = max(M.U_TURN_LEAD_MIN_M, (speed * speed - vTurn * vTurn) / (2 * M.U_TURN_DECEL),
    abs(lStart - l0) / M.U_TURN_SHIFT_SLOPE)
  local z, room = u.pos.z or 0, M.U_TURN_ROOM_M
  local pts = {}
  local function at(sv, lv, cap)
    push(pts, a.x + ex * sv + rx * lv, a.y + ey * sv + ry * lv, z, room, room, cap)
  end
  local n = math.max(1, math.floor(lead / M.U_TURN_STEP_M + 0.5))
  for i = 0, n do
    local k = i / n
    local ease = k * k * (3 - 2 * k) -- smooth start and end of the move over
    at(s0 + lead * k, l0 + (lStart - l0) * ease)
  end
  local sc, lc = s0 + lead, lStart - radius -- the circle's centre, left of the start
  local steps = math.ceil(pi / M.U_TURN_STEP_RAD)
  for i = 1, steps do
    local th = pi * i / steps
    at(sc + radius * sin(th), lc + radius * cos(th), vTurn)
  end
  local tail = math.max(1, math.floor(M.U_TURN_TAIL_M / M.U_TURN_STEP_M + 0.5))
  for i = 1, tail do
    at(sc - M.U_TURN_TAIL_M * i / tail, lStart - 2 * radius)
  end
  local flat, length = finish(pts, math.huge)
  return flat, { kind = "uTurn", length = length, vEnd = vTurn, back = { x = -ex, y = -ey }, radius = radius }
end

--- The road for a three-point turn (pog_lib/kturn) where uTurn says "narrow": a point on the middle of the
-- unit's road stretch, the way the unit points along it, the usable half-width (graph half-width plus
-- U_TURN_EDGE_M of kerb and verge). Returns { ax, ay, ex, ey, halfWidth }, or nil and "noRoad", "fast" or "angle".
function M.kTurnRoad(index, u)
  local a, b = u.n1 and index.byName[u.n1], u.n2 and index.byName[u.n2]
  if not (a and b) or a == b then
    return nil, "noRoad"
  end
  if (u.speed or 0) > M.U_TURN_MAX_SPEED then
    return nil, "fast"
  end
  local ex, ey = unit2(b.x - a.x, b.y - a.y)
  local hx, hy = unit2(u.dir.x, u.dir.y)
  local along = ex * hx + ey * hy
  if along < 0 then ex, ey, along = -ex, -ey, -along end
  if along < cos(M.U_TURN_MAX_ANGLE) then
    return nil, "angle"
  end
  return { ax = a.x, ay = a.y, ex = ex, ey = ey, halfWidth = min(a.radius or 0, b.radius or 0) + M.U_TURN_EDGE_M }
end

--- The cars the race driver must know about: those on or just beside the corridor ahead of the unit.
--   cars = { { x, y, vx, vy, hx, hy (heading, optional), length, width }, ... } (centres; the caller leaves out
--   the unit itself and a suspect it is not meant to pass); opts = { reach (m ahead, default
--   OBSTACLE_REACH_M), max }.
-- Returns at most MAX_OBSTACLES of them, nearest first, as { x, y, vx, vy, length, width } where length and
-- width are what the car takes up along and across the corridor there: a car turned across the road (turning
-- round, spun) is its length wide, and a car moving across it also takes the ground it sweeps in
-- OBSTACLE_SWEEP_S (its centre moved to the middle of that). The race driver only knows how fast a car moves
-- along its road; without this it planned to slip past a teammate turning round as if it were a parked car
-- 1.9 m wide, and hit it (Greyson's 2026-12-11 evening run, twice).
function M.obstacles(flat, cars, unitPos, opts)
  opts = opts or {}
  local reach = opts.reach or M.OBSTACLE_REACH_M
  local sUnit = locate(flat, unitPos.x, unitPos.y)
  if not sUnit then
    return {}
  end
  local found = {}
  for _, car in ipairs(cars or {}) do
    local s, d, room, ex, ey = locate(flat, car.x, car.y)
    local length, width = car.length or M.DEFAULT_CAR.length, car.width or M.DEFAULT_CAR.width
    local x, y, vx, vy = car.x, car.y, car.vx or 0, car.vy or 0
    if ex and car.hx and car.hy then
      local c, sn = math.abs(car.hx * ex + car.hy * ey), math.abs(car.hx * ey - car.hy * ex)
      length, width = length * c + width * sn, length * sn + width * c
    end
    if ex then
      local w = -vx * ey + vy * ex -- m/s across the corridor (to its left)
      local sweep = w * M.OBSTACLE_SWEEP_S
      width = width + math.abs(sweep)
      x, y = x - ey * sweep / 2, y + ex * sweep / 2
    end
    local along = s - sUnit
    if along > -M.OBSTACLE_BEHIND_M and along < reach and d < room + width / 2 + M.OBSTACLE_MARGIN_M then
      found[#found + 1] = { along = along, ob = { x = x, y = y, vx = vx, vy = vy, length = length,
        width = width } }
    end
  end
  table.sort(found, function(p, q) return p.along < q.along end)
  local out = {}
  for i = 1, min(#found, opts.max or M.MAX_OBSTACLES) do
    out[i] = found[i].ob
  end
  return out
end

--- Look before turning round: the first moving car that would get to the unit within TURN_CLEAR_S, from
-- behind in its lane or from ahead in the other one (a turn across the road blocks both), or one moving right
-- beside it. unit = { pos, dir }; cars = { { id, x, y, vx, vy }, ... } (the unit itself left out).
-- Returns that car and its time to arrive (s), or nil when the road is clear. (Greyson's 2026-12-11 evening run:
-- units pulled across the road to turn round in front of a teammate coming up at 80 mph.)
function M.turnTraffic(unit, cars)
  local best, bestEta
  for _, car in ipairs(cars or {}) do
    local rx, ry = car.x - unit.pos.x, car.y - unit.pos.y
    local d = sqrt(rx * rx + ry * ry)
    local vx, vy = car.vx or 0, car.vy or 0
    local speed = sqrt(vx * vx + vy * vy)
    if d <= M.TURN_LOOK_M and speed >= M.TURN_MOVING_MPS then
      local eta
      if d <= M.TURN_CLEAR_M then
        eta = 0
      else
        local closing = -(rx * vx + ry * vy) / d
        if closing >= M.TURN_MOVING_MPS then eta = (d - M.TURN_CLEAR_M) / closing end
      end
      if eta and eta < M.TURN_CLEAR_S and (not bestEta or eta < bestEta) then
        best, bestEta = car, eta
      end
    end
  end
  return best, bestEta
end

-- Wall probe ---------------------------------------------------------------------------------------

--- The room on each side of a road point, measured with two horizontal rays at bumper height out to
-- the road's half-width: a wall, barrier or bank inside that width narrows the corridor there.
--   cast(from, to) -> hit distance (nil when clear), ray length   (pog_adapter.castRay: static geometry)
--   node = { x, y, z, radius }, (tx, ty) = unit direction of travel
-- Returns roomLeft, roomRight (m).
function M.probeRoom(cast, node, tx, ty)
  local z = node.z + M.PROBE_HEIGHT_M
  local from = { x = node.x, y = node.y, z = z }
  local function side(sign)
    local to = { x = node.x - ty * node.radius * sign, y = node.y + tx * node.radius * sign, z = z }
    local hit = cast(from, to)
    if hit then
      return max(M.PROBE_MIN_ROOM_M, hit - M.PROBE_MARGIN_M)
    end
    return node.radius
  end
  return side(1), side(-1)
end

-- Ground probe ---------------------------------------------------------------------------------------

--- Ditches, steep drops and banks beside the suspect's tracks: the ground under each corridor point and at
-- half and all of its room each side, sampled with downward rays (pog_adapter.groundZ, 7 us each). A side
-- that drops or rises more steeply than GROUND_DROP_SLOPE / GROUND_RISE_SLOPE at its edge keeps half its room;
-- one that does so at half its room keeps GROUND_MIN_ROOM_M. (The tracks themselves are left alone: the
-- suspect drove there.) Changes `flat` in place, for the first `ahead` m of it; never widens a side.
--   ground(x, y, z) -> ground height, false when the ray found nothing (a cliff edge, water), nil when not
--   sampled (a side that is not sampled keeps its room; a point whose centre is not sampled is skipped).
-- Returns the number of points it narrowed.
function M.groundRoom(flat, ground, ahead)
  local n = #flat / 6
  local narrowed, arc = 0, 0
  for k = 1, n do
    local i = (k - 1) * 6 + 1
    if k > 1 then
      arc = arc + sqrt((flat[i] - flat[i - 6]) ^ 2 + (flat[i + 1] - flat[i - 5]) ^ 2)
      if arc > ahead then break end
    end
    local a = k > 1 and i - 6 or i
    local b = k < n and i + 6 or i
    local tx, ty, len = unit2(flat[b] - flat[a], flat[b + 1] - flat[a + 1])
    local x, y = flat[i], flat[i + 1]
    local zc = len > 0 and ground(x, y, flat[i + 2]) or nil
    if zc and zc <= flat[i + 2] + M.GROUND_ABOVE_TRACK_M then
      local cut = false
      for side = 0, 1 do
        local sign = side == 0 and 1 or -1 -- left of the direction of travel, then right
        local room = flat[i + 3 + side]
        local function steep(d)
          local z = ground(x - ty * d * sign, y + tx * d * sign, zc)
          if z == nil then return false end
          if z == false then return true end
          return (zc - z) / d > M.GROUND_DROP_SLOPE or (z - zc) / d > M.GROUND_RISE_SLOPE
        end
        local keep = room
        if room > 0 then
          if steep(room / 2) then
            keep = M.GROUND_MIN_ROOM_M
          elseif steep(room) then
            keep = room / 2
          end
        end
        if keep < room then
          flat[i + 3 + side] = keep
          cut = true
        end
      end
      if cut then narrowed = narrowed + 1 end
    end
  end
  return narrowed
end

return M
