-- pog_chase_profile: where the chase tick spends its time, section by section. Pure logic.
--
-- Greyson 2026-12-09: several cops close together lag. The scheduler only knows the whole tick; this
-- splits it (perception, brain, commander, backups, ...) so the log and status.json show the costly part.
--
--   local Pr = pog_chase_profile
--   local p = Pr.new()
--   Pr.start(p, clock())            -- top of the tick
--   Pr.mark(p, "look", clock())     -- time since the previous mark goes to "look"
--   local slow = Pr.finish(p, clock())  -- breakdown table when this tick was slow, else nil
--   Pr.status(p)                    -- { totalAvgMs, totalMaxMs, ticks, sections = { name = { avgMs, maxMs } } }

local M = {}

M.SLOW_MS = 4.0          -- a tick at least this long is reported with its breakdown ...
M.REPORT_EVERY_S = 10.0  -- ... at most this often (clock seconds)
M.PERF_LOG_S = 15.0      -- during a chase, one "perf:" line (fps, frame cost) this often (game seconds)

function M.new()
  return { sections = {}, order = {}, ticks = 0, totalMs = 0, totalMaxMs = 0, lastReport = -math.huge }
end

function M.start(p, t)
  p.t0, p.last, p.frame = t, t, {}
end

function M.mark(p, name, t)
  if not p.last then return end
  local ms = (t - p.last) * 1000
  p.last = t
  local s = p.sections[name]
  if not s then
    s = { totalMs = 0, maxMs = 0, n = 0 }
    p.sections[name] = s
    p.order[#p.order + 1] = name
  end
  s.totalMs, s.n = s.totalMs + ms, s.n + 1
  if ms > s.maxMs then s.maxMs = ms end
  p.frame[name] = (p.frame[name] or 0) + ms
end

--- End of the tick. Returns { totalMs, sections = { {name, ms} ... } } (slowest first) for a slow tick that
-- is due a report, else nil.
function M.finish(p, t)
  if not p.t0 then return nil end
  local total = (t - p.t0) * 1000
  p.ticks, p.totalMs = p.ticks + 1, p.totalMs + total
  if total > p.totalMaxMs then p.totalMaxMs = total end
  local frame = p.frame
  p.t0, p.last, p.frame = nil, nil, nil
  if total < M.SLOW_MS or t - p.lastReport < M.REPORT_EVERY_S then return nil end
  p.lastReport = t
  local list = {}
  for name, ms in pairs(frame) do list[#list + 1] = { name = name, ms = ms } end
  table.sort(list, function(a, b) return a.ms > b.ms end)
  return { totalMs = total, sections = list }
end

function M.status(p)
  local out = { ticks = p.ticks, totalAvgMs = p.ticks > 0 and p.totalMs / p.ticks or 0, totalMaxMs = p.totalMaxMs,
    sections = {} }
  for _, name in ipairs(p.order) do
    local s = p.sections[name]
    out.sections[name] = { avgMs = s.n > 0 and s.totalMs / s.n or 0, maxMs = s.maxMs }
  end
  return out
end

--- One log line for a slow tick report: "6.1 ms: command 3.2, look 1.4, ...".
function M.describe(report)
  local parts = {}
  for _, s in ipairs(report.sections) do parts[#parts + 1] = string.format("%s %.1f", s.name, s.ms) end
  return string.format("%.1f ms: %s", report.totalMs, table.concat(parts, ", "))
end

--- One "perf:" line from the scheduler's frame window (w) and the chase (c: vehicles, units, tickAvgMs):
-- "40 fps over 15 s (worst frame 120 ms, 12 frames under 30 fps), our Lua 2.1 ms a frame (max 9.8), ...".
-- Greyson 2026-12-11: long chases lose fps fast; this shows whether our Lua, the heap or the car count grows.
function M.describePerf(w, c)
  c = c or {}
  return string.format("%.0f fps over %.0f s (worst frame %.0f ms, %d frames under 30 fps), our Lua %.1f ms a frame "
    .. "(max %.1f), Lua heap %.0f MB, %d vehicles, %d police out, chase tick %.1f ms",
    w.fps, w.seconds, w.worstMs, w.slowFrames, w.ourAvgMs, w.ourMaxMs, w.memKB / 1024, c.vehicles or 0,
    c.units or 0, c.tickAvgMs or 0)
end

return M
