-- pog_lib/runflat: run-flat tyres. Pure; the vehicle extension pog_runflat applies it every frame.
--
-- A run-flat tyre that loses air (bullet, spike strip, crash puncture) keeps carrying the car: we hold
-- its pressure at HOLD_FRACTION of what it had, so it drives soft but drivable, for BUDGET_M of driving
-- (faster than FAST_MPS wears it twice as quickly). After that it goes flat like a normal tyre.
-- A tyre that is torn apart (vanilla deflatePressureGroup) may not hold pressure at all [unverified].
--
--   local t = R.newTire(nominalGauge)
--   local action, gauge = R.tick(t, currentGauge, speedMps, dt)
--   -- action: nil (nothing to do), "hold" (set the pressure to `gauge` if it is below), "release" (let it go flat)
-- Pressures are gauge (above atmosphere), in Pa.

local M = {}

M.ATMOSPHERE = 101325          -- Pa, the value vanilla wheels.lua assumes
M.PSI = 6894.757               -- Pa
M.HOLD_FRACTION = 0.5          -- of the tyre's normal pressure
M.MIN_NOMINAL = 5 * M.PSI      -- below this we do not trust the reading as a normal pressure
M.BUDGET_M = 16000             -- about 10 miles on a run-flat (real ones: ~50 miles at 50 mph)
M.FAST_MPS = 35.8              -- 80 mph: above this a run-flat wears twice as fast
M.FLAT_GAUGE = 0.1 * M.PSI     -- what vanilla deflateTire leaves in a flat tyre

function M.newTire(nominal)
  return { nominal = math.max(0, tonumber(nominal) or 0), running = false, spent = false, used = 0 }
end

-- Remember the highest pressure seen while the tyre is healthy (it settles after spawning).
function M.observe(t, gauge)
  if not t.running and not t.spent and (tonumber(gauge) or 0) > t.nominal then t.nominal = gauge end
end

function M.holdGauge(t)
  return t.nominal * M.HOLD_FRACTION
end

function M.tick(t, gauge, speed, dt)
  if t.spent or t.nominal < M.MIN_NOMINAL then return nil end
  local hold = M.holdGauge(t)
  if not t.running then
    if (tonumber(gauge) or 0) >= hold then return nil end
    t.running = true
  end
  local s = math.abs(tonumber(speed) or 0)
  t.used = t.used + s * (dt or 0) * (s > M.FAST_MPS and 2 or 1)
  if t.used >= M.BUDGET_M then
    t.spent = true
    return "release", M.FLAT_GAUGE
  end
  return "hold", hold
end

-- Metres left on a running tyre (nil when not running).
function M.left(t)
  if not t.running or t.spent then return nil end
  return math.max(0, M.BUDGET_M - t.used)
end

return M
