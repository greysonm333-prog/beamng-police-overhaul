-- pog_chase_roads: a compact copy of the road graph for spawn spots and speed limits. Pure logic.
--
-- map.getMap() returns { nodes = { [name] = { pos, radius, links = { [name2] = edge } } } }.
-- West Coast USA has ~8,500 nodes (M0: walking them all cost 18 ms), so the index is built
-- in steps of STEP_NODES from a scheduler task, never in one frame.
--
--   local R = pog_chase_roads
--   local index = R.newIndex()
--   while not R.indexStep(index, graph.nodes) do end      -- one step per frame in the game
--   local spot = R.sampleSpawn(index, center, 150, 300, rng, accept)
--   local limit = R.speedLimit(index, n1, n2)
--
-- Edge fields read: speedLimit (m/s), drivability (0..1), oneWay, inNode (the node a one-way
-- edge starts from). [unverified: field names
-- from the vanilla map.lua; missing values fall back to defaults]

local M = {}

M.STEP_NODES = 1500             -- nodes copied per indexStep call
M.DEFAULT_LIMIT = 15.6          -- m/s (35 mph) when an edge has no usable speed limit
M.MIN_LIMIT, M.MAX_LIMIT = 5.0, 45.0 -- m/s: plausible range; outside it the default is used
M.MIN_DRIVABILITY = 0.6         -- spawn only on paved roads (dirt tracks are ~0.25 in vanilla maps)
M.SAMPLE_TRIES = 400            -- candidate nodes tried per sampleSpawn

local function num(v)
  return type(v) == "number" and v == v and math.abs(v) ~= math.huge and v or nil
end

local mirrorLinks

--- A new, empty index.
function M.newIndex()
  return { list = {}, byName = {}, cursor = nil, done = false, edges = 0 }
end

local function copyNode(index, name, node)
  local pos = type(node) == "table" and node.pos
  local x, y, z = pos and num(pos.x), pos and num(pos.y), pos and num(pos.z)
  if not (x and y and z) then
    return
  end
  local links = {}
  if type(node.links) == "table" then
    for other, edge in pairs(node.links) do
      edge = type(edge) == "table" and edge or {}
      links[#links + 1] = { to = other, speedLimit = num(edge.speedLimit), drivability = num(edge.drivability),
        oneWay = edge.oneWay == true, inNode = edge.inNode, lanes = type(edge.lanes) == "string" and edge.lanes or nil }
      index.edges = index.edges + 1
    end
  end
  local entry = { name = name, x = x, y = y, z = z, radius = num(node.radius) or 4, links = links }
  index.list[#index.list + 1] = entry
  index.byName[name] = entry
end

-- The game keeps each link on one side only: map.lua's convertToSingleSided() (0.40.6, the last step of
-- loading the map) leaves an edge in the links of its outNode alone, under the name of its inNode. Here
-- every node gets all of its roads: the missing side is filled in with the same road data (so a one-way
-- road keeps its direction: `inNode`). index.edges = roads, index.mirrored = sides filled in.
-- (Read as it stood, a road could be followed in one direction only: "noRoute" right behind a suspect.)
function mirrorLinks(index)
  local has = {}
  for _, n in ipairs(index.list) do
    local set = {}
    for _, l in ipairs(n.links) do set[l.to] = true end
    has[n.name] = set
  end
  local mirrored, sides = 0, 0
  for _, n in ipairs(index.list) do
    for i = 1, #n.links do -- (links added below go to other nodes, or behind i)
      local l = n.links[i]
      local other = index.byName[l.to]
      if other and other ~= n and not has[other.name][n.name] then
        other.links[#other.links + 1] = { to = n.name, speedLimit = l.speedLimit, drivability = l.drivability,
          oneWay = l.oneWay, inNode = l.inNode, lanes = l.lanes }
        has[other.name][n.name] = true
        mirrored = mirrored + 1
      end
    end
  end
  local oneWay, bothLanes = 0, 0
  for _, n in ipairs(index.list) do
    sides = sides + #n.links
    for _, l in ipairs(n.links) do
      if l.oneWay then
        oneWay = oneWay + 1
        if l.lanes and l.lanes:find("+", 1, true) and l.lanes:find("-", 1, true) then bothLanes = bothLanes + 1 end
      end
    end
  end
  index.mirrored, index.edges = mirrored, math.floor(sides / 2 + 0.5)
  -- For the log: how many roads the map marks one-way, and how many of those still have lanes both ways
  -- (edge.lanes: '+' a lane from inNode to outNode, '-' one back). Each road is counted on both of its sides.
  index.oneWay, index.oneWayBothLanes = math.floor(oneWay / 2 + 0.5), math.floor(bothLanes / 2 + 0.5)
end

--- Copy up to `max` (default STEP_NODES) more nodes. Returns true when the index is complete.
-- `nodes` must be the same table on every call (resumes with next()).
function M.indexStep(index, nodes, max)
  if index.done then
    return true
  end
  if type(nodes) ~= "table" then
    index.done = true
    return true
  end
  max = max or M.STEP_NODES
  local k, v = next(nodes, index.cursor)
  local n = 0
  while k ~= nil and n < max do
    copyNode(index, k, v)
    index.cursor = k
    n = n + 1
    k, v = next(nodes, k)
  end
  if k == nil then
    index.done, index.cursor = true, nil
    mirrorLinks(index)
  end
  return index.done
end

local function link(index, a, b)
  local na = index.byName[a]
  if not na then return nil end
  for _, l in ipairs(na.links) do
    if l.to == b then return l end
  end
  return nil
end

--- Speed limit (m/s) of the road between nodes n1 and n2 (either direction), or `default`
-- (DEFAULT_LIMIT) when unknown or implausible.
function M.speedLimit(index, n1, n2, default)
  default = default or M.DEFAULT_LIMIT
  local l = link(index, n1, n2) or link(index, n2, n1)
  local v = l and l.speedLimit
  if v and v >= M.MIN_LIMIT and v <= M.MAX_LIMIT then
    return v
  end
  return default
end

local function paved(l)
  return (l.drivability or 1) >= M.MIN_DRIVABILITY
end

-- May a car drive from `from` along link l? One-way edges only from their inNode.
local function allowed(l, from)
  return not l.oneWay or l.inNode == nil or l.inNode == from
end

--- A spawn spot on a paved road between minR and maxR metres (2D) from `center`.
-- rng: pog_core_rng instance (int, range). accept(spot) -> true to take a spot (out of view,
-- free, ...). Returns { pos = {x,y,z}, dir = {x,y,z}, node, toward, speedLimit } or nil, reason.
-- The direction follows an outgoing link (one-way roads only in their direction).
function M.sampleSpawn(index, center, minR, maxR, rng, accept, tries)
  local n = #index.list
  if n == 0 then
    return nil, "no road graph"
  end
  local minR2, maxR2 = minR * minR, maxR * maxR
  local inRing = 0
  for _ = 1, tries or M.SAMPLE_TRIES do
    local node = index.list[rng:int(1, n)]
    local dx, dy = node.x - center.x, node.y - center.y
    local d2 = dx * dx + dy * dy
    if d2 >= minR2 and d2 <= maxR2 and #node.links > 0 then
      inRing = inRing + 1
      local l = node.links[rng:int(1, #node.links)]
      local other = index.byName[l.to]
      if other and paved(l) and allowed(l, node.name) then
        local ex, ey = other.x - node.x, other.y - node.y
        local len = math.sqrt(ex * ex + ey * ey)
        if len > 1 then
          local spot = { pos = { x = node.x, y = node.y, z = node.z }, dir = { x = ex / len, y = ey / len, z = 0 },
            node = node.name, toward = other.name, speedLimit = M.speedLimit(index, node.name, other.name) }
          if not accept or accept(spot) then
            return spot
          end
        end
      end
    end
  end
  return nil, inRing == 0 and "no road in range" or "no acceptable spot"
end

local function segmentOffRoad(a, b, pos)
  local ex, ey = b.x - a.x, b.y - a.y
  local len2 = ex * ex + ey * ey
  local u = len2 > 1e-9 and math.max(0, math.min(1, ((pos.x - a.x) * ex + (pos.y - a.y) * ey) / len2)) or 0
  local px, py = a.x + ex * u, a.y + ey * u
  local d = math.sqrt((pos.x - px) ^ 2 + (pos.y - py) ^ 2)
  return math.max(0, d - (a.radius + (b.radius - a.radius) * u))
end

--- How far `pos` is outside the road near n1/n2 (m, 0 on the road): the smallest 2D distance to any road
-- segment touching n1 or n2, minus the road's half-width there (node radius, interpolated). nil when n1 is
-- unknown. Computed here rather than read from map.findClosestRoad's third value (meaning unverified), and
-- over all segments at both nodes so the exact edge the engine reports does not matter.
function M.offRoadDistance(index, n1, n2, pos)
  local a, b = index.byName[n1], n2 and index.byName[n2]
  if not a then
    return nil
  end
  local best = segmentOffRoad(a, b or a, pos)
  for _, node in ipairs({ a, b }) do
    for _, l in ipairs(node.links) do
      local other = index.byName[l.to]
      if other then best = math.min(best, segmentOffRoad(node, other, pos)) end
    end
  end
  return best
end

--- Nearest indexed node to `pos` (2D), linear scan. For tests and one-off lookups only;
-- the game uses map.findClosestRoad through the adapter.
function M.nearest(index, pos)
  local best, bestD
  for _, node in ipairs(index.list) do
    local d = (node.x - pos.x) ^ 2 + (node.y - pos.y) ^ 2
    if not bestD or d < bestD then
      best, bestD = node, d
    end
  end
  return best, bestD and math.sqrt(bestD)
end

return M
