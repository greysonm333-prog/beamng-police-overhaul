-- pog_lib/gun_steadiness: how much a moving, bouncing car opens up a shooter's group. Pure logic.
--
-- Shooting from a car that stands still is as accurate as the gun and its recoil allow. At speed the
-- shooter's arm is in the wind and the car never sits still; a pothole, a kerb or hard steering throws the
-- aim for a moment. This module turns the car's velocity samples into one number, the factor the weapon's
-- spread is multiplied by: 1 standing still, growing with speed, jumping on a jolt and settling again.
-- The player's gun and the police both use it, so a cop firing from a car at 80 mph is as bad a shot as you.
--
--   local S = require("pog_lib/gun_steadiness")
--   local st = S.new()
--   S.update(st, velocity, dt)        -- every aim update (about 30 Hz), velocity = {x,y,z} m/s
--   local k = S.factor(st, scale)     -- multiply the spread by k

local M = {}

M.SPEED_REF = 40        -- m/s (about 90 mph): the speed term is at its full value from here on
M.SPEED_MAX_ADD = 1.5   -- added to the factor at SPEED_REF: the group is 2.5x as wide at 90 mph
M.SMOOTH_ACCEL = 2.5    -- m/s^2: below this the car counts as riding smoothly (cruising, gentle steering)
M.SHAKE_REF = 12        -- m/s^2 above SMOOTH_ACCEL: a jolt this hard gives the full shake term
M.SHAKE_MAX_ADD = 2.0   -- added to the factor right after a full jolt
M.SHAKE_DECAY_S = 0.45  -- s: time constant with which a jolt wears off
M.MAX_FACTOR = 4.5      -- cap (full speed and a full jolt together)
M.MAX_ACCEL = 80        -- m/s^2: a larger change between two samples is a teleport or reset, not a bump
M.MAX_DT = 0.5          -- s: after a longer gap the last sample is too old to difference against

local function clamp01(x) return x < 0 and 0 or (x > 1 and 1 or x) end

--- New steadiness state (one per shooter).
function M.new()
  return { speed = 0, shake = 0, vel = nil }
end

--- Feed one velocity sample taken dt seconds after the last one. vel = {x,y,z} in m/s, or nil when the
-- reading is missing (the state then only settles). Returns the state.
function M.update(st, vel, dt)
  dt = dt or 0
  if dt > 0 then st.shake = st.shake * math.exp(-dt / M.SHAKE_DECAY_S) end
  if not vel then
    st.vel = nil
    return st
  end
  st.speed = math.sqrt(vel.x * vel.x + vel.y * vel.y + vel.z * vel.z)
  local last = st.vel
  if last and dt > 0 and dt <= M.MAX_DT then
    local dx, dy, dz = vel.x - last.x, vel.y - last.y, vel.z - last.z
    local accel = math.sqrt(dx * dx + dy * dy + dz * dz) / dt
    if accel <= M.MAX_ACCEL then
      local jolt = clamp01((accel - M.SMOOTH_ACCEL) / M.SHAKE_REF)
      if jolt > st.shake then st.shake = jolt end
    end
  end
  st.vel = { x = vel.x, y = vel.y, z = vel.z }
  return st
end

--- Spread multiplier for the state: 1 at rest. scale (default 1) stretches the effect: 0 switches it off,
-- 2 doubles what speed and bumps add.
function M.factor(st, scale)
  scale = scale or 1
  if scale <= 0 then return 1 end
  local add = M.SPEED_MAX_ADD * clamp01(st.speed / M.SPEED_REF) + M.SHAKE_MAX_ADD * clamp01(st.shake)
  return math.min(M.MAX_FACTOR, 1 + scale * add)
end

--- Forget the motion history (the shooter changed cars, the car was reset).
function M.reset(st)
  st.speed, st.shake, st.vel = 0, 0, nil
  return st
end

return M
