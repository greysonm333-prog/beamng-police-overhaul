-- pog_lib/rubber_band: hidden help for a police car that has fallen far behind the suspect (pure).
--
-- Greyson 2026-12-11 picked "medium rubber banding with setting to adjust ingame" over strict physics. A cop
-- more than START_M behind gets, growing to its full share by FULL_M:
--   power:     a forward push of up to POWER_MPS2 (m/s2) on the body while the driver is on the throttle,
--   grip:      a push down into the road of up to DOWNFORCE_G (like downforce: more load on the tyres, so
--              more grip for corners and braking; the race driver plans on gripGain()).
-- Both scale with the setting chase.rubberBand (0 = off, 0.5 = medium, 1 = strong). The vehicle side applies
-- the push with thrusters.applyAccel (game vehicle Lua, see pog_driver).

local M = {}

M.G = 9.81
M.START_M = 60.0          -- m behind the suspect where the help begins (catch-up mode starts at 80 m) ...
M.FULL_M = 160.0          -- ... and where it is all there
M.POWER_MPS2 = 2.0        -- m/s2 forward at full strength and full throttle (medium: 1.0, about a tenth of g)
M.DOWNFORCE_G = 0.3       -- extra load at full strength, in g (medium: 0.15)
M.LOAD_SENSITIVITY = 0.8  -- share of extra load that becomes extra grip (tyres grip less per kg under load)
M.MIN_THROTTLE = 0.3      -- no push below this throttle; full push at full throttle
M.BRAKE_OFF = 0.05        -- no push while braking harder than this
M.TOP_MARGIN_MPS = 2.0    -- no push this close to the driver's top speed

local function finite(v)
  return type(v) == "number" and v == v and v > -math.huge and v < math.huge
end

local function clamp01(v)
  return math.max(0, math.min(1, v))
end

--- The help for a cop `gapM` metres behind, at setting `strength` (0..1). Returns 0..1.
function M.boost(gapM, strength)
  if not finite(gapM) or not finite(strength) or strength <= 0 then
    return 0
  end
  local s = clamp01((gapM - M.START_M) / (M.FULL_M - M.START_M))
  return clamp01(strength) * s * s * (3 - 2 * s)
end

--- How much more grip the race driver may plan on with `boost`.
function M.gripGain(boost)
  if not finite(boost) or boost <= 0 then
    return 1
  end
  return 1 + clamp01(boost) * M.DOWNFORCE_G * M.LOAD_SENSITIVITY
end

--- The push for this frame. car = { fx, fy, fz (forward, unit), ux, uy, uz (the car's up, unit), throttle,
-- brake (0..1), speed (m/s, signed along forward), maxSpeed (m/s), airborne }. Returns { x, y, z } (m/s2,
-- world) or nil for none.
function M.accel(boost, car)
  if not finite(boost) or boost <= 0 or car.airborne then
    return nil
  end
  boost = clamp01(boost)
  local push = 0
  local throttle, brake, speed = car.throttle or 0, car.brake or 0, car.speed or 0
  if brake <= M.BRAKE_OFF and speed > 0 and speed < (car.maxSpeed or math.huge) - M.TOP_MARGIN_MPS then
    push = boost * M.POWER_MPS2 * clamp01((throttle - M.MIN_THROTTLE) / (1 - M.MIN_THROTTLE))
  end
  local down = boost * M.DOWNFORCE_G * M.G
  return { x = car.fx * push - car.ux * down, y = car.fy * push - car.uy * down, z = car.fz * push - car.uz * down }
end

return M
