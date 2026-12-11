-- pog_core_main: the mod's entry point. Loaded by scripts/pog/modScript.lua.
--
-- Owns the on/off switch and the lifecycle of every pog system ("subsystem").
-- When the mod is on, each subsystem is started in order; when it is turned off
-- (control panel, or pog_core_main.setEnabled(false) in the console), they are
-- stopped in reverse order and everything they changed is put back, including
-- vanilla police.
--
-- Subsystem contract (all functions optional; see docs/architecture.md):
--   M.pogStart(ctx)       the mod was turned on (or the game started with it on)
--   M.pogLevelReady(ctx)  a level is loaded and the mod is on
--   M.pogLevelEnd(ctx)    the level is unloading (or the mod is turning off in a level)
--   M.pogStop(ctx)        the mod was turned off or is unloading
--   M.pogStatus()         plain table for status reports and the debug overlay
-- The function names carry a "pog" prefix so they never collide with BeamNG hooks,
-- which the engine calls on every extension by name.
--
-- Console:
--   pog_core_main.status()             -- dump state
--   pog_core_main.setEnabled(false)    -- turn the mod off (saved)
--   pog_core_main.setDebugOverlay(true)

local M = {}

M.VERSION = "0.1.0"

M.dependencies = {
  "pog_core_probe", "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler",
  "pog_core_rng", "pog_adapter",
}

-- Started in this order, stopped in reverse. Each entry is an extension name.
M.SUBSYSTEMS = {
  "pog_police_vanilla",   -- vanilla police off while the mod is on
  "pog_police_pool",      -- hidden, pre-spawned police cars
  "pog_police_drivers",   -- GE side of the police driver controller
  "pog_chase_main",       -- patrol unit, perception, pursuit brain, radio (M2)
  "pog_police_heli",      -- police helicopter at high heat (a model, a searchlight and sounds; no vehicle)
  "pog_police_news",      -- TV news helicopter over long high-heat chases (atmosphere only)
  "pog_dragy_main",       -- performance meter
  "pog_weapons_main",     -- bullet system (R&D, standalone; idle until something fires)
  "pog_weapons_gun",      -- the player's gun: aim, reticle, ammo, windows (idle until aiming)
  "pog_weapons_audio",    -- far shots heard late, ringing ears, muzzle light at night (idle until a shot)
  "pog_selftest_main",    -- one-button in-game self-test (idle until started)
  "pog_selftest_carcheck", -- car check: each cop car driven flat out and timed (idle until started)
  "pog_parts_main",       -- POG slot in the parts editor (gap cam and other POG items)
  "pog_parts_tires",      -- run-flat tyres POG item (vehicle extension pog_runflat)
  "pog_parts_lights",     -- blackout switch and strobes POG items (keys; vehicle extension pog_lights)
  "pog_ui_panel",         -- control panel state for the UI apps
  "pog_debug_overlay",    -- debug overlay (only draws when switched on)
  "pog_ui_devtools",      -- settings browser, test tools, live debug readout, perf recorder
}

M.UI_STATE_EVENT = "PogState"
local STATE_PUSH_HZ = 1

local state = {
  running = false,      -- subsystems started
  levelReady = false,   -- pogLevelReady delivered for the current level
  levelName = nil,
  booted = false,
  loaded = {},          -- extension name -> true if it loaded
  failures = {},        -- extension name -> last error
  stateTask = nil,
  ctx = nil,
}

local function g(name)
  return rawget(_G, name)
end

local function log() return g("pog_core_log") end
local function events() return g("pog_core_events") end
local function config() return g("pog_core_config") end
local function scheduler() return g("pog_core_scheduler") end
local function adapter() return g("pog_adapter") end

-- Core settings. Subsystems define their own.
M.SETTINGS = {
  ["enabled"] = { type = "boolean", default = true,
    description = "Police overhaul on. Off restores vanilla police and removes our police cars." },
  ["debug.overlay"] = { type = "boolean", default = false,
    description = "Show the debug overlay (unit markers, pool state, frame cost per system)." },
  ["log.level"] = { type = "enum", default = "info", values = { "debug", "info", "warn", "error" },
    description = "Lowest message level written to beamng.log." },
  ["rng.seed"] = { type = "integer", default = 0, min = 0, max = 2147483647,
    description = "Random seed for a session; 0 picks a new seed each time." },
}

local function buildContext()
  local seed = config().get("rng.seed")
  if seed == 0 then
    seed = math.floor((os.time() % 2147483) * 1000 + (os.clock() * 1000) % 1000)
  end
  return {
    log = log(), events = events(), config = config(), scheduler = scheduler(), adapter = adapter(),
    rng = g("pog_core_rng").new(seed), seed = seed, levelName = state.levelName, version = M.VERSION,
  }
end

-- Call fnName on every loaded subsystem (in order, or reverse). A failing
-- subsystem is logged and recorded; the others still run.
local function each(fnName, reverse)
  local first, last, step = 1, #M.SUBSYSTEMS, 1
  if reverse then
    first, last, step = #M.SUBSYSTEMS, 1, -1
  end
  for i = first, last, step do
    local name = M.SUBSYSTEMS[i]
    local sub = state.loaded[name] and g(name)
    local fn = type(sub) == "table" and sub[fnName]
    if type(fn) == "function" then
      local ok, err = pcall(fn, state.ctx)
      if not ok then
        state.failures[name] = string.format("%s: %s", fnName, tostring(err))
        log().error("main", "%s.%s failed: %s", name, fnName, tostring(err))
      end
    end
  end
end

-- Keep an extension loaded across level changes (BeamNG unloads "auto" extensions
-- that were loaded during a level when the level ends).
local function keepLoaded(name)
  local setMode = g("setExtensionUnloadMode")
  if type(setMode) == "function" then
    pcall(setMode, name, "manual")
  end
end

local function loadSubsystems()
  local exts = g("extensions")
  for _, name in ipairs(M.dependencies) do
    keepLoaded(name)
  end
  for _, name in ipairs(M.SUBSYSTEMS) do
    keepLoaded(name)
    if g(name) == nil and type(exts) == "table" and type(exts.load) == "function" then
      local ok, err = pcall(exts.load, name)
      if not ok then
        state.failures[name] = "load: " .. tostring(err)
      end
    end
    state.loaded[name] = type(g(name)) == "table"
    if not state.loaded[name] then
      state.failures[name] = state.failures[name] or "load: extension did not register"
      log().error("main", "subsystem %s failed to load: %s", name, state.failures[name])
    end
  end
end

local function levelReady()
  if not state.running or state.levelReady then
    return
  end
  state.levelName = adapter().levelName()
  if not state.levelName then
    return
  end
  state.ctx.levelName = state.levelName
  state.levelReady = true
  log().info("main", "level ready: %s", state.levelName)
  each("pogLevelReady", false)
  events().emit("pog.levelReady", { level = state.levelName })
end

local function levelEnd()
  if not state.levelReady then
    return
  end
  state.levelReady = false
  each("pogLevelEnd", true)
  events().emit("pog.levelEnd", { level = state.levelName })
  log().info("main", "level ended: %s", tostring(state.levelName))
  state.levelName = nil
  if state.ctx then
    state.ctx.levelName = nil
  end
end

function M.pushState()
  adapter().uiTrigger(M.UI_STATE_EVENT, M.uiState())
end

local function start()
  if state.running then
    return
  end
  state.ctx = buildContext()
  state.running = true
  log().info("main", "police overhaul %s starting (seed %d)", M.VERSION, state.ctx.seed)
  each("pogStart", false)
  events().emit("pog.started", { version = M.VERSION })
  levelReady()
  M.pushState()
end

local function stop()
  if not state.running then
    return
  end
  levelEnd()
  each("pogStop", true)
  state.running = false
  events().emit("pog.stopped", {})
  log().info("main", "police overhaul stopped")
  M.pushState()
end

-- Turn the mod on or off. Saved, so it sticks across restarts.
function M.setEnabled(enabled)
  local ok, err = config().set("enabled", enabled == true)
  if not ok then
    return false, err
  end
  config().save()
  if not state.booted then
    return true -- boot() starts or skips the subsystems from the saved value
  end
  if enabled then
    start()
  else
    stop()
  end
  return true
end

function M.isEnabled()
  return config().get("enabled")
end

function M.isRunning()
  return state.running
end

function M.setDebugOverlay(on)
  local ok, err = config().set("debug.overlay", on == true)
  config().save()
  M.pushState()
  return ok, err
end

-- Change any setting from the UI or console: validated, saved, applied by its owner
-- through "config.changed".
function M.setSetting(key, value)
  local ok, err = config().set(key, value)
  if ok then
    config().save()
    M.pushState()
  end
  return ok, err
end

-- Compact state for the UI apps.
function M.uiState()
  return {
    version = M.VERSION, enabled = config().get("enabled"), running = state.running,
    debugOverlay = config().get("debug.overlay"), level = state.levelName,
    failures = next(state.failures) and state.failures or nil,
  }
end

-- Full status for the console and the debug overlay.
function M.status()
  local subs = {}
  for _, name in ipairs(M.SUBSYSTEMS) do
    local sub = g(name)
    local entry = { loaded = state.loaded[name] == true, failure = state.failures[name] }
    if type(sub) == "table" and type(sub.pogStatus) == "function" then
      local ok, s = pcall(sub.pogStatus)
      entry.status = ok and s or ("pogStatus failed: " .. tostring(s))
    end
    subs[name] = entry
  end
  return {
    version = M.VERSION, running = state.running, levelReady = state.levelReady, level = state.levelName,
    seed = state.ctx and state.ctx.seed or nil, settings = config().overrides(), subsystems = subs,
    logCounts = log().counts(), tasks = scheduler().count(),
  }
end

M.STATUS_FILE = "settings/pog/status.json"

-- JSON-safe copy: string keys, finite numbers, no functions/userdata/cycles.
local function jsonSafe(value, depth, seen)
  local t = type(value)
  if t == "number" then
    if value ~= value or value == math.huge or value == -math.huge then
      return tostring(value)
    end
    return value
  elseif t == "string" or t == "boolean" then
    return value
  elseif t ~= "table" then
    return nil
  end
  seen = seen or {}
  if seen[value] or (depth or 0) > 10 then
    return "<cut>"
  end
  seen[value] = true
  local isArray, n = true, 0
  for k in pairs(value) do
    n = n + 1
    if type(k) ~= "number" or k ~= math.floor(k) or k < 1 then
      isArray = false
    end
  end
  isArray = isArray and n == #value
  local out = {}
  for k, v in pairs(value) do
    local safe = jsonSafe(v, (depth or 0) + 1, seen)
    if isArray then
      out[k] = safe
    else
      out[tostring(k)] = safe
    end
  end
  seen[value] = nil
  return out
end
M._jsonSafe = jsonSafe

-- Write status, engine capabilities and recent log lines to settings/pog/status.json,
-- so a run can be checked from the user folder without copying console output.
-- Console: pog_core_main.dumpStatus()
function M.dumpStatus(path)
  local report = M.status()
  report.capabilities = adapter().capabilities()
  report.gameVersion = adapter().gameVersion()
  report.recentLog = log().recent()
  report.schedulerTasks = scheduler().stats()
  report.events = events().stats()
  local ok, err = adapter().writeJson(path or M.STATUS_FILE, jsonSafe(report))
  if ok then
    log().info("main", "status written to %s", path or M.STATUS_FILE)
  end
  return ok, err
end

-- BeamNG hooks -----------------------------------------------------------------------------------

-- Load and start subsystems. Runs on the first frame after this extension loads,
-- not inside onExtensionLoaded, so subsystem extensions load outside the
-- extension manager's own loading pass.
local function boot()
  if state.booted then
    return
  end
  state.booted = true
  loadSubsystems()
  state.stateTask = scheduler().every("main.uiState", STATE_PUSH_HZ, M.pushState, { owner = "main" })
  if config().get("enabled") then
    start()
  else
    log().info("main", "police overhaul %s loaded, switched off", M.VERSION)
    M.pushState()
  end
end

function M.onExtensionLoaded()
  config().defineAll(M.SETTINGS)
  config().load()
  log().setLevel(config().get("log.level"))
  events().on("config.changed", function(change)
    if change.key == "log.level" then
      log().setLevel(change.value)
    end
  end, "main")
  scheduler().nextFrame(boot, { owner = "main", name = "main.boot" })
end

function M.onExtensionUnloaded()
  stop()
  scheduler().cancelOwner("main")
  events().offOwner("main")
end

function M.onUpdate(dtReal)
  scheduler().update(dtReal)
end

-- Render tasks (scheduler.onRender): the few writes that must come after the game's own per-frame ones. The game
-- calls onDrawDebug right after every extension's onPreRender, every frame, debug view or not (ge/main.lua
-- luaPreRender 0.40.6, lines 882-885), so a global audio parameter written here wins over core_sounds' own write
-- in its onPreRender (hook order between extensions follows dependency resolution, not a fixed order).
function M.onDrawDebug()
  scheduler().render()
end

function M.onClientPostStartMission()
  levelReady()
end

function M.onClientEndMission()
  levelEnd()
end

-- Test hook.
function M._state()
  return state
end

return M
