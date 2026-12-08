-- pog_spike_world_metrics: pure math for the `world` spike.
--
-- Everything here takes plain data and returns plain data. Points are any
-- tables (or BeamNG vec3 values) with numeric x, y, z fields; results are
-- plain tables {x, y, z}. Nothing here touches the engine, so the whole module
-- is unit-tested outside the game (tests/spec/world_metrics_spec.lua).

local M = {}

local sqrt, floor, acos, deg = math.sqrt, math.floor, math.acos, math.deg
local min, max = math.min, math.max

-- Below this length a vector counts as zero (no direction).
local EPSILON = 1e-9

-- Linear congruential generator constants (Numerical Recipes). 2^32 fits a
-- double exactly, so the arithmetic is exact in LuaJIT without bit ops.
local LCG_A, LCG_C, LCG_M = 1664525, 1013904223, 4294967296

---------------------------------------------------------------------------
-- Vectors
---------------------------------------------------------------------------

-- Euclidean distance between two points.
function M.distance(a, b)
  local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
  return sqrt(dx * dx + dy * dy + dz * dz)
end

-- Normalize a vector. Returns unit {x, y, z} and the original length.
-- A zero-length vector returns nil and 0.
function M.normalize(v)
  local len = sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
  if len < EPSILON then
    return nil, 0
  end
  return { x = v.x / len, y = v.y / len, z = v.z / len }, len
end

-- Unit direction and distance from `from` to `to`. Returns nil, 0 if equal.
function M.direction(from, to)
  return M.normalize({ x = to.x - from.x, y = to.y - from.y, z = to.z - from.z })
end

-- Angle between two vectors in degrees (0..180). Nil if either is zero.
function M.angleBetweenDeg(a, b)
  local ua = M.normalize(a)
  local ub = M.normalize(b)
  if not ua or not ub then
    return nil
  end
  local dot = ua.x * ub.x + ua.y * ub.y + ua.z * ub.z
  return deg(acos(max(-1, min(1, dot))))
end

-- Is `point` inside a circular view cone?
--   camPos, camFwd : camera position and forward vector (need not be unit)
--   fovDeg         : full cone angle in degrees (the cone half-angle is fovDeg / 2)
-- Returns inside (bool) and the angle off the forward axis in degrees.
-- A circular cone is an approximation of the real (rectangular) frustum.
function M.inViewCone(camPos, camFwd, fovDeg, point)
  local toPoint = { x = point.x - camPos.x, y = point.y - camPos.y, z = point.z - camPos.z }
  local angle = M.angleBetweenDeg(camFwd, toPoint)
  if angle == nil then
    return false, nil
  end
  return angle <= fovDeg * 0.5, angle
end

---------------------------------------------------------------------------
-- Paths and road graph
---------------------------------------------------------------------------

-- Total length of a polyline given as an array of points.
function M.pathLength(points)
  local total = 0
  for i = 2, #(points or {}) do
    total = total + M.distance(points[i - 1], points[i])
  end
  return total
end

-- Length of a path given as node ids, looking positions up in `nodes`
-- (nodes[id].pos). Returns length and the number of ids that had no position;
-- segments touching a missing node are skipped.
function M.pathLengthFromIds(ids, nodes)
  local total, missing = 0, 0
  local prev = nil
  for i = 1, #(ids or {}) do
    local node = nodes[ids[i]]
    local pos = node and node.pos
    if pos == nil then
      missing = missing + 1
    elseif prev ~= nil then
      total = total + M.distance(prev, pos)
    end
    prev = pos
  end
  return total, missing
end

-- Order-independent key for the edge between two node ids.
function M.edgeKey(a, b)
  a, b = tostring(a), tostring(b)
  if a < b then
    return a .. "\0" .. b
  end
  return b .. "\0" .. a
end

local function noteField(inventory, key, value)
  local entry = inventory[key]
  if not entry then
    entry = { count = 0, types = {} }
    inventory[key] = entry
  end
  entry.count = entry.count + 1
  local t = type(value)
  entry.types[t] = (entry.types[t] or 0) + 1
end

local function countInto(tbl, key)
  tbl[key] = (tbl[key] or 0) + 1
end

-- Accumulates statistics over road graph nodes fed one at a time, so the walk
-- can be split across frames. Expects the BeamNG map.getMap().nodes shape:
--   node = { pos = point, radius = number, links = { [otherId] = edge } }
--   edge = { drivability, oneWay, lanes ("+-" string), speedLimit (m/s), type, ... }
-- Edges are de-duplicated by node pair, so a graph that stores each edge on
-- one node (BeamNG does) or on both nodes gives the same totals.
local Accumulator = {}
Accumulator.__index = Accumulator

-- Create an accumulator. Optional extremes tracking finds far-apart nodes.
function M.newRoadAccumulator()
  return setmetatable({
    nodeCount = 0,
    nodesWithoutPos = 0,
    edgeCount = 0,
    duplicateEdges = 0,
    danglingEdges = 0, -- links to an id that is not in `nodes`
    totalLength = 0,
    nodeFields = {},
    edgeFields = {},
    seen = {},
    radii = {},
    drivability = {},
    speedLimits = {},
    edgeLengths = {},
    laneCounts = {},
    edgeTypes = {},
    oneWayEdges = 0,
    extremes = {},
  }, Accumulator)
end

function Accumulator:_trackExtreme(name, value, id, isMin)
  local current = self.extremes[name]
  if current == nil or (isMin and value < current.value) or (not isMin and value > current.value) then
    self.extremes[name] = { value = value, id = id }
  end
end

-- Add one node. `nodes` is the full table, used to resolve link targets.
function Accumulator:addNode(id, node, nodes)
  self.nodeCount = self.nodeCount + 1
  for key, value in pairs(node) do
    noteField(self.nodeFields, key, value)
  end
  local pos = node.pos
  if pos == nil then
    self.nodesWithoutPos = self.nodesWithoutPos + 1
  else
    self:_trackExtreme("minSum", pos.x + pos.y, id, true)
    self:_trackExtreme("maxSum", pos.x + pos.y, id, false)
    self:_trackExtreme("minDiff", pos.x - pos.y, id, true)
    self:_trackExtreme("maxDiff", pos.x - pos.y, id, false)
  end
  if type(node.radius) == "number" then
    table.insert(self.radii, node.radius)
  end
  if type(node.links) ~= "table" then
    return
  end
  for otherId, edge in pairs(node.links) do
    local key = M.edgeKey(id, otherId)
    if self.seen[key] then
      self.duplicateEdges = self.duplicateEdges + 1
    else
      self.seen[key] = true
      self:_addEdge(pos, nodes and nodes[otherId], edge)
    end
  end
end

function Accumulator:_addEdge(pos, other, edge)
  self.edgeCount = self.edgeCount + 1
  if type(edge) == "table" then
    for key, value in pairs(edge) do
      noteField(self.edgeFields, key, value)
    end
    if type(edge.drivability) == "number" then
      table.insert(self.drivability, edge.drivability)
    end
    if type(edge.speedLimit) == "number" then
      table.insert(self.speedLimits, edge.speedLimit)
    end
    if edge.oneWay == true then
      self.oneWayEdges = self.oneWayEdges + 1
    end
    if type(edge.lanes) == "string" then
      countInto(self.laneCounts, tostring(#edge.lanes))
    end
    countInto(self.edgeTypes, edge.type == nil and "(none)" or tostring(edge.type))
  end
  if other == nil or other.pos == nil or pos == nil then
    self.danglingEdges = self.danglingEdges + 1
    return
  end
  local len = M.distance(pos, other.pos)
  self.totalLength = self.totalLength + len
  table.insert(self.edgeLengths, len)
end

-- Plain-table summary of everything accumulated so far.
function Accumulator:result()
  return {
    nodeCount = self.nodeCount,
    nodesWithoutPos = self.nodesWithoutPos,
    edgeCount = self.edgeCount,
    duplicateEdges = self.duplicateEdges,
    danglingEdges = self.danglingEdges,
    totalLengthMeters = self.totalLength,
    oneWayEdges = self.oneWayEdges,
    nodeFields = self.nodeFields,
    edgeFields = self.edgeFields,
    radius = M.summarize(self.radii),
    drivability = M.summarize(self.drivability),
    speedLimitMps = M.summarize(self.speedLimits),
    edgeLengthMeters = M.summarize(self.edgeLengths),
    laneCounts = self.laneCounts,
    edgeTypes = self.edgeTypes,
    extremes = self.extremes,
  }
end

---------------------------------------------------------------------------
-- Statistics
---------------------------------------------------------------------------

-- Nearest-rank percentile of an ascending-sorted array; p in 0..100.
-- Returns nil for an empty array.
function M.percentile(sorted, p)
  local n = #sorted
  if n == 0 then
    return nil
  end
  local rank = math.ceil((p / 100) * n)
  return sorted[max(1, min(n, rank))]
end

-- Summary statistics of an array of numbers (input is not modified).
-- Returns {count, sum, mean, min, max, p50, p95}; only count = 0 when empty.
function M.summarize(values)
  local n = #(values or {})
  if n == 0 then
    return { count = 0 }
  end
  local sorted, sum = {}, 0
  for i = 1, n do
    sorted[i] = values[i]
    sum = sum + values[i]
  end
  table.sort(sorted)
  return {
    count = n,
    sum = sum,
    mean = sum / n,
    min = sorted[1],
    max = sorted[n],
    p50 = M.percentile(sorted, 50),
    p95 = M.percentile(sorted, 95),
  }
end

-- Round to `digits` decimal places (default 3). Non-numbers pass through.
function M.round(x, digits)
  if type(x) ~= "number" then
    return x
  end
  local scale = 10 ^ (digits or 3)
  return floor(x * scale + 0.5) / scale
end

-- Copy of a summarize() table with every number rounded, for compact JSON.
function M.roundSummary(summary, digits)
  local out = {}
  for k, v in pairs(summary or {}) do
    out[k] = M.round(v, digits)
  end
  return out
end

---------------------------------------------------------------------------
-- Sampling
---------------------------------------------------------------------------

-- Deterministic pseudo-random generator. Returns a function giving numbers in
-- [0, 1). Same seed, same sequence, so runs on different PCs are comparable.
function M.newLcg(seed)
  local state = floor(math.abs(seed or 1)) % LCG_M
  return function()
    state = (LCG_A * state + LCG_C) % LCG_M
    return state / LCG_M
  end
end

-- `count` points on an annulus around `center` (same z as center), at
-- distances in [minR, maxR], angles evenly spread with random jitter.
function M.ringPoints(center, count, minR, maxR, seed)
  local rand = M.newLcg(seed)
  local points = {}
  for i = 1, count do
    local angle = (i - 1 + rand()) / count * 2 * math.pi
    local r = minR + (maxR - minR) * rand()
    points[i] = { x = center.x + math.cos(angle) * r, y = center.y + math.sin(angle) * r, z = center.z }
  end
  return points
end

---------------------------------------------------------------------------
-- Raycasts
---------------------------------------------------------------------------

-- Interpret a castRayStatic-style result: the hit distance, which is >= the ray
-- length when nothing was hit. `clearance` (m) ignores hits within that distance
-- of the target (e.g. the target car's own body). Returns true if blocked.
function M.isBlocked(hitDist, rayLen, clearance)
  if type(hitDist) ~= "number" then
    return false
  end
  return hitDist < rayLen - (clearance or 0)
end

-- Classify a horizontal ray cast straight through a car from one side to the
-- other (the car's centre lies at rayLen / 2).
--   hitDist   : returned distance (>= rayLen means no hit)
--   rayLen    : ray length
--   halfWidth : the most the car's surface can be in front of its centre (m)
-- Returns "clear" (no hit), "vehicle" (hit where the car's side should be),
-- "early" (hit something before the car), or "late" (hit after the centre).
function M.classifyCrossRay(hitDist, rayLen, halfWidth)
  if type(hitDist) ~= "number" or hitDist >= rayLen then
    return "clear"
  end
  local centre = rayLen * 0.5
  if hitDist < centre - halfWidth then
    return "early"
  elseif hitDist <= centre then
    return "vehicle"
  end
  return "late"
end

---------------------------------------------------------------------------
-- Frame budget
---------------------------------------------------------------------------

-- Cost of periodic line-of-sight checks.
--   opts.units        : number of observers (police units)
--   opts.raysPerCheck : rays each observer casts per check
--   opts.hz           : checks per second per observer
--   opts.fps          : frames per second to spread the work over
--   opts.msPerRay     : measured cost of one ray (ms)
-- Returns:
--   raysPerSecond, raysPerFrame (average, perfectly staggered),
--   msPerFrameAvg (staggered), msWorstFrame (every unit in the same frame),
--   msPerSecond (total CPU per second of game time).
function M.losBudget(opts)
  local raysPerSecond = opts.units * opts.raysPerCheck * opts.hz
  local raysPerFrame = raysPerSecond / opts.fps
  return {
    raysPerSecond = raysPerSecond,
    raysPerFrame = raysPerFrame,
    msPerFrameAvg = raysPerFrame * opts.msPerRay,
    msWorstFrame = opts.units * opts.raysPerCheck * opts.msPerRay,
    msPerSecond = raysPerSecond * opts.msPerRay,
  }
end

-- Staggered scheduler: `count` jobs, each due once per `period` seconds, with
-- start offsets spread evenly so they rarely land in the same frame.
local Scheduler = {}
Scheduler.__index = Scheduler

-- Create a scheduler starting at time `now` (seconds).
function M.newStaggeredScheduler(count, period, now)
  local due = {}
  for i = 1, count do
    due[i] = (now or 0) + period * (i - 1) / count
  end
  return setmetatable({ period = period, nextDue = due }, Scheduler)
end

-- Indices of the jobs due at time `now`, in order. Each due job is advanced by
-- one period; a job that fell several periods behind runs once and catches up
-- to the next future slot (no burst of back-to-back runs).
function Scheduler:due(now)
  local out = {}
  for i, t in ipairs(self.nextDue) do
    if now >= t then
      table.insert(out, i)
      local nextT = t + self.period
      if nextT <= now then
        nextT = now + self.period
      end
      self.nextDue[i] = nextT
    end
  end
  return out
end

return M
