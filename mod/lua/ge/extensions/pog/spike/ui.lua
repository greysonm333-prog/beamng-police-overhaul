-- pog_spike_ui: can a HUD app receive data from GE Lua and send commands back?
--
-- For DURATION_S seconds this spike pushes a data packet (player speed, packet
-- number, round-trip stats) to the UI at PACKET_HZ through guihooks.trigger.
-- Two HUD apps ship with the mod and listen for it:
--   ui/modules/apps/PogDragyProbe/        Vue 3 app (app.vue, "vue": true)
--   ui/modules/apps/PogDragyProbeLegacy/  AngularJS app (app.js), the fallback
-- On every packet each app calls back pog_spike_ui.onAppPing(kind, n, seq), so
-- the round trip GE -> UI -> GE is timed here with one clock. A button in each
-- app calls pog_spike_ui.onAppCommand(kind, n) to prove user input reaches Lua.
-- Each app also polls pog_spike_ui.pollState(kind, n, lastRttMs) through
-- engineLua(code, callback): the pull path. It proves Lua return values reach
-- the app, and still works if pushed hook events were not delivered.
--
-- Console: pog_spike_runner.run("ui")  or  pog_spike_runner.run("ui", {duration = 30})
-- The apps must be on the HUD before the run; see docs/spikes/ui.md.
--
-- Unverified engine APIs (see the docs page's API table): guihooks.trigger,
-- getPlayerVehicle / be:getPlayerVehicle, vehicle:getVelocity / getVelocityXYZ.
-- Every call is guarded; a missing API becomes a failed check, never an error.

local M = {}

M.dependencies = { "pog_spike_ui_logic" }

-- Tuning -------------------------------------------------------------------

local DURATION_S = 45           -- default run length
local MIN_DURATION_S = 10
local MAX_DURATION_S = 50       -- stays under spikeInfo.timeout with margin
local PACKET_HZ = 10
local PACKET_INTERVAL_S = 1 / PACKET_HZ
local PROGRESS_INTERVAL_S = 5   -- console progress line
local MIN_SEND_RATIO = 0.9      -- packets actually sent vs. expected
local MIN_ANSWER_RATIO = 0.9    -- packets an open app answered
local MAX_RTT_P95_MS = 200      -- above this a live HUD meter would feel laggy
local MAX_TICK_MEAN_MS = 1.0    -- GE cost of building and sending one packet

-- Hook names the apps listen for. Keep in sync with app.vue and app.js.
M.PACKET_HOOK = "PogSpikeUiPacket"
M.COMMAND_ACK_HOOK = "PogSpikeUiCommandAck"

M.spikeInfo = {
  description = "Can a Vue (or Angular) HUD app receive GE data at 10 Hz and call Lua back?",
  timeout = 60,
}

local LOG_TAG = "pog.spike.ui"

local active = nil -- state of the running spike; nil when idle

-- Engine access ------------------------------------------------------------
-- Kept in one table so tests can replace it. Each function is guarded by its
-- caller or tolerates the global being absent.

local function probe()
  return rawget(_G, "pog_core_probe")
end

M.engine = {
  -- Wall-clock seconds for round-trip timing. os.clock() is wall time on
  -- Windows (MSVC CRT) but CPU time on Linux; ctx.elapsed() is recorded as a
  -- frame-granular cross-check in case it misbehaves.
  clock = function()
    return os.clock()
  end,
  -- Resolve guihooks.trigger. Returns the function or nil.
  resolveTrigger = function()
    local p = probe()
    local fn = p and p.resolve("guihooks.trigger") or nil
    if type(fn) == "function" then
      return fn
    end
    return nil
  end,
  -- Player vehicle object, trying the cached global helper first.
  -- Returns vehicle, source name; or nil, reason.
  playerVehicle = function()
    local getter = rawget(_G, "getPlayerVehicle")
    if type(getter) == "function" then
      local ok, veh = pcall(getter, 0)
      if ok and veh then
        return veh, "getPlayerVehicle(0)"
      end
    end
    local p = probe()
    if p then
      local result = p.callMethod("be", "getPlayerVehicle", 0)
      if result.ok and result.value then
        return result.value, "be:getPlayerVehicle(0)"
      end
    end
    return nil, "no player vehicle (getPlayerVehicle and be:getPlayerVehicle gave nothing)"
  end,
  -- Velocity of a vehicle object as x, y, z numbers.
  -- Returns x, y, z, method name; or nil, reason.
  velocity = function(veh)
    local okV, vel = pcall(function()
      return veh:getVelocity()
    end)
    if okV and vel ~= nil then
      local okXyz, x, y, z = pcall(function()
        return vel.x, vel.y, vel.z
      end)
      if okXyz and type(x) == "number" then
        return x, y, z, "getVelocity"
      end
    end
    local okXYZ, x, y, z = pcall(function()
      return veh:getVelocityXYZ()
    end)
    if okXYZ and type(x) == "number" then
      return x, y, z, "getVelocityXYZ"
    end
    return nil, "neither vehicle:getVelocity() nor vehicle:getVelocityXYZ() returned numbers"
  end,
  -- Console line, so Greyson sees progress while the run lasts.
  log = function(level, message)
    if type(log) == "function" then
      log(level, LOG_TAG, message)
    else
      print(string.format("[%s] %s %s", level, LOG_TAG, message))
    end
  end,
}

-- Helpers ------------------------------------------------------------------

local function resolveLogic()
  local logic = rawget(_G, "pog_spike_ui_logic")
  if logic == nil and type(extensions) == "table" and type(extensions.load) == "function" then
    pcall(extensions.load, "pog_spike_ui_logic")
    logic = rawget(_G, "pog_spike_ui_logic")
  end
  return logic
end

local function clampDuration(value)
  local d = tonumber(value) or DURATION_S
  return math.max(MIN_DURATION_S, math.min(MAX_DURATION_S, d))
end

-- Send one hook. Returns true on success; counts and remembers failures.
local function send(state, hook, data)
  local ok, err = pcall(state.trigger, hook, data)
  if not ok then
    state.sendErrors = state.sendErrors + 1
    state.firstSendError = state.firstSendError or tostring(err)
  end
  return ok
end

-- Read the player's speed in m/s, recording which APIs worked.
local function readSpeed(state)
  local veh, source = M.engine.playerVehicle()
  if not veh then
    state.vehicleMisses = state.vehicleMisses + 1
    state.lastVehicleError = source
    return nil
  end
  state.vehicleSource = source
  local x, y, z, method = M.engine.velocity(veh)
  if x == nil then
    state.velocityMisses = state.velocityMisses + 1
    state.lastVelocityError = y
    return nil
  end
  state.velocityMethod = method
  state.speedReads = state.speedReads + 1
  local mps = state.logic.speedFromVelocity(x, y, z)
  if mps > state.maxSpeedMps then
    state.maxSpeedMps = mps
  end
  return mps
end

local function sendPacket(state, ctx, finalState)
  local logic = state.logic
  local tickStart = M.engine.clock()
  state.seq = state.seq + 1
  local packet = logic.buildPacket({
    seq = state.seq,
    t = ctx.elapsed(),
    remaining = state.duration - ctx.elapsed(),
    speedMps = readSpeed(state),
    state = finalState or "running",
    pingsReceived = state.tracker.pings,
    lastRttMs = state.tracker.lastRttMs,
  })
  -- Mark as sent just before the trigger so the round trip includes queueing.
  state.tracker:markSent(state.seq, M.engine.clock())
  state.frameTracker:markSent(state.seq, ctx.elapsed())
  state.lastPacket = packet
  if send(state, M.PACKET_HOOK, packet) then
    state.packetsOk = state.packetsOk + 1
  end
  state.tickCosts[#state.tickCosts + 1] = (M.engine.clock() - tickStart) * 1000
end

local function progressLine(state, ctx)
  local kinds = state.logic.APP_KIND
  local t = state.tracker
  M.engine.log("I", string.format(
    "ui spike %.0f/%.0f s: %d packets sent, pings vue=%d (fallback path %d) angular=%d, last RTT %s; polls %d",
    ctx.elapsed(), state.duration, state.packetsOk,
    t:pingsFor(kinds.vueBridge), t:pingsFor(kinds.vueWindow), t:pingsFor(kinds.angular),
    t.lastRttMs and string.format("%.0f ms", t.lastRttMs) or "n/a", state.polls.polls))
end

local function appVerdict(vue, angular)
  if vue and angular then
    return "both"
  elseif vue then
    return "vue"
  elseif angular then
    return "angular"
  end
  return "none"
end

-- Record findings and checks at the end of the run (called from onFinish).
local function report(state, ctx)
  local logic = state.logic
  local kinds = logic.APP_KIND
  local tracker = state.tracker
  local lastSeq = state.seq

  ctx.record("durationTarget", state.duration)
  ctx.record("packetsSent", state.packetsOk)
  ctx.record("sendErrors", state.sendErrors)
  ctx.record("firstSendError", state.firstSendError)
  ctx.record("vehicleSource", state.vehicleSource)
  ctx.record("velocityMethod", state.velocityMethod)
  ctx.record("speedReads", state.speedReads)
  ctx.record("maxSpeedKmh", logic.round(logic.mpsToKmh(state.maxSpeedMps), 1))
  ctx.record("roundTrips", tracker:report())
  ctx.record("roundTripsFrameClock", logic.summarize(state.frameTracker.rtts))
  ctx.record("appPingCounters", state.appPingCounter)
  ctx.record("commands", state.commands)
  ctx.record("tickCostMs", logic.summarize(state.tickCosts))
  local pollReport = state.polls:report()
  ctx.record("polls", pollReport)

  ctx.check("player vehicle speed readable", state.speedReads > 0,
    state.speedReads > 0
      and string.format("%d reads via %s + %s", state.speedReads, tostring(state.vehicleSource),
        tostring(state.velocityMethod))
      or (state.lastVelocityError or state.lastVehicleError or "never read"))

  -- Expected count uses the time actually run, so an abort is judged fairly.
  -- The first packet goes out at t = 0, hence the + 1.
  local expected = math.floor(math.min(ctx.elapsed(), state.duration) * PACKET_HZ) + 1
  ctx.check("packets sent at 10 Hz", state.packetsOk >= expected * MIN_SEND_RATIO,
    string.format("%d sent, %d expected, %d trigger errors", state.packetsOk, expected, state.sendErrors))

  local vuePings = tracker:pingsFor(kinds.vueBridge) + tracker:pingsFor(kinds.vueWindow)
  local vuePath = tracker:pingsFor(kinds.vueBridge) > 0 and "useBridge().api.engineLua"
    or (tracker:pingsFor(kinds.vueWindow) > 0 and "window.bngApi.engineLua" or nil)
  local vuePolls = state.polls:pollsFor(kinds.vueBridge) + state.polls:pollsFor(kinds.vueWindow)
  ctx.check("Vue app round trip", vuePings > 0,
    vuePings > 0 and string.format("%d pings via %s", vuePings, vuePath)
      or (vuePolls > 0 and string.format("no pings, but %d polls arrived: the app runs and can call Lua, "
        .. "yet the pushed hook events never reached it", vuePolls))
      or "no pings or polls from the Vue app (not on the HUD, not compiled, or its Lua calls failed)")
  local angularPings = tracker:pingsFor(kinds.angular)
  local angularPolls = state.polls:pollsFor(kinds.angular)
  ctx.check("Angular app round trip", angularPings > 0,
    angularPings > 0 and string.format("%d pings", angularPings)
      or (angularPolls > 0 and string.format("no pings, but %d polls arrived: the app runs and can call Lua, "
        .. "yet the pushed hook events never reached it", angularPolls))
      or "no pings or polls from the Angular app (not on the HUD, or Angular apps no longer load)")
  ctx.record("workingApps", appVerdict(vuePings > 0, angularPings > 0))
  -- The pull path works for an app once it reports a round trip, which it can
  -- only measure after its engineLua callback received Lua's return value.
  local vueReplies = state.polls:repliesFor(kinds.vueBridge) + state.polls:repliesFor(kinds.vueWindow)
  local angularReplies = state.polls:repliesFor(kinds.angular)
  ctx.record("workingAppsPollPath", appVerdict(vueReplies > 0, angularReplies > 0))
  local replyParts = {}
  for name, entry in pairs(pollReport.byApp) do
    if entry.rttMs.count > 0 then
      replyParts[#replyParts + 1] = string.format("%s: %d replies, p50 %.1f ms, p95 %.1f ms",
        name, entry.rttMs.count, entry.rttMs.p50, entry.rttMs.p95)
    end
  end
  table.sort(replyParts)
  ctx.check("Lua return values reach an app (engineLua callback)", #replyParts > 0,
    #replyParts > 0 and table.concat(replyParts, "; ")
      or string.format("%d polls arrived but no app reported a reply", pollReport.polls))

  local rtt = tracker:report().rttMs
  ctx.check(string.format("round-trip p95 under %d ms", MAX_RTT_P95_MS),
    rtt.count > 0 and rtt.p95 <= MAX_RTT_P95_MS,
    rtt.count > 0 and string.format("p50 %.1f ms, p95 %.1f ms, max %.1f ms over %d trips",
      rtt.p50, rtt.p95, rtt.max, rtt.count) or "no round trips measured")

  local bestRatio, bestKind = nil, nil
  for _, code in pairs(kinds) do
    local ratio = tracker:answerRatio(code, lastSeq)
    if ratio and (bestRatio == nil or ratio > bestRatio) then
      bestRatio, bestKind = ratio, code
    end
  end
  ctx.record("answerRatio", bestRatio and logic.round(bestRatio, 3))
  ctx.check("an open app answered at least 90% of packets", bestRatio ~= nil and bestRatio >= MIN_ANSWER_RATIO,
    bestRatio and string.format("%.1f%% (%s)", bestRatio * 100, logic.kindName(bestKind)) or "no app answered")

  local cost = logic.summarize(state.tickCosts)
  ctx.check(string.format("packet tick costs under %.1f ms on average", MAX_TICK_MEAN_MS),
    cost.count > 0 and cost.mean <= MAX_TICK_MEAN_MS,
    cost.count > 0 and string.format("mean %.3f ms, max %.3f ms", cost.mean, cost.max) or "no ticks")
end

-- Spike entry --------------------------------------------------------------

-- Run the spike. ctx.params.duration (seconds, 10..50) overrides the default 45.
function M.runSpike(ctx)
  local logic = resolveLogic()
  if not ctx.check("helper pog_spike_ui_logic loaded", logic ~= nil) then
    ctx.finish("error")
    return
  end

  local trigger = M.engine.resolveTrigger()
  ctx.record("apis", probe() and probe().describeAll({
    "guihooks.trigger", "guihooks.triggerRawJS", "getPlayerVehicle", "be", "extensions.ui_apps",
  }) or "pog_core_probe missing")
  if not ctx.check("guihooks.trigger available", trigger ~= nil,
      trigger and nil or "guihooks.trigger is missing; nothing can reach the UI") then
    ctx.finish("done")
    return
  end

  local state = {
    logic = logic,
    trigger = trigger,
    duration = clampDuration(ctx.params.duration),
    seq = 0,
    packetsOk = 0,
    sendErrors = 0,
    firstSendError = nil,
    tracker = logic.newTracker(),
    frameTracker = logic.newTracker(),
    tickCosts = {},
    polls = logic.newPollStats(),
    lastPacket = nil,    -- latest packet sent, returned to polling apps
    speedReads = 0,
    maxSpeedMps = 0,
    vehicleMisses = 0,
    velocityMisses = 0,
    appPingCounter = {}, -- kind name -> highest ping number the app reported
    commands = {},       -- kind name -> button presses received
    ctx = ctx,
  }
  active = state

  -- Report on any ending (done, timeout, abort), then tell the apps the run is
  -- over so they stop showing stale "live" data.
  ctx.onFinish(function()
    if active ~= state then
      return
    end
    active = nil
    local ok, err = pcall(report, state, ctx)
    if not ok then
      ctx.check("report", false, tostring(err))
    end
    sendPacket(state, ctx, "finished")
  end)

  M.engine.log("I", string.format(
    "ui spike: sending %d Hz packets for %.0f s. Watch the POG Dragy Probe apps on the HUD.",
    PACKET_HZ, state.duration))

  sendPacket(state, ctx)
  ctx.every(PACKET_INTERVAL_S, function()
    sendPacket(state, ctx)
  end)
  ctx.every(PROGRESS_INTERVAL_S, function()
    progressLine(state, ctx)
  end)
  ctx.after(state.duration, function()
    ctx.finish("done")
  end)
end

-- Callbacks from the HUD apps --------------------------------------------------
-- The apps build these calls from numbers only, e.g.
--   if pog_spike_ui then pog_spike_ui.onAppPing(1, 17, 230) end
-- They are no-ops when no run is active, and never raise into the UI.

-- An app received packet `echoSeq` and answers it.
--   kind : APP_KIND code; n : the app's own ping counter; echoSeq : packet seq
function M.onAppPing(kind, n, echoSeq)
  local state = active
  if not state then
    return
  end
  local ok, err = pcall(function()
    kind, n, echoSeq = tonumber(kind), tonumber(n), tonumber(echoSeq)
    if kind == nil or echoSeq == nil then
      return
    end
    state.tracker:onPing(kind, echoSeq, M.engine.clock())
    state.frameTracker:onPing(kind, echoSeq, state.ctx.elapsed())
    local name = state.logic.kindName(kind)
    if n and n > (state.appPingCounter[name] or 0) then
      state.appPingCounter[name] = n
    end
  end)
  if not ok then
    state.ctx.warn("onAppPing: " .. tostring(err))
  end
end

-- The user pressed the app's test button.
--   kind : APP_KIND code; n : the app's own press counter
function M.onAppCommand(kind, n)
  local state = active
  if not state then
    return
  end
  local ok, err = pcall(function()
    kind = tonumber(kind)
    local name = state.logic.kindName(kind)
    local count = (state.commands[name] or 0) + 1
    state.commands[name] = count
    state.ctx.log(string.format("command from %s app (press %s)", name, tostring(n)))
    M.engine.log("I", string.format("ui spike: button press received from the %s app", name))
    send(state, M.COMMAND_ACK_HOOK, { kind = kind, count = count, t = state.logic.round(state.ctx.elapsed(), 2) })
  end)
  if not ok then
    state.ctx.warn("onAppCommand: " .. tostring(err))
  end
end

-- An app polls for the latest packet (the pull path). Called as the expression
--   pog_spike_ui and pog_spike_ui.pollState(1, 12, 23.5)
-- through engineLua(code, callback); the return value goes to the callback.
--   kind : APP_KIND code; n : the app's own poll counter;
--   lastRttMs : the app's measured round trip of its previous poll, or -1
-- Returns the latest packet, or { state = "idle" } when no run is active.
function M.pollState(kind, n, lastRttMs)
  local state = active
  if not state then
    return { state = "idle" }
  end
  local ok, err = pcall(function()
    kind = tonumber(kind)
    if kind ~= nil then
      state.polls:onPoll(kind, n, lastRttMs)
    end
  end)
  if not ok then
    state.ctx.warn("pollState: " .. tostring(err))
  end
  return state.lastPacket or { v = state.logic.PACKET_VERSION, state = "running", seq = 0 }
end

-- True while a run is active (used by tests and handy in the console).
function M.isRunning()
  return active ~= nil
end

return M
