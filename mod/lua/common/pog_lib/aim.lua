-- pog_lib/aim: pure model of the player's dynamic reticle (no engine calls).
--
-- The gun aims at the centre of the view, but it is a separate direction that follows the view on a
-- spring-damper, so the reticle trails a little when the player turns, sways with the car's motion and is
-- pushed by recoil. Recoil moves the reticle, not the camera: the player pulls it back onto the target
-- by moving the view (Star Citizen-style first-person aiming, Greyson's pick 2026-12-08).
--
-- All angles are degrees relative to the view centre: yaw > 0 is right, pitch > 0 is up.
--
--   local s = A.new()                      -- or A.new({ stiffness = ..., ... })
--   A.update(s, dt, camYawDeg, camPitchDeg, accelRight, accelUp, rand)
--   A.kick(s, { pitch = 1.6, yaw = 0.6 }, rand)
--   local yaw, pitch = A.offset(s)        -- where the round goes, relative to the view centre

local M = {}

-- Run 4 (Greyson): "less drag and delay". Settles in ~0.15 s instead of ~0.5 s, the same steady sway,
-- recoil comes back about twice as fast.
M.DEFAULTS = {
  stiffness = 320,       -- 1/s^2, how hard the gun is pulled back to the view direction (~2.8 Hz)
  damping = 34,          -- 1/s, about critical for that stiffness (2 * sqrt(320) = 35.8): no overshoot
  swayGain = 1.2,        -- deg/s^2 of gun push per m/s^2 of car acceleration: ~0.03 deg at 8 m/s^2 (as before)
  maxLagDeg = 3,         -- the gun never trails the view by more than this
  recoilRecovery = 4,    -- 1/s, recoil offset decays as exp(-rate * t) (sustained fire still climbs)
  maxRecoilDeg = 10,
}

local function clamp(x, lo, hi)
  if x < lo then return lo end
  if x > hi then return hi end
  return x
end

--- Shortest signed difference a - b in degrees (wraps at +-180).
function M.angleDiff(a, b)
  local d = (a - b) % 360
  if d > 180 then d = d - 360 end
  return d
end

--- Yaw and pitch (degrees) of a unit forward vector; yaw 0 = +y, positive towards +x.
function M.yawPitch(f)
  local yaw = math.deg(math.atan2(f.x, f.y))
  local pitch = math.deg(math.asin(clamp(f.z, -1, 1)))
  return yaw, pitch
end

function M.new(params)
  local p = {}
  for k, v in pairs(M.DEFAULTS) do p[k] = v end
  for k, v in pairs(params or {}) do p[k] = v end
  return {
    p = p,
    lagYaw = 0, lagPitch = 0,     -- gun minus view, from the spring (deg)
    velYaw = 0, velPitch = 0,     -- deg/s of the lag
    recYaw = 0, recPitch = 0,     -- recoil offset (deg)
    camYaw = nil, camPitch = nil, -- last view angles
  }
end

--- Advance the model. cam angles in degrees; accelRight / accelUp in m/s^2 (car frame, optional).
function M.update(s, dt, camYaw, camPitch, accelRight, accelUp)
  if not dt or dt <= 0 then return s end
  local p = s.p
  if s.camYaw ~= nil then
    -- the gun keeps pointing where it was while the view turns: the lag grows by the view's motion
    s.lagYaw = s.lagYaw - M.angleDiff(camYaw, s.camYaw)
    s.lagPitch = s.lagPitch - (camPitch - s.camPitch)
  end
  s.camYaw, s.camPitch = camYaw, camPitch
  -- semi-implicit Euler on the spring-damper, plus sway from the car (the gun swings against acceleration)
  local ay = -p.stiffness * s.lagYaw - p.damping * s.velYaw - p.swayGain * (accelRight or 0)
  local ap = -p.stiffness * s.lagPitch - p.damping * s.velPitch - p.swayGain * (accelUp or 0)
  s.velYaw = s.velYaw + ay * dt
  s.velPitch = s.velPitch + ap * dt
  s.lagYaw = clamp(s.lagYaw + s.velYaw * dt, -p.maxLagDeg, p.maxLagDeg)
  s.lagPitch = clamp(s.lagPitch + s.velPitch * dt, -p.maxLagDeg, p.maxLagDeg)
  local decay = math.exp(-p.recoilRecovery * dt)
  s.recYaw = s.recYaw * decay
  s.recPitch = s.recPitch * decay
  return s
end

--- Recoil of one shot: up by recoil.pitch degrees, sideways by up to +-recoil.yaw (rand() in 0..1).
function M.kick(s, recoil, rand)
  local r = rand and rand() or 0.5
  local p = s.p
  s.recPitch = clamp(s.recPitch + (recoil.pitch or 0), -p.maxRecoilDeg, p.maxRecoilDeg)
  s.recYaw = clamp(s.recYaw + (r * 2 - 1) * (recoil.yaw or 0), -p.maxRecoilDeg, p.maxRecoilDeg)
  return s
end

--- Where the gun points, relative to the view centre (deg).
function M.offset(s)
  return s.lagYaw + s.recYaw, s.lagPitch + s.recPitch
end

--- Direction for an offset: view forward turned by yaw/pitch degrees using the view's right/up vectors.
function M.direction(fwd, right, up, yawDeg, pitchDeg)
  local ty, tp = math.tan(math.rad(yawDeg)), math.tan(math.rad(pitchDeg))
  local x = fwd.x + right.x * ty + up.x * tp
  local y = fwd.y + right.y * ty + up.y * tp
  local z = fwd.z + right.z * ty + up.z * tp
  local l = math.sqrt(x * x + y * y + z * z)
  return { x = x / l, y = y / l, z = z / l }
end

function M.reset(s)
  s.lagYaw, s.lagPitch, s.velYaw, s.velPitch, s.recYaw, s.recPitch = 0, 0, 0, 0, 0, 0
  s.camYaw, s.camPitch = nil, nil
  return s
end

return M
