-- pog_spike_spawn_stats: pure statistics for the `spawn` spike: frame-time summaries and speed traces.
-- No BeamNG dependencies; unit-tested in tests/spec/spawn_stats_spec.lua.

-- Loaded in game as a GE extension (a dependency of pog_spike_spawn) and
-- reached through its global.

local M = {}

-- A frame counts as a hitch when it takes at least this many times the median.
M.HITCH_FACTOR = 2

local function sortedCopy(list)
  local out = {}
  for i, v in ipairs(list) do
    out[i] = v
  end
  table.sort(out)
  return out
end

--- Median of a list of numbers, or nil for an empty list.
function M.median(list)
  local n = #list
  if n == 0 then
    return nil
  end
  local s = sortedCopy(list)
  if n % 2 == 1 then
    return s[(n + 1) / 2]
  end
  return (s[n / 2] + s[n / 2 + 1]) / 2
end

--- Nearest-rank percentile (p in 0..100) of a list, or nil for an empty list.
function M.percentile(list, p)
  local n = #list
  if n == 0 then
    return nil
  end
  local s = sortedCopy(list)
  local rank = math.max(1, math.min(n, math.ceil(p / 100 * n)))
  return s[rank]
end

--- Summarise frame durations (seconds).
-- Returns { count, median, mean, max, p95, excessOverMedian, hitches } with times in
-- milliseconds rounded to 0.01 ms, or { count = 0 } for no samples.
-- `hitches` counts frames >= HITCH_FACTOR x median.
function M.frameStats(samples)
  local n = #samples
  if n == 0 then
    return { count = 0 }
  end
  local sum, maxV = 0, -math.huge
  for _, v in ipairs(samples) do
    sum = sum + v
    if v > maxV then
      maxV = v
    end
  end
  local med = M.median(samples)
  local hitches = 0
  for _, v in ipairs(samples) do
    if med > 0 and v >= med * M.HITCH_FACTOR then
      hitches = hitches + 1
    end
  end
  local function ms(v)
    return math.floor(v * 100000 + 0.5) / 100
  end
  return {
    count = n,
    median = ms(med),
    mean = ms(sum / n),
    max = ms(maxV),
    p95 = ms(M.percentile(samples, 95)),
    excessOverMedian = ms(maxV - med),
    hitches = hitches,
  }
end

--- Compare frames before and after an action.
-- before/after: arrays of frame durations in seconds.
-- Returns { before = frameStats, after = frameStats, spikeMs, spikeFrames } where
--   spikeMs     = worst frame after the action minus the median frame before it,
--   spikeFrames = frames after the action that took >= HITCH_FACTOR x the before-median.
-- callMs (optional): how long the action call itself blocked, in ms. The frame that made
-- the call is not in `after` (M0 bug), so the spike is at least the call's own cost.
function M.compareWindows(before, after, callMs)
  local b, a = M.frameStats(before), M.frameStats(after)
  local result = { before = b, after = a }
  if b.count > 0 and a.count > 0 then
    local worst = a.max - b.median
    if type(callMs) == "number" and callMs > worst then
      worst = callMs
      result.spikeFromCall = true
    end
    result.spikeMs = math.floor(worst * 100 + 0.5) / 100
    local threshold = M.median(before) * M.HITCH_FACTOR
    local count = 0
    for _, v in ipairs(after) do
      if v >= threshold then
        count = count + 1
      end
    end
    result.spikeFrames = count
  end
  return result
end

--- First time in a trace at which the value reaches the threshold.
-- trace: array of { t = seconds, v = value } in time order. Returns t or nil.
function M.timeToReach(trace, threshold)
  for _, s in ipairs(trace) do
    if s.v >= threshold then
      return s.t
    end
  end
  return nil
end

--- Aggregate several compareWindows results into worst and mean spike.
-- Returns { trials, worstSpikeMs, meanSpikeMs } (spike fields nil if no data).
function M.aggregateSpikes(results)
  local worst, sum, n = nil, 0, 0
  for _, r in ipairs(results) do
    if r.spikeMs then
      n = n + 1
      sum = sum + r.spikeMs
      if not worst or r.spikeMs > worst then
        worst = r.spikeMs
      end
    end
  end
  return {
    trials = #results,
    worstSpikeMs = worst,
    meanSpikeMs = n > 0 and math.floor(sum / n * 100 + 0.5) / 100 or nil,
  }
end

return M
