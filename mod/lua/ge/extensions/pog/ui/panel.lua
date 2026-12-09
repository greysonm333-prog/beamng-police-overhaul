-- pog_ui_panel: state for the PogControl app (the mod's control panel).
--
-- pog_core_main already pushes the small "PogState" event every second. This module adds
-- a richer "PogPanel" event on request (the app calls pog_ui_panel.request() when it
-- opens and after each click): the same state plus police pool counts, the Dragy unit and
-- a one-line summary. request() reads other modules through _G only, so the panel keeps
-- working while the mod is switched off (core main stops the subsystems, not this file's
-- functions). The toggles themselves are plain pog_core_main calls made by the app:
--   pog_core_main.setEnabled(bool), setDebugOverlay(bool), setSetting("dragy.primaryUnit", "kmh").

local M = {}

M.dependencies = { "pog_core_log", "pog_core_config", "pog_adapter" }

M.UI_EVENT = "PogPanel"
M.REPORT_FILE = "settings/pog/status.json"   -- fallback target of saveStatusReport()

local state = { requests = 0, lastError = nil }

local function g(name) return rawget(_G, name) end

local function safeStatus(name)
  local sub = g(name)
  if type(sub) == "table" and type(sub.pogStatus) == "function" then
    local ok, s = pcall(sub.pogStatus)
    if ok and type(s) == "table" then
      return s
    end
  end
  return nil
end

local function summary(base, pool)
  if base.enabled == false then
    return "Mod is switched off"
  end
  if not base.running then
    return "Starting..."
  end
  if pool and pool.counts then
    local active, parked = pool.counts.active or 0, pool.counts.parked or 0
    return string.format("On. Police pool: %d parked, %d active", parked, active)
  end
  return "On"
end

-- The payload of the PogPanel event (also returned by request()).
-- Testing switch from the chase (absent while the chase is not loaded).
local function radioWithoutScanner(config)
  if not config then return false end
  local ok, v = pcall(config.get, "chase.radioWithoutScanner")
  return ok and v == true
end

function M.build()
  local main = g("pog_core_main")
  local config = g("pog_core_config")
  local base = {}
  if type(main) == "table" and type(main.uiState) == "function" then
    local ok, s = pcall(main.uiState)
    if ok and type(s) == "table" then
      base = s
    end
  end
  local pool = safeStatus("pog_police_pool")
  local payload = {
    version = base.version, enabled = base.enabled, running = base.running, level = base.level,
    debugOverlay = base.debugOverlay, failures = base.failures,
    dragyUnit = config and config.get("dragy.primaryUnit") or "mph",
    radioWithoutScanner = radioWithoutScanner(config),
    dragyEnabled = config and config.get("dragy.enabled"),
    poolCounts = pool and pool.counts or nil,
  }
  payload.summary = summary(base, pool)
  return payload
end

-- Push the PogPanel event and return its payload. Safe at any time.
function M.request()
  state.requests = state.requests + 1
  local payload = M.build()
  local a = g("pog_adapter")
  if a then
    a.uiTrigger(M.UI_EVENT, payload)
  end
  return payload
end

-- Write the full status for bug reports. Uses pog_core_main.dumpStatus() when it exists,
-- else writes pog_core_main.status() to M.REPORT_FILE. Returns true or false, reason.
function M.saveStatusReport()
  local main = g("pog_core_main")
  if type(main) ~= "table" then
    return false, "pog_core_main is not loaded"
  end
  if type(main.dumpStatus) == "function" then
    local ok, res, err = pcall(main.dumpStatus)
    if not ok then
      state.lastError = tostring(res)
      return false, state.lastError
    end
    return res ~= false, err
  end
  local a = g("pog_adapter")
  local ok, status = pcall(main.status)
  if not ok or not a then
    state.lastError = "no status available"
    return false, state.lastError
  end
  return a.writeJson(M.REPORT_FILE, status)
end

function M.pogStart()
  M.request()
end

function M.pogLevelReady() end

function M.pogLevelEnd() end

function M.pogStop() end

function M.pogStatus()
  return { requests = state.requests, lastError = state.lastError }
end

return M
