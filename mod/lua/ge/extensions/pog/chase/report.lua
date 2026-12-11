-- pog_chase_report: what the chase shows (glue). The 2 Hz HUD state (PogChase), the POG Cops test app push
-- (PogCops) and the pogStatus table that pog_chase_main returns.
-- State: pog_chase_ctx.state (pog_chase_main's). Split out of pog_chase_main 2026-12-11, behaviour unchanged.

local M = {}

local function g(name) return rawget(_G, name) end
local function C() return g("pog_chase_ctx") end
local function adapter() return g("pog_adapter") end
local function K() return g("pog_chase_knowledge") end
local function H() return g("pog_chase_heat") end
local function T() return g("pog_chase_tactics") end
local function S() return g("pog_chase_squad") end
local function Cmd() return g("pog_chase_command") end
local function Prof() return g("pog_chase_profile") end
local function G() return g("pog_chase_gunfire") end
local function Gf() return g("pog_chase_gunfight") end
local function W() return g("pog_chase_witness") end
local function Rc() return g("pog_chase_racing") end
local function pool() return g("pog_police_pool") end

local function cfg(key) return C().cfg(key) end
local function now() return C().now() end
local function dist2d(...) return C().dist2d(...) end
local function callsignOf(...) return C().callsignOf(...) end

function M.uiState()
  local state = C().state
  local b = state.brain
  local est = state.track and K().estimate(state.track, now()) or { status = "none" }
  return {
    enabled = cfg("chase.enabled"), state = b and b.state or "off", callsign = b and b.callsign,
    level = state.heat and H().level(state.heat) or 0, points = state.heat and state.heat.points or 0,
    risk = state.heat and math.floor(state.heat.risk * 100 + 0.5) / 100 or 0, seen = state.seen,
    picture = est.status, unit = state.unit ~= nil, backups = #state.backups,
    box = state.boxState, armed = state.heat and state.heat.violent == true or false,
    force = state.force and state.force.name or "holstered",
  }
end

function M.pushUi()
  local s = M.uiState()
  adapter().uiTrigger(g("pog_chase_main").STATE_EVENT, s)
end

local TEST_UI_EVENT = "PogCops"
local MPS_TO_MPH = 2.23694

--- Test (POG Cops app): push the chase and every police car to the app as the "PogCops" event.
function M.testUi()
  local state = C().state
  local data = { running = state.ctx ~= nil and state.levelReady == true, units = {} }
  if state.ctx and state.heat then
    local pp = state.playerId and adapter().pose(state.playerId)
    data.state = state.brain and state.brain.state or "patrol"
    data.level = H().level(state.heat)
    data.solo, data.held = state.solo == true, state.held == true
    data.spawnError = state.lastSpawnError -- why the last "behind me" car could not be placed
    data.silent = state.lightbar ~= nil and state.lightbar.silent or false
    data.settings = { maxBackups = cfg("chase.maxBackups"), pit = cfg("chase.pitEnabled"),
      box = cfg("chase.boxEnabled"), aggression = cfg("chase.pursuitAggression"), press = cfg("chase.pressMode") }
    -- Our own race driver (Fable thread, PR 30): shown in the app only where that setting exists.
    local okRace, race = pcall(cfg, "chase.raceDriver")
    if okRace then data.settings.raceDriver = race end
    local okPit, pitBackup = pcall(cfg, "chase.pitNeedsBackup")
    if okPit then data.settings.pitNeedsBackup = pitBackup end
    local okArmed, armed = pcall(cfg, "chase.armedResponse")
    if okArmed then data.settings.armedResponse = armed end
    -- police gunfire: the ladder, the switches and the officer on foot (test)
    data.settings.shoot = cfg("chase.policeShoot")
    data.settings.alongside = cfg("chase.alongsideShooter")
    data.settings.figures = cfg("chase.officerFigures")
    data.settings.freeLevel = cfg("chase.weaponsFreeLevel")
    data.force = state.force and state.force.name or "holstered"
    data.forceReason = state.force and state.force.reason or nil
    local foot = state.gunfight and Gf().status(state.gunfight).onFoot
    data.onFoot = foot and foot.out[1] and foot.out[1].phase or nil
    local function add(vehId, callsign, lights)
      local up = adapter().exists(vehId) and adapter().pose(vehId)
      local r = state.roles[vehId]
      local slot = pool() and pool().slotOf and pool().slotOf(vehId)
      data.units[#data.units + 1] = { callsign = callsign, role = r and r.role or "-",
        car = slot and (slot.model .. "/" .. slot.config) or nil, tier = slot and slot.tier or nil,
        dist = (up and pp) and math.floor(dist2d(up.pos, pp.pos) + 0.5) or nil,
        mph = up and math.floor(up.speed * MPS_TO_MPH + 0.5) or nil, lights = lights or 0 }
    end
    if state.unit then add(state.unit.vehId, state.brain.callsign, state.lastLights) end
    for _, bk in ipairs(state.backups) do
      if not bk.leaving then add(bk.vehId, bk.callsign, bk.lastLights) end
    end
  end
  -- The pool's cars for the "behind me" picker: one row per car, with its tier and how many are parked.
  local ps = pool() and pool().pogStatus and pool().pogStatus()
  if ps and ps.slots then
    local rows, byCar = {}, {}
    for _, sl in ipairs(ps.slots) do
      if sl.model and sl.config then
        local key = sl.model .. "/" .. sl.config
        local row = byCar[key]
        if not row then
          row = { car = key, tier = sl.tier, parked = 0, total = 0 }
          byCar[key] = row
          rows[#rows + 1] = row
        end
        row.total = row.total + 1
        if sl.state == "parked" then row.parked = row.parked + 1 end
      end
    end
    data.fleet = rows
  end
  local heli = g("pog_police_heli")
  if heli and heli.uiStatus then data.heli = heli.uiStatus() end
  adapter().uiTrigger(TEST_UI_EVENT, data)
  return data
end

function M.status()
  local state = C().state
  if not state.ctx then
    return { running = false }
  end
  local b = state.brain
  local hist = {}
  for i = math.max(1, #b.history - 9), #b.history do hist[#hist + 1] = b.history[i] end
  local radioLog = {}
  local chLog = state.channel.log
  for i = math.max(1, #chLog - 9), #chLog do radioLog[#radioLog + 1] = chLog[i] end
  local s = M.uiState()
  s.running = true
  s.unitVehId = state.unit and state.unit.vehId or nil
  s.driverMode = state.unit and state.unit.applied.mode or nil
  s.pending = state.pending ~= nil
  s.indexNodes = state.index and #state.index.list or 0
  s.indexReady = state.index and state.index.done or false
  s.spawns, s.respawns, s.relocations = state.spawns, state.respawns, state.relocations
  s.stragglers = state.stragglers or 0
  s.placedAhead = state.placedAhead or 0 -- fresh cars put ahead of the suspect on his road (pog_chase_fleet)
  local rec = g("pog_chase_recorder")
  s.tapes = rec and rec.status() or nil
  s.lastSpawnError, s.lastAbortReason, s.spawnFails = state.lastSpawnError, state.lastAbortReason, state.spawnFails
  s.speedLimit, s.sightReason = state.limit, state.lastSightReason
  s.offenses = state.heat and H().offenseLabels(state.heat) or {}
  s.history, s.radio = hist, radioLog
  s.radioDropped = state.channel.dropped
  s.scorecards = state.scorecards
  s.tactics = state.tactics and T().status(state.tactics) or nil
  s.squad = state.squad and S().status(state.squad) or nil
  s.silentApproach = state.lightbar ~= nil and state.lightbar.silent or false
  s.solo, s.held = state.solo == true, state.held == true
  s.tickProfile = state.profile and Prof().status(state.profile) or nil
  s.framePerf = state.framePerf
  s.roles = {}
  for _, r in ipairs(state.command and Cmd().status(state.command) or {}) do
    local car = (state.unit and state.unit.vehId == r.id) and state.unit or C().backupById(r.id)
    s.roles[#s.roles + 1] = { callsign = callsignOf(r.id), vehId = r.id, role = r.role, node = r.node,
      follows = r.followId and callsignOf(r.followId) or nil,
      leading = car and car.lead ~= nil or nil } -- placed ahead of him, driving on until he catches it
  end
  s.gunfire = state.gunfire and G().status(state.gunfire) or nil
  s.armedSuspect = state.heat and state.heat.violent == true or false
  s.wrecks = #state.wrecks
  s.policeShots = state.policeShots or 0
  s.witness = state.witness and W().status(state.witness) or nil
  s.trafficReactFailures = state.reactFailures or 0
  -- officer: the lead unit's driver (as before the crews); crew: both seats; force: the ladder and the pass
  s.crew = (state.unit and state.gunfight) and Gf().crewStatus(state.gunfight, state.unit.vehId) or nil
  s.officer = s.crew and s.crew.driver or nil
  s.force = state.gunfight and Gf().status(state.gunfight) or nil
  s.race = (state.racing and Rc()) and Rc().status(state.racing, state.unit) or {}
  s.race.on = cfg("chase.raceDriver") == true
  s.contain = state.blockade and g("pog_chase_blockade").status(state.blockade) or { active = false }
  s.pit = state.pit and g("pog_chase_pit").status(state.pit) or {}
  s.backupUnits = {}
  for _, bu in ipairs(state.backups) do
    local role = state.squad and S().roleOf(state.squad, bu.vehId)
    s.backupUnits[#s.backupUnits + 1] = { vehId = bu.vehId, callsign = bu.callsign, leaving = bu.leaving,
      driverMode = bu.applied.mode, tactic = bu.lastTactic and bu.lastTactic.mode, role = role and role.role }
  end
  s.prediction = state.prediction and {
    interceptNode = state.prediction.intercept and state.prediction.intercept.node,
    interceptReachable = state.prediction.intercept and state.prediction.intercept.reachable or false,
    straightAhead = state.prediction.straight == true } or nil
  return s
end

return M
