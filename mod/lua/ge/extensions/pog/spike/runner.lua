-- pog_spike_runner: runs Milestone 0 spikes inside BeamNG and saves results.
--
-- Console usage (open the Lua console with the ~ key, switch it to GE):
--   pog_spike_runner.list()                 -- print known spikes
--   pog_spike_runner.run("world")           -- run one spike
--   pog_spike_runner.run("driver", {mode = "input"})  -- run with parameters
--   pog_spike_runner.runAll()               -- run every spike in order
--   pog_spike_runner.abort()                -- stop the current spike
--   pog_spike_runner.status()               -- print what is running
--
-- Each spike is a GE extension named pog_spike_<name> that returns a table
-- with spikeInfo and runSpike(ctx); see session.lua for the ctx API.
-- Results go to <user folder>/settings/pog/spike_results/<name>.json (latest
-- run) plus a timestamped copy <name>_<YYYYMMDD-HHMMSS>.json, and a
-- one-line summary is printed to the console and the log.

local M = {}

M.dependencies = { "pog_core_probe", "pog_spike_session" }

-- Spikes in the order runAll() uses. Each entry is the suffix after pog_spike_.
-- The order runs cheap, read-only probes first and spawning probes last.
M.knownSpikes = { "world", "ui", "props", "spawn", "driver", "perf" }

M.resultsDir = "settings/pog/spike_results/"

local LOG_TAG = "pog.spike"

local current = nil -- active Session
local queue = {}    -- pending { name, params } for runAll

-- Engine access, kept in one place so tests can replace it.
-- Every function tolerates the engine global being absent.
M.engine = {
  log = function(level, message)
    if type(log) == "function" then
      log(level, LOG_TAG, message)
    else
      print(string.format("[%s] %s %s", level, LOG_TAG, message))
    end
  end,
  loadExtension = function(name)
    if type(extensions) == "table" and type(extensions.load) == "function" then
      extensions.load(name)
    end
    return rawget(_G, name)
  end,
  writeJson = function(path, data)
    if type(jsonWriteFile) == "function" then
      return jsonWriteFile(path, data, true)
    end
    return false
  end,
  gameVersion = function()
    for _, key in ipairs({ "beamng_versiond", "beamng_versionb", "beamng_version" }) do
      local value = rawget(_G, key)
      if value ~= nil then
        return tostring(value)
      end
    end
    return "unknown"
  end,
  levelName = function()
    local getter = rawget(_G, "getCurrentLevelIdentifier")
    if type(getter) == "function" then
      local ok, value = pcall(getter)
      if ok then
        return value
      end
    end
    return nil
  end,
  now = function()
    return os.date("!%Y-%m-%dT%H:%M:%SZ")
  end,
  fileStamp = function()
    return os.date("!%Y%m%d-%H%M%S")
  end,
}

local function sessionClass()
  return rawget(_G, "pog_spike_session")
end

local function say(level, message)
  M.engine.log(level, message)
end

local function writeResult(session, path)
  local called, ok = pcall(M.engine.writeJson, path, session:serializableResult())
  if not called then
    say("E", "could not write " .. path .. ": " .. tostring(ok))
  elseif ok == false then
    say("W", "could not write " .. path .. " (jsonWriteFile unavailable or failed)")
  end
  return path
end

-- Write the result twice: <name>.json (always the latest run) and
-- <name>_<UTC time>.json (kept), so repeated runs never lose earlier results.
local function saveResult(session)
  local stamped = M.resultsDir .. session.spikeName .. "_" .. M.engine.fileStamp() .. ".json"
  writeResult(session, stamped)
  return writeResult(session, M.resultsDir .. session.spikeName .. ".json")
end

local function finishCurrent()
  local session = current
  current = nil
  local path = saveResult(session)
  local s = session:summary()
  say(
    s.failed > 0 and "W" or "I",
    string.format(
      "spike '%s' %s: %d passed, %d failed, %.1f s. Result: %s",
      session.spikeName,
      session.result.status,
      s.passed,
      s.failed,
      session.result.durationSeconds,
      path
    )
  )
end

local function startNext()
  local item = table.remove(queue, 1)
  if item then
    M.run(item.name, item.params)
  end
end

-- Print the known spikes and their descriptions.
function M.list()
  for _, name in ipairs(M.knownSpikes) do
    local spike = M.engine.loadExtension("pog_spike_" .. name)
    local info = type(spike) == "table" and spike.spikeInfo or nil
    say("I", string.format("%-8s %s", name, info and info.description or "(not loaded)"))
  end
end

-- Run one spike. Returns true if it started.
function M.run(name, params)
  if current then
    say("W", "spike '" .. current.spikeName .. "' is still running; call pog_spike_runner.abort() first")
    return false
  end
  local Session = sessionClass()
  if not Session then
    say("E", "pog_spike_session is not loaded")
    return false
  end
  local spike = M.engine.loadExtension("pog_spike_" .. tostring(name))
  local session = Session.new(tostring(name), spike, {
    params = params,
    onLog = say,
    meta = {
      gameVersion = M.engine.gameVersion(),
      level = M.engine.levelName(),
      startedAt = M.engine.now(),
    },
  })
  current = session
  say("I", "running spike '" .. tostring(name) .. "'")
  session:start()
  if session.finished then
    finishCurrent()
    startNext()
  end
  return true
end

-- Run every known spike, one after another.
function M.runAll(params)
  queue = {}
  for _, name in ipairs(M.knownSpikes) do
    table.insert(queue, { name = name, params = params })
  end
  if not current then
    startNext()
  end
end

-- Stop the running spike and clear the queue.
function M.abort()
  queue = {}
  if current then
    current:finish("aborted")
    finishCurrent()
  end
end

function M.status()
  if current then
    say("I", string.format("running '%s' for %.1f s", current.spikeName, current.time))
  else
    say("I", "idle")
  end
  return current and current.spikeName or nil
end

-- Engine hook: called once per graphics frame.
-- dtReal is wall-clock time; spikes measure real time, not simulation time,
-- so pausing the physics does not stall a timeout.
function M.onUpdate(dtReal)
  if not current then
    return
  end
  current:step(dtReal)
  if current.finished then
    finishCurrent()
    startNext()
  end
end

-- Engine hook: abort cleanly if the level is unloaded mid-run.
function M.onClientEndMission()
  if current then
    say("W", "level unloaded during spike '" .. current.spikeName .. "'")
    M.abort()
  end
end

return M
