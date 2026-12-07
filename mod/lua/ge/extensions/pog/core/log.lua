-- pog_core_log: levelled, tagged logging for every pog module.
--
--   local log = pog_core_log
--   log.info("pool", "built %d of %d cars", built, wanted)
--   log.warn("adapter", "setPosRot failed: %s", err)
--
-- Messages go to the BeamNG log (beamng.log and the console) through the
-- engine's global log(level, tag, message), prefixed "pog." so they are easy
-- to filter. The most recent entries are also kept in a ring buffer that the
-- debug overlay and status reports read.
--
-- Formatting never raises: a bad format string or argument is logged as-is.
-- No BeamNG dependencies; unit-tested outside the game.

local M = {}

M.LEVELS = { debug = 1, info = 2, warn = 3, error = 4 }
local ENGINE_LEVEL = { "D", "I", "W", "E" }
local LEVEL_NAME = { "debug", "info", "warn", "error" }

local DEFAULT_CAPACITY = 200

local state = {
  threshold = M.LEVELS.info,
  capacity = DEFAULT_CAPACITY,
  ring = {},
  head = 0,     -- index of the newest entry
  count = 0,
  sink = nil,   -- function(levelName, tag, message); nil = engine log
  clock = os.clock,
}

local function format(fmt, ...)
  if select("#", ...) == 0 then
    return tostring(fmt)
  end
  local ok, text = pcall(string.format, tostring(fmt), ...)
  if ok then
    return text
  end
  local parts = { tostring(fmt) }
  for i = 1, select("#", ...) do
    parts[#parts + 1] = tostring((select(i, ...)))
  end
  return table.concat(parts, " ")
end

local function engineSink(levelName, tag, message)
  local engineLog = rawget(_G, "log")
  if type(engineLog) == "function" then
    pcall(engineLog, ENGINE_LEVEL[M.LEVELS[levelName]], "pog." .. tag, message)
  end
end

local function remember(entry)
  state.head = state.head % state.capacity + 1
  state.ring[state.head] = entry
  if state.count < state.capacity then
    state.count = state.count + 1
  end
end

local function write(level, tag, fmt, ...)
  local message = format(fmt, ...)
  tag = tostring(tag or "pog")
  local levelName = LEVEL_NAME[level]
  -- Warnings and errors are always kept for the overlay, even below the threshold.
  if level >= state.threshold or level >= M.LEVELS.warn then
    remember({ t = state.clock(), level = levelName, tag = tag, message = message })
  end
  if level < state.threshold then
    return message
  end
  local sink = state.sink or engineSink
  local ok = pcall(sink, levelName, tag, message)
  if not ok and sink ~= engineSink then
    engineSink(levelName, tag, message)
  end
  return message
end

function M.debug(tag, fmt, ...) return write(1, tag, fmt, ...) end
function M.info(tag, fmt, ...) return write(2, tag, fmt, ...) end
function M.warn(tag, fmt, ...) return write(3, tag, fmt, ...) end
function M.error(tag, fmt, ...) return write(4, tag, fmt, ...) end

-- Set the lowest level that reaches the BeamNG log ("debug", "info", "warn", "error").
-- Returns true if the name was valid.
function M.setLevel(name)
  local level = M.LEVELS[name]
  if not level then
    return false
  end
  state.threshold = level
  return true
end

function M.getLevel()
  return LEVEL_NAME[state.threshold]
end

-- The newest `n` entries (default all kept), oldest first.
function M.recent(n)
  n = math.min(n or state.count, state.count)
  local out = {}
  for i = n - 1, 0, -1 do
    local index = (state.head - 1 - i) % state.capacity + 1
    out[#out + 1] = state.ring[index]
  end
  return out
end

-- Count kept entries per level, e.g. { warn = 2, error = 1 }.
function M.counts()
  local out = {}
  for _, entry in ipairs(M.recent()) do
    out[entry.level] = (out[entry.level] or 0) + 1
  end
  return out
end

function M.clear()
  state.ring, state.head, state.count = {}, 0, 0
end

-- Test hooks: replace the output sink and clock. Pass nil to restore.
function M.setSink(fn) state.sink = fn end
function M.setClock(fn) state.clock = fn or os.clock end

function M.setCapacity(n)
  state.capacity = math.max(1, math.floor(n))
  M.clear()
end

return M
