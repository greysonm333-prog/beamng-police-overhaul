-- pog_chase_shots: the player's gunfire as the police and traffic perceive it (glue). weapons.shot and
-- weapons.hit go through pog_chase_gunfire (seen, heard, a round in a police car) and pog_chase_witness
-- (traffic reactions, 911 calls); what follows is booked, put in the police picture and said on the radio.
-- State: pog_chase_ctx.state (pog_chase_main's). Split out of pog_chase_main 2026-12-11, behaviour unchanged.

local M = {}

local WITNESS_CONFIDENCE = 0.3     -- a 911 caller's location in the police picture
local WITNESS_EYE_M = 1.2          -- m: a driver's eye above the car position

local function g(name) return rawget(_G, name) end
local function C() return g("pog_chase_ctx") end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function events() return g("pog_core_events") end
local function K() return g("pog_chase_knowledge") end
local function H() return g("pog_chase_heat") end
local function R() return g("pog_chase_radio") end
local function Lb() return g("pog_chase_lightbar") end
local function G() return g("pog_chase_gunfire") end
local function W() return g("pog_chase_witness") end
local function Fleet() return g("pog_chase_fleet") end
local function pool() return g("pog_police_pool") end

local function cfg(key) return C().cfg(key) end
local function now() return C().now() end
local function dist2d(...) return C().dist2d(...) end
local function vehicleLabel(...) return C().vehicleLabel(...) end
local function say(...) return C().say(...) end
local function callsignOf(...) return C().callsignOf(...) end

-- Every police car on the map, for pog_chase_gunfire: { id, callsign, pos, seesShooter, siren }.
function M.policeUnits()
  local state = C().state
  local list = {}
  local function add(u, callsign, sees, lights)
    local p = u and adapter().exists(u.vehId) and adapter().pose(u.vehId)
    if p and p.valid then
      list[#list + 1] = { id = u.vehId, callsign = callsign, pos = p.pos, seesShooter = sees == true,
        siren = lights == 2 }
    end
  end
  if state.unit then add(state.unit, state.brain.callsign, state.unitSeesPlayer, state.lastLights) end
  for _, b in ipairs(state.backups) do
    if not b.leaving then add(b, b.callsign, b.seen, b.lastLights) end
  end
  return list
end

-- Gunfire nobody saw (heard, 911) starts a silent approach when no stop or chase is running;
-- eyes on the shooter ends it (Greyson's pick, 2026-12-09).
function M.silentResponse(saw)
  local state = C().state
  if not state.lightbar then return end
  if saw then
    Lb().setSilent(state.lightbar, false)
  elseif C().QUIET_STATES[state.brain.state] then
    Lb().setSilent(state.lightbar, true)
    log().info("chase", "silent approach: units respond dark until contact")
  end
end

-- What the police learned from a shot or hit: book it, put the position in the picture, say it.
function M.applyGunfire(r, what)
  local state = C().state
  if not r then return end
  local t = now()
  for _, name in ipairs(r.offenses) do
    H().offense(state.heat, name, t)
  end
  local a = r.alert
  if a then
    -- A heard position is worse than eyes on or a fresh dead reckoning: only fill a gap with it.
    local est = K().estimate(state.track, t)
    if not a.saw and est.status ~= "visual" and est.status ~= "recent" then
      K().report(state.track, { t = t, pos = a.pos, vel = { x = 0, y = 0 }, speed = 0, confidence = a.confidence,
        source = a.source })
    end
    state.pendingAlert = { saw = a.saw, why = what }
    M.silentResponse(a.saw)
  end
  local pp = state.playerId and adapter().pose(state.playerId)
  local dir = (pp and pp.valid) and R().compass(pp.vel.x, pp.vel.y) or "direction unknown"
  for _, m in ipairs(r.radio) do
    say(m.speaker, m.key, { unit = m.speaker, vehicle = state.vehicleLabel or "the vehicle", dir = dir },
      m.priority)
  end
  if r.disabled then Fleet().disableUnit(r.hitUnit) end
  log().info("chase", "%s: seen by %d unit(s), heard by %d; level %d%s", what, #r.sawBy, #r.heardBy,
    H().level(state.heat), state.heat.violent and ", armed suspect" or "")
  events().emit("chase.gunfire", { what = what, sawBy = r.sawBy, heardBy = r.heardBy, hitUnit = r.hitUnit,
    level = H().level(state.heat), callsign = r.hitUnit and callsignOf(r.hitUnit) or nil })
end

-- Traffic cars near `origin` (not the player, not police) for pog_chase_witness: { id, pos, sees }.
function M.civilians(origin, range)
  local state = C().state
  local list = {}
  local playerId = state.playerId
  for _, id in ipairs(adapter().trafficIds()) do
    if id ~= playerId and not (pool() and pool().isPoolVehicle(id)) then
      local p = adapter().pose(id)
      if p and p.valid and dist2d(p.pos, origin) <= range then
        local eye = { x = p.pos.x, y = p.pos.y, z = p.pos.z + WITNESS_EYE_M }
        local sees = dist2d(p.pos, origin) <= W().DESCRIBE_M and not adapter().castRay(eye, origin)
        list[#list + 1] = { id = id, pos = p.pos, sees = sees }
      end
    end
  end
  return list
end

function M.applyReactions(reactions, playerId)
  local state = C().state
  for _, r in ipairs(reactions) do
    local ok, err = adapter().trafficReact(r.id, r.action, playerId, r.honkS)
    if not ok then
      state.reactFailures = (state.reactFailures or 0) + 1
      if state.reactFailures == 1 then log().warn("chase", "traffic reaction failed: %s", tostring(err)) end
    end
  end
end

function M.playerDir()
  local state = C().state
  local pp = state.playerId and adapter().pose(state.playerId)
  return (pp and pp.valid) and R().compass(pp.vel.x, pp.vel.y) or "direction unknown"
end

-- A 911 call reached dispatch. A described car books the offense and sends units; a vague call is only
-- radio (nobody to look for).
function M.applyWitnessCall(call)
  local state = C().state
  local t = now()
  local key = call.victim and "victimCall" or (call.described and "witnessCall" or "witnessCallVague")
  local dispatch = C().DISPATCH
  say(dispatch, key, { unit = dispatch, vehicle = state.vehicleLabel or "a car", dir = call.dir or "unknown" }, 3)
  log().info("chase", "911 call: %s (%d shot(s), %.0f s after the first)", key, call.shots or 0,
    t - (call.incidentT or t))
  events().emit("chase.witnessCall", { described = call.described, victim = call.victim, pos = call.pos })
  if not call.described then return end
  H().offense(state.heat, call.victim and "shootingAtCivilians" or "shotsFired", t)
  local est = K().estimate(state.track, t)
  if est.status ~= "visual" and est.status ~= "recent" then
    K().report(state.track, { t = t, pos = call.pos, vel = { x = 0, y = 0 }, speed = 0,
      confidence = WITNESS_CONFIDENCE, source = "911 caller" })
  end
  state.pendingAlert = { saw = false, why = "911 call" }
  M.silentResponse(false)
end

function M.gunfireLive()
  local state = C().state
  return state.levelReady and state.heat ~= nil and cfg("chase.enabled") and cfg("chase.gunfireReactions")
end

function M.playerShot(shot)
  local state = C().state
  if not M.gunfireLive() then return end
  local playerId = adapter().playerVehicleId()
  if not G().counts(shot, playerId) then return end
  state.playerId = state.playerId or playerId
  local rng = state.ctx.rng
  local rand = function() return rng:next() end
  if not state.vehicleLabel then state.vehicleLabel = vehicleLabel(playerId) end
  local r = G().shot(state.gunfire, now(), shot, M.policeUnits(), { rand = rand })
  M.applyGunfire(r, "shots fired")
  if cfg("chase.witnesses") and type(shot.origin) == "table" then
    local hear = G().hearRange(shot.weapon)
    local range = math.max(W().REACT_M, W().witnessRange(hear))
    M.applyReactions(W().shot(state.witness, now(), shot, M.civilians(shot.origin, range),
      { rand = rand, policePerceived = r ~= nil, hearRange = hear, dir = M.playerDir() }), playerId)
  end
end

function M.playerHit(hit)
  local state = C().state
  if not M.gunfireLive() or type(hit) ~= "table" or hit.kind ~= "vehicle" then return end
  local playerId = adapter().playerVehicleId()
  if not G().counts(hit, playerId) then return end
  local pp = adapter().pose(playerId)
  local r = G().hit(state.gunfire, now(), hit, M.policeUnits(), { shooterPos = pp and pp.pos,
    toughness = cfg("chase.unitToughness"), dropOut = cfg("chase.shotUnitsDropOut") })
  if r then
    M.applyGunfire(r, "shots at police")
    W().policeAware(state.witness)
  elseif cfg("chase.witnesses") and pp then
    local rng = state.ctx.rng
    local victims = M.civilians(pp.pos, math.huge)
    M.applyReactions(W().hit(state.witness, now(), hit, victims, { rand = function() return rng:next() end,
      dir = M.playerDir() }), playerId)
  end
end

return M
