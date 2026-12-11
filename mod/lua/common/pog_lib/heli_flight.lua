-- pog_lib/heli_flight: where the police helicopter flies and how it is oriented. Pure math, no engine calls.
--
-- Real pursuit crews do not hover straight over the car. The tactical flight officer (left seat) keeps the
-- suspect off the aircraft's left door, so the helicopter runs parallel to a moving car, off to its side and a
-- little behind, and flies a left-hand orbit (counter-clockwise seen from above) round a car that is slow or
-- stopped. The loudspeaker is aimed out of the left side too (San Diego PD air support FAQ). Altitudes in real
-- work are 500-2000 ft; the defaults here are lower so the aircraft reads on screen (settings scale them).
--
--   local F = require("pog_lib/heli_flight")
--   local heli = F.new(pos, opts)                     -- opts: see M.DEFAULTS
--   local st = F.station(heli, target, dt)           -- target = { pos, vel, groundZ }
--   F.step(heli, dt, st, { groundZ = zUnderHeli })   -- moves heli.pos / heli.vel, updates attitude
--   local q = F.quat(heli.yaw, heli.pitch, heli.roll) -- {x, y, z, w} for the model
--
-- World frame: x east, y north, z up (BeamNG). The model's nose points along +y at yaw 0; yaw turns it
-- counter-clockwise (towards -x / west) like a heading angle measured from north to the left.

local M = {}

local G = 9.81                -- m/s^2

M.DEFAULTS = {
  altitudeM = 110,            -- m above the car while following it
  sideM = 95,                 -- m to the car's side (positive: the car's right, so it is off the left door)
  behindM = 45,               -- m behind the car (along its travel direction)
  leadS = 0.8,                -- s of the car's velocity added to the station (stays level with it)
  orbitRadiusM = 120,         -- m radius of the left-hand orbit round a slow or stopped car
  orbitPeriodS = 70,          -- s per orbit
  orbitBelowMps = 4,          -- m/s: a car slower than this is orbited
  followAboveMps = 12,        -- m/s: a car faster than this is paralleled; in between the two are blended
  maxSpeedMps = 80,           -- m/s top speed (~155 kt; police AS350/H125 cruise ~ 125-135 kt, Vne ~ 155 kt)
  maxAccelMps2 = 6.5,         -- m/s^2 horizontal
  maxClimbMps = 9,            -- m/s vertical
  gainPerS = 0.55,            -- 1/s: how hard it closes the distance to the station
  brakeShare = 0.7,           -- share of maxAccel the approach plans to brake with (the rest is margin)
  responseS = 1.1,            -- s: velocity response time constant
  minClearanceM = 45,         -- m: never lower than this over the ground or a roof under it
  yawRateDegS = 50,           -- deg/s
  hoverFaceBelowMps = 12,     -- m/s: slower than this it turns to keep the car off its left door
  maxPitchRad = 0.32,         -- nose down/up limit (~18 deg)
  maxRollRad = 0.45,          -- bank limit (~26 deg)
  attitudeS = 0.6,            -- s: attitude smoothing
  dragTiltPerMps = 0.0028,    -- rad of nose-down per m/s of forward speed (rotor disc tilted to hold speed)
}

local function clamp(v, lo, hi) return v < lo and lo or (v > hi and hi or v) end
local function len2(x, y) return math.sqrt(x * x + y * y) end

--- Smallest signed difference a - b of two angles, in (-pi, pi].
function M.angleDiff(a, b)
  local d = (a - b) % (2 * math.pi)
  if d > math.pi then d = d - 2 * math.pi end
  return d
end

--- Yaw (rad) that points the nose (+y at yaw 0) along the horizontal direction (dx, dy).
function M.yawOf(dx, dy)
  return math.atan2(-dx, dy)
end

--- Nose direction of a yaw: the unit vector the model's +y axis points along.
function M.forward(yaw)
  return -math.sin(yaw), math.cos(yaw)
end

--- New helicopter state at `pos` ({x,y,z}). `opts` overrides M.DEFAULTS.
function M.new(pos, opts)
  local o = {}
  for k, v in pairs(M.DEFAULTS) do o[k] = v end
  for k, v in pairs(opts or {}) do o[k] = v end
  return {
    opts = o, pos = { x = pos.x, y = pos.y, z = pos.z }, vel = { x = 0, y = 0, z = 0 },
    accel = { x = 0, y = 0, z = 0 }, yaw = 0, pitch = 0, roll = 0,
    orbitAngle = nil, carDir = nil,
  }
end

-- The car's travel direction, remembered while it is too slow to have one.
local function carDirection(heli, vel)
  local sp = len2(vel.x or 0, vel.y or 0)
  if sp > 1.5 then
    heli.carDir = { x = vel.x / sp, y = vel.y / sp }
  end
  return heli.carDir or { x = 0, y = 1 }, sp
end

--- The point the helicopter wants to be at now: beside and behind a moving car, on a left-hand orbit round
-- a slow one, blended in between. target = { pos = {x,y,z}, vel = {x,y}, groundZ = ground height at the car
-- (optional, defaults to pos.z) }. Advances the orbit by dt. Returns { x, y, z, vx, vy } (the station's own
-- velocity, so the helicopter can match it).
function M.station(heli, target, dt)
  local o = heli.opts
  local p, v = target.pos, target.vel or { x = 0, y = 0 }
  local dir, speed = carDirection(heli, v)
  local right = { x = dir.y, y = -dir.x }
  local fx = p.x + right.x * o.sideM - dir.x * o.behindM + (v.x or 0) * o.leadS
  local fy = p.y + right.y * o.sideM - dir.y * o.behindM + (v.y or 0) * o.leadS
  -- the orbit angle follows the helicopter's own bearing from the car, so switching to the orbit never jumps
  local bx, by = heli.pos.x - p.x, heli.pos.y - p.y
  local w = clamp((speed - o.orbitBelowMps) / math.max(o.followAboveMps - o.orbitBelowMps, 0.1), 0, 1)
  if w >= 1 or heli.orbitAngle == nil then
    heli.orbitAngle = math.atan2(by, bx)
  end
  heli.orbitAngle = heli.orbitAngle + (2 * math.pi / o.orbitPeriodS) * (dt or 0) * (1 - w) -- counter-clockwise
  local ox = p.x + math.cos(heli.orbitAngle) * o.orbitRadiusM
  local oy = p.y + math.sin(heli.orbitAngle) * o.orbitRadiusM
  local omega = 2 * math.pi / o.orbitPeriodS
  local ovx = -math.sin(heli.orbitAngle) * o.orbitRadiusM * omega
  local ovy = math.cos(heli.orbitAngle) * o.orbitRadiusM * omega
  local gz = target.groundZ or p.z
  return {
    x = ox + (fx - ox) * w, y = oy + (fy - oy) * w, z = gz + o.altitudeM,
    vx = ovx * (1 - w) + (v.x or 0) * w, vy = ovy * (1 - w) + (v.y or 0) * w,
  }
end

--- A station that is just a point to fly to (inbound, leaving): no velocity to match.
function M.waypoint(x, y, z)
  return { x = x, y = y, z = z, vx = 0, vy = 0 }
end

-- Clamp a 2D vector to a length.
local function cap2(x, y, maxLen)
  local l = len2(x, y)
  if l > maxLen and l > 0 then return x / l * maxLen, y / l * maxLen end
  return x, y
end

--- Advance the helicopter by dt towards `st` (from station or waypoint). env = { groundZ = ground or roof
-- height under the helicopter (optional), faceX, faceY = a point to keep off the left door when slow
-- (optional) }. Updates pos, vel, accel and the attitude (yaw, pitch, roll).
function M.step(heli, dt, st, env)
  if not dt or dt <= 0 then return end
  local o = heli.opts
  env = env or {}
  -- desired velocity: the station's own velocity plus a pull towards it. The pull never asks for more closing
  -- speed than the helicopter can brake off before it gets there (v^2 = 2 a d), so it arrives without
  -- flying past; the sum is capped at top speed
  local ex, ey = st.x - heli.pos.x, st.y - heli.pos.y
  local dist = len2(ex, ey)
  local pull = math.min(dist * o.gainPerS, math.sqrt(2 * o.maxAccelMps2 * o.brakeShare * dist))
  local px, py = 0, 0
  if dist > 1e-6 then px, py = ex / dist * pull, ey / dist * pull end
  local dvx, dvy = cap2((st.vx or 0) + px, (st.vy or 0) + py, o.maxSpeedMps)
  local floorZ = env.groundZ and (env.groundZ + o.minClearanceM) or -math.huge
  local wantZ = math.max(st.z, floorZ)
  local dvz = clamp((wantZ - heli.pos.z) * o.gainPerS * 1.5, -o.maxClimbMps, o.maxClimbMps)
  local ax, ay = cap2((dvx - heli.vel.x) / o.responseS, (dvy - heli.vel.y) / o.responseS, o.maxAccelMps2)
  local az = clamp((dvz - heli.vel.z) / o.responseS, -o.maxAccelMps2, o.maxAccelMps2)
  heli.vel.x, heli.vel.y, heli.vel.z = heli.vel.x + ax * dt, heli.vel.y + ay * dt, heli.vel.z + az * dt
  heli.pos.x, heli.pos.y = heli.pos.x + heli.vel.x * dt, heli.pos.y + heli.vel.y * dt
  heli.pos.z = math.max(heli.pos.z + heli.vel.z * dt, floorZ)
  heli.accel.x, heli.accel.y, heli.accel.z = ax, ay, az
  M.attitude(heli, dt, env)
end

--- Update yaw, pitch and roll from the motion. Fast: nose along the flight path. Slow: turned so the point
-- env.faceX/faceY is off the left door (nose 90 deg to the right of the bearing to it).
function M.attitude(heli, dt, env)
  local o = heli.opts
  local sp = len2(heli.vel.x, heli.vel.y)
  local wantYaw = heli.yaw
  if sp >= o.hoverFaceBelowMps or not env.faceX then
    if sp > 2 then wantYaw = M.yawOf(heli.vel.x, heli.vel.y) end
  else
    local bearing = M.yawOf(env.faceX - heli.pos.x, env.faceY - heli.pos.y)
    wantYaw = bearing - math.pi / 2 -- target 90 deg to the left of the nose
  end
  local maxTurn = math.rad(o.yawRateDegS) * dt
  heli.yaw = heli.yaw + clamp(M.angleDiff(wantYaw, heli.yaw), -maxTurn, maxTurn)
  -- body-frame acceleration: forward along the nose, right = nose turned 90 deg clockwise
  local fx, fy = M.forward(heli.yaw)
  local rx, ry = fy, -fx
  local aFwd = heli.accel.x * fx + heli.accel.y * fy
  local aRight = heli.accel.x * rx + heli.accel.y * ry
  local vFwd = heli.vel.x * fx + heli.vel.y * fy
  -- a turn at speed needs centripetal acceleration: bank into it like a coordinated turn
  local wantPitch = clamp(-math.atan(aFwd / G) - vFwd * o.dragTiltPerMps, -o.maxPitchRad, o.maxPitchRad)
  local wantRoll = clamp(math.atan(aRight / G), -o.maxRollRad, o.maxRollRad)
  local k = math.min(1, dt / math.max(o.attitudeS, 1e-3))
  heli.pitch = heli.pitch + (wantPitch - heli.pitch) * k
  heli.roll = heli.roll + (wantRoll - heli.roll) * k
end

--- Quaternion {x, y, z, w} for yaw (about z), then pitch (about the body x / right axis, positive = nose up),
-- then roll (about the body y / nose axis, positive = right side down). Order: q = qz(yaw) * qx(pitch) * qy(roll).
function M.quat(yaw, pitch, roll)
  local cy, sy = math.cos(yaw / 2), math.sin(yaw / 2)
  local cp, sp = math.cos(pitch / 2), math.sin(pitch / 2)
  local cr, sr = math.cos(roll / 2), math.sin(roll / 2)
  -- qz * qx
  local w1, x1, y1, z1 = cy * cp, cy * sp, sy * sp, sy * cp
  -- (qz * qx) * qy, with qy = (w = cr, y = sr)
  return {
    w = w1 * cr - y1 * sr,
    x = x1 * cr - z1 * sr,
    y = w1 * sr + y1 * cr,
    z = z1 * cr + x1 * sr,
  }
end

--- Rotate vector v by unit quaternion q.
function M.rotate(q, v)
  local ux, uy, uz, w = q.x, q.y, q.z, q.w
  local tx = 2 * (uy * v.z - uz * v.y)
  local ty = 2 * (uz * v.x - ux * v.z)
  local tz = 2 * (ux * v.y - uy * v.x)
  return {
    x = v.x + w * tx + (uy * tz - uz * ty),
    y = v.y + w * ty + (uz * tx - ux * tz),
    z = v.z + w * tz + (ux * ty - uy * tx),
  }
end

--- Quaternion that turns +y onto the direction (dx, dy, dz) with no roll (for the searchlight, whose beam
-- shines along its +y axis). Returns q and the unit direction.
function M.lookQuat(dx, dy, dz)
  local l = math.sqrt(dx * dx + dy * dy + dz * dz)
  if l < 1e-9 then return M.quat(0, 0, 0), { x = 0, y = 1, z = 0 } end
  dx, dy, dz = dx / l, dy / l, dz / l
  local yaw = M.yawOf(dx, dy)
  local pitch = math.asin(clamp(dz, -1, 1))
  return M.quat(yaw, pitch, 0), { x = dx, y = dy, z = dz }
end

--- Point on a circle round `center` at angle `a` (rad, counter-clockwise from east) and radius r.
function M.ringPoint(center, a, r)
  return { x = center.x + math.cos(a) * r, y = center.y + math.sin(a) * r, z = center.z }
end

--- Horizontal distance between two points.
function M.dist2(a, b)
  return len2(a.x - b.x, a.y - b.y)
end

return M
