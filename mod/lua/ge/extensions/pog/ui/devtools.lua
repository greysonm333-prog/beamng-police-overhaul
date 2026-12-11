-- pog_ui_devtools: developer tools for the POG apps (Greyson 2026-12-11: "audit of all apps and options, improve
-- for flow and better debugging, remove outdated tests, and more dev tools").
--
-- Four parts:
--   * Settings browser (POG Control > Settings): every pog_core_config setting, grouped, with the changed ones
--     marked. settingsRequest() pushes "PogDevSettings"; the app changes values with pog_core_main.setSetting (which
--     saves) and resets them with reset(key) / resetGroup(group). Works while the mod is switched off.
--   * Tools registry (POG Control > Tools, and the Cops / Helicopter buttons of POG Cops): one entry per test button,
--     { id, group, label, hint, run = function(arg) return ok, note end }. Other modules add their own buttons with
--     pog_ui_devtools.register{...}; the built-in ones below only call public functions through _G.
--     toolsRequest() pushes "PogDevTools"; run(id, arg) runs one and reports the result in the same event.
--   * Live readout (POG Debug): debugRequest() pushes "PogDevDebug" (pog_lib/debug_digest), polled by the app while
--     it is open. Nothing is computed while no app asks.
--   * Performance recorder (pog_lib/perf_log): while a chase runs (setting debug.perfLog) or after "Start perf
--     recording", one sample every debug.perfLogSeconds goes to beamng.log as a "[perf]" line; the recording is
--     written to settings/pog/perf.json when it stops. mark() writes a "MARK n" line with the same figures, so a
--     moment seen in game can be found in the log (key binding "POG dev: mark this moment").

local M = {}

M.dependencies = { "pog_core_log", "pog_core_config", "pog_adapter" }

local V = require("pog_lib/settings_view")
local P = require("pog_lib/perf_log")
local D = require("pog_lib/debug_digest")

M.SETTINGS_EVENT = "PogDevSettings"
M.TOOLS_EVENT = "PogDevTools"
M.DEBUG_EVENT = "PogDevDebug"
M.PERF_FILE = "settings/pog/perf.json"

M.SETTINGS = {
  ["debug.perfLog"] = { type = "enum", values = { "chase", "always", "off" }, default = "chase",
    description = "Performance recorder: one line in beamng.log every few seconds (frame rate, Lua memory, cars, "
      .. "police, wrecks, costliest systems) while you are wanted (chase), all the time (always), or only "
      .. "after Start perf recording in POG Control > Tools (off). Written to settings/pog/perf.json at the end." },
  ["debug.perfLogSeconds"] = { type = "number", default = 5, min = 1, max = 60,
    description = "Seconds between performance samples." },
}

local WATCH_HZ = 1             -- housekeeping: start/stop the recorder, keep or drop the frame counter
local FRAME_HZ = 240           -- scheduler runs it at most once per frame, i.e. every frame
local FRAME_BUDGET_MS = 0.05
local WATCH_KEEP_S = 5         -- the frame counter keeps running this long after the last debugRequest
local TOP_TASKS = 3            -- costliest scheduler tasks in a perf sample
local MPS_TO_MPH = 2.23694
local BYTES_PER_MB = 1024      -- collectgarbage("count") is in KB
local CHASE_STATES = { pursuit = true, lost = true, search = true, stop = true }

-- Group order and labels for the Tools tab and POG Cops.
M.GROUPS = { "cops", "heli", "weapons", "reports" }
M.GROUP_LABELS = { cops = "Cops", heli = "Helicopter", weapons = "Bullets", reports = "Reports and logs" }

local tools, toolOrder = {}, {}
local state = {
  ctx = nil, last = nil, marks = {}, markCount = 0,
  rec = P.new(), recording = false, manual = false, watchUntil = -math.huge, frameTask = nil,
  sinceSample = 0, recordStartT = nil,
}

local function g(name) return rawget(_G, name) end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function config() return g("pog_core_config") end
local function now() return state.ctx and state.ctx.scheduler.time() or 0 end

local function call(modName, fnName, ...)
  local m = g(modName)
  if type(m) ~= "table" or type(m[fnName]) ~= "function" then
    return false, modName .. " is not running"
  end
  return m[fnName](...)
end

local function safeStatus(name)
  local m = g(name)
  if type(m) == "table" and type(m.pogStatus) == "function" then
    local ok, s = pcall(m.pogStatus)
    if ok and type(s) == "table" then return s end
  end
  return nil
end

-- Settings browser --------------------------------------------------------------------------------

--- Push "PogDevSettings": tabs, and the rows of one group. opts = { group, search, changedOnly }.
function M.settingsRequest(opts)
  opts = opts or {}
  local c = config()
  local all = c and c.describe() or {}
  local groups = V.groups(all)
  local group = opts.group
  if (group == nil or group == "") and groups[1] then group = groups[1].id end
  local search = type(opts.search) == "string" and opts.search or ""
  local rows = V.rows(all, search ~= "" and "all" or group, { search = search, changedOnly = opts.changedOnly })
  local changed = 0
  for _, grp in ipairs(groups) do changed = changed + grp.changed end
  local payload = { groups = groups, group = group, search = search, changedOnly = opts.changedOnly == true,
    rows = rows, total = #all, changed = changed, note = state.settingsNote }
  state.settingsNote = nil
  adapter().uiTrigger(M.SETTINGS_EVENT, payload)
  return payload
end

local function setSetting(key, value)
  local main = g("pog_core_main")
  if main and type(main.setSetting) == "function" then return main.setSetting(key, value) end
  local c = config()
  local ok, err = c.set(key, value)
  if ok then c.save() end
  return ok, err
end

--- Change one setting from the browser (validated and saved); the reason lands in the next push on failure.
function M.set(key, value)
  local ok, err = setSetting(key, value)
  if not ok then state.settingsNote = tostring(err) end
  return ok, err
end

--- Back to the default value. Returns true, or false and the reason.
function M.reset(key)
  local c = config()
  if not c or not c.isDefined(key) then return false, "unknown setting " .. tostring(key) end
  for _, s in ipairs(c.describe()) do
    if s.key == key then return M.set(key, s.default) end
  end
  return false, "unknown setting " .. tostring(key)
end

--- Every changed setting of a group (or of all groups with "all") back to its default. Returns how many.
function M.resetGroup(group)
  local c = config()
  if not c then return 0 end
  local n = 0
  for _, key in ipairs(V.changedKeys(c.describe(), group)) do
    if M.reset(key) then n = n + 1 end
  end
  state.settingsNote = n == 1 and "1 setting back to its default" or (n .. " settings back to their defaults")
  return n
end

-- Tools registry ----------------------------------------------------------------------------------

--- Add or replace a tool: { id, group, label (text or function), hint, run = function(arg) -> ok, note,
-- on = function() -> bool (shown green while true), danger = true (red button) }.
function M.register(spec)
  assert(type(spec) == "table" and type(spec.id) == "string" and spec.id ~= "", "devtools.register: id")
  assert(type(spec.run) == "function", "devtools.register: run must be a function")
  if not tools[spec.id] then toolOrder[#toolOrder + 1] = spec.id end
  tools[spec.id] = spec
end

function M.unregister(id)
  if not tools[id] then return false end
  tools[id] = nil
  for i, t in ipairs(toolOrder) do
    if t == id then table.remove(toolOrder, i) break end
  end
  return true
end

local function textOf(v)
  if type(v) == "function" then
    local ok, s = pcall(v)
    return ok and s ~= nil and tostring(s) or nil
  end
  return v ~= nil and tostring(v) or nil
end

--- Tools by group: { { id, label, tools = { { id, label, hint, on, danger } } } } in M.GROUPS order.
function M.list()
  local byGroup, extra = {}, {}
  for _, id in ipairs(toolOrder) do
    local t = tools[id]
    local gid = t.group or "other"
    if not byGroup[gid] then
      byGroup[gid] = {}
      local known = false
      for _, k in ipairs(M.GROUPS) do known = known or k == gid end
      if not known then extra[#extra + 1] = gid end
    end
    local on = nil
    if type(t.on) == "function" then
      local ok, v = pcall(t.on)
      on = ok and v == true or false
    end
    local list = byGroup[gid]
    list[#list + 1] = { id = id, label = textOf(t.label) or id, hint = textOf(t.hint), on = on, danger = t.danger }
  end
  local out = {}
  local function add(gid)
    if byGroup[gid] then out[#out + 1] = { id = gid, label = M.GROUP_LABELS[gid] or gid, tools = byGroup[gid] } end
  end
  for _, gid in ipairs(M.GROUPS) do add(gid) end
  for _, gid in ipairs(extra) do add(gid) end
  return out
end

--- Push "PogDevTools": the tools and the result of the last one run.
function M.toolsRequest()
  local last = state.last
  local payload = { groups = M.list(), running = state.ctx ~= nil,
    last = last and { id = last.id, label = last.label, ok = last.ok, note = last.note,
      age = math.floor(now() - last.t + 0.5) } or nil }
  adapter().uiTrigger(M.TOOLS_EVENT, payload)
  return payload
end

--- Run a tool. Returns ok, note (also logged and pushed with the next toolsRequest).
function M.run(id, arg)
  local t = tools[id]
  if not t then return false, "no tool " .. tostring(id) end
  local label = textOf(t.label) or id -- before the run: a Start / Stop label flips with it
  local okCall, ok, note = pcall(t.run, arg)
  if not okCall then
    ok, note = false, "error: " .. tostring(ok)
  elseif ok == nil then
    ok = true
  end
  ok = ok ~= false
  note = note ~= nil and tostring(note) or nil
  state.last = { id = id, label = label, ok = ok, note = note, t = now() }
  local l = log()
  if l then l.info("devtools", "tool %s: %s%s", id, ok and "done" or "failed", note and (" (" .. note .. ")") or "") end
  M.toolsRequest()
  return ok, note
end

-- Performance recorder ----------------------------------------------------------------------------

local function count(list) return type(list) == "table" and #list or nil end

local function topTasks(n)
  local out = {}
  if not state.ctx then return out end
  local stats = state.ctx.scheduler.stats()
  table.sort(stats, function(a, b) return (a.avgMs or 0) > (b.avgMs or 0) end)
  for i = 1, math.min(n, #stats) do out[i] = { name = stats[i].name, avgMs = stats[i].avgMs } end
  return out
end

-- One sample: frame figures since the last one, memory, cars, chase, helicopter, bullets.
local function sample()
  local a = adapter()
  local f = P.takeFrames(state.rec) or {}
  local okV, ids = pcall(a.vehicleIds)
  local okT, traffic = pcall(a.trafficIds)
  local pool = safeStatus("pog_police_pool")
  local chase = safeStatus("pog_chase_main")
  local heli = g("pog_police_heli")
  local heliStatus = heli and type(heli.uiStatus) == "function" and select(2, pcall(heli.uiStatus)) or nil
  local weapons = safeStatus("pog_weapons_main")
  local s = {
    t = now(), fps = f.fps, avgMs = f.avgMs, worstMs = f.worstMs,
    luaMB = collectgarbage("count") / BYTES_PER_MB,
    vehicles = okV and count(ids) or nil, traffic = okT and count(traffic) or nil,
    police = pool and pool.counts and pool.counts.active or nil,
    top = topTasks(TOP_TASKS),
  }
  if chase and chase.running then
    s.chase, s.level, s.backups, s.wrecks = chase.state, chase.level, chase.backups, chase.wrecks
  end
  if type(heliStatus) == "table" then s.heli = heliStatus.phase end
  if weapons and weapons.running then
    s.bullets, s.holes = weapons.inFlight, weapons.holes and weapons.holes.worldHoles or nil
  end
  return s
end

local function frameTick(dt)
  P.addFrame(state.rec, dt)
  if not state.recording and now() > state.watchUntil then
    state.ctx.scheduler.cancel(state.frameTask)
    state.frameTask = nil
  end
end

local function ensureFrames()
  if state.ctx and not state.frameTask then
    P.takeFrames(state.rec) -- drop stale frames
    state.frameTask = state.ctx.scheduler.every("devtools.frame", FRAME_HZ, frameTick,
      { owner = "devtools", budgetMs = FRAME_BUDGET_MS })
  end
end

--- Write the recording to settings/pog/perf.json. Returns true, or false and a reason.
function M.savePerf()
  local samples = state.rec.samples
  if #samples == 0 then return false, "nothing recorded yet" end
  local trend = P.trend(state.rec)
  local ok, err = adapter().writeJson(M.PERF_FILE, { samples = samples, trend = trend,
    suspects = P.suspects(trend, samples[#samples]), level = state.ctx and state.ctx.levelName or nil })
  if ok and log() then log().info("perf", "recording of %d samples written to %s", #samples, M.PERF_FILE) end
  return ok, err
end

local function startRecording(why)
  if state.recording then return end
  P.clear(state.rec)
  state.recording, state.sinceSample, state.recordStartT = true, 0, now()
  ensureFrames()
  if log() then log().info("perf", "recording started (%s), one sample every %.0f s", why,
    config().get("debug.perfLogSeconds")) end
end

local function stopRecording(why)
  if not state.recording then return end
  state.recording = false
  if log() then log().info("perf", "recording stopped (%s)", why) end
  M.savePerf()
end

local function wantRecording()
  if state.manual then return true, "by hand" end
  local mode = config().get("debug.perfLog")
  if mode == "always" then return true, "always" end
  if mode ~= "chase" then return false, "setting off" end
  local chase = g("pog_chase_main")
  local w = chase and type(chase.wanted) == "function" and chase.wanted() or nil
  if w and CHASE_STATES[w.state] then return true, "chase" end
  return false, "chase over"
end

local function watch(dt)
  local want, why = wantRecording()
  if want and not state.recording then
    startRecording(why)
  elseif not want and state.recording then
    stopRecording(why)
  end
  if not state.recording then return end
  state.sinceSample = state.sinceSample + (dt or 0)
  if state.sinceSample + 1e-6 < config().get("debug.perfLogSeconds") then return end
  state.sinceSample = 0
  local s = sample()
  P.add(state.rec, s)
  if log() then log().info("perf", "%s", P.line(s)) end
end

--- Start or stop recording by hand (the Tools button). Returns true and "on" | "off".
function M.togglePerf()
  if not state.ctx then return false, "mod is not running" end
  state.manual = not state.recording
  if state.manual then startRecording("by hand") else stopRecording("by hand") end
  return true, state.recording and "recording" or "saved to " .. M.PERF_FILE
end

--- Write a "MARK n" line to beamng.log with the current figures, so a moment seen in game can be found later.
function M.mark(note)
  if not state.ctx then return false, "mod is not running" end
  ensureFrames()
  state.markCount = state.markCount + 1
  local s = sample()
  local chase = s.chase and string.format("%s lvl %s", s.chase, tostring(s.level)) or "no chase"
  log().info("mark", "=== MARK %d === %s%s | %s", state.markCount, chase, note and (" | " .. tostring(note)) or "",
    P.line(s))
  state.marks[#state.marks + 1] = { n = state.markCount, t = s.t }
  local recorder = rawget(_G, "pog_chase_recorder") -- the mark goes into the chase tape as well
  if recorder and recorder.mark then recorder.mark(state.markCount, note) end
  if #state.marks > 5 then table.remove(state.marks, 1) end
  adapter().uiMessage("POG: marked moment " .. state.markCount .. " in beamng.log", 3, "pogMark")
  return true, "MARK " .. state.markCount
end

-- Live readout ----------------------------------------------------------------------------------------

local function unitPoses(chase)
  local a = adapter()
  local player = a.playerVehicleId()
  local pp = player and a.pose(player)
  local out = {}
  local function add(vehId)
    local p = vehId and a.exists(vehId) and a.pose(vehId)
    if p then
      local dist = pp and math.sqrt((p.pos.x - pp.pos.x) ^ 2 + (p.pos.y - pp.pos.y) ^ 2) or nil
      out[vehId] = { dist = dist and math.floor(dist + 0.5), mph = math.floor((p.speed or 0) * MPS_TO_MPH + 0.5) }
    end
  end
  if chase and chase.running then
    add(chase.unitVehId)
    for _, b in ipairs(chase.backupUnits or {}) do add(b.vehId) end
  end
  return out
end

--- Push "PogDevDebug" (the POG Debug app polls this while it is open). Returns the payload.
function M.debugRequest()
  state.watchUntil = now() + WATCH_KEEP_S
  ensureFrames()
  local main = g("pog_core_main")
  local base = main and type(main.uiState) == "function" and main.uiState() or {}
  local chase = state.ctx and safeStatus("pog_chase_main") or nil
  local heli = g("pog_police_heli")
  local latest = state.recording and state.rec.samples[#state.rec.samples] or nil
  if not latest and state.ctx then
    -- not recording: a fresh sample from the frames counted since the last request
    latest = sample()
  end
  local trend = state.recording and P.trend(state.rec) or nil
  local payload = D.build({
    level = base.level, running = base.running,
    perf = state.ctx and { latest = latest, trend = trend, suspects = P.suspects(trend, latest),
      recording = state.recording, samples = #state.rec.samples, file = M.PERF_FILE } or nil,
    chase = chase,
    units = state.ctx and unitPoses(chase) or nil,
    heli = state.ctx and heli and type(heli.uiStatus) == "function" and heli.uiStatus() or nil,
    weapons = state.ctx and safeStatus("pog_weapons_main") or nil,
    pool = state.ctx and safeStatus("pog_police_pool") or nil,
    tasks = state.ctx and state.ctx.scheduler.stats() or nil,
    log = log() and log().recent() or nil,
    failures = base.failures,
    marks = state.marks,
  })
  adapter().uiTrigger(M.DEBUG_EVENT, payload)
  return payload
end

-- Built-in tools --------------------------------------------------------------------------------------
-- Only public functions of other modules, through _G, so this file never needs their internals.

local function chaseCall(fnName, ...)
  local ok, why = call("pog_chase_main", fnName, ...)
  if g("pog_chase_main") and g("pog_chase_main").pushTestUi then pcall(g("pog_chase_main").pushTestUi) end
  return ok, why
end

local function onFoot()
  local c = g("pog_chase_main")
  local s = c and c.pogStatus and safeStatus("pog_chase_main")
  return s and s.force and s.force.onFoot and s.force.onFoot.out and s.force.onFoot.out[1] ~= nil or false
end

M.BUILTIN = {
  { id = "cops.solo", group = "cops", label = "1 cop behind me", danger = true,
    hint = "One fast sedan on the road behind you, chasing at once (wanted level 3), no backup.",
    run = function() return chaseCall("solo") end },
  { id = "cops.spawn", group = "cops", label = "Spawn patrol unit",
    hint = "Places the patrol unit on a road near you now (replaces the current one).",
    run = function() return chaseCall("spawn") end },
  { id = "cops.wanted", group = "cops", label = "Make me wanted",
    hint = "Books a stolen-car offense: the patrol unit comes for you.",
    run = function() return chaseCall("offense", "stolen") end },
  { id = "cops.stars4", group = "cops", label = "Make me 4 stars", danger = true,
    hint = "Stolen car plus ramming a police car: heat 4, the helicopter launches.",
    run = function()
      local ok, why = chaseCall("offense", "stolen")
      if ok == false then return ok, why end
      return chaseCall("offense", "ramPolice")
    end },
  { id = "cops.squad", group = "cops", label = "4 cops behind me", danger = true,
    hint = "Four police cars in line behind you, wanted at once (tests the rolling box and boxing in).",
    run = function()
      local c = g("pog_chase_main")
      if not c or type(c.soloSquad) ~= "function" then return false, "needs the cop driving update (soloSquad)" end
      return chaseCall("soloSquad", 4)
    end },
  { id = "cops.behindPatrol", group = "cops", label = "Patrol car behind me",
    hint = "One more police car right behind you from the patrol tier; it stays in the chase whatever the "
      .. "backup count (press several times to test the rolling box).",
    run = function() return chaseCall("spawnBehind", "patrol") end },
  { id = "cops.behindFast", group = "cops", label = "3-star car behind me",
    hint = "One more police car right behind you from the 3-star tier (stays in the chase).",
    run = function() return chaseCall("spawnBehind", "fast") end },
  { id = "cops.behindPursuit", group = "cops", label = "4-5 star car behind me",
    hint = "One more police car right behind you from the 4-5 star tier (stays in the chase).",
    run = function() return chaseCall("spawnBehind", "pursuit") end },
  { id = "cops.carCheck", group = "cops", danger = true,
    label = function()
      local c = g("pog_selftest_carcheck")
      local st = c and c.pogStatus and c.pogStatus()
      return st and st.running and "Stop car check" or "Car check (speed of each cop car)"
    end,
    on = function()
      local c = g("pog_selftest_carcheck")
      local st = c and c.pogStatus and c.pogStatus()
      return st and st.running or false
    end,
    hint = "Spawns each cop car of the pool on the level's longest straight road and drives it flat out: 0-60 mph, "
      .. "1/4 mile and top speed, then checks the tiers are in order. About a minute per car, traffic off; "
      .. "the game freezes for a moment at each spawn. Results: toast, beamng.log, settings/pog/selftest/"
      .. "carcheck.json and the self-test's police.carCheck row.",
    run = function()
      local c = g("pog_selftest_carcheck")
      local st = c and c.pogStatus and c.pogStatus()
      if st and st.running then return call("pog_selftest_carcheck", "abort") end
      return call("pog_selftest_carcheck", "run")
    end },
  { id = "cops.reset", group = "cops", label = "Reset chase",
    hint = "Clears your record; the unit goes back to patrol.",
    run = function() return chaseCall("reset") end },
  { id = "cops.clear", group = "cops", label = "Remove all cops",
    hint = "Every police car goes back to the pool; none comes until Spawn or 1 cop behind me.",
    run = function() return chaseCall("clearCops") end },
  { id = "cops.stepOut", group = "cops", label = function() return onFoot() and "Officer back in car" or
      "Officer steps out" end,
    hint = "The driver of the nearest stopped police car steps out and takes cover; again sends him back.",
    run = function() return chaseCall("officerStepOut") end },
  { id = "heli.launch", group = "heli", label = "Helicopter now",
    hint = "Brings the helicopter in 10 s, with or without a chase.",
    run = function() return call("pog_police_heli", "launch", 10) end },
  { id = "heli.dismiss", group = "heli", label = "Helicopter go home",
    run = function() return call("pog_police_heli", "dismiss") end },
  { id = "heli.megaphone", group = "heli", label = "Loudspeaker line",
    hint = "The crew calls one line on the loudspeaker now.",
    run = function() return call("pog_police_heli", "megaphone") end },
  { id = "news.launch", group = "heli", label = "News helicopter now",
    hint = "Brings the TV news helicopter in 10 s, with or without a chase (it only films).",
    run = function() return call("pog_police_news", "launch", 10) end },
  { id = "news.dismiss", group = "heli", label = "News helicopter go home",
    run = function() return call("pog_police_news", "dismiss") end },
  { id = "weapons.volley", group = "weapons", label = "Police volley at my car", danger = true,
    hint = "10 rifle rounds at your car from its left side (impact feel, damage to your car).",
    run = function() return call("pog_weapons_main", "policeTest", { rounds = 10 }) end },
  { id = "weapons.squad", group = "weapons", label = "Fire squad", danger = true,
    hint = "Shooters in a line fire at your car; side, gun and rounds are on the POG Weapons Fire tab.",
    run = function() return call("pog_weapons_main", "firingSquad") end },
  { id = "weapons.stopSquad", group = "weapons", label = "Stop squad",
    run = function() return call("pog_weapons_main", "stopSquad") end },
  { id = "weapons.soundDirection", group = "weapons", label = "Sound direction test",
    hint = "Three gunshots 15 m to your left, one per way of placing sounds (ui, channel3d, emitter): note which "
      .. "came from the left; the best goes in the setting weapons.worldSound.",
    run = function() return call("pog_weapons_audio", "soundDirectionTest") end },
  { id = "weapons.clearHoles", group = "weapons", label = "Clear bullet holes",
    run = function() return call("pog_weapons_main", "clearHoles") end },
  { id = "reports.mark", group = "reports", label = "Mark this moment",
    hint = "Writes MARK n with the current figures to beamng.log (also a key binding: POG dev: mark this moment).",
    run = function() return M.mark() end },
  { id = "reports.perf", group = "reports",
    label = function() return state.recording and "Stop perf recording" or "Start perf recording" end,
    on = function() return state.recording end,
    hint = "A [perf] line in beamng.log every few seconds; settings/pog/perf.json when it stops.",
    run = function() return M.togglePerf() end },
  { id = "reports.status", group = "reports", label = "Save status report",
    hint = "settings/pog/status.json: every system's status, settings changed, recent log.",
    run = function()
      local ok, err = call("pog_ui_panel", "saveStatusReport")
      return ok, ok and "settings/pog/status.json" or err
    end },
  { id = "reports.weapons", group = "reports", label = "Save weapons report",
    run = function() return call("pog_weapons_main", "dumpReport") end },
  { id = "reports.engineCalls", group = "reports", label = "Check engine calls",
    hint = "Runs every game call the mod still marks unverified once (about 10 s; borrows a parked police car "
      .. "beside you) and writes which passed to settings/pog/selftest/engine_calls.json and beamng.log.",
    run = function() return call("pog_selftest_main", "run", { only = "calls" }) end },
  { id = "reports.chaseTape", group = "reports", label = "Save chase tape",
    hint = "Writes the chase recorded so far to settings/pog/chase/tapes/ (every chase is saved by itself when it "
      .. "ends); a tape replays in our simulator.",
    run = function()
      local file, why = call("pog_chase_recorder", "saveNow")
      if file then return true, file end
      return false, why
    end },
}

-- Subsystem ------------------------------------------------------------------------------------------

function M.onExtensionLoaded()
  local c = config()
  if c then c.defineAll(M.SETTINGS) end
  for _, spec in ipairs(M.BUILTIN) do M.register(spec) end
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.recording, state.manual, state.frameTask = false, false, nil
  P.clear(state.rec)
  ctx.scheduler.cancelOwner("devtools")
  ctx.scheduler.every("devtools.watch", WATCH_HZ, watch, { owner = "devtools" })
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  stopRecording("level end")
  state.manual = false
end

function M.pogStop(ctx)
  stopRecording("mod off")
  ctx.scheduler.cancelOwner("devtools")
  state.ctx, state.frameTask, state.manual = nil, nil, false
end

function M.pogStatus()
  return { tools = #toolOrder, recording = state.recording, manual = state.manual,
    samples = #state.rec.samples, marks = state.markCount, frameCounter = state.frameTask ~= nil }
end

-- For tests.
function M._state() return state end

return M
