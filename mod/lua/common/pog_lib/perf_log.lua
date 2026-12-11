-- pog_lib/perf_log: the performance recorder behind POG Debug and the "perf" lines in beamng.log. Pure logic.
--
-- Greyson 2026-12-11: "when doing a long chase performance drops fast and cops crash once fps goes". The recorder
-- keeps one sample every few seconds (frame rate, Lua memory, how many cars, police, wrecks, bullets, the costliest
-- scheduler tasks) so a slow-down can be matched to what grew. trend() compares the start of the recording with
-- now and suspects() turns that into plain hints for the app.
--
--   local P = require("pog_lib/perf_log")
--   local rec = P.new({ max = 720 })
--   P.addFrame(rec, dt)                    -- every frame
--   local f = P.takeFrames(rec)            -- { fps, avgMs, worstMs, frames } since the last take, or nil
--   P.add(rec, sample)                     -- { t, fps, avgMs, worstMs, luaMB, vehicles, traffic, police, ... }
--   P.line(sample), P.trend(rec), P.suspects(P.trend(rec), sample)

local M = {}

M.DEFAULT_MAX = 720          -- samples kept (one hour at one every 5 s)
local EDGE_SAMPLES = 3       -- samples averaged for "at the start" and "now"
local FPS_DROP_HINT = 0.2    -- fraction of the starting frame rate lost before it is called out
local MEM_GROWTH_HINT = 5    -- MB of Lua memory per minute before it is called out
local CARS_GROWTH_HINT = 4   -- more cars in the world than at the start before it is called out
local WRECKS_HINT = 2        -- shot-out police cars still in the world before they are called out
local MIN_TREND_S = 30       -- s of recording before trends are reported
local SLOW_TASK_MS = 1.0     -- average ms per run of a scheduler task before it is called out

function M.new(opts)
  opts = opts or {}
  return { max = opts.max or M.DEFAULT_MAX, samples = {}, frames = { n = 0, sum = 0, worst = 0 } }
end

--- Count one frame of dt seconds.
function M.addFrame(rec, dt)
  if type(dt) ~= "number" or dt <= 0 then return end
  local f = rec.frames
  f.n, f.sum = f.n + 1, f.sum + dt
  if dt > f.worst then f.worst = dt end
end

--- Frame figures since the last call ({ fps, avgMs, worstMs, frames }), or nil when no frame was counted.
function M.takeFrames(rec)
  local f = rec.frames
  if f.n == 0 or f.sum <= 0 then return nil end
  local out = { fps = f.n / f.sum, avgMs = f.sum / f.n * 1000, worstMs = f.worst * 1000, frames = f.n }
  rec.frames = { n = 0, sum = 0, worst = 0 }
  return out
end

--- Keep a sample; the oldest is dropped beyond rec.max.
function M.add(rec, sample)
  local s = rec.samples
  s[#s + 1] = sample
  while #s > rec.max do table.remove(s, 1) end
end

function M.clear(rec)
  rec.samples = {}
  rec.frames = { n = 0, sum = 0, worst = 0 }
end

local function avg(samples, first, last, field)
  local sum, n = 0, 0
  for i = first, last do
    local v = samples[i] and samples[i][field]
    if type(v) == "number" then sum, n = sum + v, n + 1 end
  end
  return n > 0 and sum / n or nil
end

-- Least-squares slope of field over t (units per second), or nil with fewer than two points.
local function slope(samples, field)
  local n, st, sv, stt, stv = 0, 0, 0, 0, 0
  for _, s in ipairs(samples) do
    local t, v = s.t, s[field]
    if type(t) == "number" and type(v) == "number" then
      n, st, sv, stt, stv = n + 1, st + t, sv + v, stt + t * t, stv + t * v
    end
  end
  local den = n * stt - st * st
  if n < 2 or den == 0 then return nil end
  return (n * stv - st * sv) / den
end

--- Start versus now: { durationS, fpsStart, fpsNow, fpsDrop (fraction), luaMBPerMin, carsStart, carsNow }, or nil
-- with fewer than two samples.
function M.trend(rec)
  local s = rec.samples
  if #s < 2 then return nil end
  local k = math.min(EDGE_SAMPLES, math.floor(#s / 2))
  local fpsStart, fpsNow = avg(s, 1, k, "fps"), avg(s, #s - k + 1, #s, "fps")
  local perS = slope(s, "luaMB")
  return {
    durationS = (s[#s].t or 0) - (s[1].t or 0),
    fpsStart = fpsStart, fpsNow = fpsNow,
    fpsDrop = (fpsStart and fpsNow and fpsStart > 0) and (fpsStart - fpsNow) / fpsStart or nil,
    luaMBPerMin = perS and perS * 60 or nil,
    carsStart = avg(s, 1, k, "vehicles"), carsNow = avg(s, #s - k + 1, #s, "vehicles"),
  }
end

--- Plain hints from a trend and the latest sample, most telling first (may be empty).
function M.suspects(trend, latest)
  local out = {}
  latest = latest or {}
  if trend and trend.durationS >= MIN_TREND_S then
    if trend.fpsDrop and trend.fpsDrop >= FPS_DROP_HINT then
      out[#out + 1] = string.format("frame rate down %d%% since the start (%.0f -> %.0f fps)",
        math.floor(trend.fpsDrop * 100 + 0.5), trend.fpsStart, trend.fpsNow)
    end
    if trend.luaMBPerMin and trend.luaMBPerMin >= MEM_GROWTH_HINT then
      out[#out + 1] = string.format("Lua memory grows %.0f MB per minute", trend.luaMBPerMin)
    end
    if trend.carsStart and trend.carsNow and trend.carsNow - trend.carsStart >= CARS_GROWTH_HINT then
      out[#out + 1] = string.format("%.0f more cars in the world than at the start", trend.carsNow - trend.carsStart)
    end
  end
  if (latest.wrecks or 0) >= WRECKS_HINT then
    out[#out + 1] = string.format("%d shot-out police cars still in the world", latest.wrecks)
  end
  local top = latest.top and latest.top[1]
  if top and (top.avgMs or 0) >= SLOW_TASK_MS then
    out[#out + 1] = string.format("%s costs %.1f ms per run", top.name, top.avgMs)
  end
  return out
end

local function num(v, fmt)
  return type(v) == "number" and string.format(fmt, v) or "-"
end

--- One beamng.log line for a sample.
function M.line(s)
  local parts = {
    string.format("fps %s (%s / %s ms)", num(s.fps, "%.0f"), num(s.avgMs, "%.1f"), num(s.worstMs, "%.1f")),
    "lua " .. num(s.luaMB, "%.1f") .. " MB",
    string.format("cars %s (traffic %s, police %s, wrecks %s)", num(s.vehicles, "%d"), num(s.traffic, "%d"),
      num(s.police, "%d"), num(s.wrecks, "%d")),
  }
  if s.chase then
    parts[#parts + 1] = string.format("chase %s lvl %s backups %s", tostring(s.chase), num(s.level, "%d"),
      num(s.backups, "%d"))
  end
  if s.heli and s.heli ~= "idle" and s.heli ~= "off" then parts[#parts + 1] = "heli " .. tostring(s.heli) end
  if s.bullets or s.holes then
    parts[#parts + 1] = string.format("bullets %s holes %s", num(s.bullets, "%d"), num(s.holes, "%d"))
  end
  if s.top and #s.top > 0 then
    local t = {}
    for i, task in ipairs(s.top) do t[i] = string.format("%s %.2f", tostring(task.name), task.avgMs or 0) end
    parts[#parts + 1] = "top " .. table.concat(t, ", ")
  end
  return table.concat(parts, " | ")
end

return M
