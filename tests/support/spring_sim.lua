-- spring_sim: a small node/beam integrator for checking that a POG mount holds still. Test support only.
--
-- It steps like BeamNG's physics: a fixed 2000 Hz step, semi-implicit Euler (velocity first, then
-- position), beams as springs with damping along the beam. Car nodes are moved by a prescribed path
-- (the car body), mount nodes are free. This is a stand-in for the game's solver, not a copy of it:
-- it catches an unstable spring/mass/damping mix and a mount that sags or swings, nothing finer.
--
--   local sim = require("spring_sim")
--   local r = sim.run({ nodes = {...}, beams = {...}, seconds = 2, carMotion = fn })
--   -- r.maxDrift (m): the largest distance a mount node moved from where it sits relative to the car
--   -- r.maxSpeed (m/s): the largest mount node speed relative to the car body
--   -- r.exploded: true once any node is further than 10 m from its start or is NaN
--   -- with spec.watch = node name and spec.quiet = m: r.lastLoud (s), the last time that node was further
--   -- than `quiet` from its rest spot (how long a bounce takes to die out)

local M = {}

M.DT = 1 / 2000      -- s, BeamNG's physics step
M.GRAVITY = -9.81    -- m/s^2 along +Z
M.EXPLODE_DIST = 10  -- m

local function len(x, y, z) return math.sqrt(x * x + y * y + z * z) end

-- spec.nodes: { name = { x, y, z, mass, fixed } }; spec.beams: { { a, b, k, c } };
-- spec.carMotion(t) -> dx, dy, dz offset of every fixed node at time t (default: none).
function M.run(spec)
  local nodes, order = {}, {}
  for name, n in pairs(spec.nodes) do
    nodes[name] = { x = n.x, y = n.y, z = n.z, x0 = n.x, y0 = n.y, z0 = n.z, vx = 0, vy = 0, vz = 0,
      m = n.mass, fixed = n.fixed }
    order[#order + 1] = name
  end
  table.sort(order)
  local beams = {}
  for _, b in ipairs(spec.beams) do
    local A, B = nodes[b[1]], nodes[b[2]]
    assert(A and B, "beam to unknown node " .. tostring(b[1]) .. "-" .. tostring(b[2]))
    beams[#beams + 1] = { A = A, B = B, k = b[3], c = b[4], L0 = len(B.x - A.x, B.y - A.y, B.z - A.z) }
  end
  local motion = spec.carMotion or function() return 0, 0, 0 end
  local steps = math.floor((spec.seconds or 1) / M.DT + 0.5)
  local settle = math.floor((spec.settleSeconds or 0.5) / M.DT + 0.5)
  local result = { maxDrift = 0, maxSpeed = 0, exploded = false, drift = {} }
  local rest = {}
  for i = 1, steps do
    local t = i * M.DT
    for _, name in ipairs(order) do
      local n = nodes[name]
      n.fx, n.fy, n.fz = 0, 0, n.fixed and 0 or n.m * M.GRAVITY
    end
    for _, b in ipairs(beams) do
      local A, B = b.A, b.B
      local dx, dy, dz = B.x - A.x, B.y - A.y, B.z - A.z
      local L = len(dx, dy, dz)
      if L > 1e-9 then
        local ux, uy, uz = dx / L, dy / L, dz / L
        local vrel = (B.vx - A.vx) * ux + (B.vy - A.vy) * uy + (B.vz - A.vz) * uz
        local f = b.k * (L - b.L0) + b.c * vrel
        A.fx, A.fy, A.fz = A.fx + f * ux, A.fy + f * uy, A.fz + f * uz
        B.fx, B.fy, B.fz = B.fx - f * ux, B.fy - f * uy, B.fz - f * uz
      end
    end
    local ox, oy, oz = motion(t)
    local ox1, oy1, oz1 = motion(t - M.DT)
    local cvx, cvy, cvz = (ox - ox1) / M.DT, (oy - oy1) / M.DT, (oz - oz1) / M.DT
    for _, name in ipairs(order) do
      local n = nodes[name]
      if n.fixed then
        n.x, n.y, n.z = n.x0 + ox, n.y0 + oy, n.z0 + oz
        n.vx, n.vy, n.vz = cvx, cvy, cvz
      else
        n.vx, n.vy, n.vz = n.vx + n.fx / n.m * M.DT, n.vy + n.fy / n.m * M.DT, n.vz + n.fz / n.m * M.DT
        n.x, n.y, n.z = n.x + n.vx * M.DT, n.y + n.vy * M.DT, n.z + n.vz * M.DT
        local away = len(n.x - n.x0 - ox, n.y - n.y0 - oy, n.z - n.z0 - oz)
        if away ~= away or away > M.EXPLODE_DIST then
          result.exploded = true
          return result
        end
        if i == settle then rest[name] = { n.x - ox, n.y - oy, n.z - oz } end
        if i > settle then
          local r = rest[name]
          local drift = len(n.x - ox - r[1], n.y - oy - r[2], n.z - oz - r[3])
          if drift > result.maxDrift then result.maxDrift = drift end
          if drift > (result.drift[name] or 0) then result.drift[name] = drift end
          if name == spec.watch and drift > (spec.quiet or 0) then result.lastLoud = t end
          local speed = len(n.vx - cvx, n.vy - cvy, n.vz - cvz)
          if speed > result.maxSpeed then result.maxSpeed = speed end
        end
      end
    end
  end
  return result
end

-- A road-like body motion: vertical bumps (amplitude m, frequency Hz) plus a side sway.
function M.bumpyRoad(amplitude, hz)
  local w = 2 * math.pi * hz
  return function(t)
    return 0.3 * amplitude * math.sin(0.7 * w * t), 0, amplitude * math.sin(w * t)
  end
end

-- One bump: the body rises `height` m and comes back down over `duration` s, starting at `at` s.
function M.bump(height, at, duration)
  return function(t)
    if t < at or t > at + duration then return 0, 0, 0 end
    return 0, 0, height * 0.5 * (1 - math.cos(2 * math.pi * (t - at) / duration))
  end
end

return M
