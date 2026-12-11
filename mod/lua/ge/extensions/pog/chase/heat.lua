-- pog_chase_heat: why the police want the suspect, how dangerous the chase is, and whether a
-- supervisor would let it continue. Pure logic, no engine calls.
--
-- Two numbers, not one bar (design doc "Heat and pursuit risk"):
--   * severity: a ledger of offenses with weights sets the response level 0..5;
--   * risk: how dangerous the pursuit is right now (speed over the limit, near misses,
--     wrong way, traffic), smoothed over time.
-- Every SUPERVISOR_PERIOD_S a simulated supervisor compares them: when risk outweighs what
-- the offenses justify, the pursuit is terminated. Never after a violent offense (shots fired):
-- real policies keep pursuing a suspect who is a danger to the public whatever the risk.
--
--   local H = pog_chase_heat
--   local heat = H.new()
--   H.offense(heat, "speeding", t, { overMph = 18 })
--   H.observeRisk(heat, t, { speed = 38, limit = 20, nearMiss = false, wrongWay = false })
--   H.level(heat)                 -- 0..5
--   H.supervisor(heat, t)         -- nil, or { terminate = true, reason = ... } when it is time to check

local M = {}

-- Offense weights (points). Level thresholds below turn points into a response level.
M.OFFENSES = {
  speeding = { points = 1, label = "speeding" },
  noPlates = { points = 1, label = "no license plates" },
  reckless = { points = 3, label = "reckless driving" },
  failToYield = { points = 4, label = "failure to yield" },
  evading = { points = 6, label = "evading police" },
  hitAndRun = { points = 6, label = "hit and run" },
  ramPolice = { points = 10, label = "ramming a police car" },
  stolen = { points = 10, label = "stolen vehicle" },
  -- Violent offenses (gunfire): a pursuit of an armed suspect is never called off by the supervisor.
  shotsFired = { points = 12, label = "shots fired", violent = true },
  shootingAtPolice = { points = 20, label = "shooting at police", violent = true },
  shootingAtCivilians = { points = 16, label = "shooting at civilians", violent = true },
}

-- Minimum points for each level (index = level). Level 0 is below LEVELS[1].
M.LEVELS = { 1, 4, 10, 18, 30 }

-- What each level is worth against risk: the supervisor terminates when smoothed risk is
-- above this for the current level. Risk is 0..1 (see riskSample).
-- Greyson 2026-12-11: "supervisor calls off low-level chases that get too risky. remove this or make it much more
-- lenient". Before: 0.35 / 0.55 / 0.7 / 0.85 for levels 1-4 at one check. Now only levels 1-2 can be called off,
-- only near the top of the scale (flat out alone is 0.6, through traffic 0.8: never enough), and only after
-- CALLOFF_STRIKES checks in a row over it. Setting chase.supervisorCallOff off: never.
M.RISK_TOLERANCE = { [0] = 0.9, [1] = 0.9, [2] = 0.95, [3] = 1.01, [4] = 1.01, [5] = 1.01 }
M.CALLOFF_STRIKES = 3           -- checks in a row over the tolerance (15 s) before the call-off

M.SUPERVISOR_PERIOD_S = 5.0     -- s between supervisor checks (design doc)
M.RISK_SMOOTHING_S = 6.0        -- s time constant of the risk average
M.SPEEDING_REPEAT_S = 20.0      -- s: the same offense is only booked again after this long
M.WRONG_WAY_RISK = 0.35
M.NEAR_MISS_RISK = 0.25
M.NEAR_MISS_DECAY_S = 4.0       -- s a near miss keeps counting
M.SPEED_RISK_FULL = 25.0        -- m/s over the limit that counts as full speed risk (~56 mph over)

--- A new heat record.
function M.new()
  return { points = 0, ledger = {}, lastBooked = {}, risk = 0, riskT = nil, lastNearMiss = nil,
    nextCheck = nil, terminated = false, violent = false }
end

--- Book an offense at time t. Repeats of the same offense inside SPEEDING_REPEAT_S are
-- ignored (one speeding episode is one offense). Returns true if it was booked.
function M.offense(heat, name, t, detail)
  local o = M.OFFENSES[name]
  if not o then
    return false
  end
  local last = heat.lastBooked[name]
  if last and t - last < M.SPEEDING_REPEAT_S then
    return false
  end
  heat.lastBooked[name] = t
  heat.points = heat.points + o.points
  if o.violent then
    heat.violent = true
  end
  heat.ledger[#heat.ledger + 1] = { name = name, label = o.label, t = t, points = o.points, detail = detail }
  return true
end

--- Whether officers keep their distance from this suspect while it drives: only one who has been shooting,
-- and only under the "cautious" armed response (chase.armedResponse). Under "aggressive" shots make the police
-- end the chase sooner instead: they stay close, PIT and box.
function M.standsOff(heat, response)
  return heat.violent == true and response == "cautious"
end

--- Test (POG Cops app): set the record to exactly `level` (0..5) by booking or writing off points, so the level
-- reads `level` at once. Returns the new level.
function M.setLevel(heat, level, t)
  level = math.max(0, math.min(#M.LEVELS, math.floor(tonumber(level) or 0)))
  local target = level > 0 and M.LEVELS[level] or 0
  local delta = target - heat.points
  if delta ~= 0 then
    heat.points = target
    heat.ledger[#heat.ledger + 1] = { name = "test", label = "test: set to level " .. level, t = t, points = delta }
  end
  return M.level(heat)
end

--- Response level 0..5 from the booked points.
function M.level(heat)
  local lvl = 0
  for i, minPoints in ipairs(M.LEVELS) do
    if heat.points >= minPoints then
      lvl = i
    end
  end
  return lvl
end

--- Instantaneous risk 0..1 from one observation:
--   obs = { speed, limit (m/s), nearMiss (bool), wrongWay (bool), traffic (0..1, optional) }
function M.riskSample(heat, t, obs)
  local over = math.max(0, (obs.speed or 0) - (obs.limit or 0))
  local r = math.min(1, over / M.SPEED_RISK_FULL) * 0.6
  if obs.nearMiss then
    heat.lastNearMiss = t
  end
  if heat.lastNearMiss and t - heat.lastNearMiss <= M.NEAR_MISS_DECAY_S then
    r = r + M.NEAR_MISS_RISK
  end
  if obs.wrongWay then
    r = r + M.WRONG_WAY_RISK
  end
  r = r + 0.2 * math.max(0, math.min(1, obs.traffic or 0))
  return math.min(1, r)
end

--- Fold one observation into the smoothed risk (exponential average, time constant
-- RISK_SMOOTHING_S). Returns the smoothed risk.
function M.observeRisk(heat, t, obs)
  local sample = M.riskSample(heat, t, obs)
  if heat.riskT == nil then
    heat.risk, heat.riskT = sample, t
    return heat.risk
  end
  local dt = math.max(0, t - heat.riskT)
  local a = 1 - math.exp(-dt / M.RISK_SMOOTHING_S)
  heat.risk = heat.risk + (sample - heat.risk) * a
  heat.riskT = t
  return heat.risk
end

--- Supervisor check. Call every tick during a pursuit; it only decides every
-- SUPERVISOR_PERIOD_S. Returns nil between checks, else { terminate, reason, risk, level,
-- tolerance, violent, strikes }. A violent record (heat.violent) never terminates; enabled = false
-- (setting chase.supervisorCallOff) never does either.
function M.supervisor(heat, t, enabled)
  if heat.nextCheck == nil then
    heat.nextCheck = t + M.SUPERVISOR_PERIOD_S
    return nil
  end
  if t < heat.nextCheck then
    return nil
  end
  heat.nextCheck = t + M.SUPERVISOR_PERIOD_S
  local lvl = M.level(heat)
  local tolerance = M.RISK_TOLERANCE[lvl] or 1.01
  local over = heat.risk > tolerance and not heat.violent and enabled ~= false
  heat.strikes = over and (heat.strikes or 0) + 1 or 0
  local verdict = { terminate = heat.strikes >= M.CALLOFF_STRIKES, risk = heat.risk, level = lvl,
    tolerance = tolerance, violent = heat.violent, strikes = heat.strikes }
  if verdict.terminate then
    verdict.reason = string.format("risk %.2f over %.2f allowed at level %d for %.0f s", heat.risk, tolerance, lvl,
      heat.strikes * M.SUPERVISOR_PERIOD_S)
    heat.terminated = true
  end
  return verdict
end

--- Start a new pursuit episode: keep the offenses (the record stays, violent included), reset risk
-- and the supervisor clock.
function M.newEpisode(heat)
  heat.risk, heat.riskT, heat.lastNearMiss, heat.nextCheck, heat.terminated = 0, nil, nil, nil, false
  heat.strikes = 0
end

--- Labels of the booked offenses, oldest first (for the scorecard).
function M.offenseLabels(heat)
  local out = {}
  for _, e in ipairs(heat.ledger) do
    out[#out + 1] = e.label
  end
  return out
end

return M
