-- pog_lib/ballistics: pure ballistics maths shared by the GE VM and every vehicle VM.
--
-- Loaded with require("pog_lib/ballistics"). Both VMs put lua/common on package.path
-- (vehicle main.lua line 11 sets "lua/common/?.lua"; GE main.lua requires mathlib and
-- utils from lua/common). No engine calls: vectors are plain {x, y, z} tables and
-- randomness comes from a caller-supplied function returning [0, 1).
--
-- Why pog_lib/ and not pog/: the extension loader maps an extension name to a module path
-- (pog_ballistics -> "pog/ballistics", extNameToLuaPath in lua/common/extensions.lua), so in the
-- vehicle VM require("pog/ballistics") returned the pog_ballistics extension itself (first
-- in-game run). No extension name maps to a directory with an underscore in it.
--
-- Units: metres, seconds, kilograms, joules, degrees for user-facing angles.
--
-- Contents
--   vector helpers            add, sub, scale, dot, cross, len, norm, lerp
--   flight                    dragK(round), step(pos, vel, k, dt) with gravity + quadratic drag
--   geometry                  rayBox (oriented box slab test), rayTriangle (Moller-Trumbore),
--                             segmentSphere, segmentPointDistance, falloff, reflect, bloomShot
--   aiming                    spread(dir, halfAngleDeg, rand), basis(dir)
--   terminal ballistics       energy, impact(round, speed, cosIncidence, material, rand)
--
-- The impact model is deliberately simple and tunable (see docs/weapons.md):
--   * grazing angle below the material's ricochet angle -> ricochet, keeps a share of speed;
--   * otherwise the round must spend  k * thickness / sin(grazing) * caliber_mm  joules to
--     get through; if it has that energy it exits slower, else it stops.
-- Calibrated so a 9 mm round goes through both skins of a car door, 00 buckshot barely
-- does, and an engine block stops pistol and rifle rounds.

local M = {}

M.GRAVITY = 9.81            -- m/s^2
M.AIR_DENSITY = 1.225       -- kg/m^3, sea level
M.MAX_STEP = 1 / 240        -- s; flight integration sub-step
M.MIN_GRAZING_SIN = 0.2     -- path-length factor cap for very oblique hits (5x thickness at most)
M.EPS = 1e-9

local sqrt, abs, min, max = math.sqrt, math.abs, math.min, math.max
local pi, sin, cos, asin, log = math.pi, math.sin, math.cos, math.asin, math.log

-- Vectors -------------------------------------------------------------------------------------------

local function v(x, y, z) return { x = x, y = y, z = z } end
M.vec = v

function M.add(a, b) return v(a.x + b.x, a.y + b.y, a.z + b.z) end
function M.sub(a, b) return v(a.x - b.x, a.y - b.y, a.z - b.z) end
function M.scale(a, s) return v(a.x * s, a.y * s, a.z * s) end
function M.dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
function M.cross(a, b) return v(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) end
function M.len(a) return sqrt(a.x * a.x + a.y * a.y + a.z * a.z) end
function M.lerp(a, b, t) return v(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t) end

--- Unit vector and the original length; a zero vector gives (nil, 0).
function M.norm(a)
  local l = M.len(a)
  if l < M.EPS then return nil, 0 end
  return v(a.x / l, a.y / l, a.z / l), l
end

-- Flight --------------------------------------------------------------------------------------------

--- Quadratic drag constant k (1/m) so that drag deceleration = k * |v| * v.
-- round: { mass (kg), diameter (m), cd (drag coefficient) }.
function M.dragK(round)
  local area = pi * (round.diameter * 0.5) ^ 2
  return M.AIR_DENSITY * (round.cd or 0.3) * area / (2 * round.mass)
end

--- Advance one projectile by dt seconds (sub-stepped). Returns new pos, new vel.
-- Midpoint (RK2) sub-steps: over 300 m a 9 mm round drops ~5 m and the error against an
-- RK4 reference stays under 1 cm at the default 240 Hz sub-step (unit-tested).
function M.step(pos, vel, k, dt, gravity)
  local g = gravity or M.GRAVITY
  local px, py, pz = pos.x, pos.y, pos.z
  local vx, vy, vz = vel.x, vel.y, vel.z
  local remaining = dt
  while remaining > M.EPS do
    local h = min(remaining, M.MAX_STEP)
    local d = k * sqrt(vx * vx + vy * vy + vz * vz)
    local mx = vx - d * vx * h * 0.5
    local my = vy - d * vy * h * 0.5
    local mz = vz - (d * vz + g) * h * 0.5
    local dm = k * sqrt(mx * mx + my * my + mz * mz)
    local nx = vx - dm * mx * h
    local ny = vy - dm * my * h
    local nz = vz - (dm * mz + g) * h
    px, py, pz = px + (vx + nx) * 0.5 * h, py + (vy + ny) * 0.5 * h, pz + (vz + nz) * 0.5 * h
    vx, vy, vz = nx, ny, nz
    remaining = remaining - h
  end
  return v(px, py, pz), v(vx, vy, vz)
end

-- Geometry ------------------------------------------------------------------------------------------

--- Ray (origin o, unit dir d, length len) against an oriented box.
-- box = { center = {x,y,z}, axes = { {x,y,z}, {x,y,z}, {x,y,z} } (unit), half = {hx, hy, hz} }
-- margin (m) inflates the box. Returns tEnter, tExit (clamped to [0, len]) or nil.
function M.rayBox(o, d, len, box, margin)
  margin = margin or 0
  local rel = M.sub(o, box.center)
  local tMin, tMax = 0, len
  for i = 1, 3 do
    local axis = box.axes[i]
    local h = box.half[i] + margin
    local e = M.dot(axis, rel)
    local f = M.dot(axis, d)
    if abs(f) > M.EPS then
      local t1 = (-h - e) / f
      local t2 = (h - e) / f
      if t1 > t2 then t1, t2 = t2, t1 end
      if t1 > tMin then tMin = t1 end
      if t2 < tMax then tMax = t2 end
      if tMin > tMax then return nil end
    elseif abs(e) > h then
      return nil
    end
  end
  return tMin, tMax
end

--- Moller-Trumbore ray/triangle test, both faces. Returns t, u, v (barycentric of b and c)
-- for 0 <= t <= maxT, else nil.
function M.rayTriangle(o, d, a, b, c, maxT)
  local e1x, e1y, e1z = b.x - a.x, b.y - a.y, b.z - a.z
  local e2x, e2y, e2z = c.x - a.x, c.y - a.y, c.z - a.z
  local px = d.y * e2z - d.z * e2y
  local py = d.z * e2x - d.x * e2z
  local pz = d.x * e2y - d.y * e2x
  local det = e1x * px + e1y * py + e1z * pz
  if abs(det) < 1e-12 then return nil end
  local inv = 1 / det
  local tx, ty, tz = o.x - a.x, o.y - a.y, o.z - a.z
  local u = (tx * px + ty * py + tz * pz) * inv
  if u < 0 or u > 1 then return nil end
  local qx = ty * e1z - tz * e1y
  local qy = tz * e1x - tx * e1z
  local qz = tx * e1y - ty * e1x
  local w = (d.x * qx + d.y * qy + d.z * qz) * inv
  if w < 0 or u + w > 1 then return nil end
  local t = (e2x * qx + e2y * qy + e2z * qz) * inv
  if t < 0 or (maxT and t > maxT) then return nil end
  return t, u, w
end

--- Unit normal of triangle abc (right-hand order), or nil if degenerate.
function M.triangleNormal(a, b, c)
  return M.norm(M.cross(M.sub(b, a), M.sub(c, a)))
end

--- Recoil bloom. heat in [0, 1] decays exponentially over dt seconds (time constant bloom.recoverS); returns
-- the spread (degrees) for a shot now and the heat after that shot. bloom = { perShot, maxFactor, recoverS }.
function M.bloomShot(baseSpreadDeg, heat, dt, bloom)
  if not bloom then return baseSpreadDeg, 0 end
  local h = (heat or 0) * math.exp(-math.max(0, dt or 0) / bloom.recoverS)
  local spreadDeg = baseSpreadDeg * (1 + h * bloom.maxFactor)
  h = math.min(1, h + bloom.perShot)
  return spreadDeg, h
end

--- Closest distance from point c to segment p0->p1, and the fraction along the segment where it occurs.
function M.segmentPointDistance(p0, p1, c)
  local d = M.sub(p1, p0)
  local a = M.dot(d, d)
  local t = 0
  if a > M.EPS then
    t = M.dot(M.sub(c, p0), d) / a
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
  end
  return M.len(M.sub(M.add(p0, M.scale(d, t)), c)), t
end

--- Volume factor (linear amplitude) for a sound heard at distance d (m): 1 inside refDistance, then 1/d
-- (sound pressure in open air: -6 dB per doubling of distance), 0 beyond maxDistance.
function M.falloff(d, refDistance, maxDistance)
  if d >= maxDistance then return 0 end
  if d <= refDistance then return 1 end
  return refDistance / d
end

--- Segment p0->p1 against a sphere; returns the entry fraction in [0, 1] or nil.
function M.segmentSphere(p0, p1, center, radius)
  local d = M.sub(p1, p0)
  local f = M.sub(p0, center)
  local a = M.dot(d, d)
  if a < M.EPS then
    return (M.dot(f, f) <= radius * radius) and 0 or nil
  end
  local b = 2 * M.dot(f, d)
  local c = M.dot(f, f) - radius * radius
  local disc = b * b - 4 * a * c
  if disc < 0 then return nil end
  local s = sqrt(disc)
  local t1 = (-b - s) / (2 * a)
  local t2 = (-b + s) / (2 * a)
  if t1 >= 0 and t1 <= 1 then return t1 end
  if t1 < 0 and t2 >= 0 then return 0 end
  return nil
end

--- Mirror direction d about the plane with unit normal n.
function M.reflect(d, n)
  local k = 2 * M.dot(d, n)
  return v(d.x - k * n.x, d.y - k * n.y, d.z - k * n.z)
end

-- Aiming --------------------------------------------------------------------------------------------

--- Two unit vectors perpendicular to unit dir (and to each other).
function M.basis(dir)
  local up = abs(dir.z) < 0.95 and v(0, 0, 1) or v(1, 0, 0)
  local right = M.norm(M.cross(dir, up))
  local up2 = M.cross(right, dir)
  return right, up2
end

--- Gaussian cone: a unit direction around dir whose angular error has standard deviation
-- halfAngleDeg (per axis). rand() returns [0, 1). halfAngleDeg <= 0 returns dir.
function M.spread(dir, halfAngleDeg, rand)
  if not halfAngleDeg or halfAngleDeg <= 0 then return v(dir.x, dir.y, dir.z) end
  local r1 = max(rand(), 1e-12)
  local r2 = rand()
  local mag = sqrt(-2 * log(r1))
  local sigma = halfAngleDeg * pi / 180
  local ax = mag * cos(2 * pi * r2) * sigma
  local ay = mag * sin(2 * pi * r2) * sigma
  local right, up = M.basis(dir)
  local out = M.add(dir, M.add(M.scale(right, math.tan(ax)), M.scale(up, math.tan(ay))))
  return (M.norm(out))
end

--- Rotate unit vector d by up to maxDeg in a random direction (uniform angle, uniform roll).
function M.jitter(d, maxDeg, rand)
  if not maxDeg or maxDeg <= 0 then return v(d.x, d.y, d.z) end
  local a = rand() * maxDeg * pi / 180
  local roll = rand() * 2 * pi
  local right, up = M.basis(d)
  local off = M.add(M.scale(right, cos(roll)), M.scale(up, sin(roll)))
  return (M.norm(M.add(M.scale(d, cos(a)), M.scale(off, sin(a)))))
end

-- Terminal ballistics -------------------------------------------------------------------------------

function M.energy(mass, speed) return 0.5 * mass * speed * speed end

function M.speedFromEnergy(mass, joules)
  if joules <= 0 then return 0 end
  return sqrt(2 * joules / mass)
end

--- Grazing angle in degrees between a unit direction and a surface with unit normal
-- (0 = skimming along the surface, 90 = straight in).
function M.grazingDeg(dir, normal)
  local c = abs(M.dot(dir, normal))
  if c > 1 then c = 1 end
  return asin(c) * 180 / pi
end

--- Energy (J) a round of diameter (m) must spend to pass a material at this grazing angle.
-- material = { k (J per mm thickness per mm caliber), thickness (mm) }; thicknessScale
-- multiplies the thickness (setting weapons.penetrationScale works the other way round).
function M.resistance(material, diameter, grazingDeg, thicknessScale)
  local s = sin(grazingDeg * pi / 180)
  if s < M.MIN_GRAZING_SIN then s = M.MIN_GRAZING_SIN end
  local t = (material.thickness or 1) * (thicknessScale or 1) / s
  return (material.k or 0) * t * diameter * 1000
end

--- What happens when a round meets a surface.
-- round  = { mass, diameter }
-- speed  = impact speed (m/s), grazing = grazing angle (deg)
-- material = { k, thickness, ricochetDeg, ricochetKeep, deflectDeg, stops }
-- opts   = { rand = fn, thicknessScale = number, noRicochet = bool }
-- Returns { kind = "ricochet" | "penetrate" | "stop", speedOut, absorbed (J), deflectDeg }.
function M.impact(round, speed, grazing, material, opts)
  opts = opts or {}
  local e = M.energy(round.mass, speed)
  local ricDeg = material.ricochetDeg or 0
  if not opts.noRicochet and ricDeg > 0 then
    local limit = ricDeg
    if opts.rand then
      limit = ricDeg * (0.8 + 0.4 * opts.rand()) -- +-20 % so ricochets are not a hard line
    end
    if grazing < limit then
      local keep = material.ricochetKeep or 0.6
      local out = speed * keep
      return { kind = "ricochet", speedOut = out, absorbed = e - M.energy(round.mass, out),
        deflectDeg = material.deflectDeg or 3 }
    end
  end
  if material.stops then
    return { kind = "stop", speedOut = 0, absorbed = e, deflectDeg = 0 }
  end
  local need = M.resistance(material, round.diameter, grazing, opts.thicknessScale)
  if e <= need then
    return { kind = "stop", speedOut = 0, absorbed = e, deflectDeg = 0 }
  end
  local left = e - need
  -- Deflection grows as the round loses energy: a round that barely makes it through
  -- tumbles more than one that keeps most of its speed.
  local lost = need / e
  return { kind = "penetrate", speedOut = M.speedFromEnergy(round.mass, left), absorbed = need,
    deflectDeg = (material.deflectDeg or 0) * lost }
end

--- Momentum (N s) handed to the target by a hit: m * (v_in - v_out) along the path.
function M.impulse(mass, speedIn, speedOut)
  return mass * max(0, speedIn - (speedOut or 0))
end

-- Serialisation ---------------------------------------------------------------------------------------

--- Plain value (numbers, strings, booleans, nested tables) as a Lua literal, for messages
-- between VMs (queueGameEngineLua / queueLuaCommand). Numbers keep 9 significant digits
-- (sub-millimetre at 100 km); NaN and infinities become 0.
function M.encode(value, depth)
  depth = depth or 0
  local t = type(value)
  if t == "number" then
    if value ~= value or value == math.huge or value == -math.huge then return "0" end
    if value == math.floor(value) and math.abs(value) < 1e15 then return string.format("%d", value) end
    return string.format("%.9g", value)
  elseif t == "string" then
    return string.format("%q", value)
  elseif t == "boolean" or t == "nil" then
    return tostring(value)
  elseif t == "table" then
    assert(depth < 10, "encode: table too deep")
    local parts = {}
    local n = #value
    for i = 1, n do parts[#parts + 1] = M.encode(value[i], depth + 1) end
    local keys = {}
    for k in pairs(value) do
      if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then keys[#keys + 1] = k end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
      local key
      if type(k) == "string" and k:match("^[%a_][%w_]*$") then
        key = k
      else
        key = "[" .. M.encode(k, depth + 1) .. "]"
      end
      parts[#parts + 1] = key .. "=" .. M.encode(value[k], depth + 1)
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return "nil"
end

--- Deterministic [0, 1) generator (32-bit LCG) so a shot can be replayed from its seed.
function M.rng(seed)
  local s = math.floor(math.abs(seed or 1)) % 2147483648
  if s == 0 then s = 1 end
  return function()
    s = (1103515245 * s + 12345) % 2147483648
    return s / 2147483648
  end
end

return M
