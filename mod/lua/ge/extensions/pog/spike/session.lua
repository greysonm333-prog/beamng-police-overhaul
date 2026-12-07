-- pog_spike_session: one run of one spike, independent of BeamNG.
--
-- A session owns a spike's context (`ctx`), its timers, its checks and its
-- result. The runner extension feeds it time through `session:step(dt)`; the
-- session never reads a clock itself, so tests can drive it deterministically.
--
-- Spike authors only see `ctx`:
--   ctx.log(message)                    -- info line, kept in the result
--   ctx.warn(message)                   -- warning line, kept in the result
--   ctx.check(name, ok, detail)         -- a pass/fail finding
--   ctx.record(key, value)              -- a measured value (number, string, table)
--   ctx.after(seconds, fn)              -- run fn once after a delay; returns a cancel function
--   ctx.every(seconds, fn)              -- run fn repeatedly; return false from fn to stop; returns cancel
--   ctx.onFrame(fn)                     -- run fn(dt) every step; return false to stop; returns cancel
--   ctx.onFinish(fn)                    -- cleanup hook, runs once when the session ends (any reason)
--   ctx.finish(status)                  -- end the session; status defaults to "done"
--   ctx.elapsed()                       -- seconds since the session started
--   ctx.params                          -- table of parameters passed to the run
--
-- Every callback runs under pcall. An error records a failed check named
-- "uncaught error", logs the message, and ends the session with status "error".

local Session = {}
Session.__index = Session

local VALID_STATUS = { done = true, error = true, timeout = true, aborted = true }

local function shallowCopy(t)
  local out = {}
  for k, v in pairs(t or {}) do
    out[k] = v
  end
  return out
end

-- Create a session.
--   spikeName : string
--   spike     : table with runSpike(ctx) and optional spikeInfo
--   options   : { params = table, timeout = seconds, meta = table }
function Session.new(spikeName, spike, options)
  options = options or {}
  local info = (type(spike) == "table" and spike.spikeInfo) or {}
  local self = setmetatable({}, Session)
  self.spikeName = spikeName
  self.spike = spike
  self.timeout = options.timeout or info.timeout or 120
  self.time = 0
  self.finished = false
  self.timers = {}
  self.nextTimerId = 1
  self.finishHooks = {}
  self.onLog = options.onLog   -- optional function(level, message): mirror log lines live
  self.result = {
    spike = spikeName,
    description = info.description,
    status = "running",
    meta = shallowCopy(options.meta),
    params = shallowCopy(options.params),
    checks = {},
    records = {},
    logs = {},
    durationSeconds = 0,
  }
  self.ctx = self:_makeContext(options.params or {})
  return self
end

function Session:_log(level, message)
  table.insert(self.result.logs, {
    t = math.floor(self.time * 1000 + 0.5) / 1000,
    level = level,
    message = tostring(message),
  })
  -- The result file is only written at the end, so a game crash would lose every line;
  -- mirroring them to the game log keeps the progress in beamng.log.
  if self.onLog then
    pcall(self.onLog, level, string.format("[%s %.1fs] %s", self.spikeName, self.time, tostring(message)))
  end
end

function Session:_guard(label, fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok then
    local message = label .. ": " .. tostring(err)
    self:_log("E", message)
    table.insert(self.result.checks, { name = "uncaught error", ok = false, detail = message })
    self:finish("error")
    return false, nil
  end
  return true, err
end

function Session:_addTimer(kind, interval, fn)
  local id = self.nextTimerId
  self.nextTimerId = id + 1
  self.timers[id] = { kind = kind, interval = interval, due = self.time + (interval or 0), fn = fn }
  return function()
    self.timers[id] = nil
  end
end

function Session:_makeContext(params)
  local ctx = { params = params }
  ctx.log = function(message)
    self:_log("I", message)
  end
  ctx.warn = function(message)
    self:_log("W", message)
  end
  ctx.check = function(name, ok, detail)
    table.insert(self.result.checks, { name = tostring(name), ok = ok and true or false, detail = detail })
    return ok and true or false
  end
  ctx.record = function(key, value)
    self.result.records[tostring(key)] = value
  end
  ctx.after = function(seconds, fn)
    return self:_addTimer("after", math.max(0, seconds or 0), fn)
  end
  ctx.every = function(seconds, fn)
    return self:_addTimer("every", math.max(0, seconds or 0), fn)
  end
  ctx.onFrame = function(fn)
    return self:_addTimer("frame", 0, fn)
  end
  ctx.onFinish = function(fn)
    table.insert(self.finishHooks, fn)
  end
  ctx.finish = function(status)
    self:finish(status or "done")
  end
  ctx.elapsed = function()
    return self.time
  end
  return ctx
end

-- Start the spike. Returns false if it failed immediately.
function Session:start()
  if type(self.spike) ~= "table" or type(self.spike.runSpike) ~= "function" then
    self:_log("E", "spike has no runSpike(ctx) function")
    table.insert(self.result.checks, { name = "spike loads", ok = false, detail = "no runSpike(ctx)" })
    self:finish("error")
    return false
  end
  self:_log("I", "start")
  local ok = self:_guard("runSpike", self.spike.runSpike, self.ctx)
  return ok
end

-- Advance time by dt seconds and fire due callbacks.
function Session:step(dt)
  if self.finished then
    return
  end
  dt = math.max(0, dt or 0)
  self.time = self.time + dt

  -- Collect due timers first so callbacks may add or cancel timers safely.
  local due = {}
  for id, timer in pairs(self.timers) do
    if timer.kind == "frame" or timer.due <= self.time then
      table.insert(due, id)
    end
  end
  table.sort(due)

  for _, id in ipairs(due) do
    if self.finished then
      return
    end
    local timer = self.timers[id]
    if timer then
      local ok, keep
      if timer.kind == "frame" then
        ok, keep = self:_guard("onFrame", timer.fn, dt)
      else
        ok, keep = self:_guard(timer.kind, timer.fn)
      end
      if not ok then
        return
      end
      if timer.kind == "after" or keep == false then
        self.timers[id] = nil
      elseif timer.kind == "every" then
        -- Schedule from the previous due time to avoid drift, but never in the past.
        timer.due = math.max(timer.due + timer.interval, self.time)
        if timer.interval == 0 then
          timer.due = self.time
        end
      end
    end
  end

  if not self.finished and self.time >= self.timeout then
    self:_log("W", string.format("timed out after %.1f s", self.timeout))
    self:finish("timeout")
  end
end

-- End the session. Safe to call more than once; only the first call counts.
function Session:finish(status)
  if self.finished then
    return
  end
  self.finished = true
  self.timers = {}
  if not VALID_STATUS[status] then
    self:_log("W", "unknown status '" .. tostring(status) .. "', using 'done'")
    status = "done"
  end
  local hooks = self.finishHooks
  self.finishHooks = {}
  for _, hook in ipairs(hooks) do
    local ok, err = pcall(hook)
    if not ok then
      self:_log("E", "onFinish: " .. tostring(err))
      table.insert(self.result.checks, { name = "cleanup", ok = false, detail = tostring(err) })
    end
  end
  self.result.status = status
  self.result.durationSeconds = math.floor(self.time * 1000 + 0.5) / 1000
  self:_log("I", "finish: " .. status)
end

local MAX_SANITIZE_DEPTH = 12

-- Return a JSON-safe deep copy of `value`.
-- Engine values (vec3/quat userdata, functions, cdata) and non-finite numbers
-- would make the JSON writer fail and lose the whole result, so they are
-- converted: vector-like objects to {x, y, z[, w]}, NaN and infinities to
-- strings, anything else unknown to its tostring() text. Cycles and very deep
-- nesting become the string "<cycle>" or "<too deep>".
function Session.sanitize(value, seen, depth)
  local kind = type(value)
  if kind == "nil" or kind == "boolean" or kind == "string" then
    return value
  end
  if kind == "number" then
    if value ~= value then
      return "NaN"
    elseif value == math.huge then
      return "Infinity"
    elseif value == -math.huge then
      return "-Infinity"
    end
    return value
  end
  depth = depth or 0
  if depth > MAX_SANITIZE_DEPTH then
    return "<too deep>"
  end
  if kind == "table" then
    seen = seen or {}
    if seen[value] then
      return "<cycle>"
    end
    seen[value] = true
    local out = {}
    for k, v in pairs(value) do
      local key = (type(k) == "number" or type(k) == "string") and k or tostring(k)
      out[key] = Session.sanitize(v, seen, depth + 1)
    end
    seen[value] = nil
    return out
  end
  if kind == "userdata" or kind == "cdata" then
    local ok, vector = pcall(function()
      if type(value.x) == "number" and type(value.y) == "number" then
        return { x = value.x, y = value.y, z = value.z, w = value.w }
      end
    end)
    if ok and vector then
      return Session.sanitize(vector, seen, depth + 1)
    end
  end
  return "<" .. tostring(value) .. ">"
end

-- The result as a JSON-safe table (see Session.sanitize).
function Session:serializableResult()
  return Session.sanitize(self.result)
end

-- Summary counts for logs and the HUD: passed, failed, total.
function Session:summary()
  local passed, failed = 0, 0
  for _, check in ipairs(self.result.checks) do
    if check.ok then
      passed = passed + 1
    else
      failed = failed + 1
    end
  end
  return { passed = passed, failed = failed, total = passed + failed }
end

return Session
