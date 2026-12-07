-- pog_spike_spawn_geometry: pure geometry for the `spawn` spike: view cone tests and spawn candidate scoring.
--
-- No BeamNG dependencies. Points and vectors are any tables with numeric x, y, z
-- fields (BeamNG's vec3 qualifies), and every function returns plain tables, so
-- the module is unit-tested outside the game (tests/spec/spawn_geometry_spec.lua).
-- World convention assumed: z is up (true for BeamNG).

-- Loaded in game as a GE extension (a dependency of pog_spike_spawn) and
-- reached through its global.

local M = {}

local EPSILON = 1e-9

-- Candidate scoring weights. Distance closeness to the target distance matters a
-- bit more than how far outside the view cone the point is.
M.DISTANCE_WEIGHT = 0.6
M.ANGLE_WEIGHT = 0.4
-- Added to the score of a candidate confirmed hidden by a raycast, so any
-- occluded candidate outranks any candidate that is merely outside the cone.
M.OCCLUDED_BONUS = 1.0

local function vec(x, y, z)
  return { x = x, y = y, z = z }
end

--- Component-wise a - b. Returns a new table.
function M.sub(a, b)
  return vec(a.x - b.x, a.y - b.y, a.z - b.z)
end

--- Dot product of two vectors.
function M.dot(a, b)
  return a.x * b.x + a.y * b.y + a.z * b.z
end

--- Euclidean length of a vector.
function M.length(a)
  return math.sqrt(M.dot(a, a))
end

--- Unit vector in the direction of a, or nil if a is (near) zero.
function M.normalize(a)
  local len = M.length(a)
  if len < EPSILON then
    return nil
  end
  return vec(a.x / len, a.y / len, a.z / len)
end

--- Unit vector of a projected onto the ground plane (z = 0), or nil if vertical/zero.
function M.flatten(a)
  return M.normalize(vec(a.x, a.y, 0))
end

--- Distance between a and b ignoring height.
function M.horizontalDistance(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  elseif v > hi then
    return hi
  end
  return v
end

--- Half-angle (degrees) of the smallest cone around the view direction that
-- contains the whole rectangular view frustum.
--   vFovDeg : vertical field of view in degrees
--   aspect  : width / height of the screen
-- The frustum corner is the farthest direction from the view axis, so the cone
-- uses the diagonal: tan(half) = tan(vFov/2) * sqrt(1 + aspect^2).
function M.frustumHalfAngleDeg(vFovDeg, aspect)
  local halfV = math.rad(vFovDeg) / 2
  local t = math.tan(halfV) * math.sqrt(1 + aspect * aspect)
  return math.deg(math.atan(t))
end

--- Angle (degrees, 0..180) between the camera forward vector and the direction
-- from the camera to the point. Returns 0 when the point is at the camera.
function M.angleToPointDeg(camPos, camForward, point)
  local toPoint = M.normalize(M.sub(point, camPos))
  local fwd = M.normalize(camForward)
  if not toPoint or not fwd then
    return 0
  end
  return math.deg(math.acos(clamp(M.dot(toPoint, fwd), -1, 1)))
end

--- True if the point lies inside the view cone (half-angle plus a safety margin).
function M.isInViewCone(camPos, camForward, halfAngleDeg, marginDeg, point)
  return M.angleToPointDeg(camPos, camForward, point) <= halfAngleDeg + (marginDeg or 0)
end

--- Score one spawn candidate. Higher is better; nil means "never use".
--   c    : { distance = metres from the player, angleDeg = angle from camera forward,
--            occluded = true/false/nil (nil = not raycast yet) }
--   opts : { minDist, maxDist, targetDist, halfAngleDeg, marginDeg }
-- Rejected: outside [minDist, maxDist], inside the view cone, or known visible (occluded == false).
function M.scoreCandidate(c, opts)
  if c.distance < opts.minDist or c.distance > opts.maxDist then
    return nil
  end
  local coneLimit = opts.halfAngleDeg + (opts.marginDeg or 0)
  if c.angleDeg <= coneLimit then
    return nil
  end
  if c.occluded == false then
    return nil
  end
  local span = math.max(EPSILON, opts.maxDist - opts.minDist)
  local distanceScore = clamp(1 - math.abs(c.distance - opts.targetDist) / span, 0, 1)
  local angleScore = clamp((c.angleDeg - coneLimit) / math.max(EPSILON, 180 - coneLimit), 0, 1)
  local score = M.DISTANCE_WEIGHT * distanceScore + M.ANGLE_WEIGHT * angleScore
  if c.occluded == true then
    score = score + M.OCCLUDED_BONUS
  end
  return score
end

--- Score every candidate, drop rejected ones, and return a new array sorted by
-- score (best first). Each returned entry is the original table with `score` set.
-- Ties keep a stable order by `name` when present, for deterministic results.
function M.rankCandidates(candidates, opts)
  local out = {}
  for _, c in ipairs(candidates) do
    local s = M.scoreCandidate(c, opts)
    if s then
      c.score = s
      out[#out + 1] = c
    end
  end
  table.sort(out, function(a, b)
    if a.score ~= b.score then
      return a.score > b.score
    end
    return tostring(a.name or "") < tostring(b.name or "")
  end)
  return out
end

--- Greedily pick up to `count` entries from a ranked list, skipping any entry
-- closer than `minSeparation` metres (horizontal) to an already picked one.
-- Entries need a `pos` field.
function M.pickSpread(ranked, count, minSeparation)
  local picked = {}
  for _, c in ipairs(ranked) do
    if #picked >= count then
      break
    end
    local ok = true
    for _, p in ipairs(picked) do
      if M.horizontalDistance(c.pos, p.pos) < minSeparation then
        ok = false
        break
      end
    end
    if ok then
      picked[#picked + 1] = c
    end
  end
  return picked
end

--- Choose a driving heading at a road node: the link direction that points most
-- toward the target (usually the player), so a spawned unit drives toward them.
--   nodePos   : position of the road node
--   neighbors : array of neighbour node positions (linked nodes)
--   targetPos : where the unit should head
-- Returns unitDirection (flat, z = 0), index into neighbors; or nil if no usable link.
function M.chooseHeading(nodePos, neighbors, targetPos)
  local toTarget = M.flatten(M.sub(targetPos, nodePos))
  local bestDir, bestIndex, bestDot = nil, nil, -math.huge
  for i, n in ipairs(neighbors) do
    local dir = M.flatten(M.sub(n, nodePos))
    if dir then
      local d = toTarget and M.dot(dir, toTarget) or 0
      if d > bestDot then
        bestDir, bestIndex, bestDot = dir, i, d
      end
    end
  end
  return bestDir, bestIndex
end

--- Record a node's two-way, drivable road links in an undirected adjacency set.
-- The BeamNG road graph may store each edge on one of its two nodes only, so the
-- whole graph is fed through this before neighbours are read with neighborNames.
--   adj            : table name -> set of neighbour names (filled in place)
--   name           : this node's name
--   links          : the node's `links` table, otherName -> edge { drivability, oneWay }
--   minDrivability : edges below this drivability are ignored (missing value counts as 1)
-- One-way edges are skipped: a spawned car must be able to drive either way on them.
-- Returns the number of links added.
function M.addTwoWayLinks(adj, name, links, minDrivability)
  if type(links) ~= "table" then
    return 0
  end
  local added = 0
  for otherName, edge in pairs(links) do
    local drivability = type(edge) == "table" and tonumber(edge.drivability) or 1
    local oneWay = type(edge) == "table" and edge.oneWay
    if not oneWay and drivability >= (minDrivability or 0) and otherName ~= name then
      adj[name] = adj[name] or {}
      adj[otherName] = adj[otherName] or {}
      adj[name][otherName] = true
      adj[otherName][name] = true
      added = added + 1
    end
  end
  return added
end

--- Sorted neighbour names of a node in an adjacency set built by addTwoWayLinks.
function M.neighborNames(adj, name)
  local out = {}
  for other in pairs(adj[name] or {}) do
    out[#out + 1] = other
  end
  table.sort(out, function(a, b)
    return tostring(a) < tostring(b)
  end)
  return out
end

--- Right-hand vector of a flat heading (z up): rotate the heading -90 degrees about z.
function M.rightOf(dir)
  return vec(dir.y, -dir.x, 0)
end

--- Shift a road-centre point sideways into a driving lane.
--   pos       : road centre
--   dir       : unit heading
--   radius    : road half-width in metres (BeamNG road graph node radius)
--   keepRight : true for right-hand traffic
--   maxOffset : cap on the sideways shift in metres
-- Moves half the half-width toward the travel side, capped at maxOffset.
function M.laneOffsetPoint(pos, dir, radius, keepRight, maxOffset)
  local right = M.rightOf(dir)
  local side = keepRight and 1 or -1
  local offset = math.min((radius or 0) * 0.5, maxOffset or math.huge) * side
  return vec(pos.x + right.x * offset, pos.y + right.y * offset, pos.z)
end

--- Agreement between an intended heading and an actual one: the dot product of
-- their flattened unit vectors (1 = same, -1 = reversed). nil if either is degenerate.
function M.headingAgreement(intended, actual)
  local a, b = M.flatten(intended), M.flatten(actual)
  if not a or not b then
    return nil
  end
  return M.dot(a, b)
end

--- Raycast plan for a visibility test: the target points (above the road at
-- each height) and the direction/length from the eye to each.
-- Returns array of { target, dir, length } (dir is unit; skipped if target == eye).
function M.rayPlan(eye, groundPos, heights)
  local plan = {}
  for _, h in ipairs(heights) do
    local target = vec(groundPos.x, groundPos.y, groundPos.z + h)
    local delta = M.sub(target, eye)
    local len = M.length(delta)
    if len > EPSILON then
      plan[#plan + 1] = { target = target, dir = vec(delta.x / len, delta.y / len, delta.z / len), length = len }
    end
  end
  return plan
end

--- Interpret raycast results: a point is occluded only if every ray was blocked.
-- `hitDistances[i]` is what the engine returned for ray i (distance to the first
-- hit); a ray is "clear" if it reached at least `tolerance` short of its length.
function M.isOccluded(plan, hitDistances, tolerance)
  tolerance = tolerance or 0
  if #plan == 0 then
    return false
  end
  for i, ray in ipairs(plan) do
    local hit = hitDistances[i]
    if type(hit) ~= "number" or hit >= ray.length - tolerance then
      return false
    end
  end
  return true
end

return M
