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
M.WRONG_WAY_FACTOR = 2.0       -- a one-way road against its direction counts this many times its length
M.HEAD_ON_SPEED = 2.0          -- m/s towards the unit's line of arrival: the suspect comes head-on
M.APPROACH_MARGIN_M = 2.0      -- m outside the road's half-width before a unit needs an approach leg
M.APPROACH_MIN_M = 20.0        -- m along the road before an approach leg joins it, at least
M.APPROACH_SLOPE = 2.0         -- ... and this many times the unit's distance from the road
M.APPROACH_SPEED = 12.0        -- m/s cap on the approach leg (unknown ground)
M.OFFROAD_ROOM_M = 3.0         -- m of room each side on an approach leg
M.OFFROAD_SUSPECT_M = 8.0      -- m outside the road: the suspect has left it, follow its tracks
M.OFFROAD_UNIT_M = 15.0        -- m outside the road: the unit is off it, follow the tracks if they are near
M.TRAIL_ROOM_M = 3.0           -- m of room each side of the suspect's tracks
M.TRAIL_REACH_M = 60.0         -- m: tracks further than this from the unit are no use to it
M.TRAIL_TIE_M = 3.0            -- m: an older crumb must be this much nearer to be picked over a newer one
M.TRAIL_SPEED_SHARE = 1.15     -- speed cap on the tracks: this share of what the suspect drove there ...
M.TRAIL_SPEED_EXTRA = 2.0      -- ... plus this, m/s (enough to catch up, on ground nobody else has tested)
M.TRAIL_AHEAD_S = 3.0          -- s of the suspect's speed the corridor runs on beyond it, off-road ...
M.TRAIL_AHEAD_MIN_M = 40.0     -- ... and at least this far
M.MIN_POINT_GAP_M = 1.0        -- m: points closer than this to their predecessor are dropped
M.MIN_LENGTH_M = 15.0          -- m: a shorter corridor is no corridor
M.OBSTACLE_MARGIN_M = 1.0      -- m beside the corridor's edge within which a car still counts
M.OBSTACLE_BEHIND_M = 2.0      -- m behind the unit within which a car still counts
M.OBSTACLE_REACH_M = 250.0     -- m ahead of the unit (default)
M.MAX_OBSTACLES = 8
M.DEFAULT_CAR = { length = 4.6, width = 1.9 }
M.PROBE_HEIGHT_M = 0.8         -- m above the road: bumper height, clear of kerbs
M.PROBE_MARGIN_M = 0.3         -- m kept from a wall the probe found
M.PROBE_MIN_ROOM_M = 1.2       -- m: never report less (a probe that starts inside something)

local sqrt, max, min = math.sqrt, math.max, math.min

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
  for _, n in ipairs({ a, b }) do
    local other = n == a and b or a
    local ex, ey, len = unit2(n.x - pos.x, n.y - pos.y)
    local behind = len > 1 and (ex * hx + ey * hy) < M.BEHIND_COS
    local w = (other and legCost(other, n, len) or len) + (behind and M.U_TURN_PENALTY_M or 0)
    cost[n.name], length[n.name], behindOf[n.name] = w, len, behind
    heapPush(heap, w, n)
  end
  local expansions = 0
  while true do
    local w, node = heapPop(heap)
    if not w or (best and w >= best.cost) or w > maxLength or expansions >= maxExp then
      break
    end
    if not done[node.name] and w <= cost[node.name] then
      done[node.name] = true
      expansions = expansions + 1
      -- The first node is reached along the unit's own stretch: from there, neither back along that
      -- stretch to its other end nor back to a suspect on it (both would be turning round in the road).
      local firstNode = prev[node.name] == nil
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
            heapPush(heap, nw, nxt)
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

-- A road node as a corridor point, with the room the caller's probe allows.
local function pushNode(pts, node, room)
  local last = pts[#pts]
  local wl, wr = node.radius, node.radius
  if room and last then
    local tx, ty, len = unit2(node.x - last.x, node.y - last.y)
    if len >= M.MIN_POINT_GAP_M then
      local l, r = room(node, tx, ty)
      wl, wr = l or wl, r or wr
    end
  end
  return push(pts, node.x, node.y, node.z, wl, wr, 0)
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

-- The suspect's tracks as a corridor.
local function trailCorridor(u, s, trail, horizon, back)
  local best, bestD
  for i = #trail, 1, -1 do
    local d = dist(u.pos, trail[i])
    if not bestD or d < bestD - M.TRAIL_TIE_M then best, bestD = i, d end
  end
  if not best or bestD > M.TRAIL_REACH_M then
    return nil, "noTrail"
  end
  local hx, hy = unit2(u.dir.x, u.dir.y)
  local c = trail[best]
  if (c.x - u.pos.x) * hx + (c.y - u.pos.y) * hy < 0 and best < #trail then
    best = best + 1 -- the nearest crumb is behind the unit: start with the next one
  end
  local room = M.TRAIL_ROOM_M
  local function capOf(v)
    return max(0, v or 0) * M.TRAIL_SPEED_SHARE + M.TRAIL_SPEED_EXTRA
  end
  local pts = {}
  push(pts, u.pos.x - hx * back, u.pos.y - hy * back, u.pos.z, room, room, 0)
  for i = best, #trail do
    local p = trail[i]
    push(pts, p.x, p.y, p.z, room, room, capOf(p.v))
  end
  push(pts, s.pos.x, s.pos.y, s.pos.z, room, room, capOf(s.speed))
  local toSuspect = arcOf(pts) - back
  local dx, dy = unit2(s.dir.x, s.dir.y)
  local on = max(M.TRAIL_AHEAD_MIN_M, (s.speed or 0) * M.TRAIL_AHEAD_S)
  push(pts, s.pos.x + dx * on, s.pos.y + dy * on, s.pos.z, room, room, capOf(s.speed))
  local flat, length = finish(pts, back + horizon)
  if #flat < 12 or length < M.MIN_LENGTH_M then
    return nil, "short"
  end
  return flat, { kind = "trail", length = length, toSuspect = toSuspect, vEnd = 0, headOn = false,
    approach = false }
end

--- Build a corridor for one unit.
--   inp = {
--     unit    = { pos = {x, y, z}, dir = {x, y}, speed, n1, n2 (closest road edge), roadDist (m outside
--                 the road, optional) },
--     suspect = { pos, dir, vel = {x, y}, speed, n1, n2, roadDist, ahead = pog_chase_predict.path(...) }
--               or nil with goalNode = road node name to drive to,
--     trail   = { { x, y, z, v }, ... } the suspect's breadcrumbs, oldest first (optional),
--     horizon = m of corridor ahead of the unit, back = m of corridor behind it (default 8),
--     room    = function(node, tx, ty) -> roomLeft, roomRight (m) or nil for the node's radius; node is
--               a pog_chase_roads entry, (tx, ty) the direction of travel there (optional),
--     routeOpts = see M.route,
--   }
-- Returns flat = { x, y, z, roomLeft, roomRight, speedCap, ... } and meta = { kind = "road" | "trail",
-- length (m), toSuspect (m of corridor from the unit to the suspect, nil without one), headOn,
-- approach (starts with a leg onto the road), vEnd = 0 }; or nil and a reason.
function M.build(index, inp)
  local u, s = inp.unit, inp.suspect
  local horizon, back = inp.horizon or 200, inp.back or 8
  if s and inp.trail and #inp.trail > 0 then
    local suspectOff = (s.roadDist or 0) > M.OFFROAD_SUSPECT_M
    if suspectOff or (u.roadDist or 0) > M.OFFROAD_UNIT_M then
      local flat, meta = trailCorridor(u, s, inp.trail, horizon, back)
      if flat or suspectOff then
        return flat, meta
      end
    end
  end

  local r, why = M.route(index, u, s or { node = inp.goalNode }, inp.routeOpts)
  if not r then
    return nil, why
  end
  if r.uTurn then
    return nil, "uTurn"
  end
  local a, b = u.n1 and index.byName[u.n1], u.n2 and index.byName[u.n2]
  if not a then a, b = b, nil end
  local hx, hy = unit2(u.dir.x, u.dir.y)
  local first = r.names[1] and index.byName[r.names[1]]
  local from, toward
  if first then
    toward = first
    from = (first == a) and b or a
    if from == first then from = nil end
  else
    -- Straight along the unit's own stretch: oriented the way the unit drives it.
    local fwd = b and ((b.x - a.x) * hx + (b.y - a.y) * hy) >= 0
    from, toward = fwd and a or b, fwd and b or a
  end

  -- The unit on its stretch of road (from -> toward): where, how wide, how far off.
  local pts = {}
  local ex, ey, px, py, pz, radius, off = hx, hy, u.pos.x, u.pos.y, u.pos.z or 0, toward and toward.radius or 4, 0
  if from and toward then
    local sx, sy, len = unit2(toward.x - from.x, toward.y - from.y)
    if len > 1e-6 then
      local t = ((u.pos.x - from.x) * sx + (u.pos.y - from.y) * sy) / len
      local tc = max(0, min(1, t))
      ex, ey = sx, sy
      px, py = from.x + sx * len * t, from.y + sy * len * t
      pz = from.z + (toward.z - from.z) * tc
      radius = from.radius + (toward.radius - from.radius) * tc
      off = sqrt((u.pos.x - px) ^ 2 + (u.pos.y - py) ^ 2)
    end
  end
  local approach = off > radius + M.APPROACH_MARGIN_M
  if approach then
    local room = M.OFFROAD_ROOM_M
    push(pts, u.pos.x - hx * back, u.pos.y - hy * back, u.pos.z, room, room, M.APPROACH_SPEED)
    push(pts, u.pos.x, u.pos.y, u.pos.z, room, room, M.APPROACH_SPEED)
    local along = max(M.APPROACH_MIN_M, M.APPROACH_SLOPE * off)
    local toNode = toward and ((toward.x - px) * ex + (toward.y - py) * ey) or math.huge
    local toSuspectAlong = (not first and s) and ((s.pos.x - px) * ex + (s.pos.y - py) * ey) or math.huge
    if along < toNode - M.MIN_POINT_GAP_M and along < toSuspectAlong then
      push(pts, px + ex * along, py + ey * along, pz, radius, radius, 0)
    end
  else
    -- Behind the unit by `back`, measured along the road, so the corridor's first point is fixed to
    -- the road and not to the car.
    local bx, by = px - ex * back, py - ey * back
    local w = radius
    if from and toward then
      local len = dist(from, toward)
      local t = max(0, min(1, ((bx - from.x) * ex + (by - from.y) * ey) / max(len, 1e-6)))
      w = from.radius + (toward.radius - from.radius) * t
    end
    push(pts, bx, by, pz, w, w, 0)
  end

  for _, name in ipairs(r.names) do
    pushNode(pts, index.byName[name], inp.room)
  end

  local toSuspect
  if s then
    -- The suspect on the road: its position projected on the stretch it is driving.
    local c, d = s.n1 and index.byName[s.n1], s.n2 and index.byName[s.n2]
    if not c then c, d = d, nil end
    local last = pts[#pts]
    local sx, sy, sz = s.pos.x, s.pos.y, s.pos.z or last.z
    if c and d then
      local gx, gy, len = unit2(d.x - c.x, d.y - c.y)
      if len > 1e-6 then
        local t = max(0, min(len, (s.pos.x - c.x) * gx + (s.pos.y - c.y) * gy))
        sx, sy, sz = c.x + gx * t, c.y + gy * t, c.z + (d.z - c.z) * t / len
      end
    end
    local arcBefore = arcOf(pts)
    toSuspect = arcBefore + sqrt((sx - last.x) ^ 2 + (sy - last.y) ^ 2) - back
    local ahead = s.ahead
    local moving = ahead and not ahead.standing and ahead.points and #ahead.points > 1
    local lastName = r.names[#r.names]
    if r.headOn or not moving then
      local w = c and c.radius or last.wl
      push(pts, sx, sy, sz, w, w, 0)
      if not r.headOn then
        -- On to the end of the suspect's stretch, the way the unit arrives.
        local far = (c and c.name ~= lastName) and c or d
        if lastName == nil then far = toward end
        if far and far.name ~= lastName then
          pushNode(pts, far, inp.room)
        end
      end
    else
      for i = 2, #ahead.points do
        local p = ahead.points[i]
        local node = p.node and index.byName[p.node]
        if node and p.node ~= lastName then
          pushNode(pts, node, inp.room)
        end
      end
    end
  end

  local flat, length = finish(pts, back + horizon)
  if #flat < 12 or length < M.MIN_LENGTH_M then
    return nil, "short"
  end
  return flat, { kind = "road", length = length, toSuspect = toSuspect, headOn = r.headOn, approach = approach,
    vEnd = 0, nodes = #r.names }
end

-- Obstacles ----------------------------------------------------------------------------------------

-- Closest point of the corridor's centre line to (x, y): arc position, distance, room on that side.
local function locate(flat, x, y)
  local bestS, bestD, bestRoom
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
      end
      arc = arc + len
    end
  end
  return bestS, bestD, bestRoom
end

--- The cars the race driver must know about: those on or just beside the corridor ahead of the unit.
--   cars = { { x, y, vx, vy, length, width }, ... } (centres; the caller leaves out the unit itself and
--   a suspect it is not meant to pass); opts = { reach (m ahead, default OBSTACLE_REACH_M), max }.
-- Returns at most MAX_OBSTACLES of them, nearest first, as { x, y, vx, vy, length, width }.
function M.obstacles(flat, cars, unitPos, opts)
  opts = opts or {}
  local reach = opts.reach or M.OBSTACLE_REACH_M
  local sUnit = locate(flat, unitPos.x, unitPos.y)
  if not sUnit then
    return {}
  end
  local found = {}
  for _, car in ipairs(cars or {}) do
    local s, d, room = locate(flat, car.x, car.y)
    local width = car.width or M.DEFAULT_CAR.width
    local along = s - sUnit
    if along > -M.OBSTACLE_BEHIND_M and along < reach and d < room + width / 2 + M.OBSTACLE_MARGIN_M then
      found[#found + 1] = { along = along, ob = { x = car.x, y = car.y, vx = car.vx or 0, vy = car.vy or 0,
        length = car.length or M.DEFAULT_CAR.length, width = width } }
    end
  end
  table.sort(found, function(p, q) return p.along < q.along end)
  local out = {}
  for i = 1, min(#found, opts.max or M.MAX_OBSTACLES) do
    out[i] = found[i].ob
  end
  return out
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

return M
