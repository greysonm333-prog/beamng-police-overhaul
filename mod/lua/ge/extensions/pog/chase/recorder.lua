-- pog_chase_recorder: the chase recorder (glue). Greyson 2026-12-11: "save each chase (positions, roles, inputs) to
-- a file you can replay in our simulator. Every bug you hit becomes a test, and it is the data a learned driving
-- model would need later."
--
-- While the police are on the player (traffic stop, pursuit, lost, search) it samples RECORD_HZ times a second:
-- the player's car (pose, throttle, brake, steering, gear), every police car (pose, our driver's outputs, role,
-- driver mode, tactic, light bar) and the chase (state, wanted level, seen, picture), plus the chase's events
-- (state changes, radio, gunfire, 911 calls, marks, the outcome). When the chase is over it writes one tape
-- (format: pog_lib/chase_tape) with the roads around it to settings/pog/chase/tapes/chase_NN.json, the oldest
-- slot overwritten once chase.tapeKeep are kept; index.json lists them. tests/support/chase_replay.lua plays a
-- tape back through the chase code on the fake engine (docs/chase.md "Chase recorder").
--
--   pog_chase_recorder.saveNow()   -- write what is recorded so far (POG Control > Tools "Save chase tape")
--   pog_chase_recorder.status()
--
-- State: pog_chase_ctx.state (read only). Started and stopped by pog_chase_main.

local M = {}

local Tape = require("pog_lib/chase_tape")

M.DIR = "settings/pog/chase/tapes/"
M.INDEX_FILE = M.DIR .. "index.json"

M.SETTINGS = {
  ["chase.recordTapes"] = { type = "boolean", default = true,
    description = "Record every chase to settings/pog/chase/tapes/ (positions, roles, your inputs) so a run can be "
      .. "replayed in our simulator. Costs about 0.1 ms five times a second while you are wanted." },
  ["chase.tapeKeep"] = { type = "number", default = 20, min = 1, max = 100,
    description = "How many chase tapes are kept; the oldest is overwritten." },
}

local RECORD_HZ = 5
local RECORD_BUDGET_MS = 0.5
local QUIET_END_S = 3.0          -- s back on patrol before a tape without an outcome is closed
local MIN_TAPE_S = 5.0           -- s: shorter tapes are not written
local INPUT_FRESH_S = 1.0        -- s: older player inputs count as unknown (0)
local TELEMETRY_FRESH_S = 0.5    -- s: older driver telemetry counts as unknown (0)
local ROAD_EVERY = 5             -- every 5th frame of the player's path is used to pick the roads
local RECORDING = { stop = true, pursuit = true, lost = true, search = true }
local OWNER = "chase"

local state = {
  ctx = nil, tape = nil, quietSince = nil, inputs = nil, saved = 0, lastFile = nil, lastError = nil,
  index = nil,
}

local function g(name) return rawget(_G, name) end
local function C() return g("pog_chase_ctx") end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function K() return g("pog_chase_knowledge") end
local function H() return g("pog_chase_heat") end
local function pool() return g("pog_police_pool") end
local function drivers() return g("pog_police_drivers") end

local function cfg(key) return state.ctx.config.get(key) end
local function now() return state.ctx.scheduler.time() end

-- Settings this tape was made with (the ones that change how the police drive and decide).
local SETTING_KEYS = { "chase.raceDriver", "chase.pursuitAggression", "chase.pressMode", "chase.pitEnabled",
  "chase.pitNeedsBackup", "chase.boxEnabled", "chase.containEnabled", "chase.maxBackups", "chase.armedResponse",
  "chase.policeShoot", "chase.raceWallCheck", "chase.raceGroundCheck",
  "chase.rubberBand", "drivers.maxSpeed", "drivers.raceMaxSpeed" }

local function settingsNow()
  local out = {}
  for _, key in ipairs(SETTING_KEYS) do
    local ok, v = pcall(cfg, key)
    if ok then out[key] = v end
  end
  return out
end

local function newTape()
  local a = adapter()
  return Tape.new({ level = a.levelName and a.levelName() or nil, game = a.gameVersion and a.gameVersion() or nil,
    hz = RECORD_HZ, startedAt = os.date("%Y-%m-%d %H:%M:%S"), settings = settingsNow() })
end

-- Our driver's last outputs for a police car, when fresh: throttle, brake, steering (0 when unknown).
local function controls(vehId)
  if not drivers() then return 0, 0, 0 end
  local tel, at = drivers().telemetry(vehId)
  if not tel or not at or now() - at > TELEMETRY_FRESH_S then return 0, 0, 0 end
  return tonumber(tel.throttle) or 0, tonumber(tel.brake) or 0, tonumber(tel.steer) or 0
end

local function unitRow(s, u, callsign, lights, extraMode)
  local a = adapter()
  local p = a.exists(u.vehId) and a.pose(u.vehId)
  if not (p and p.valid) then return nil end
  local thr, brk, str = controls(u.vehId)
  local r = s.roles and s.roles[u.vehId]
  local slot = pool() and pool().slotOf and pool().slotOf(u.vehId)
  return { vehId = u.vehId, pos = p.pos, dir = p.dir, vel = p.vel, thr = thr, brk = brk, str = str,
    role = r and r.role or nil, mode = extraMode or (u.applied and u.applied.mode) or nil,
    tactic = u.lastTactic and u.lastTactic.mode or nil, callsign = callsign, lights = lights,
    car = slot and slot.model and (slot.model .. "/" .. tostring(slot.config)) or nil, tier = slot and slot.tier }
end

local function sample()
  local s = C().state
  local a = adapter()
  local pp = s.playerId and a.pose(s.playerId)
  if not (pp and pp.valid) then return end
  local t = now()
  local inp = state.inputs
  local fresh = inp and t - inp.t <= INPUT_FRESH_S
  local units = {}
  if s.unit then units[#units + 1] = unitRow(s, s.unit, s.brain.callsign, s.lastLights) end
  for _, b in ipairs(s.backups or {}) do
    units[#units + 1] = unitRow(s, b, b.callsign, b.lastLights, b.leaving and "leaving" or nil)
  end
  for _, w in ipairs(s.wrecks or {}) do
    units[#units + 1] = unitRow(s, w, w.callsign, 1, "wreck")
  end
  local est = s.track and K().estimate(s.track, t)
  Tape.frame(state.tape, t, {
    player = { pos = pp.pos, dir = pp.dir, vel = pp.vel, thr = fresh and inp.thr or 0, brk = fresh and inp.brk or 0,
      str = fresh and inp.str or 0, gear = fresh and inp.gear or 0 },
    units = units,
    chase = { state = s.brain and s.brain.state, level = s.heat and H().level(s.heat) or 0, seen = s.seen == true,
      picture = est and est.status or nil },
  })
  a.requestDriverInputs(s.playerId, "pog_chase_recorder.driverInputs")
end

-- Slot of the next tape (1..keep), from the index (oldest overwritten).
local function nextSlot(keep)
  local idx = state.index
  idx.count = (idx.count or 0) + 1
  return (idx.count - 1) % keep + 1
end

local function readIndex()
  local idx = adapter().readJson(M.INDEX_FILE)
  if type(idx) ~= "table" or type(idx.tapes) ~= "table" then idx = { version = 1, count = 0, tapes = {} } end
  state.index = idx
end

-- Write the tape now (road picked around its path). Returns the file, or nil and why.
local function write(tape, why)
  local s = C().state
  local frames = tape.frames
  local span = #frames > 1 and frames[#frames].t - frames[1].t or 0
  if span < MIN_TAPE_S then return nil, "too short" end
  local pts = {}
  for i = 1, #frames, ROAD_EVERY do pts[#pts + 1] = { x = frames[i].p[1], y = frames[i].p[2] } end
  local road = s.index and s.index.done and Tape.roadNear(s.index.list, pts, Tape.ROAD_RADIUS_M) or {}
  Tape.finish(tape, frames[#frames].t, tape.outcome, road)
  tape.meta.closedBy = why
  if not state.index then readIndex() end
  local keep = math.max(1, math.floor(cfg("chase.tapeKeep")))
  local slot = nextSlot(keep)
  local file = string.format("%schase_%02d.json", M.DIR, slot)
  local ok, err = adapter().writeJson(file, Tape.export(tape), true)
  if not ok then
    state.lastError = tostring(err)
    log().warn("chase", "chase tape not saved (%s): %s", file, tostring(err))
    return nil, err
  end
  local sum = Tape.summary(tape)
  local entry = { file = file, slot = slot, savedAt = os.date("%Y-%m-%d %H:%M:%S"), level = tape.meta.level,
    durationS = sum.durationS, units = sum.units, outcome = sum.outcome, frames = sum.frames }
  local list = {}
  for _, e in ipairs(state.index.tapes) do
    if e.slot ~= slot then list[#list + 1] = e end
  end
  list[#list + 1] = entry
  state.index.tapes = list
  adapter().writeJson(M.INDEX_FILE, state.index)
  state.saved, state.lastFile = state.saved + 1, file
  log().info("chase", "chase tape saved: %s (%.0f s, %d frames, %d police cars, %d road nodes, %s)", file,
    sum.durationS, sum.frames, sum.units, #road, tostring(sum.outcome or why))
  return file
end

local function close(why)
  local tape = state.tape
  state.tape, state.quietSince = nil, nil
  if not tape then return nil, "not recording" end
  return write(tape, why)
end

local function tick()
  local s = C().state
  if not (s and s.ctx and s.levelReady and s.brain) then return end
  local recording = cfg("chase.enabled") and cfg("chase.recordTapes")
  local bstate = s.brain.state
  if not state.tape then
    if recording and RECORDING[bstate] then state.tape = newTape() else return end
  end
  if not recording then
    close("recording switched off")
    return
  end
  if RECORDING[bstate] then
    state.quietSince = nil
  else
    state.quietSince = state.quietSince or now()
    if state.tape.outcome or now() - state.quietSince >= QUIET_END_S then
      close(state.tape.outcome and "outcome" or "back on patrol")
      return
    end
  end
  sample()
end

local function onEvent(kind, describe)
  return function(p)
    if not state.tape then return end
    Tape.event(state.tape, now(), kind, describe(p or {}))
  end
end

--- The player's car answers adapter.requestDriverInputs (called in GE by the game).
function M.driverInputs(id, thr, brk, str, gear)
  local s = C() and C().state
  if not state.ctx or not s or id ~= s.playerId then return end
  state.inputs = { t = now(), thr = tonumber(thr) or 0, brk = tonumber(brk) or 0, str = tonumber(str) or 0,
    gear = tonumber(gear) or 0 }
end

--- A moment Greyson marked (POG dev: mark this moment) goes into the tape too.
function M.mark(n, note)
  if not state.tape or not state.ctx then return false end
  return Tape.event(state.tape, now(), "mark", string.format("MARK %s%s", tostring(n), note and (" " .. note) or ""))
end

--- Write the chase recorded so far (it keeps recording into a new tape). Returns the file, or nil and why.
function M.saveNow()
  if not state.ctx then return nil, "chase not running" end
  local tape = state.tape
  if not tape then return nil, "no chase is being recorded" end
  state.tape = newTape()
  return write(tape, "saved by hand")
end

function M.status()
  return { recording = state.tape ~= nil, frames = state.tape and #state.tape.frames or 0, saved = state.saved,
    lastFile = state.lastFile, lastError = state.lastError }
end

function M.onExtensionLoaded()
  local config = g("pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

--- pog_chase_main.pogStart: settings, the sample task and the event listeners (owner "chase", which main cancels).
function M.start(ctx)
  state.ctx = ctx
  if not ctx.config.isDefined("chase.recordTapes") then ctx.config.defineAll(M.SETTINGS) end
  state.tape, state.quietSince, state.inputs, state.index = nil, nil, nil, nil
  ctx.scheduler.every("chase.record", RECORD_HZ, tick, { owner = OWNER, budgetMs = RECORD_BUDGET_MS })
  ctx.events.on("chase.stateChanged", onEvent("state", function(p)
    return string.format("%s: %s -> %s (%s)", tostring(p.callsign), tostring(p.from), tostring(p.to), tostring(p.why))
  end), OWNER)
  ctx.events.on("chase.radio", onEvent("radio", function(p)
    return string.format("%s: %s", tostring(p.speaker), tostring(p.text))
  end), OWNER)
  ctx.events.on("chase.gunfire", onEvent("gunfire", function(p)
    return string.format("%s (level %s)", tostring(p.what), tostring(p.level))
  end), OWNER)
  ctx.events.on("chase.witnessCall", onEvent("witness", function(p)
    return p.described and "described" or "vague"
  end), OWNER)
  ctx.events.on("chase.outcome", function(card)
    if not state.tape then return end
    state.tape.outcome = card
    Tape.event(state.tape, now(), "outcome", string.format("%s (%s)", tostring(card.kind), tostring(card.reason)))
  end, OWNER)
end

--- The level is going away: keep what was recorded.
function M.levelEnd()
  if state.ctx and state.tape then close("level ended") end
end

--- pog_chase_main.pogStop (its owner cancels the task and listeners).
function M.stop()
  M.levelEnd()
  state.ctx = nil
end

return M
