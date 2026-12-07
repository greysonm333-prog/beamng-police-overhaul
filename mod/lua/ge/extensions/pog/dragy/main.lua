-- pog_dragy_main: Dragy-style performance meter for the car the player drives.
--
-- Every frame it reads the player car (pog_adapter.pose), keeps a running horizontal
-- distance and feeds pog_dragy_meter, which detects and times the runs. When a run
-- finishes the timeslip is stored per car setup (pog_dragy_store) and pushed to the
-- PogDragy app. UI events (all through pog_adapter.uiTrigger):
--   PogDragyLive     ~15 Hz: { off?, unit, speed, speedUnit, speedAlt, elapsed, stateLabel, state, split?, ... }
--   PogDragyTimeslip when a run ends: { setup, unit, kind, rows = {...}, bests, popupSeconds, ... }
--   PogDragyBests    on requestState()/clearHistory(): { setup, unit, runs, rows = {...} }
-- Event emitted: "dragy.runFinished" { setup = {key,name}, timeslip, newBests }.
-- Settings: dragy.enabled, dragy.rollout, dragy.primaryUnit, dragy.slopeLimitPct, dragy.popupSeconds.
-- docs/dragy.md describes the measurements and payloads.

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_dragy_meter", "pog_dragy_store" }

M.SETTINGS = {
  ["dragy.enabled"] = { type = "boolean", default = true, description = "Show the Dragy performance meter." },
  ["dragy.rollout"] = { type = "boolean", default = false,
    description = "Subtract the first foot of travel from standing results (drag-strip convention)." },
  ["dragy.primaryUnit"] = { type = "enum", values = { "mph", "kmh" }, default = "mph",
    description = "Unit shown large in the meter and first in the timeslip." },
  ["dragy.slopeLimitPct"] = { type = "number", default = 1.0, min = 0, max = 20,
    description = "Results over a slope steeper than this (percent grade) are flagged and cannot set a best." },
  ["dragy.popupSeconds"] = { type = "number", default = 12, min = 2, max = 120,
    description = "Seconds the timeslip popup stays up (click it to dismiss)." },
}

M.LIVE_EVENT = "PogDragyLive"
M.TIMESLIP_EVENT = "PogDragyTimeslip"
M.BESTS_EVENT = "PogDragyBests"
M.RUN_FINISHED_EVENT = "dragy.runFinished"

local SAMPLE_HZ = 240             -- scheduler runs it at most once per frame, i.e. every frame
-- Measured in game (first M1 run): 0.04 ms average per frame. Frames that also push to the UI
-- (15 Hz) took up to ~1-2 ms, so 1 ms is the warning line. The history file write (one 22 ms
-- frame) no longer happens inside sampling: it runs as its own task on the next frame.
local SAMPLE_BUDGET_MS = 1.0
local LIVE_PUSH_HZ = 15
local OWNER = "dragy"

local state = {
  ctx = nil, meter = nil, history = nil, active = false,
  vehId = nil, identity = nil, dist = 0, lastPos = nil, lastLivePushT = -1,
  skipped = 0, samples = 0, runs = 0, lastSlip = nil, lastRecord = nil, saveError = nil, historyWarning = nil,
}

local function adapter() return rawget(_G, "pog_adapter") end
local function meterMod() return rawget(_G, "pog_dragy_meter") end
local function storeMod() return rawget(_G, "pog_dragy_store") end

local function unit()
  return meterMod().normalUnit(state.ctx and state.ctx.config.get("dragy.primaryUnit") or "mph")
end

local function push(name, data)
  adapter().uiTrigger(name, data)
end

-- Identity of the car setup being driven (cached; refreshed when a run ends).
local function refreshIdentity()
  local setup = adapter().vehicleSetup(state.vehId)
  state.identity = storeMod().identify(setup)
  return state.identity
end

local function measurementOrder()
  return meterMod().MEASUREMENTS
end

-- Rows of stored bests for a setup key, in measurement order.
local function bestRows(key)
  local meter, store = meterMod(), storeMod()
  local rows, u = {}, unit()
  for _, def in ipairs(measurementOrder()) do
    for _, rollout in ipairs(def.standing and { false, true } or { false }) do
      local best = store.bests(state.history, key)[store.bestKey({ id = def.id, standing = def.standing }, rollout)]
      if best then
        local shaped = { id = def.id, label = def.label, timeS = best.timeS, distM = best.distM,
          trapMps = best.trapMps, gradePct = best.gradePct, rankBy = best.rankBy or def.rankBy,
          decimals = def.decimals, valid = true }
        local row = meter.displayRow(shaped, u, best, false)
        row.rollout = rollout
        rows[#rows + 1] = row
      end
    end
  end
  return rows
end

local function setupInfo()
  local id = state.identity
  return id and { key = id.key, name = id.name } or nil
end

-- Push the stored bests of the current setup (PogDragyBests).
local function pushBests()
  if not state.history or not state.identity then
    push(M.BESTS_EVENT, { unit = unit(), rows = {}, runs = 0 })
    return
  end
  local key = state.identity.key
  push(M.BESTS_EVENT, { setup = setupInfo(), unit = unit(), runs = storeMod().runCount(state.history, key),
    rows = bestRows(key) })
end

local function liveIdle()
  local live = { state = "idle", speedMps = 0, elapsedS = 0 }
  return live
end

local function pushLive(live)
  local payload = meterMod().displayLive(live or liveIdle(), unit())
  payload.state = live and live.state or "idle"
  payload.unit = unit()
  payload.setup = setupInfo()
  push(M.LIVE_EVENT, payload)
end

local SAVE_OWNER = "dragy.save"   -- not OWNER: turning Dragy off must not drop a pending save

local function persist()
  state.savePending = false
  local ok, err = storeMod().save(state.history, adapter().writeJson)
  state.saveError = (not ok) and err or nil
  if not ok then
    state.ctx.log.warn("dragy", "could not save the run history: %s", tostring(err))
  end
end

-- Build, store and push the timeslip of a finished run.
local function finishRun(slip)
  local store, meter, u = storeMod(), meterMod(), unit()
  refreshIdentity()
  local rec = store.record(state.history, state.identity, slip, os.time())
  state.savePending = true
  state.ctx.scheduler.nextFrame(persist, { name = "dragy.save", owner = SAVE_OWNER })
  local rows = {}
  for _, r in ipairs(slip.results or {}) do
    local best = store.bestFor(state.history, state.identity.key, r, slip.rollout)
    rows[#rows + 1] = meter.displayRow(r, u, best, rec.newBests[r.id] == true)
  end
  local payload = {
    setup = setupInfo(), unit = u, kind = slip.kind, endReason = slip.endReason, rollout = slip.rollout == true,
    rolloutNote = slip.rollout and "1 ft rollout subtracted" or nil, slopeLimitPct = slip.slopeLimitPct,
    peak = meter.formatSpeed(slip.peakMps, u), peakAlt = meter.formatSpeed(slip.peakMps, meter.otherUnit(u)),
    duration = meter.formatTime(slip.durationS, 1), rows = rows, hasPb = next(rec.newBests) ~= nil,
    popupSeconds = state.ctx.config.get("dragy.popupSeconds"), runs = store.runCount(state.history, state.identity.key),
  }
  state.runs, state.lastSlip, state.lastRecord = state.runs + 1, payload, rec
  push(M.TIMESLIP_EVENT, payload)
  pushBests()
  state.ctx.events.emit(M.RUN_FINISHED_EVENT, { setup = setupInfo(), timeslip = slip, newBests = rec.newBests })
end

local function switchVehicle(id)
  state.meter:reset("vehicle changed")
  state.vehId, state.dist, state.lastPos = id, 0, nil
  if id then
    refreshIdentity()
  else
    state.identity = nil
  end
  pushBests()
  pushLive(nil)
end

-- One frame of sampling (scheduled task).
function M.sample()
  local a = adapter()
  local id = a.playerVehicleId()
  if id ~= state.vehId then
    switchVehicle(id)
  end
  if not id then
    return
  end
  local pose = a.pose(id)
  if not pose or pose.valid == false or not pose.pos or not pose.vel then
    state.skipped = state.skipped + 1
    return
  end
  if state.lastPos then
    local dx, dy = pose.pos.x - state.lastPos.x, pose.pos.y - state.lastPos.y
    state.dist = state.dist + math.sqrt(dx * dx + dy * dy)
  end
  state.lastPos = pose.pos
  local t = state.ctx.scheduler.time()
  local speed = math.sqrt(pose.vel.x * pose.vel.x + pose.vel.y * pose.vel.y)
  state.samples = state.samples + 1
  local out = state.meter:update({ t = t, speed = speed, dist = state.dist, z = pose.pos.z })
  for _, slip in ipairs(out.finished or {}) do
    finishRun(slip)
  end
  if t - state.lastLivePushT >= 1 / LIVE_PUSH_HZ then
    state.lastLivePushT = t
    pushLive(state.meter:live())
  end
end

local function meterOptions()
  local c = state.ctx.config
  return { rollout = c.get("dragy.rollout"), slopeLimitPct = c.get("dragy.slopeLimitPct") }
end

local function applyEnabled()
  local ctx = state.ctx
  if not ctx then
    return
  end
  local want = ctx.config.get("dragy.enabled") == true
  if want == state.active then
    return
  end
  state.active = want
  ctx.scheduler.cancelOwner(OWNER)
  if want then
    state.lastLivePushT = -1
    ctx.scheduler.every("dragy.sample", SAMPLE_HZ, M.sample, { owner = OWNER, budgetMs = SAMPLE_BUDGET_MS })
  else
    state.meter:reset("disabled")
    state.vehId, state.lastPos, state.dist = nil, nil, 0
    push(M.LIVE_EVENT, { off = true })
  end
end

local function onConfigChanged(change)
  local key = change.key
  if key == "dragy.enabled" then
    applyEnabled()
  elseif key == "dragy.rollout" or key == "dragy.slopeLimitPct" then
    state.meter:setOptions(meterOptions())
  elseif key == "dragy.primaryUnit" then
    pushBests()
    if state.active then
      pushLive(state.meter:live())
    end
  end
end

-- Ask for the current state: pushes live, bests (and the last timeslip). Safe while the mod is off.
function M.requestState()
  if not state.ctx then
    push(M.LIVE_EVENT, { off = true })
    return { running = false }
  end
  local id = adapter().playerVehicleId()
  if id ~= state.vehId then
    switchVehicle(id) -- also pushes live and bests
  end
  if state.active then
    pushLive(state.meter:live())
  else
    push(M.LIVE_EVENT, { off = true })
  end
  pushBests()
  return M.pogStatus()
end

-- Forget the history of a setup (default: the car being driven; "*" = everything).
-- Returns true if something was removed.
function M.clearHistory(setupKey)
  if not state.ctx or not state.history then
    return false, "dragy is not running"
  end
  local key = setupKey or (state.identity and state.identity.key)
  if not key then
    return false, "no car setup"
  end
  local removed = storeMod().clear(state.history, key)
  if removed then
    persist()
  end
  pushBests()
  return removed
end

function M.pogStart(ctx)
  state.ctx, state.active = ctx, false
  state.meter = meterMod().new()
  state.meter:setOptions(meterOptions())
  state.history, state.historyWarning = storeMod().load(adapter().readJson)
  if state.historyWarning then
    ctx.log.warn("dragy", "%s", tostring(state.historyWarning))
  end
  state.vehId, state.identity, state.dist, state.lastPos = nil, nil, 0, nil
  ctx.events.on("config.changed", onConfigChanged, OWNER)
  applyEnabled()
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  if state.meter then
    state.meter:reset("level ended")
  end
  state.vehId, state.identity, state.lastPos, state.dist = nil, nil, nil, 0
end

function M.pogStop(ctx)
  ctx = ctx or state.ctx
  if ctx then
    ctx.scheduler.cancelOwner(OWNER)
    ctx.scheduler.cancelOwner(SAVE_OWNER)
    ctx.events.offOwner(OWNER)
  end
  if state.savePending and state.ctx then
    persist()
  end
  if state.ctx then
    push(M.LIVE_EVENT, { off = true })
  end
  state.ctx, state.active, state.meter, state.history = nil, false, nil, nil
  state.vehId, state.identity, state.lastPos, state.dist = nil, nil, nil, 0
end

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then
    config.defineAll(M.SETTINGS)
  end
end

function M.pogStatus()
  return {
    active = state.active, vehicleId = state.vehId, setup = setupInfo(), samples = state.samples,
    skipped = state.skipped, runs = state.runs, meter = state.meter and state.meter:stats() or nil,
    saveError = state.saveError, historyWarning = state.historyWarning,
  }
end

return M
