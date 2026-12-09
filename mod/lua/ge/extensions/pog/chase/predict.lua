-- pog_chase_predict: where is the suspect going? Pure logic over the pog_chase_roads index.
--
-- A pro pursuit driver does not chase the car's tail; it reads the road and goes for where the
-- car will be. This module walks the road graph ahead of the suspect the way a driver keeping
-- their line would go (straightest branch, biased by the way they are already turning), then
-- finds the first point on that path a police unit can reach no later than the suspect.
--
--   local path = P.path(index, pos, vel, n1, n2, { horizonS = 8, yawRate = 0.2 })
--   path.points   -- { {x, y, z, node, d} ... }, d = metres along the path from the suspect
--   P.pointAt(path, 120)                 -- position 120 m ahead along the path
--   P.intercept(path, suspectSpeed, unitPos, unitSpeed)   -- { x, y, node, d, tSuspect, tUnit }
--   P.maxCurvature(path, 0, 80)          -- 1/m, sharpest bend in the first 80 m
--
-- n1, n2: the closest road edge to the suspect (map.findClosestRoad through the adapter).

local M = {}

M.MIN_HORIZON_M = 60       -- always look at least this far ahead
M.MAX_HORIZON_M = 900
M.MAX_STEPS = 80           -- nodes walked at most
M.MAX_TURN_DEG = 110       -- branches turning more than this are not taken (no U-turns)
M.TURN_BIAS_M = 80         -- the current turn biases branch choice within this distance
M.TURN_BIAS_PER_RADS = 4.0 -- turn bias weight per rad/s of yaw rate, against straightness (cos of the angle):
M.TURN_BIAS_MAX = 1.5      -- a steady 0.3 rad/s turn outweighs going straight; a lane change (< 0.1) does not
M.MIN_SPEED = 1.0          -- m/s: slower than this the suspect is treated as standing
M.DETOUR = 1.3             -- road distance / straight distance assumed for the unit's route
M.INTERCEPT_MARGIN_S = 0.5 -- the unit should be there this much before the suspect

local function unit(x, y)
  local l = math.sqrt(x * x + y * y)
  if l < 1e-9 then return 0, 0, 0 end
  return x / l, y / l, l
end

local function allowed(l, from)
  return not l.oneWay or l.inNode == nil or l.inNode == from
end

--- Predicted path. Returns { points = {...}, length, standing } (points[1] is the suspect).
function M.path(index, pos, vel, n1, n2, opts)
  opts = opts or {}
  local p0 = { x = pos.x, y = pos.y, z = pos.z or 0, d = 0 }
  local out = { points = { p0 }, length = 0, standing = false }
  local dx, dy, speed = unit(vel.x or 0, vel.y or 0)
  local a, b = n1 and index.byName[n1], n2 and index.byName[n2]
  if speed < M.MIN_SPEED or not (a or b) then
    out.standing = true
    return out
  end
  local function ahead(n) return n and ((n.x - pos.x) * dx + (n.y - pos.y) * dy) or -math.huge end
  local cur, prev = a, b
  if ahead(b) > ahead(a) then cur, prev = b, a end
  if ahead(cur) <= 0 then
    -- The closest edge lies behind the suspect (just past a node): start from the node ahead of it.
    local best, bestAhead = nil, 0
    for _, l in ipairs(cur.links) do
      local nxt = index.byName[l.to]
      if nxt and nxt ~= prev and allowed(l, cur.name) and ahead(nxt) > bestAhead then
        best, bestAhead = nxt, ahead(nxt)
      end
    end
    if best then prev, cur = cur, best end
  end
  local horizon = math.max(M.MIN_HORIZON_M, math.min(M.MAX_HORIZON_M, speed * (opts.horizonS or 8)))
  local turn = opts.yawRate or 0
  local hx, hy = dx, dy
  local lastX, lastY, d = pos.x, pos.y, 0
  local maxCos = math.cos(math.rad(M.MAX_TURN_DEG))
  for _ = 1, M.MAX_STEPS do
    local sx, sy, seg = unit(cur.x - lastX, cur.y - lastY)
    if seg > 0.5 then
      hx, hy = sx, sy
    end
    d = d + seg
    out.points[#out.points + 1] = { x = cur.x, y = cur.y, z = cur.z, node = cur.name, d = d }
    lastX, lastY = cur.x, cur.y
    if d >= horizon then break end
    local best, bestScore
    for _, l in ipairs(cur.links) do
      local nxt = index.byName[l.to]
      if nxt and nxt ~= prev and allowed(l, cur.name) then
        local ex, ey = unit(nxt.x - cur.x, nxt.y - cur.y)
        local cosA = ex * hx + ey * hy
        if cosA >= maxCos then
          local cross = hx * ey - hy * ex -- + = branch turns left
          local score = cosA
          if d < M.TURN_BIAS_M then
            local w = math.min(M.TURN_BIAS_MAX, M.TURN_BIAS_PER_RADS * math.abs(turn))
            score = score + w * cross * (turn > 0 and 1 or -1)
          end
          if not bestScore or score > bestScore then best, bestScore = nxt, score end
        end
      end
    end
    if not best then break end
    prev, cur = cur, best
  end
  out.length = d
  return out
end

M.ROUTE_BRANCH_M = 250     -- routes split at junctions within this distance of the suspect
M.MAX_ROUTES = 4

-- Walk on from `cur` (coming from `prev`) along the straightest allowed branch until `horizon`.
local function extend(index, pts, cur, prev, d, horizon, hx, hy, maxCos)
  local lastX, lastY = pts[#pts].x, pts[#pts].y
  for _ = 1, M.MAX_STEPS do
    if d >= horizon then break end
    local best, bestCos
    for _, l in ipairs(cur.links) do
      local nxt = index.byName[l.to]
      if nxt and nxt ~= prev and allowed(l, cur.name) then
        local ex, ey = unit(nxt.x - cur.x, nxt.y - cur.y)
        local c = ex * hx + ey * hy
        if c >= maxCos and (not bestCos or c > bestCos) then best, bestCos = nxt, c end
      end
    end
    if not best then break end
    local sx, sy, seg = unit(best.x - lastX, best.y - lastY)
    if seg > 0.5 then hx, hy = sx, sy end
    d = d + seg
    pts[#pts + 1] = { x = best.x, y = best.y, z = best.z, node = best.name, d = d }
    lastX, lastY, prev, cur = best.x, best.y, cur, best
  end
  return d
end

--- Up to `opts.maxRoutes` (MAX_ROUTES) distinct routes the suspect could take: the main prediction
-- (M.path) first, then one route per other branch at each junction within ROUTE_BRANCH_M, each continued
-- along its straightest line. Routes are { points, length, branchD (m to the junction where it leaves
-- the main route), branchNode }. Units sent to different routes cover different escapes.
function M.routes(index, pos, vel, n1, n2, opts)
  opts = opts or {}
  local main = M.path(index, pos, vel, n1, n2, opts)
  local out = { main }
  if main.standing then
    return out
  end
  local maxRoutes = opts.maxRoutes or M.MAX_ROUTES
  local maxCos = math.cos(math.rad(M.MAX_TURN_DEG))
  local pts = main.points
  for i = 2, #pts - 1 do
    if #out >= maxRoutes or pts[i].d > M.ROUTE_BRANCH_M then break end
    local node, prevNode, nextNode = index.byName[pts[i].node], pts[i - 1].node and index.byName[pts[i - 1].node],
      index.byName[pts[i + 1].node]
    local hx, hy = unit(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
    for _, l in ipairs(node and node.links or {}) do
      local nxt = index.byName[l.to]
      if #out >= maxRoutes then break end
      if nxt and nxt ~= nextNode and nxt ~= prevNode and allowed(l, node.name) then
        local ex, ey, seg = unit(nxt.x - node.x, nxt.y - node.y)
        if ex * hx + ey * hy >= maxCos then
          local branch = {}
          for j = 1, i do branch[j] = pts[j] end
          local d = pts[i].d + seg
          branch[#branch + 1] = { x = nxt.x, y = nxt.y, z = nxt.z, node = nxt.name, d = d }
          d = extend(index, branch, nxt, node, d, main.length, ex, ey, maxCos)
          out[#out + 1] = { points = branch, length = d, standing = false, branchD = pts[i].d, branchNode = node.name }
        end
      end
    end
  end
  return out
end

M.EXIT_FAN_DEG = 25        -- off-road: roads this far to either side of the heading are offered too
M.EXIT_MIN_HORIZON_M = 150 -- off-road: always look at least this far for a road
M.EXIT_MIN_M = 25          -- a road met nearer than this is the one it drives beside (the road routes cover it)
M.EXIT_SLACK_M = 150       -- nodes this far beyond the horizon may still own a stretch the heading crosses

-- Where the ray from (px, py) along (dx, dy) first meets a road stretch within `horizon` m:
-- distance, the stretch's two nodes, the meeting point. nil when it meets none.
local function firstRoad(near, px, py, dx, dy, horizon)
  local bestT, bestA, bestB
  for _, a in ipairs(near) do
    for _, l in ipairs(a.links) do
      local b = near[l.to]
      if b and a.name < b.name then -- every stretch once
        local ex, ey = b.x - a.x, b.y - a.y
        local den = dx * ey - dy * ex
        if math.abs(den) > 1e-9 then
          local wx, wy = a.x - px, a.y - py
          local t = (wx * ey - wy * ex) / den
          local u = (wx * dy - wy * dx) / den
          if t >= 0 and t <= horizon and u >= 0 and u <= 1 and (not bestT or t < bestT) then
            bestT, bestA, bestB = t, a, b
          end
        end
      end
    end
  end
  if not bestT then return nil end
  return bestT, bestA, bestB, px + dx * bestT, py + dy * bestT
end

--- Where a suspect that has left the road will come out: the roads its heading (and EXIT_FAN_DEG to either
-- side of it) meets within opts.horizonS seconds of driving (at least EXIT_MIN_HORIZON_M). Each exit is a
-- route like M.routes gives ({ points, length, standing = false, offroad = true }): the suspect, the point
-- where it meets the road, the nearer node of that stretch, then on along the road the way it was heading.
-- So M.intercept and the commander's cutoffs work on them unchanged. The exit straight ahead comes first;
-- {} when it is standing, heads into open country, or only meets the road it is driving beside.
function M.exits(index, pos, vel, opts)
  opts = opts or {}
  local hx, hy, speed = unit(vel.x, vel.y)
  if speed < M.MIN_SPEED then
    return {}
  end
  local horizon = math.min(M.MAX_HORIZON_M, math.max(M.EXIT_MIN_HORIZON_M, speed * (opts.horizonS or 8)))
  -- The nodes that can own a stretch in reach: by index for the walk, by name for the links.
  local near, reach = {}, (horizon + M.EXIT_SLACK_M) ^ 2
  for _, n in ipairs(index.list) do
    if (n.x - pos.x) ^ 2 + (n.y - pos.y) ^ 2 <= reach then
      near[#near + 1] = n
      near[n.name] = n
    end
  end
  local maxCos = math.cos(math.rad(M.MAX_TURN_DEG))
  local out, taken = {}, {}
  local fan = math.rad(M.EXIT_FAN_DEG)
  for _, turn in ipairs({ 0, fan, -fan }) do
    local c, s = math.cos(turn), math.sin(turn)
    local dx, dy = hx * c - hy * s, hx * s + hy * c
    local t, a, b, x, y = firstRoad(near, pos.x, pos.y, dx, dy, horizon)
    if t and t >= M.EXIT_MIN_M then
      local da, db = math.sqrt((a.x - x) ^ 2 + (a.y - y) ^ 2), math.sqrt((b.x - x) ^ 2 + (b.y - y) ^ 2)
      local node, dn = a, da
      if db < da then node, dn = b, db end
      if not taken[node.name] then
        taken[node.name] = true
        local u = da + db > 1e-9 and da / (da + db) or 0
        local z = a.z + (b.z - a.z) * u
        local pts = {
          { x = pos.x, y = pos.y, z = pos.z or z, d = 0 },
          { x = x, y = y, z = z, d = t },
          { x = node.x, y = node.y, z = node.z, node = node.name, d = t + dn },
        }
        local d = extend(index, pts, node, nil, t + dn, t + dn + horizon, hx, hy, maxCos)
        out[#out + 1] = { points = pts, length = d, standing = false, offroad = true, straight = turn == 0 }
      end
    elseif t and turn == 0 then
      return {} -- it is about to be back on the road beside it
    end
  end
  table.sort(out, function(p, q)
    if p.straight ~= q.straight then return p.straight end
    return p.points[2].d < q.points[2].d
  end)
  return out
end

--- Position `dist` metres along the path (clamped to its ends): { x, y, z, node (next node) }.
function M.pointAt(path, dist)
  local pts = path.points
  if dist <= 0 or #pts == 1 then
    return { x = pts[1].x, y = pts[1].y, z = pts[1].z, node = pts[2] and pts[2].node }
  end
  for i = 2, #pts do
    local p, q = pts[i - 1], pts[i]
    if q.d >= dist then
      local u = (q.d - p.d) > 1e-6 and (dist - p.d) / (q.d - p.d) or 1
      return { x = p.x + (q.x - p.x) * u, y = p.y + (q.y - p.y) * u, z = (p.z or 0) + ((q.z or 0) - (p.z or 0)) * u,
        node = q.node }
    end
  end
  local l = pts[#pts]
  return { x = l.x, y = l.y, z = l.z, node = l.node }
end

--- First node on the path the unit reaches (straight distance x DETOUR at unitSpeed) at least
-- INTERCEPT_MARGIN_S before the suspect (at suspectSpeed). Returns { x, y, z, node, d, tSuspect,
-- tUnit, reachable }, the path's end node (reachable = false) when the unit cannot get ahead, or nil
-- when the path has no node.
function M.intercept(path, suspectSpeed, unitPos, unitSpeed, detour)
  detour = detour or M.DETOUR
  local vS, vU = math.max(suspectSpeed or 0, M.MIN_SPEED), math.max(unitSpeed or 0, M.MIN_SPEED)
  local last
  for i = 2, #path.points do
    local p = path.points[i]
    if p.node then
      local du = math.sqrt((p.x - unitPos.x) ^ 2 + (p.y - unitPos.y) ^ 2) * detour
      local tS, tU = p.d / vS, du / vU
      last = { x = p.x, y = p.y, z = p.z, node = p.node, d = p.d, tSuspect = tS, tUnit = tU, reachable = false }
      if tU + M.INTERCEPT_MARGIN_S <= tS then
        last.reachable = true
        return last
      end
    end
  end
  return last
end

--- Sharpest bend (1/m: turn angle per metre, averaged over each pair of segments) between
-- fromD and toD metres along the path. 0 on a straight or a too-short path.
function M.maxCurvature(path, fromD, toD)
  local pts, worst = path.points, 0
  for i = 2, #pts - 1 do
    local p, q, r = pts[i - 1], pts[i], pts[i + 1]
    if q.d >= fromD and q.d <= toD then
      local ax, ay, la = unit(q.x - p.x, q.y - p.y)
      local bx, by, lb = unit(r.x - q.x, r.y - q.y)
      if la > 0.5 and lb > 0.5 then
        local ang = math.abs(math.atan2(ax * by - ay * bx, ax * bx + ay * by))
        worst = math.max(worst, ang / ((la + lb) / 2))
      end
    end
  end
  return worst
end

return M
