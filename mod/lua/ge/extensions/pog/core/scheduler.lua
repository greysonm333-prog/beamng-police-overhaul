-- pog_core_scheduler: runs every pog system's periodic work from one place.
--
--   local sched = pog_core_scheduler
--   local h = sched.every("drivers.pose", 30, function(dt) ... end, { budgetMs = 1.0, owner = "drivers" })
--   sched.after(2.5, function() ... end, { owner = "pool" })
--   sched.cancel(h); sched.cancelOwner("pool")
--
-- pog_core_main calls update(dtReal) once per frame. A periodic task runs at
-- most once per frame, when its interval has elapsed, and receives the real
-- time since its previous run (so 30 Hz work stays correct at 20 fps).
-- Tasks with the same interval are spread over different frames by giving
-- each a phase offset, so many 1 Hz tasks never land on one frame.
--
-- Each task is timed. A task over its budget is counted, and logged at most
-- once every LOG_INTERVAL_S per task, so the debug overlay can show which
-- system is costing frame time. A task that raises is logged and kept, unless
-- it fails MAX_CONSECUTIVE_ERRORS times in a row, then it is stopped.
--
-- Time comes from the dt passed to update(); the cost clock is injectable.
-- No BeamNG dependencies; unit-tested outside the game.

local M = {}

M.dependencies = { "pog_core_log" }

M.MAX_CONSECUTIVE_ERRORS = 5
M.LOG_INTERVAL_S = 10

local tasks = {}       -- array, run order = creation order
local byHandle = {}
local nextHandle = 0
local now = 0          -- scheduler time, seconds (sum of update dts)
local costClock = os.clock
local phaseCounter = {} -- interval -> how many tasks share it (for phase spreading)

-- Frame window: fps and what our tasks cost per frame, since the last frameWindow(true).
-- Greyson 2026-12-11: long chases lose fps fast; this tells our Lua apart from the rest of the frame.
M.SLOW_FRAME_S = 1 / 30   -- a frame longer than this counts as slow (under 30 fps)
local win = { frames = 0, seconds = 0, worst = 0, slow = 0, ourMs = 0, ourMax = 0 }
local frameCost = 0       -- ms our tasks spent in the current update

local function logger()
  return rawget(_G, "pog_core_log")
end

local function newTask(kind, name, interval, fn, opts)
  assert(type(fn) == "function", "scheduler: task function required")
  assert(type(interval) == "number" and interval >= 0, "scheduler: interval must be a number >= 0")
  opts = opts or {}
  nextHandle = nextHandle + 1
  local task = {
    handle = nextHandle, kind = kind, name = name or ("task" .. nextHandle), fn = fn,
    interval = interval, owner = opts.owner, budgetMs = opts.budgetMs,
    lastRun = now, calls = 0, totalMs = 0, maxMs = 0, overBudget = 0, errors = 0,
    consecutiveErrors = 0, lastLogged = -math.huge,
  }
  if kind == "every" then
    -- Spread tasks that share an interval: phase = k * interval / 4, cycling.
    local k = phaseCounter[interval] or 0
    phaseCounter[interval] = k + 1
    local phase = (opts.phase ~= nil) and opts.phase or (interval > 0 and (k % 4) * interval / 4 or 0)
    task.due = now + phase
    if opts.immediate then
      task.due = now
    end
    task.lastRun = now
  else
    task.due = now + interval
  end
  tasks[#tasks + 1] = task
  byHandle[task.handle] = task
  return task.handle
end

-- Run fn(dt) about `hz` times per second (hz > 0). Options: owner, budgetMs,
-- phase (seconds of delay before the first run), immediate (run on the next update).
function M.every(name, hz, fn, opts)
  assert(type(hz) == "number" and hz > 0, "scheduler.every: hz must be > 0")
  return newTask("every", name, 1 / hz, fn, opts)
end

-- Run fn() once after `seconds`. Options: owner, name, budgetMs.
function M.after(seconds, fn, opts)
  opts = opts or {}
  return newTask("after", opts.name, math.max(0, seconds or 0), fn, opts)
end

-- Run fn() every frame just before the frame is drawn (core main's onDrawDebug), after every extension's
-- onPreRender work. For the few things that must be written after the game writes them each frame (the ear
-- ring's audio blur: the game's core_sounds sets that parameter in its own onPreRender). Options: owner.
function M.onRender(name, fn, opts)
  local handle = newTask("render", name, 0, fn, opts)
  byHandle[handle].due = math.huge -- never run by update()
  return handle
end

-- Run fn() on the next update.
function M.nextFrame(fn, opts)
  return M.after(0, fn, opts)
end

function M.cancel(handle)
  local task = byHandle[handle]
  if not task then
    return false
  end
  task.cancelled = true
  byHandle[handle] = nil
  return true
end

function M.cancelOwner(owner)
  local n = 0
  for _, task in ipairs(tasks) do
    if task.owner == owner and not task.cancelled then
      M.cancel(task.handle)
      n = n + 1
    end
  end
  return n
end

function M.isScheduled(handle)
  return byHandle[handle] ~= nil
end

local function runTask(task)
  local dt = now - task.lastRun
  task.lastRun = now
  local t0 = costClock()
  local ok, err
  if task.kind == "every" then
    ok, err = pcall(task.fn, dt)
  else
    ok, err = pcall(task.fn)
  end
  local ms = (costClock() - t0) * 1000
  frameCost = frameCost + ms
  task.calls = task.calls + 1
  task.totalMs = task.totalMs + ms
  if ms > task.maxMs then
    task.maxMs = ms
  end
  local log = logger()
  if task.budgetMs and ms > task.budgetMs then
    task.overBudget = task.overBudget + 1
    if log and now - task.lastLogged >= M.LOG_INTERVAL_S then
      task.lastLogged = now
      log.warn("scheduler", "task '%s' took %.2f ms (budget %.2f ms, over %d times)",
        task.name, ms, task.budgetMs, task.overBudget)
    end
  end
  if ok then
    task.consecutiveErrors = 0
    return
  end
  task.errors = task.errors + 1
  task.consecutiveErrors = task.consecutiveErrors + 1
  if log then
    log.error("scheduler", "task '%s' failed: %s", task.name, tostring(err))
  end
  if task.kind ~= "after" and task.consecutiveErrors >= M.MAX_CONSECUTIVE_ERRORS then
    if log then
      log.error("scheduler", "stopping task '%s' after %d failures in a row", task.name, task.consecutiveErrors)
    end
    M.cancel(task.handle)
  end
end

-- Run the render tasks (core main's onDrawDebug, which follows every onPreRender).
function M.render()
  for i = 1, #tasks do
    local task = tasks[i]
    if task.kind == "render" and not task.cancelled then runTask(task) end
  end
end

-- Advance time by dt seconds and run whatever is due. Tasks created while
-- this runs are first considered on the next update.
function M.update(dt)
  if type(dt) ~= "number" or dt ~= dt or dt < 0 then
    dt = 0
  end
  now = now + dt
  frameCost = 0
  local count = #tasks
  for i = 1, count do
    local task = tasks[i]
    if not task.cancelled and now >= task.due then
      if task.kind == "every" then
        -- Next due time keeps the cadence but never schedules in the past
        -- (no burst of catch-up runs after a long frame).
        task.due = task.due + task.interval
        if task.due <= now then
          task.due = now + task.interval
        end
      else
        task.cancelled = true
        byHandle[task.handle] = nil
      end
      runTask(task)
    end
  end
  -- Compact the array: drop cancelled tasks, keep order.
  local live = {}
  for _, task in ipairs(tasks) do
    if not task.cancelled then
      live[#live + 1] = task
    end
  end
  tasks = live
  win.frames, win.seconds = win.frames + 1, win.seconds + dt
  if dt > win.worst then win.worst = dt end
  if dt > M.SLOW_FRAME_S then win.slow = win.slow + 1 end
  win.ourMs = win.ourMs + frameCost
  if frameCost > win.ourMax then win.ourMax = frameCost end
end

--- The frame window: { frames, seconds, fps, worstMs, slowFrames (under 30 fps), ourAvgMs, ourMaxMs (all our
-- tasks in one frame), memKB (Lua heap of this state) }. reset = true starts a new window after reading.
function M.frameWindow(reset)
  local out = {
    frames = win.frames, seconds = win.seconds, worstMs = win.worst * 1000, slowFrames = win.slow,
    fps = win.seconds > 0 and win.frames / win.seconds or 0,
    ourAvgMs = win.frames > 0 and win.ourMs / win.frames or 0, ourMaxMs = win.ourMax,
    memKB = collectgarbage("count"),
  }
  if reset then
    win = { frames = 0, seconds = 0, worst = 0, slow = 0, ourMs = 0, ourMax = 0 }
  end
  return out
end

function M.time()
  return now
end

-- Per-task cost numbers for the overlay: array sorted by total cost, highest first.
function M.stats()
  local out = {}
  for _, task in ipairs(tasks) do
    if not task.cancelled then
        out[#out + 1] = {
        name = task.name, owner = task.owner, kind = task.kind,
        hz = task.kind == "every" and task.interval > 0 and 1 / task.interval or nil,
        calls = task.calls, totalMs = task.totalMs, maxMs = task.maxMs,
        avgMs = task.calls > 0 and task.totalMs / task.calls or 0,
      overBudget = task.overBudget, errors = task.errors, budgetMs = task.budgetMs,
      }
    end
  end
  table.sort(out, function(a, b) return a.totalMs > b.totalMs end)
  return out
end

function M.count()
  local n = 0
  for _, task in ipairs(tasks) do
    if not task.cancelled then
      n = n + 1
    end
  end
  return n
end

function M.clear()
  tasks, byHandle, phaseCounter = {}, {}, {}
  now = 0
  win = { frames = 0, seconds = 0, worst = 0, slow = 0, ourMs = 0, ourMax = 0 }
end

-- Test hook: replace the clock used to time task cost (seconds).
function M.setCostClock(fn)
  costClock = fn or os.clock
end

return M
