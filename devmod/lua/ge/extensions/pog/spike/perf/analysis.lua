-- pog_spike_perf_analysis: pure maths for the perf spike. Unit-tested in tests/spec/perf_analysis_spec.lua.
--
-- Input: one sample per number of active police cars, { cars, meanMs, p95Ms }.
-- Output: steady-state cost per car (least-squares slope of mean frame time over car
-- count), and the largest car count that keeps the added frame time inside a budget.

local M = {}

M.DEFAULT_BUDGET_MS = 4.0   -- added frame time we accept for police cars (a quarter of a 60 fps frame)
M.MIN_CAP = 2
M.MAX_CAP = 12

--- Least-squares line through (x, y) points. Returns slope, intercept, r2 (nil if < 2 distinct x).
function M.fitLine(points)
  local n, sx, sy, sxx, sxy = 0, 0, 0, 0, 0
  for _, p in ipairs(points) do
    n = n + 1
    sx, sy, sxx, sxy = sx + p.x, sy + p.y, sxx + p.x * p.x, sxy + p.x * p.y
  end
  local den = n * sxx - sx * sx
  if n < 2 or math.abs(den) < 1e-12 then
    return nil
  end
  local slope = (n * sxy - sx * sy) / den
  local intercept = (sy - slope * sx) / n
  local meanY, ssTot, ssRes = sy / n, 0, 0
  for _, p in ipairs(points) do
    ssTot = ssTot + (p.y - meanY) ^ 2
    ssRes = ssRes + (p.y - (intercept + slope * p.x)) ^ 2
  end
  local r2 = ssTot > 0 and 1 - ssRes / ssTot or 1
  return slope, intercept, r2
end

--- Analyse perf samples. Returns { baselineMs, costPerCarMs, r2, recommendedCap, measuredCap, budgetMs }.
-- recommendedCap comes from the fitted cost; measuredCap is the largest tested count whose measured
-- mean stayed inside the budget (so a non-linear jump is not hidden by the fit).
function M.analyse(samples, budgetMs)
  budgetMs = budgetMs or M.DEFAULT_BUDGET_MS
  local points, baseline = {}, nil
  for _, s in ipairs(samples) do
    if type(s.cars) == "number" and type(s.meanMs) == "number" then
      points[#points + 1] = { x = s.cars, y = s.meanMs }
      if s.cars == 0 then
        baseline = s.meanMs
      end
    end
  end
  local slope, intercept, r2 = M.fitLine(points)
  local out = { budgetMs = budgetMs, r2 = r2, costPerCarMs = slope }
  out.baselineMs = baseline or intercept
  if slope and slope > 1e-6 then
    out.recommendedCap = math.max(M.MIN_CAP, math.min(M.MAX_CAP, math.floor(budgetMs / slope)))
  elseif slope then
    out.recommendedCap = M.MAX_CAP
  end
  if out.baselineMs then
    local measured = 0
    for _, p in ipairs(points) do
      if p.y - out.baselineMs <= budgetMs and p.x > measured then
        measured = p.x
      end
    end
    out.measuredCap = measured
  end
  return out
end

return M
