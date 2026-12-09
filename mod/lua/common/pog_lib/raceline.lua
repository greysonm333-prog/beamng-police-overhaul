-- pog_lib/raceline: a racing line and its speeds through a corridor. Pure math, both VMs and tests.
--
-- A racing driver does not follow the middle of the road. They use its whole width to make every
-- corner as wide as it can be (out, in to the apex, out again), brake as late as the tyres allow and
-- are back on the throttle at the apex. This module does that for a corridor: a centre line with the
-- room to its left and right at every point (a road, a set of tyre tracks, a gap in traffic).
--
--   local RL = require("pog_lib/raceline")
--   local C = RL.corridor({ {x, y, z, wl, wr, cap}, ... })      -- centre points, half-widths in m, speed cap
--   local st = RL.plan(C, s0, { shrink = 1.4 })                  -- stations every 4 m from arc position s0,
--                                                                -- with the line fitted: offsets st.o[i]
--   local line = RL.line(st)                                     -- points, arc length, curvature
--   RL.envelope(line, { aLat = 8, aBrake = 8, vMax = 60, vEnd = 20 })   -- line.v[i]: fastest safe speed
--   local pr = RL.project(line, px, py, hint)                    -- where a car is on the line
--   RL.avoid(st, obstacle, car)                                  -- before a fit: route round a car, or slow
--
-- Conventions: 2D in the horizontal plane (z only for crests and slopes). A heading (tx, ty) has its
-- left at (-ty, tx). Lateral offsets and errors are + to the left. Curvature is 1/m, + turning left.
--
-- The line minimises the sum of squared second differences of its points (bending), plus a little
-- length (shortest path) and a little distance from the centre. With the points on fixed normals of
-- the centre line that is a quadratic in the offsets with a five-wide band matrix: solved directly,
-- with the road edges handled by a primal active-set method (hold a point at the edge it reaches, solve
-- again, release what wants back in). The first two offsets are fixed: where the car is and where it is
-- pointing. plan() then lays the stations along the fitted line and fits again (twice), which is what
-- lets the line reach the inside of a sharp corner.

local M = {}

M.G = 9.81                    -- m/s^2
M.DEFAULT_DS = 4.0            -- m between stations
M.MAX_STATIONS = 120
M.LENGTH_WEIGHT = 0.004       -- weight of path length against bending (pulls the line taut, a little)
M.CENTER_WEIGHT = 0.0003      -- weight of the offset itself (keeps a straight line from drifting)
M.FIT_ROUNDS_PER_STATION = 3   -- active-set rounds at most, per station
M.INSIDE_RADIUS_SHARE = 0.75  -- an offset to the inside of a bend stays below this share of its radius
M.START_RETURN_SLOPE = 0.25   -- m of offset per m: how fast a car outside the corridor must come back in
M.COMBINE_EXPONENT = 1.3      -- braking while cornering: between a diamond (1) and the friction circle (2)
M.MIN_BRAKE_SHARE = 0.15      -- share of the brakes always left over in a corner (envelope)
M.CREST_LOAD_SHARE = 0.5      -- share of the car's weight that must stay on the wheels over a crest
M.Z_SMOOTH_PASSES = 3         -- moving-average passes over station heights before crests are measured
M.CURVATURE_SMOOTH_PASSES = 1 -- [1 2 1]/4 passes over the finished line's curvature
M.SMOOTH_PASSES = 3           -- [1 2 1]/4 passes that round the centre line's sharp vertices
M.ROOM_STEP_M = 0.5           -- m between coarse samples along a station's normal ...
M.ROOM_BISECTIONS = 3         -- ... refined by this many halvings (6 cm)
M.REFINE_ROUNDS = 2           -- times the line is re-stationed along itself and fitted again
M.MIN_ROOM_M = 0.3            -- m of room every corridor keeps on each side, however narrow it is
M.REPLAN_STEP = 0.6           -- share of the way a replan moves from the previous line to the new fit
M.REPLAN_NEAR_STATIONS = 8    -- stations from the car over which that damping fades in
M.TAIL_BLEND_M = 40.0         -- m over which a re-used line's last offset fades into the new corridor's centre
M.NEAR_HEADWAY_S = 2.0        -- s of own speed (plus the follow gap) within which a car ahead always counts
M.PULLING_AWAY_MS = 3.0       -- m/s faster than the driver at which even a near car is let go
M.FOLLOW_BACKOFF = 0.5        -- (m/s) slower than the car ahead per m inside the follow gap
M.ROOM_REACH = 1.6            -- samples reach this many half-widths out (a corner's inside is w / cos(turn/2))
M.ROOM_SEGMENTS = 3           -- centre segments on each side of a station that can hold its room

local sqrt, abs, min, max, floor = math.sqrt, math.abs, math.min, math.max, math.floor

local function clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
end

--- Build a corridor from a list of points { x, y, z, wl, wr, cap } (named or positional fields).
-- wl / wr: room to the left / right of the centre in m. cap: speed limit in m/s at that point (optional).
-- Points closer than 5 cm to their predecessor are dropped. Returns
-- { n, x, y, z, wl, wr, cap, arc } (arrays; arc = cumulative length) or nil with fewer than 2 points.
function M.corridor(points)
  local C = { n = 0, x = {}, y = {}, z = {}, wl = {}, wr = {}, cap = {}, arc = {} }
  for _, p in ipairs(points or {}) do
    local x, y = p.x or p[1], p.y or p[2]
    local n = C.n
    local d = n > 0 and sqrt((x - C.x[n]) ^ 2 + (y - C.y[n]) ^ 2) or math.huge
    if d > 0.05 then
      n = n + 1
      C.n = n
      C.x[n], C.y[n], C.z[n] = x, y, p.z or p[3] or 0
      C.wl[n], C.wr[n] = max(0, p.wl or p[4] or 0), max(0, p.wr or p[5] or 0)
      C.cap[n] = p.cap or p[6] or math.huge
      C.arc[n] = n > 1 and C.arc[n - 1] + d or 0
    end
  end
  if C.n < 2 then
    return nil
  end
  return C
end

--- Build a corridor from the flat array the driver receives: { x1, y1, z1, wl1, wr1, cap1, x2, ... },
-- cap <= 0 meaning no cap. Returns the corridor or nil.
function M.corridorFromFlat(flat)
  local pts = {}
  for i = 1, #flat - 5, 6 do
    local cap = flat[i + 5]
    pts[#pts + 1] = { x = flat[i], y = flat[i + 1], z = flat[i + 2], wl = flat[i + 3], wr = flat[i + 4],
      cap = (cap and cap > 0) and cap or nil }
  end
  return M.corridor(pts)
end

--- Where (px, py) is along a corridor's centre line: arc position (m), offset (+ left), segment index.
-- The first and last segments are extended, so a point before the start has a negative arc position.
function M.locate(C, px, py)
  local best, bestD2, bestArc, bestY
  for i = 1, C.n - 1 do
    local ex, ey = C.x[i + 1] - C.x[i], C.y[i + 1] - C.y[i]
    local len = C.arc[i + 1] - C.arc[i]
    local tx, ty = ex / len, ey / len
    local t = (px - C.x[i]) * tx + (py - C.y[i]) * ty
    local tc = clamp(t, 0, len)
    if (i == 1 and t < 0) or (i == C.n - 1 and t > len) then tc = t end
    local cx, cy = C.x[i] + tx * tc, C.y[i] + ty * tc
    local d2 = (px - cx) ^ 2 + (py - cy) ^ 2
    if not bestD2 or d2 < bestD2 then
      best, bestD2, bestArc = i, d2, C.arc[i] + tc
      bestY = tx * (py - C.y[i]) - ty * (px - C.x[i])
    end
  end
  return bestArc, bestY, best
end

-- Corridor values at arc position s (clamped to its ends): x, y, z, wl, wr, cap.
local function corridorAt(C, s, hint)
  local i = hint or 1
  while i < C.n - 1 and C.arc[i + 1] < s do i = i + 1 end
  while i > 1 and C.arc[i] > s do i = i - 1 end
  local len = C.arc[i + 1] - C.arc[i]
  local u = (s - C.arc[i]) / len
  local uc = clamp(u, 0, 1)
  -- positions extrapolate before the start (a car just short of the corridor); widths do not
  local ux = s < 0 and u or uc
  return C.x[i] + (C.x[i + 1] - C.x[i]) * ux, C.y[i] + (C.y[i + 1] - C.y[i]) * ux,
    C.z[i] + (C.z[i + 1] - C.z[i]) * uc, C.wl[i] + (C.wl[i + 1] - C.wl[i]) * uc,
    C.wr[i] + (C.wr[i + 1] - C.wr[i]) * uc, min(C.cap[i], C.cap[i + 1]), i
end

-- Signed curvature (1/m, + left) of the circle through three points.
local function menger(ax, ay, bx, by, cx, cy)
  local abx, aby, bcx, bcy, acx, acy = bx - ax, by - ay, cx - bx, cy - by, cx - ax, cy - ay
  local la, lb, lc = sqrt(abx * abx + aby * aby), sqrt(bcx * bcx + bcy * bcy), sqrt(acx * acx + acy * acy)
  local den = la * lb * lc
  if den < 1e-9 then
    return 0
  end
  return 2 * (abx * bcy - aby * bcx) / den
end
M.curvature3 = menger

-- Is (px, py) inside the corridor: within the room of one of the centre segments around `seg` (the room
-- on the side of the segment the point is on, less `shrink`)? Segment ends count as round, so the
-- outside of a corner is an arc around its vertex and the inside is the sharp corner where the two
-- edges meet. Returns true and the segment that holds the point.
local function inside(C, px, py, seg, shrink)
  local last = C.n - 1
  for step = 0, 2 * M.ROOM_SEGMENTS do
    -- seg, seg + 1, seg - 1, seg + 2, ... (the nearest segments first: they usually hold the point)
    local i = seg + ((step % 2 == 1) and (step + 1) / 2 or -step / 2)
    if i >= 1 and i <= last then
      local len = C.arc[i + 1] - C.arc[i]
      local tx, ty = (C.x[i + 1] - C.x[i]) / len, (C.y[i + 1] - C.y[i]) / len
      local dx, dy = px - C.x[i], py - C.y[i]
      local t = clamp(dx * tx + dy * ty, 0, len)
      local ex, ey = dx - tx * t, dy - ty * t
      local u = t / len
      local w
      if tx * dy - ty * dx >= 0 then
        w = C.wl[i] + (C.wl[i + 1] - C.wl[i]) * u
      else
        w = C.wr[i] + (C.wr[i + 1] - C.wr[i]) * u
      end
      w = max(M.MIN_ROOM_M, w - shrink)
      if ex * ex + ey * ey <= w * w + 1e-9 then
        return true, i
      end
    end
  end
  return false
end

-- How far a station can move along its normal (dir = +1 left, -1 right) and stay inside the corridor:
-- coarse steps out to the first point outside, then bisection. `reach`: the farthest offset tried.
local function roomOneSide(C, x, y, nx, ny, dir, seg, shrink, reach)
  local step = M.ROOM_STEP_M
  local okAt = 0
  local bad
  local o = step
  while o <= reach do
    if inside(C, x + nx * o * dir, y + ny * o * dir, seg, shrink) then
      okAt = o
    else
      bad = o
      break
    end
    o = o + step
  end
  if not bad then
    return okAt
  end
  for _ = 1, M.ROOM_BISECTIONS do
    local mid = (okAt + bad) / 2
    if inside(C, x + nx * mid * dir, y + ny * mid * dir, seg, shrink) then okAt = mid else bad = mid end
  end
  return okAt
end

-- Offset limits lo, hi (m, + left) of a station at (x, y) with left normal (nx, ny).
local function room(C, x, y, nx, ny, seg, shrink, reach)
  if inside(C, x, y, seg, shrink) then
    return -roomOneSide(C, x, y, nx, ny, -1, seg, shrink, reach), roomOneSide(C, x, y, nx, ny, 1, seg, shrink, reach)
  end
  -- The station itself is outside (a road narrower than the car, a start beside the road): the nearest
  -- point back inside, on either side, is all the room there is.
  local step = M.ROOM_STEP_M
  local o = step
  while o <= reach do
    if inside(C, x + nx * o, y + ny * o, seg, shrink) then
      return o, o + roomOneSide(C, x + nx * o, y + ny * o, nx, ny, 1, seg, shrink, reach)
    end
    if inside(C, x - nx * o, y - ny * o, seg, shrink) then
      return -o - roomOneSide(C, x - nx * o, y - ny * o, nx, ny, -1, seg, shrink, reach), -o
    end
    o = o + step
  end
  return 0, 0
end

-- Nearest centre segment to (x, y) among those around `seg`, and the arc position of the projection.
local function nearSegment(C, x, y, seg)
  local best, bestD2, bestArc
  for i = max(1, seg - M.ROOM_SEGMENTS), min(C.n - 1, seg + M.ROOM_SEGMENTS) do
    local len = C.arc[i + 1] - C.arc[i]
    local tx, ty = (C.x[i + 1] - C.x[i]) / len, (C.y[i + 1] - C.y[i]) / len
    local t = clamp((x - C.x[i]) * tx + (y - C.y[i]) * ty, 0, len)
    local d2 = (x - C.x[i] - tx * t) ^ 2 + (y - C.y[i] - ty * t) ^ 2
    if not bestD2 or d2 < bestD2 then best, bestD2, bestArc = i, d2, C.arc[i] + t end
  end
  return best, bestArc
end

-- Finish a set of base points st.x / st.y (with segment hints st.seg): tangents, normals, height and
-- speed cap from the corridor, offset limits measured against the corridor's edges.
local function finishStations(C, st, shrink)
  local n, x, y = st.n, st.x, st.y
  for i = 1, n do
    local a, b = max(1, i - 1), min(n, i + 1)
    local dx, dy = x[b] - x[a], y[b] - y[a]
    local len = sqrt(dx * dx + dy * dy)
    if len < 1e-6 then
      dx, dy, len = 1, 0, 1
    end
    st.tx[i], st.ty[i] = dx / len, dy / len
    st.nx[i], st.ny[i] = -dy / len, dx / len
  end
  for i = 1, n do
    local seg, arc = nearSegment(C, x[i], y[i], st.seg[i])
    st.seg[i] = seg
    local _, _, z, wl, wr, cap = corridorAt(C, arc, seg)
    st.z[i], st.cap[i], st.o[i] = z, cap, 0
    local reach = M.ROOM_REACH * max(wl, wr) + 2
    st.lo[i], st.hi[i] = room(C, x[i], y[i], st.nx[i], st.ny[i], seg, shrink, reach)
  end
  -- On the inside of a tight bend the normals converge: an offset beyond the bend's radius would fold
  -- the line back on itself.
  for i = 2, n - 1 do
    local k = menger(x[i - 1], y[i - 1], x[i], y[i], x[i + 1], y[i + 1])
    if k > 1e-4 then
      st.hi[i] = max(min(st.hi[i], M.INSIDE_RADIUS_SHARE / k), min(st.lo[i], st.hi[i]))
    elseif k < -1e-4 then
      st.lo[i] = min(max(st.lo[i], -M.INSIDE_RADIUS_SHARE / -k), max(st.lo[i], st.hi[i]))
    end
  end
  return st
end

local function newStations(n, ds, shrink)
  return { n = n, ds = ds, shrink = shrink, x = {}, y = {}, z = {}, tx = {}, ty = {}, nx = {}, ny = {},
    lo = {}, hi = {}, cap = {}, o = {}, seg = {} }
end

-- Smooth base points i1..i2 of the stations in place (SMOOTH_PASSES of [1 2 1] / 4).
local function smoothBase(st, i1, i2)
  local x, y = st.x, st.y
  for _ = 1, M.SMOOTH_PASSES do
    local px, py = x[i1 - 1], y[i1 - 1]
    for i = i1, i2 do
      local cx, cy = x[i], y[i]
      x[i], y[i] = (px + 2 * cx + x[i + 1]) / 4, (py + 2 * cy + y[i + 1]) / 4
      px, py = cx, cy
    end
  end
end

--- Stations: the corridor's centre line resampled every `ds` metres from arc position `s0` (at most
-- `maxN`), with unit tangents, left normals and the offset limits lo/hi (m, + left) measured against
-- the corridor's edges. The centre line is rounded first (SMOOTH_PASSES): a road graph turns in sharp
-- vertices. opts.shrink (m) is taken off both sides (half the car's width plus a margin).
-- Returns { n, ds, x, y, z, tx, ty, nx, ny, lo, hi, cap, o, seg } or nil when fewer than 3 stations fit.
function M.stations(C, s0, ds, maxN, opts)
  ds = ds or M.DEFAULT_DS
  maxN = min(maxN or M.MAX_STATIONS, M.MAX_STATIONS)
  local shrink = opts and opts.shrink or 0
  local n = min(maxN, floor((C.arc[C.n] - s0) / ds + 1e-6) + 1)
  if n < 3 then
    return nil
  end
  local st = newStations(n, ds, shrink)
  local hint
  for i = 1, n do
    local cx, cy, _, _, _, _, seg = corridorAt(C, s0 + (i - 1) * ds, hint)
    st.x[i], st.y[i], st.seg[i], hint = cx, cy, seg, seg
  end
  smoothBase(st, 2, n - 1)
  return finishStations(C, st, shrink)
end

--- Stations along the line just fitted through `st` (its points at their offsets), evenly spaced again.
-- Fitting on these refines the line: the normals now stand on a smooth curve, so offsets can reach the
-- inside of a corner that the centre line's own normals could not. Returns new stations or nil.
function M.restation(C, st, maxN)
  local n, ds = st.n, st.ds
  local px, py, arc = {}, {}, {}
  for i = 1, n do
    px[i], py[i] = st.x[i] + st.o[i] * st.nx[i], st.y[i] + st.o[i] * st.ny[i]
    arc[i] = i > 1 and arc[i - 1] + sqrt((px[i] - px[i - 1]) ^ 2 + (py[i] - py[i - 1]) ^ 2) or 0
  end
  local m = min(maxN or M.MAX_STATIONS, M.MAX_STATIONS, floor(arc[n] / ds + 1e-6) + 1)
  if m < 3 then
    return nil
  end
  local out = newStations(m, ds, st.shrink)
  local j = 1
  for i = 1, m do
    local s = (i - 1) * ds
    while j < n - 1 and arc[j + 1] < s do j = j + 1 end
    local len = arc[j + 1] - arc[j]
    local u = len > 1e-9 and (s - arc[j]) / len or 0
    out.x[i], out.y[i] = px[j] + (px[j + 1] - px[j]) * u, py[j] + (py[j + 1] - py[j]) * u
    out.seg[i] = u < 0.5 and st.seg[j] or st.seg[j + 1]
  end
  return finishStations(C, out, st.shrink)
end

--- The whole plan in one call: stations from `s0`, a first fit from the car's offset and direction
-- (opts.o1, opts.o2), then opts.refine (default REFINE_ROUNDS) rounds of re-stationing along the
-- fitted line and fitting again. opts: ds, maxN, shrink, o1, o2, refine, prepare (function(st, round)
-- called before every fit: the place to narrow the limits around obstacles; it may return the first
-- two offsets for that fit, measured against the stations it was given, instead of o1 / o2 in round 0
-- and 0 / 0 after). Returns the final stations (use M.line on them) or nil.
function M.plan(C, s0, opts)
  opts = opts or {}
  local st = M.stations(C, s0, opts.ds, opts.maxN, { shrink = opts.shrink })
  if not st then
    return nil
  end
  local o1, o2 = opts.o1, opts.o2
  if opts.prepare then
    local a, b = opts.prepare(st, 0)
    o1, o2 = a or o1, b or o2
  end
  M.fit(st, { o1 = o1, o2 = o2 })
  for round = 1, opts.refine or M.REFINE_ROUNDS do
    local nxt = M.restation(C, st, opts.maxN)
    if not nxt then break end
    st = nxt
    o1, o2 = 0, 0
    if opts.prepare then
      local a, b = opts.prepare(st, round)
      o1, o2 = a or 0, b or 0
    end
    M.fit(st, { o1 = o1, o2 = o2 })
  end
  return st
end

--- Plan again from the line driven so far: the stations run along the previous line (`prev`, the
-- stations M.plan or M.replan returned) from where the car is now, as far as it still lies inside the
-- new corridor, and on along the corridor's centre from there. One fit then gives a line that agrees
-- with the previous one where nothing changed (the apex stays where it was) and gets better with every
-- call. opts: x, y (the car), maxN, o1, o2 (the car's offset from the previous line and where it
-- points, default 0), prepare (function(st)), shrink (default prev.shrink).
-- Returns the stations, or nil when the previous line cannot be used (too short, car far from it, the
-- corridor went elsewhere): plan from scratch then.
function M.replan(C, prev, opts)
  local n, ds = prev.n, prev.ds
  local shrink = opts.shrink or prev.shrink or 0
  local px, py, arc = {}, {}, {}
  for i = 1, n do
    px[i], py[i] = prev.x[i] + prev.o[i] * prev.nx[i], prev.y[i] + prev.o[i] * prev.ny[i]
    arc[i] = i > 1 and arc[i - 1] + sqrt((px[i] - px[i - 1]) ^ 2 + (py[i] - py[i - 1]) ^ 2) or 0
  end
  -- The car's place on the previous line.
  local best, bestD2, a0
  for i = 1, n - 1 do
    local len = arc[i + 1] - arc[i]
    if len > 1e-6 then
      local tx, ty = (px[i + 1] - px[i]) / len, (py[i + 1] - py[i]) / len
      local t = clamp((opts.x - px[i]) * tx + (opts.y - py[i]) * ty, 0, len)
      local d2 = (opts.x - px[i] - tx * t) ^ 2 + (opts.y - py[i] - ty * t) ^ 2
      if not bestD2 or d2 < bestD2 then best, bestD2, a0 = i, d2, arc[i] + t end
    end
  end
  if not best or arc[n] - a0 < 3 * ds then
    return nil
  end
  local maxN = min(opts.maxN or M.MAX_STATIONS, M.MAX_STATIONS)
  local st = newStations(0, ds, shrink)
  local _, _, seg = M.locate(C, opts.x, opts.y)
  -- 1. Along the previous line while it stays inside the new corridor (its full width: the fit keeps
  --    the car's own margin).
  local j, m = best, 0
  while m < maxN do
    local s = a0 + m * ds
    if s > arc[n] then break end
    while j < n - 1 and arc[j + 1] < s do j = j + 1 end
    local len = arc[j + 1] - arc[j]
    local u = len > 1e-9 and (s - arc[j]) / len or 0
    local x, y = px[j] + (px[j + 1] - px[j]) * u, py[j] + (py[j + 1] - py[j]) * u
    local ok, at = inside(C, x, y, seg, 0)
    if not ok then break end
    seg = at
    m = m + 1
    st.x[m], st.y[m], st.seg[m] = x, y, seg
  end
  if m < 2 then
    return nil
  end
  -- 2. On along the corridor's centre, fading the last offset out.
  local kept = m
  local sTail, yTail = M.locate(C, st.x[m], st.y[m])
  local hint = seg
  while m < maxN do
    local d = (m - kept + 1) * ds
    local s = sTail + d
    if s > C.arc[C.n] + 1e-6 then break end
    local cx, cy, _, _, _, _, at = corridorAt(C, s, hint)
    hint = at
    local len = C.arc[at + 1] - C.arc[at]
    local nx, ny = -(C.y[at + 1] - C.y[at]) / len, (C.x[at + 1] - C.x[at]) / len
    local o = yTail * max(0, 1 - d / M.TAIL_BLEND_M)
    m = m + 1
    st.x[m], st.y[m], st.seg[m] = cx + nx * o, cy + ny * o, at
  end
  if m < 3 then
    return nil
  end
  st.n = m
  if m > kept + 1 then
    smoothBase(st, kept + 1, m - 1)
  end
  finishStations(C, st, shrink)
  if opts.prepare then opts.prepare(st) end
  M.fit(st, { o1 = opts.o1 or 0, o2 = opts.o2 or opts.o1 or 0 })
  -- Move only part of the way from the previous line to the new fit: fitting on the previous line's
  -- normals overshoots a little, and undamped the line would flip between two shapes call after call.
  -- Not near the car: there the line must lead back from where the car really is.
  for i = 3, st.n do
    local step = 1 - (1 - M.REPLAN_STEP) * clamp((i - 3) / M.REPLAN_NEAR_STATIONS, 0, 1)
    st.o[i] = clamp(step * st.o[i], st.lo[i], st.hi[i])
  end
  return st
end

-- Solve the symmetric five-band system in place. A[i] = { a(i,i-2), a(i,i-1), a(i,i), a(i,i+1), a(i,i+2) }.
local function solveBand(A, rhs, n)
  for i = 1, n do
    local piv = A[i][3]
    for k = i + 1, min(i + 2, n) do
      local f = A[k][3 + i - k] / piv
      if f ~= 0 then
        for m = 0, 2 do
          local col = i + m
          if col <= n and 3 + col - k <= 5 then
            A[k][3 + col - k] = A[k][3 + col - k] - f * A[i][3 + m]
          end
        end
        rhs[k] = rhs[k] - f * rhs[i]
      end
    end
  end
  for i = n, 1, -1 do
    local sum = rhs[i]
    for m = 1, 2 do
      if i + m <= n then sum = sum - A[i][3 + m] * rhs[i + m] end
    end
    rhs[i] = sum / A[i][3]
  end
  return rhs
end

-- The quadratic J(o) = o'Ho + 2g'o for the stations: bending + length + centre terms.
-- Returns the bands d0 (diagonal), d1 (i, i+1), d2 (i, i+2) and g.
local function quadratic(st, lengthW, centerW)
  local n = st.n
  local d0, d1, d2, g = {}, {}, {}, {}
  for i = 1, n do d0[i], d1[i], d2[i], g[i] = centerW, 0, 0, 0 end
  local x, y, nx, ny = st.x, st.y, st.nx, st.ny
  for j = 2, n - 1 do
    local ax, ay, bx, by, cx, cy = nx[j - 1], ny[j - 1], nx[j], ny[j], nx[j + 1], ny[j + 1]
    local ex, ey = x[j - 1] - 2 * x[j] + x[j + 1], y[j - 1] - 2 * y[j] + y[j + 1]
    d0[j - 1], d0[j], d0[j + 1] = d0[j - 1] + 1, d0[j] + 4, d0[j + 1] + 1
    d1[j - 1] = d1[j - 1] - 2 * (ax * bx + ay * by)
    d1[j] = d1[j] - 2 * (bx * cx + by * cy)
    d2[j - 1] = d2[j - 1] + ax * cx + ay * cy
    g[j - 1] = g[j - 1] + ax * ex + ay * ey
    g[j] = g[j] - 2 * (bx * ex + by * ey)
    g[j + 1] = g[j + 1] + cx * ex + cy * ey
  end
  if lengthW > 0 then
    for j = 1, n - 1 do
      local ex, ey = x[j + 1] - x[j], y[j + 1] - y[j]
      d0[j], d0[j + 1] = d0[j] + lengthW, d0[j + 1] + lengthW
      d1[j] = d1[j] - lengthW * (nx[j] * nx[j + 1] + ny[j] * ny[j + 1])
      g[j] = g[j] - lengthW * (nx[j] * ex + ny[j] * ey)
      g[j + 1] = g[j + 1] + lengthW * (nx[j + 1] * ex + ny[j + 1] * ey)
    end
  end
  return d0, d1, d2, g
end

-- (H o)[i] + g[i]: half the gradient of J at station i.
local function halfGradient(d0, d1, d2, g, o, i, n)
  local sum = d0[i] * o[i] + g[i]
  if i > 1 then sum = sum + d1[i - 1] * o[i - 1] end
  if i > 2 then sum = sum + d2[i - 2] * o[i - 2] end
  if i < n then sum = sum + d1[i] * o[i + 1] end
  if i < n - 1 then sum = sum + d2[i] * o[i + 2] end
  return sum
end

--- Fit the racing line: fills st.o (lateral offsets, m, + left) within st.lo / st.hi.
-- opts.o1, opts.o2: the first two offsets, fixed (the car's position and where it points); default 0
-- and o1. A start outside the limits widens them so the line can come back in at START_RETURN_SLOPE.
-- opts.lengthWeight, opts.centerWeight override the defaults. Returns st, and the rounds used.
function M.fit(st, opts)
  opts = opts or {}
  local n = st.n
  local o1 = opts.o1 or 0
  local o2 = opts.o2 or o1
  local lo, hi, o = st.lo, st.hi, st.o
  for i = 1, n do
    if lo[i] > hi[i] then
      local mid = (lo[i] + hi[i]) / 2
      lo[i], hi[i] = mid, mid
    end
  end
  -- Let a car that starts outside the corridor (or pointing out of it) come back in gradually.
  local startHi, startLo = max(o1, o2), min(o1, o2)
  for i = 1, n do
    local reach = M.START_RETURN_SLOPE * max(0, i - 2) * st.ds
    if startHi - reach > hi[i] then hi[i] = startHi - reach end
    if startLo + reach < lo[i] then lo[i] = startLo + reach end
  end
  local d0, d1, d2, g = quadratic(st, opts.lengthWeight or M.LENGTH_WEIGHT, opts.centerWeight or M.CENTER_WEIGHT)
  -- Primal active-set method. `held[i]` = the value station i is held at (the two start stations for
  -- good, others while they sit on an edge). Start from a feasible line: the centre, clamped.
  local held = { [1] = o1, [2] = o2 }
  o[1], o[2] = o1, o2
  for i = 3, n do
    o[i] = clamp(0, lo[i], hi[i])
    if hi[i] - lo[i] < 1e-6 then held[i] = lo[i] end
  end
  local A, rhs = {}, {}
  for i = 1, n do A[i] = { 0, 0, 0, 0, 0 } end
  local rounds = 0
  for round = 1, M.FIT_ROUNDS_PER_STATION * n do
    rounds = round
    -- Minimise with the held stations fixed.
    for i = 1, n do
      local row = A[i]
      if held[i] ~= nil then
        row[1], row[2], row[3], row[4], row[5], rhs[i] = 0, 0, 1, 0, 0, held[i]
      else
        local r = -g[i]
        local h1, h2, h4, h5 = 0, 0, 0, 0
        if i > 2 then
          if held[i - 2] ~= nil then r = r - d2[i - 2] * held[i - 2] else h1 = d2[i - 2] end
        end
        if i > 1 then
          if held[i - 1] ~= nil then r = r - d1[i - 1] * held[i - 1] else h2 = d1[i - 1] end
        end
        if i < n then
          if held[i + 1] ~= nil then r = r - d1[i] * held[i + 1] else h4 = d1[i] end
        end
        if i < n - 1 then
          if held[i + 2] ~= nil then r = r - d2[i] * held[i + 2] else h5 = d2[i] end
        end
        row[1], row[2], row[3], row[4], row[5], rhs[i] = h1, h2, d0[i], h4, h5, r
      end
    end
    solveBand(A, rhs, n)
    -- Step towards that minimum as far as the edges allow.
    local alpha, block, blockAt = 1, nil, nil
    for i = 3, n do
      if held[i] == nil then
        local step = rhs[i] - o[i]
        if step > 1e-9 and rhs[i] > hi[i] then
          local a = (hi[i] - o[i]) / step
          if a < alpha then alpha, block, blockAt = a, i, hi[i] end
        elseif step < -1e-9 and rhs[i] < lo[i] then
          local a = (lo[i] - o[i]) / step
          if a < alpha then alpha, block, blockAt = a, i, lo[i] end
        end
      end
    end
    for i = 3, n do
      if held[i] == nil then o[i] = o[i] + alpha * (rhs[i] - o[i]) end
    end
    if block then
      held[block], o[block] = blockAt, blockAt
    else
      -- At the minimum for this set of held stations: let go of the one that most wants back in.
      local worst, worstGain = nil, 1e-7
      for i = 3, n do
        if held[i] ~= nil and hi[i] - lo[i] >= 1e-6 then
          local grad = halfGradient(d0, d1, d2, g, o, i, n)
          local gain = (o[i] >= hi[i] - 1e-9) and grad or -grad
          if gain > worstGain then worst, worstGain = i, gain end
        end
      end
      if not worst then break end
      held[worst] = nil
    end
  end
  for i = 3, n do o[i] = clamp(o[i], lo[i], hi[i]) end
  return st, rounds
end

--- The line through the stations at their offsets: { n, x, y, z, s, k, kz, cap } with arc length s
-- (m from the first point), signed curvature k (1/m, + left) and crest curvature kz (1/m, >= 0 where the
-- road falls away, from smoothed heights).
function M.line(st)
  local n = st.n
  local L = { n = n, x = {}, y = {}, z = {}, s = {}, k = {}, kz = {}, cap = {}, v = {} }
  for i = 1, n do
    L.x[i], L.y[i] = st.x[i] + st.o[i] * st.nx[i], st.y[i] + st.o[i] * st.ny[i]
    L.z[i], L.cap[i] = st.z[i], st.cap[i]
    L.s[i] = i > 1 and L.s[i - 1] + sqrt((L.x[i] - L.x[i - 1]) ^ 2 + (L.y[i] - L.y[i - 1]) ^ 2) or 0
  end
  for i = 2, n - 1 do
    L.k[i] = menger(L.x[i - 1], L.y[i - 1], L.x[i], L.y[i], L.x[i + 1], L.y[i + 1])
  end
  L.k[1], L.k[n] = L.k[2] or 0, L.k[n - 1] or 0
  -- Where the line touches an edge its curvature peaks at a single point. No car follows a 4 m long
  -- spike, so the speeds must not be planned for one: spread it over the neighbours.
  for _ = 1, M.CURVATURE_SMOOTH_PASSES do
    local prev = L.k[1]
    for i = 2, n - 1 do
      local cur = L.k[i]
      L.k[i] = (prev + 2 * cur + L.k[i + 1]) / 4
      prev = cur
    end
  end
  -- Crests: second derivative of the smoothed height along the line.
  local z = {}
  for i = 1, n do z[i] = L.z[i] end
  for _ = 1, M.Z_SMOOTH_PASSES do
    local prev = z[1]
    for i = 2, n - 1 do
      local cur = z[i]
      z[i] = (prev + 2 * cur + z[i + 1]) / 4
      prev = cur
    end
  end
  for i = 2, n - 1 do
    local da, db = L.s[i] - L.s[i - 1], L.s[i + 1] - L.s[i]
    local zpp = 0
    if da > 1e-3 and db > 1e-3 then
      zpp = 2 * ((z[i + 1] - z[i]) / db - (z[i] - z[i - 1]) / da) / (da + db)
    end
    L.kz[i] = zpp < 0 and -zpp or 0
  end
  L.kz[1], L.kz[n] = L.kz[2] or 0, L.kz[n - 1] or 0
  return L
end

--- The speed envelope: line.v[i] = the fastest speed (m/s) at each point from which the car can still
-- make every corner ahead. opts: aLat (m/s^2 the tyres hold sideways), aBrake (m/s^2 of braking in a
-- straight line), vMax, vEnd (speed the line's end may be reached at: what lies beyond is unknown),
-- g, combine. Corner speed: v^2 k <= aLat with the load lost over a crest taken off; braking shares the
-- tyres with cornering and gets help or hindrance from the slope. opts.combine is the exponent of
-- that sharing: 2 = the full friction circle (brake deep into the corner, the tail gets light), 1 = a
-- diamond (brake almost in a straight line); default COMBINE_EXPONENT. Returns the line.
function M.envelope(line, opts)
  local n = line.n
  local g = opts.g or M.G
  local aLat, aBrake, vMax = opts.aLat, opts.aBrake, opts.vMax or math.huge
  local mu = aLat / g
  local combine = opts.combine or M.COMBINE_EXPONENT
  local v = line.v
  for i = 1, n do
    local k, kz = abs(line.k[i]), line.kz[i]
    local vc = vMax
    local den = k + mu * kz
    if den > 1e-6 then vc = min(vc, sqrt(aLat / den)) end
    if kz > 1e-6 then vc = min(vc, sqrt((1 - M.CREST_LOAD_SHARE) * g / kz)) end
    v[i] = min(vc, line.cap[i] or math.huge)
  end
  v[n] = min(v[n], opts.vEnd or v[n])
  for i = n - 1, 1, -1 do
    local ds = line.s[i + 1] - line.s[i]
    local vn = v[i + 1]
    local used = vn * vn * (abs(line.k[i + 1]) + abs(line.k[i])) / 2 / aLat
    local share = used < 1 and (1 - used ^ combine) ^ (1 / combine) or 0
    local a = aBrake * max(M.MIN_BRAKE_SHARE, share)
    local slope = ds > 1e-3 and (line.z[i + 1] - line.z[i]) / ds or 0
    a = max(0.5, a + g * clamp(slope, -0.3, 0.3)) -- uphill helps the brakes, downhill hurts
    v[i] = min(v[i], sqrt(vn * vn + 2 * a * ds))
  end
  return line
end

--- Where (px, py) is on the line. hint: the segment index of the last projection (searched from a little
-- behind it to `ahead` segments further, so the projection moves along the line and never jumps); nil
-- searches everything. Returns { i (segment), u (0..1 along it), s (arc position, extended past both
-- ends), y (offset, + left of the line), tx, ty (the segment's heading), past (beyond the last point) }.
function M.project(line, px, py, hint, ahead)
  local n = line.n
  local from, to = 1, n - 1
  if hint then
    from, to = max(1, hint - 2), min(n - 1, hint + (ahead or 12))
  end
  local best, bestD2, bestT, bestLen
  for i = from, to do
    local ex, ey = line.x[i + 1] - line.x[i], line.y[i + 1] - line.y[i]
    local len = sqrt(ex * ex + ey * ey)
    if len > 1e-6 then
      local tx, ty = ex / len, ey / len
      local t = (px - line.x[i]) * tx + (py - line.y[i]) * ty
      local tc = clamp(t, 0, len)
      if (i == 1 and t < 0) or (i == n - 1 and t > len) then tc = t end
      local d2 = (px - line.x[i] - tx * tc) ^ 2 + (py - line.y[i] - ty * tc) ^ 2
      if not bestD2 or d2 < bestD2 then
        best, bestD2, bestT, bestLen = i, d2, tc, len
      end
    end
  end
  if not best then
    return nil
  end
  local ex, ey = line.x[best + 1] - line.x[best], line.y[best + 1] - line.y[best]
  local tx, ty = ex / bestLen, ey / bestLen
  return { i = best, u = bestT / bestLen, s = line.s[best] + bestT,
    y = tx * (py - line.y[best]) - ty * (px - line.x[best]), tx = tx, ty = ty,
    past = best == n - 1 and bestT > bestLen }
end

--- Line values at arc position s (clamped): speed envelope v, curvature k, heading tx, ty, x, y.
-- hint: a segment index near s (optional). Also returns the segment index used.
function M.at(line, s, hint)
  local n = line.n
  local i = clamp(hint or 1, 1, n - 1)
  while i < n - 1 and line.s[i + 1] < s do i = i + 1 end
  while i > 1 and line.s[i] > s do i = i - 1 end
  local len = line.s[i + 1] - line.s[i]
  local u = len > 1e-6 and clamp((s - line.s[i]) / len, 0, 1) or 0
  local ex, ey = line.x[i + 1] - line.x[i], line.y[i + 1] - line.y[i]
  local l = sqrt(ex * ex + ey * ey)
  local out = {
    v = (line.v[i] or 0) + ((line.v[i + 1] or 0) - (line.v[i] or 0)) * u,
    k = line.k[i] + (line.k[i + 1] - line.k[i]) * u,
    x = line.x[i] + ex * u, y = line.y[i] + ey * u,
    tx = l > 1e-6 and ex / l or 1, ty = l > 1e-6 and ey / l or 0,
  }
  return out, i
end

--- Keep an obstacle out of the line: a car on (or coming along) the corridor. Narrows st.lo / st.hi
-- where the driver will meet it so the line passes on the side with more room, or, with no room on
-- either side, caps the speed so the driver slots in behind it (or stops for an oncoming one).
--   ob = { s (arc position of its centre, m from station 1), o (its offset, + left), u (its speed along
--          the corridor, m/s, negative = oncoming), length, width }
--   car = { v (own speed), halfWidth, front (own reference point to its front, m, default 0) }
--   opts = { clearance (m beside it, default 0.8), followGap (m behind it, default 8), maxT (s, default 8) }
-- Returns "pass", "follow", "stop" or nil when the obstacle does not matter.
function M.avoid(st, ob, car, opts)
  opts = opts or {}
  local clearance, followGap, maxT = opts.clearance or 0.8, opts.followGap or 8, opts.maxT or 8
  local half = (ob.length or 4.6) / 2
  local rel = ob.s - half - (car.front or 0)   -- m from the car's front to the obstacle's near end
  if rel < -2 * half - 2 then
    return nil -- already past it
  end
  local closing = max(car.v, 3) - ob.u
  -- A car just ahead stays in the plan even when the gap is not shrinking (the driver has matched its
  -- speed): letting go of it would mean accelerating into it again.
  local near = rel < followGap + M.NEAR_HEADWAY_S * car.v
  if closing <= 0.5 and (not near or closing < -M.PULLING_AWAY_MS) then
    return nil -- it pulls away
  end
  local t = closing > 0.5 and max(0, rel) / closing or 0
  if t > maxT then
    return nil
  end
  local meet = ob.s + ob.u * t
  -- Where it will be while the car goes by, with slack for both speeds changing.
  local slack = 4 + 0.5 * abs(ob.u) + 0.25 * car.v
  local from, to = min(ob.s, meet) - half - slack, max(ob.s, meet) + half + slack
  local i1 = max(3, floor(from / st.ds) + 1)
  local i2 = min(st.n, floor(to / st.ds) + 2)
  if i1 > i2 then
    return nil
  end
  local keep = (ob.width or 1.9) / 2 + car.halfWidth + clearance
  local roomL, roomR = math.huge, math.huge
  for i = i1, i2 do
    roomL = min(roomL, st.hi[i] - (ob.o + keep))
    roomR = min(roomR, (ob.o - keep) - st.lo[i])
  end
  if roomL >= 0 or roomR >= 0 then
    local left = roomL >= roomR
    for i = i1, i2 do
      if left then
        st.lo[i] = max(st.lo[i], ob.o + keep)
      else
        st.hi[i] = min(st.hi[i], ob.o - keep)
      end
    end
    return "pass"
  end
  -- No way round: hold its speed from followGap behind it (0 for an oncoming car: stop short of it).
  local capV = max(0, ob.u)
  if ob.u >= 0 and rel < followGap then
    capV = max(0, capV - M.FOLLOW_BACKOFF * (followGap - rel)) -- too close: drop back
  end
  local stopAt = (ob.u >= 0 and ob.s or meet) - half - followGap - (car.front or 0)
  local iCap = clamp(floor(stopAt / st.ds) + 1, 1, st.n)
  for i = iCap, st.n do
    st.cap[i] = min(st.cap[i], capV)
  end
  return ob.u >= 0 and "follow" or "stop"
end

return M
