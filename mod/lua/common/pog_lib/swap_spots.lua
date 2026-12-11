-- pog_lib/swap_spots: where a fresh police car joins a pursuit. Pure logic, no engine calls.
--
-- Greyson 2026-12-11: rather than more cars, "make the 6 we have smarter at swapping in (straggler out, fresh car
-- placed ahead on his predicted road)". A car that has fallen hopelessly behind goes back to the pool out of view
-- (pog_chase_straggler); its replacement comes in where the suspect is about to be, not somewhere around him:
--   * ahead: on the predicted road (pog_chase_predict.path) about `leadS` seconds of his driving ahead, facing his
--     way and already rolling, so he catches it up and it is right there to press, box or PIT;
--   * side: on a side road leaving that stretch, 40-140 m from the junction, facing the junction and standing, so
--     it pulls out behind him as he passes (the joining car real units would be, and out of view far more often
--     than a spot on the road he is looking down).
-- The caller tries the spots in order and takes the first that is out of the player's view and free.
--
--   local Spots = require("pog_lib/swap_spots")
--   for _, s in ipairs(Spots.candidates(index, path, { speed = 35, leadS = 7 })) do
--     -- s = { pos, dir, speed, kind = "ahead" | "side", along (m ahead of the suspect), node, cost }
--   end

local M = {}

M.LEAD_S = 7.0              -- s of the suspect's driving between him and the fresh car
M.MIN_AHEAD_M = 150         -- m: never nearer than this (he would see it appear) ...
M.MAX_AHEAD_M = 450         -- ... nor further (too long before it matters)
M.STEP_M = 40               -- m between candidate spots along the road
M.ROLL_FRACTION = 0.5       -- an ahead car starts at this fraction of his speed ...
M.ROLL_MAX = 25             -- ... at most this (m/s)
M.SIDE_MIN_M, M.SIDE_MAX_M = 40, 140 -- m from the junction along a side road
M.SIDE_COST_M = 60          -- a side spot counts as this much further from the ideal than an ahead spot
M.MAX_CANDIDATES = 12
M.TANGENT_M = 6             -- m either side of a spot for the road's direction there

local function unit(x, y)
  local l = math.sqrt(x * x + y * y)
  if l < 1e-9 then return 0, 0, 0 end
  return x / l, y / l, l
end

-- Position `dist` m along the path points ({ x, y, z, node, d }), with the next node.
local function pointAt(pts, dist)
  if dist <= 0 or #pts == 1 then return pts[1].x, pts[1].y, pts[1].z or 0, pts[2] and pts[2].node end
  for i = 2, #pts do
    local p, q = pts[i - 1], pts[i]
    if q.d >= dist then
      local u = (q.d - p.d) > 1e-6 and (dist - p.d) / (q.d - p.d) or 1
      return p.x + (q.x - p.x) * u, p.y + (q.y - p.y) * u, (p.z or 0) + ((q.z or 0) - (p.z or 0)) * u, q.node
    end
  end
  local l = pts[#pts]
  return l.x, l.y, l.z or 0, l.node
end

--- How far ahead the fresh car should be (m) for a suspect at `speed` m/s.
function M.idealAhead(speed, leadS)
  return math.max(M.MIN_AHEAD_M, math.min(M.MAX_AHEAD_M, (speed or 0) * (leadS or M.LEAD_S)))
end

-- Walk a side road from junction `j` through `first` until it is SIDE_MIN_M..SIDE_MAX_M from the junction.
-- Returns the node there, the node before it, or nil.
local function sideEnd(index, j, first, onPath)
  local prev, cur = j, first
  for _ = 1, 6 do
    local d = math.sqrt((cur.x - j.x) ^ 2 + (cur.y - j.y) ^ 2)
    if d >= M.SIDE_MIN_M then
      if d <= M.SIDE_MAX_M then return cur, prev end
      return nil
    end
    local nxt
    for _, l in ipairs(cur.links or {}) do
      local n = index.byName[l.to]
      if n and n ~= prev and not onPath[n.name] then nxt = n break end
    end
    if not nxt then return nil end
    prev, cur = cur, nxt
  end
  return nil
end

--- Spots for a fresh car, best first. path: pog_chase_predict.path (points[1] is the suspect).
-- opts: { speed (suspect m/s), leadS, minAhead, maxAhead }. Empty when the path is too short or standing.
function M.candidates(index, path, opts)
  opts = opts or {}
  local out = {}
  local pts = path and path.points
  if not pts or #pts < 2 or path.standing then return out end
  local speed = opts.speed or 0
  local ideal = M.idealAhead(speed, opts.leadS)
  local minA, maxA = opts.minAhead or M.MIN_AHEAD_M, math.min(opts.maxAhead or M.MAX_AHEAD_M, path.length or 0)
  if maxA < minA then return out end
  ideal = math.max(minA, math.min(maxA, ideal))
  local roll = math.min(M.ROLL_MAX, speed * M.ROLL_FRACTION)
  -- ahead on his road
  local d = minA
  while d <= maxA + 1e-6 do
    local x, y, z, node = pointAt(pts, d)
    local ax, ay = pointAt(pts, math.max(0, d - M.TANGENT_M))
    local bx, by = pointAt(pts, d + M.TANGENT_M)
    local dx, dy = unit(bx - ax, by - ay)
    if dx ~= 0 or dy ~= 0 then
      out[#out + 1] = { kind = "ahead", pos = { x = x, y = y, z = z }, dir = { x = dx, y = dy, z = 0 }, speed = roll,
        along = d, node = node, cost = math.abs(d - ideal) }
    end
    d = d + M.STEP_M
  end
  -- side roads leaving the stretch
  local onPath = {}
  for _, p in ipairs(pts) do if p.node then onPath[p.node] = true end end
  for _, p in ipairs(pts) do
    local j = p.node and index.byName[p.node]
    if j and p.d >= minA - M.SIDE_MAX_M * 0.5 and p.d <= maxA then
      for _, l in ipairs(j.links or {}) do
        local first = index.byName[l.to]
        if first and not onPath[first.name] then
          local e, before = sideEnd(index, j, first, onPath)
          if e then
            local dx, dy = unit(before.x - e.x, before.y - e.y)
            out[#out + 1] = { kind = "side", pos = { x = e.x, y = e.y, z = e.z }, dir = { x = dx, y = dy, z = 0 },
              speed = 0, along = p.d, node = e.name, junction = j.name,
              cost = math.abs(p.d - ideal) + M.SIDE_COST_M }
          end
        end
      end
    end
  end
  table.sort(out, function(a, b)
    if a.cost ~= b.cost then return a.cost < b.cost end
    return a.along < b.along
  end)
  while #out > M.MAX_CANDIDATES do table.remove(out) end
  return out
end

return M
