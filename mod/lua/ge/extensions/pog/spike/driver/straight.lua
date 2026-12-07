-- pog_spike_driver_straight: find the longest straight road on the road graph.
--
-- Pure logic, no BeamNG calls. The input is the table BeamNG returns from
-- map.getMap().nodes (GE): nodeId -> { pos = {x, y, z}, radius, links }, where
-- links[otherId] = edge { drivability, oneWay, lanes, inNode, outNode,
-- hiddenInNavi, gated, type }. Each edge is stored on one of its two nodes
-- only, so adjacency is rebuilt in both directions here.
--
-- The search is incremental so the caller can spread it over frames:
--   local search = Straight.newSearch(nodes, opts)
--   repeat local done = Straight.step(search, 200) until done
--   local chain = search.best -- nil if nothing qualified
--
-- A chain is { nodes = {id...}, points = {{x, y, z}...}, length, minLanes, minRadius }
-- ordered in a legal driving direction.

local M = {}

M.defaults = {
  minDrivability = 0.5,   -- edges below this are ignored
  minLanes = 2,           -- lanes in the driving direction
  maxTurnDeg = 12,        -- max heading change at any node
  maxChordDeviation = 4,  -- m, every node must stay this close to the start-end line
  maxGrade = 0.08,        -- rise over run per edge
  maxLength = 2500,       -- m, stop growing a chain beyond this
  laneWidth = 3.61,       -- m, used when an edge has no lane data (BeamNG's own fallback width)
}

local function copyOpts(opts)
  local out = {}
  for k, v in pairs(M.defaults) do out[k] = v end
  for k, v in pairs(opts or {}) do out[k] = v end
  return out
end

local function dist2d(a, b)
  local dx, dy = b.x - a.x, b.y - a.y
  return math.sqrt(dx * dx + dy * dy)
end

local function edgeKey(a, b)
  if a < b then return a .. "\0" .. b end
  return b .. "\0" .. a
end

-- Number of lanes an edge offers when driven from `from`. Uses the lanes
-- string when present ('+' = lane in the inNode->outNode direction), else
-- infers the total from the road width like BeamNG does.
function M.lanesFrom(edge, from, radiusA, radiusB, laneWidth)
  local lanes = edge.lanes
  if type(lanes) == "string" and #lanes > 0 then
    local forward = edge.inNode == nil or edge.inNode == from
    local _, plus = string.gsub(lanes, "%+", "")
    local _, minus = string.gsub(lanes, "%-", "")
    return forward and plus or minus
  end
  local total = math.max(1, math.floor((radiusA + radiusB) / laneWidth + 0.5))
  if edge.oneWay then
    return total
  end
  return math.max(1, math.floor(total / 2))
end

-- True if driving the edge from `from` is legal (one-way roads only one way).
function M.isLegal(edge, from)
  if not edge.oneWay then return true end
  return edge.inNode == nil or edge.inNode == from
end

local function usable(edge, opts)
  if (edge.drivability or 1) < opts.minDrivability then return false end
  if edge.hiddenInNavi or edge.gated then return false end
  if edge.type == "private" then return false end
  return true
end

-- Largest distance (2D) of any point from the line through first and last.
function M.chordDeviation(points)
  local n = #points
  if n < 3 then return 0 end
  local a, b = points[1], points[n]
  local dx, dy = b.x - a.x, b.y - a.y
  local len = math.sqrt(dx * dx + dy * dy)
  if len < 1e-6 then return math.huge end
  local worst = 0
  for i = 2, n - 1 do
    local p = points[i]
    local d = math.abs((p.x - a.x) * dy - (p.y - a.y) * dx) / len
    if d > worst then worst = d end
  end
  return worst
end

-- Heading change in degrees between segment p0->p1 and p1->p2.
function M.turnDeg(p0, p1, p2)
  local ax, ay = p1.x - p0.x, p1.y - p0.y
  local bx, by = p2.x - p1.x, p2.y - p1.y
  local la, lb = math.sqrt(ax * ax + ay * ay), math.sqrt(bx * bx + by * by)
  if la < 1e-6 or lb < 1e-6 then return 0 end
  local c = (ax * bx + ay * by) / (la * lb)
  c = math.max(-1, math.min(1, c))
  return math.deg(math.acos(c))
end

local function grade(a, b)
  local run = dist2d(a, b)
  if run < 1e-6 then return 0 end
  return math.abs((b.z or 0) - (a.z or 0)) / run
end

-- Create an incremental search over `nodes` (map.getMap().nodes).
function M.newSearch(nodes, opts)
  local ids = {}
  for id in pairs(nodes or {}) do
    ids[#ids + 1] = id
  end
  table.sort(ids, function(a, b) return tostring(a) < tostring(b) end) -- deterministic order
  return {
    nodes = nodes or {}, opts = copyOpts(opts), ids = ids,
    stage = "index", cursor = 1,
    adj = {}, seen = {}, seeds = {}, visited = {},
    best = nil, chainsTried = 0, edgeCount = 0,
  }
end

local function addAdj(search, a, b, edge)
  local key = edgeKey(a, b)
  if search.seen[key] then return end
  search.seen[key] = true
  search.edgeCount = search.edgeCount + 1
  search.adj[a] = search.adj[a] or {}
  search.adj[b] = search.adj[b] or {}
  table.insert(search.adj[a], { to = b, edge = edge })
  table.insert(search.adj[b], { to = a, edge = edge })
  table.insert(search.seeds, { a = a, b = b, edge = edge })
end

-- Can the chain step from node `from` to node `to` over `edge`?
local function stepOk(search, from, to, edge)
  local nodes, opts = search.nodes, search.opts
  local nf, nt = nodes[from], nodes[to]
  if not nf or not nt or not nf.pos or not nt.pos then return false end
  if not usable(edge, opts) or not M.isLegal(edge, from) then return false end
  if M.lanesFrom(edge, from, nf.radius or 0, nt.radius or 0, opts.laneWidth) < opts.minLanes then return false end
  if grade(nf.pos, nt.pos) > opts.maxGrade then return false end
  return true
end

local function pointOf(search, id)
  local p = search.nodes[id].pos
  return { x = p.x, y = p.y, z = p.z or 0 }
end

-- Grow the chain at one end. `forward` = true extends after the last node.
local function grow(search, chain, inChain, forward)
  local opts = search.opts
  while chain.length < opts.maxLength do
    local n = #chain.nodes
    local endId = forward and chain.nodes[n] or chain.nodes[1]
    local prevId = forward and chain.nodes[n - 1] or chain.nodes[2]
    local pEnd, pPrev = chain.points[forward and n or 1], chain.points[forward and n - 1 or 2]
    local bestNext, bestTurn, bestEdge = nil, math.huge, nil
    for _, link in ipairs(search.adj[endId] or {}) do
      local cand = link.to
      if cand ~= prevId and not inChain[cand] then
        local ok
        if forward then
          ok = stepOk(search, endId, cand, link.edge)
        else
          ok = stepOk(search, cand, endId, link.edge)
        end
        if ok then
          local pc = pointOf(search, cand)
          local turn
          if forward then
            turn = M.turnDeg(pPrev, pEnd, pc)
          else
            turn = M.turnDeg(pc, pEnd, pPrev)
          end
          if turn <= opts.maxTurnDeg and turn < bestTurn then
            bestNext, bestTurn, bestEdge = cand, turn, link.edge
          end
        end
      end
    end
    if not bestNext then return end

    local pc = pointOf(search, bestNext)
    if forward then
      table.insert(chain.points, pc)
    else
      table.insert(chain.points, 1, pc)
    end
    if M.chordDeviation(chain.points) > opts.maxChordDeviation then
      table.remove(chain.points, forward and #chain.points or 1)
      return
    end
    if forward then
      table.insert(chain.nodes, bestNext)
    else
      table.insert(chain.nodes, 1, bestNext)
    end
    inChain[bestNext] = true
    chain.length = chain.length + dist2d(pEnd, pc)
    local nodes = search.nodes
    local a, b = endId, bestNext
    if not forward then a, b = bestNext, endId end
    local lanes = M.lanesFrom(bestEdge, a, nodes[a].radius or 0, nodes[b].radius or 0, opts.laneWidth)
    chain.minLanes = math.min(chain.minLanes, lanes)
    chain.minRadius = math.min(chain.minRadius, nodes[bestNext].radius or 0)
    search.visited[edgeKey(a, b)] = true
  end
end

local function chainFromSeed(search, a, b, edge)
  local nodes = search.nodes
  local lanes = M.lanesFrom(edge, a, nodes[a].radius or 0, nodes[b].radius or 0, search.opts.laneWidth)
  local chain = {
    nodes = { a, b }, points = { pointOf(search, a), pointOf(search, b) },
    length = dist2d(nodes[a].pos, nodes[b].pos),
    minLanes = lanes,
    minRadius = math.min(nodes[a].radius or 0, nodes[b].radius or 0),
  }
  local inChain = { [a] = true, [b] = true }
  grow(search, chain, inChain, true)
  grow(search, chain, inChain, false)
  return chain
end

-- Advance the search by up to `budget` units of work (nodes indexed or seeds
-- tried). Returns true when the search is complete.
function M.step(search, budget)
  budget = budget or 100
  if search.stage == "index" then
    local ids, nodes = search.ids, search.nodes
    local last = math.min(#ids, search.cursor + budget - 1)
    for i = search.cursor, last do
      local a = ids[i]
      local node = nodes[a]
      if type(node) == "table" and type(node.links) == "table" then
        for b, edge in pairs(node.links) do
          if nodes[b] and type(edge) == "table" then
            addAdj(search, a, b, edge)
          end
        end
      end
    end
    search.cursor = last + 1
    if search.cursor > #ids then
      search.stage, search.cursor = "seed", 1
    end
    return false
  end

  if search.stage == "seed" then
    local seeds = search.seeds
    local last = math.min(#seeds, search.cursor + budget - 1)
    for i = search.cursor, last do
      local seed = seeds[i]
      if not search.visited[edgeKey(seed.a, seed.b)] then
        -- Try the legal direction(s) of the seed edge.
        for _, dir in ipairs({ { seed.a, seed.b }, { seed.b, seed.a } }) do
          local from, to = dir[1], dir[2]
          if stepOk(search, from, to, seed.edge) then
            search.chainsTried = search.chainsTried + 1
            local chain = chainFromSeed(search, from, to, seed.edge)
            if not search.best or chain.length > search.best.length then
              search.best = chain
            end
          end
        end
      end
    end
    search.cursor = last + 1
    if search.cursor > #seeds then
      search.stage = "done"
    end
    return search.stage == "done"
  end

  return true
end

-- Lateral offset (m, negative = right of the centre line) of the centre of
-- the rightmost lane in the driving direction, for a road whose half width is
-- `halfWidth`. Lane width is capped so very narrow roads stay on the road.
function M.rightLaneOffset(halfWidth, laneWidth)
  laneWidth = math.min(laneWidth or M.defaults.laneWidth, halfWidth)
  return -halfWidth + laneWidth / 2
end

-- Distance still needed (m) for a run: target accelerates over `accelDistance`,
-- then drives `seconds` at `speed`, plus `margin` at both ends.
function M.requiredLength(speed, seconds, accelDistance, margin)
  return accelDistance + speed * seconds + 2 * margin
end

---------------------------------------------------------------------------
-- polyline helpers
---------------------------------------------------------------------------

-- Cumulative 2D distance at each point of a polyline (first = 0).
function M.cumulative(points)
  local out = { 0 }
  for i = 2, #points do
    out[i] = out[i - 1] + dist2d(points[i - 1], points[i])
  end
  return out
end

-- Point at distance d along the polyline, clamped to its ends.
-- Returns x, y, z, fx, fy (unit horizontal direction of that segment).
function M.pointAtDistance(points, d)
  local n = #points
  if n < 2 then return nil end
  local cum = M.cumulative(points)
  d = math.max(0, math.min(d, cum[n]))
  local i = 1
  while i < n - 1 and cum[i + 1] < d do
    i = i + 1
  end
  local a, b = points[i], points[i + 1]
  local segLen = cum[i + 1] - cum[i]
  local t = segLen > 1e-9 and (d - cum[i]) / segLen or 0
  local fx, fy = b.x - a.x, b.y - a.y
  local len = math.sqrt(fx * fx + fy * fy)
  if len > 1e-9 then fx, fy = fx / len, fy / len end
  return a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, (a.z or 0) + ((b.z or 0) - (a.z or 0)) * t, fx, fy
end

-- Project (x, y) onto the polyline. Returns distance along it, signed
-- lateral offset (+ = left of the driving direction) and the distance to it.
function M.project(points, x, y)
  local cum = M.cumulative(points)
  local bestAlong, bestLat, bestDist = 0, 0, math.huge
  for i = 1, #points - 1 do
    local a, b = points[i], points[i + 1]
    local dx, dy = b.x - a.x, b.y - a.y
    local len2 = dx * dx + dy * dy
    local t = 0
    if len2 > 1e-12 then
      t = math.max(0, math.min(1, ((x - a.x) * dx + (y - a.y) * dy) / len2))
    end
    local px, py = a.x + dx * t, a.y + dy * t
    local dist = math.sqrt((x - px) ^ 2 + (y - py) ^ 2)
    if dist < bestDist then
      local len = math.sqrt(len2)
      bestDist = dist
      bestAlong = cum[i] + t * len
      bestLat = len > 1e-9 and ((x - a.x) * -dy + (y - a.y) * dx) / len or 0
    end
  end
  return bestAlong, bestLat, bestDist
end

-- Node ids of a chain that lie further than d along it (for AI paths that
-- start ahead of a car placed at distance d).
function M.nodesAfter(chain, d)
  local cum = M.cumulative(chain.points)
  local out = {}
  for i, id in ipairs(chain.nodes) do
    if cum[i] > d then
      out[#out + 1] = id
    end
  end
  return out
end

return M
