-- pog_spike_props_geometry: pure geometry for placing spike strips across a lane.
--
-- No BeamNG dependencies. Every function takes plain values; "vectors" are any
-- tables or userdata with numeric x, y (and optionally z) fields, so BeamNG
-- vec3 values work as inputs. Returned vectors are plain tables {x, y, z}.
--
-- Conventions (world space, z up, as in BeamNG):
--   heading : degrees clockwise from +Y ("north"), so +X ("east") is 90.
--   right   : the horizontal direction 90 degrees clockwise from a tangent.
-- Right-hand traffic is assumed for "right lane" placement; the lane fraction
-- argument can be negated for left-hand traffic.

local M = {}

local EPSILON = 1e-9
local MAX_WALK_STEPS = 2000 -- guard against cycles in a malformed road graph

-- Build a plain vector.
function M.vec(x, y, z)
  return { x = x or 0, y = y or 0, z = z or 0 }
end

-- Copy any x/y/z value (table or userdata) into a plain vector.
function M.copy(v)
  return M.vec(v.x, v.y, v.z or 0)
end

function M.add(a, b)
  return M.vec(a.x + b.x, a.y + b.y, (a.z or 0) + (b.z or 0))
end

function M.sub(a, b)
  return M.vec(a.x - b.x, a.y - b.y, (a.z or 0) - (b.z or 0))
end

function M.scale(a, s)
  return M.vec(a.x * s, a.y * s, (a.z or 0) * s)
end

-- Horizontal (XY) dot product.
function M.dot2(a, b)
  return a.x * b.x + a.y * b.y
end

-- Horizontal (XY) length.
function M.len2(a)
  return math.sqrt(a.x * a.x + a.y * a.y)
end

-- Horizontal unit vector (z = 0), or nil for a zero-length input.
function M.normalize2(a)
  local l = M.len2(a)
  if l < EPSILON then
    return nil
  end
  return M.vec(a.x / l, a.y / l, 0)
end

-- Heading in degrees [0, 360) of a horizontal direction.
function M.headingDeg(dir)
  local h = math.deg(math.atan2(dir.x, dir.y))
  if h < 0 then
    h = h + 360
  end
  return h
end

-- Unit horizontal direction for a heading in degrees.
function M.dirFromHeading(deg)
  local r = math.rad(deg)
  return M.vec(math.sin(r), math.cos(r), 0)
end

-- Rotate a horizontal direction clockwise by `deg` degrees.
function M.rotate2(dir, deg)
  local r = math.rad(deg)
  local c, s = math.cos(r), math.sin(r)
  -- Clockwise rotation in a right-handed XY plane viewed from above.
  return M.vec(dir.x * c + dir.y * s, -dir.x * s + dir.y * c, 0)
end

-- Unit vector pointing to the right of a horizontal tangent.
function M.rightOf(tangent)
  local n = M.normalize2(tangent)
  if not n then
    return nil
  end
  return M.vec(n.y, -n.x, 0)
end

-- Signed angle in degrees (-180, 180] that rotates `from` onto `to`, clockwise positive.
function M.signedAngleDeg(from, to)
  local d = M.headingDeg(to) - M.headingDeg(from)
  while d > 180 do
    d = d - 360
  end
  while d <= -180 do
    d = d + 360
  end
  return d
end

-- Acute angle in degrees [0, 90] between two undirected axes.
function M.axisAngleDeg(a, b)
  local na, nb = M.normalize2(a), M.normalize2(b)
  if not na or not nb then
    return nil
  end
  local c = math.abs(M.dot2(na, nb))
  if c > 1 then
    c = 1
  end
  return math.deg(math.acos(c))
end

-- Principal (longest) horizontal axis of a point cloud.
-- Returns { axis = unit vector, length = extent along axis, width = extent across },
-- or nil with fewer than two distinct points.
function M.principalAxis2(points)
  local n = #points
  if n < 2 then
    return nil
  end
  local mx, my = 0, 0
  for _, p in ipairs(points) do
    mx, my = mx + p.x, my + p.y
  end
  mx, my = mx / n, my / n
  local sxx, syy, sxy = 0, 0, 0
  for _, p in ipairs(points) do
    local dx, dy = p.x - mx, p.y - my
    sxx, syy, sxy = sxx + dx * dx, syy + dy * dy, sxy + dx * dy
  end
  if sxx + syy < EPSILON then
    return nil
  end
  -- Orientation of the major eigenvector of the 2x2 covariance matrix.
  local theta = 0.5 * math.atan2(2 * sxy, sxx - syy)
  local axis = M.vec(math.cos(theta), math.sin(theta), 0)
  local across = M.vec(-axis.y, axis.x, 0)
  local minA, maxA, minB, maxB = math.huge, -math.huge, math.huge, -math.huge
  for _, p in ipairs(points) do
    local d = M.vec(p.x - mx, p.y - my, 0)
    local a, b = M.dot2(d, axis), M.dot2(d, across)
    minA, maxA = math.min(minA, a), math.max(maxA, a)
    minB, maxB = math.min(minB, b), math.max(maxB, b)
  end
  return { axis = axis, length = maxA - minA, width = maxB - minB, center = M.vec(mx, my, 0) }
end

-- Project point p onto segment a-b in the horizontal plane.
-- Returns t in [0, 1] and the projected point (z interpolated).
function M.projectOnSegment(p, a, b)
  local ab = M.sub(b, a)
  local l2 = M.dot2(ab, ab)
  local t = 0
  if l2 > EPSILON then
    t = M.dot2(M.sub(p, a), ab) / l2
  end
  t = math.max(0, math.min(1, t))
  return t, M.add(a, M.scale(ab, t))
end

local function lerp(a, b, t)
  return a + (b - a) * t
end

-- Walk `distance` metres along a road graph, starting on the edge between
-- nodes `startA` and `startB` at the projection of `fromPos`, heading in the
-- edge direction that best matches `forward`.
--
--   getNode(name) -> { pos = vector, radius = number|nil, links = { name, ... } } or nil
--
-- At each junction the walk takes the link that continues straightest.
-- Returns a table:
--   pos      : point reached (vector)
--   tangent  : unit horizontal direction of travel at that point
--   radius   : interpolated road half-width at that point (nil if unknown)
--   covered  : metres actually walked
--   complete : true if the full distance was walked, false at a dead end
--   path     : node names visited, starting with the first node ahead
-- or nil, reason when the start edge is unusable.
function M.walkRoad(getNode, startA, startB, fromPos, forward, distance)
  local nodeA, nodeB = getNode(startA), getNode(startB)
  if not nodeA or not nodeB then
    return nil, "start nodes not found"
  end
  local nameA, nameB = startA, startB
  local edge = M.sub(nodeB.pos, nodeA.pos)
  if M.len2(edge) < EPSILON then
    return nil, "start edge has zero length"
  end
  if forward and M.dot2(edge, forward) < 0 then
    nodeA, nodeB, nameA, nameB = nodeB, nodeA, nameB, nameA
  end

  local t, here = M.projectOnSegment(fromPos, nodeA.pos, nodeB.pos)
  local radiusHere = nodeA.radius and nodeB.radius and lerp(nodeA.radius, nodeB.radius, t) or nil
  local remaining = math.max(0, distance or 0)
  local covered = 0
  local path = { nameB }
  local tangent = M.normalize2(M.sub(nodeB.pos, nodeA.pos))

  for _ = 1, MAX_WALK_STEPS do
    local toB = M.sub(nodeB.pos, here)
    local segLen = M.len2(toB)
    if remaining <= segLen then
      local f = segLen > EPSILON and remaining / segLen or 0
      local pos = M.add(here, M.scale(toB, f))
      local tt = M.projectOnSegment(pos, nodeA.pos, nodeB.pos)
      local radius = nodeA.radius and nodeB.radius and lerp(nodeA.radius, nodeB.radius, tt) or radiusHere
      return {
        pos = pos, tangent = tangent, radius = radius,
        covered = covered + remaining, complete = true, path = path,
      }
    end
    remaining = remaining - segLen
    covered = covered + segLen

    -- Choose the straightest continuation from nodeB, never going back to nodeA.
    local bestName, bestNode, bestDot = nil, nil, -math.huge
    for _, linkName in ipairs(nodeB.links or {}) do
      if linkName ~= nameA then
        local candidate = getNode(linkName)
        local dir = candidate and M.normalize2(M.sub(candidate.pos, nodeB.pos))
        if dir then
          local d = M.dot2(dir, tangent)
          if d > bestDot then
            bestName, bestNode, bestDot = linkName, candidate, d
          end
        end
      end
    end
    if not bestNode then
      return {
        pos = M.copy(nodeB.pos), tangent = tangent, radius = nodeB.radius,
        covered = covered, complete = false, path = path,
      }
    end
    nodeA, nameA = nodeB, nameB
    nodeB, nameB = bestNode, bestName
    here = M.copy(nodeA.pos)
    tangent = M.normalize2(M.sub(nodeB.pos, nodeA.pos))
    path[#path + 1] = nameB
  end
  return nil, "walk exceeded step limit (cyclic graph?)"
end

-- Point to place a strip: offset sideways from the road centre line.
--   roadPos      : point on the road centre line
--   tangent      : road direction of travel
--   radius       : road half-width in metres
--   laneFraction : 0 = centre line, 0.5 = middle of the right half (right lane of a
--                  two-lane road), negative values go left
-- Returns the placement point (vector) or nil if the tangent is degenerate.
function M.lanePoint(roadPos, tangent, radius, laneFraction)
  local right = M.rightOf(tangent)
  if not right then
    return nil
  end
  return M.add(M.copy(roadPos), M.scale(right, (radius or 0) * (laneFraction or 0)))
end

-- Error between where we asked a prop to be and where it ended up.
-- Returns { horizontal, vertical, along, across } in metres; along/across are
-- relative to `tangent` (positive = further down the road / further right).
function M.positionError(target, actual, tangent)
  local d = M.sub(actual, target)
  local out = { horizontal = M.len2(d), vertical = d.z or 0 }
  local t = tangent and M.normalize2(tangent)
  if t then
    out.along = M.dot2(d, t)
    out.across = M.dot2(d, M.rightOf(t))
  end
  return out
end

-- Signed distance of `pos` past `origin` along `tangent` (negative = before it).
function M.alongDistance(pos, origin, tangent)
  local t = M.normalize2(tangent)
  if not t then
    return nil
  end
  return M.dot2(M.sub(pos, origin), t)
end

-- Quaternion {x, y, z, w} for a rotation of `deg` degrees about +Z
-- (counter-clockwise seen from above, the right-handed convention).
function M.quatAboutZ(deg)
  local half = math.rad(deg) * 0.5
  return { x = 0, y = 0, z = math.sin(half), w = math.cos(half) }
end

-- Rotate vector v by unit quaternion q (used by tests and for sanity checks).
function M.quatRotate(q, v)
  -- v' = v + 2w(q x v) + 2 q x (q x v)
  local qx, qy, qz, qw = q.x, q.y, q.z, q.w
  local vx, vy, vz = v.x, v.y, v.z or 0
  local cx = qy * vz - qz * vy
  local cy = qz * vx - qx * vz
  local cz = qx * vy - qy * vx
  local ccx = qy * cz - qz * cy
  local ccy = qz * cx - qx * cz
  local ccz = qx * cy - qy * cx
  return M.vec(vx + 2 * (qw * cx + ccx), vy + 2 * (qw * cy + ccy), vz + 2 * (qw * cz + ccz))
end

-- Fallback spawn rotation when the engine's quatFromDir is unavailable:
-- a yaw quaternion that turns the model's forward axis onto `heading`.
--   modelForward : "-y" (BeamNG vehicles are modelled facing -Y; unverified for
--                  props) or "+y".
function M.yawQuatForHeading(heading, modelForward)
  -- Rotating +Y counter-clockwise by a gives heading -a; rotating -Y gives heading 180 - a.
  local ccw
  if modelForward == "+y" then
    ccw = -heading
  else
    ccw = 180 - heading
  end
  return M.quatAboutZ(ccw)
end

return M
