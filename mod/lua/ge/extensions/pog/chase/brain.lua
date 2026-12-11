-- pog_chase_brain: one police unit's state machine, from patrol to search. Pure logic.
--
-- The brain decides; pog_chase_main senses and acts. Each tick (10 Hz) main passes what the
-- unit knows, never more: the true suspect position is only in `inp` while the unit can see
-- the suspect (inp.seen), otherwise the brain works from the police picture (inp.est).
--
--   local B = pog_chase_brain
--   local brain = B.new({ callsign = "Adam-12" })
--   local out = B.tick(brain, inp)
--
-- inp = {
--   t, dt,                        -- seconds (simulation clock)
--   seen,                         -- the unit has eyes on (perception hysteresis)
--   dist,                         -- m to the suspect (only meaningful when seen)
--   ableDist,                     -- m from the nearest unit able to arrest (nil: use dist; math.huge: none)
--   suspectSpeed,                 -- m/s (from the sighting; only meaningful when seen)
--   suspectDir,                   -- compass text of the suspect's travel ("northbound")
--   est,                          -- pog_chase_knowledge.estimate(...)
--   radar,                        -- nil or { speed, distance } this tick
--   noPlates,                     -- the suspect's car has no license plates (POG parts kit, "No plates")
--   limit,                        -- m/s speed limit at the suspect (best guess)
--   heatLevel,                    -- pog_chase_heat.level
--   verdict,                      -- nil or the supervisor's verdict this tick
--   driverAbort,                  -- nil or a reason the unit's driver stopped by itself ("stuck", ...)
--   vehicle,                      -- suspect description for the radio ("white Covet")
--   threat,                       -- true while the suspect's last shot is recent enough to be a threat
--                                 -- (nobody walks up to a car that is still shooting: no arrest meanwhile)
--   alert,                        -- nil or { saw, why } when gunfire reached the police this tick
--                                 -- (pog_chase_gunfire; main has put its position in the picture)
-- }
-- out = {
--   state,                        -- current state name
--   driver,                       -- desired driving: { mode = "patrol" | "pursue" | "goto" | "hold", gap, pos }
--   lights,                       -- 0 off, 1 lights, 2 lights and siren
--   radio = { {key, fields, priority} ... },
--   offenses = { name ... },      -- for pog_chase_heat.offense
--   outcome,                      -- nil or { kind = "ticket"|"arrest"|"surrender"|"escape"|"terminated", reason }
--   changed,                      -- the state changed this tick
--   from,                         -- set when it was forced since the last tick: the state before that
--   respawn,                      -- ask main to bring the unit back near the last known position
-- }
--
-- States: patrol -> stop (traffic stop) -> pursuit <-> lost -> search -> clear -> patrol;
-- disabled when the driver gives up (stuck); clear after any outcome. Gunfire (inp.alert) sends a
-- unit on patrol, in a stop, clearing or searching straight to pursuit (eyes on) or to lost (drive
-- hot to where the shots were). The gunfire module does the radio for it.

local M = {}

M.STATES = { patrol = true, stop = true, pursuit = true, lost = true, search = true, clear = true, disabled = true }

M.DEFAULTS = {
  speedingTolerance = 4.5,     -- m/s over the limit before a radar hit counts (~10 mph)
  noPlatesSeeM = 35.0,         -- m: a unit with eyes on notices missing plates within this
  noPlatesRepeatS = 300.0,     -- s after a no-plates stop before the same unit stops the car for it again
  stopGap = 15.0,              -- m: follow distance during a traffic stop
  pursuitGap = 18.0,           -- m: minimum follow distance in a pursuit
  pursuitGapPerSpeed = 0.8,    -- s: extra gap per m/s of suspect speed
  stoppedSpeed = 1.5,          -- m/s: "stopped"
  stopCompleteS = 4.0,         -- s stopped near the unit to complete a traffic stop
  stopNearM = 45.0,            -- m: "near" for a traffic stop
  stopGraceS = 12.0,           -- s the driver gets to pull over before it is failure to yield
  fleeSpeedOver = 9.0,         -- m/s over the limit during a stop: fleeing (~20 mph)
  fleeDistanceM = 140.0,       -- m: pulling this far away during a stop is fleeing
  arrestNearM = 14.0,          -- m: unit this close to a stopped suspect
  arrestHoldS = 5.0,           -- s stopped with the unit close: arrest (design doc)
  surrenderNearM = 60.0,       -- m: stopped within this of the unit (but not close enough to arrest)
  evadingAfterS = 20.0,        -- s of pursuit before "evading" is booked
  searchTimeoutS = 180.0,      -- s of search with no sighting: escape (design doc default 3 minutes)
  clearCooldownS = 15.0,       -- s after an outcome before radar enforcement resumes
  disabledRecoverS = 5.0,      -- s in disabled before asking for a respawn
  pursuitCalloutS = 15.0,      -- s between "still with it" updates
  lostGraceS = 4.0,            -- s out of every unit's sight before a pursuit counts as lost (2.5 s gave 20 flips in
                               -- his 2026-12-11 run)
}

--- A new brain. opts = { callsign, overrides = { ...DEFAULTS keys } }.
function M.new(opts)
  opts = opts or {}
  local cfg = {}
  for k, v in pairs(M.DEFAULTS) do cfg[k] = v end
  for k, v in pairs(opts.overrides or {}) do
    if M.DEFAULTS[k] ~= nil and type(v) == "number" then cfg[k] = v end
  end
  return { cfg = cfg, callsign = opts.callsign or "Adam-12", state = "patrol", since = 0, t = 0,
    stoppedFor = 0, lastCallout = -math.huge, evadingBooked = false, outcomes = 0, history = {},
    noPlatesStopAt = -math.huge }
end

local function enter(b, out, state, why)
  if b.state ~= state then
    b.history[#b.history + 1] = { t = b.t, from = b.state, to = state, why = why }
    if #b.history > 30 then table.remove(b.history, 1) end
    b.state, b.since, b.stoppedFor, b.unseenFor = state, b.t, 0, 0
    out.changed = true
  end
end

local function radio(out, key, fields, priority)
  out.radio[#out.radio + 1] = { key = key, fields = fields, priority = priority or 2 }
end

local function fields(b, inp, extra)
  local f = { unit = b.callsign, vehicle = inp.vehicle or "the vehicle", dir = inp.suspectDir or "direction unknown" }
  local MPH = 0.44704
  local speed = inp.seen and inp.suspectSpeed or (inp.est and inp.est.speed)
  if speed then
    local v = speed / MPH
    f.speed = (v >= 20 and math.floor(v / 5 + 0.5) * 5 or math.floor(v + 0.5)) .. " mph"
  end
  for k, v in pairs(extra or {}) do f[k] = v end
  return f
end

local function finish(b, out, kind, reason)
  out.outcome = { kind = kind, reason = reason }
  b.outcomes = b.outcomes + 1
  enter(b, out, "clear", kind)
end

-- Stopped-suspect timer: counts while the suspect is seen, slow and within `near` metres of `dist`
-- (default the nearest seeing unit).
local function stoppedTimer(b, inp, near, dist)
  if dist == nil then dist = inp.dist end
  if inp.seen and (inp.suspectSpeed or 99) <= b.cfg.stoppedSpeed and (dist or 1e9) <= near then
    b.stoppedFor = b.stoppedFor + inp.dt
  else
    b.stoppedFor = 0
  end
  return b.stoppedFor
end

-- Distance of the nearest unit that can take the suspect into custody: inp.ableDist when the chase gives it
-- (pog_chase_arrest: a crashed, flipped or wrecked unit cannot; math.huge = none can), else the nearest unit.
local function custodyDist(inp)
  if inp.ableDist ~= nil then return inp.ableDist end
  return inp.dist
end

local function pursuitGap(b, inp)
  return b.cfg.pursuitGap + b.cfg.pursuitGapPerSpeed * (inp.suspectSpeed or 0)
end

local TICK = {}

function TICK.patrol(b, inp, out)
  out.driver, out.lights = { mode = "patrol" }, 0
  if inp.seen and (inp.heatLevel or 0) >= 2 then
    -- A wanted vehicle (record from an earlier chase) is pursued on sight.
    radio(out, "failToYield", fields(b, inp), 3)
    enter(b, out, "pursuit", "wanted vehicle seen")
    return
  end
  local r = inp.radar
  if r and inp.seen and inp.limit and r.speed > inp.limit + b.cfg.speedingTolerance then
    out.offenses[#out.offenses + 1] = "speeding"
    radio(out, "radarHit", fields(b, inp), 2)
    enter(b, out, "stop", string.format("radar %.1f m/s, limit %.1f", r.speed, inp.limit))
    return
  end
  -- No plates (Greyson: the only POG item that gives the police a reason to stop you). Once per unit per
  -- noPlatesRepeatS, so a finished stop does not start the next one straight away.
  if inp.noPlates and inp.seen and (inp.dist or math.huge) <= b.cfg.noPlatesSeeM
    and b.t - b.noPlatesStopAt >= b.cfg.noPlatesRepeatS then
    b.noPlatesStopAt = b.t
    out.offenses[#out.offenses + 1] = "noPlates"
    radio(out, "noPlates", fields(b, inp), 2)
    enter(b, out, "stop", "no license plates")
  end
end

function TICK.stop(b, inp, out)
  out.driver, out.lights = { mode = "pursue", gap = b.cfg.stopGap }, 2
  local age = b.t - b.since
  if stoppedTimer(b, inp, b.cfg.stopNearM) >= b.cfg.stopCompleteS then
    radio(out, "stopComplete", fields(b, inp), 2)
    finish(b, out, "ticket", "pulled over for the stop")
    return
  end
  local fleeing = inp.seen and inp.limit and (inp.suspectSpeed or 0) > inp.limit + b.cfg.fleeSpeedOver
  local far = (not inp.seen) or (inp.dist or 0) > b.cfg.fleeDistanceM
  if age >= b.cfg.stopGraceS or (age >= 2 and (fleeing or far)) then
    out.offenses[#out.offenses + 1] = "failToYield"
    radio(out, "failToYield", fields(b, inp), 3)
    enter(b, out, inp.seen and "pursuit" or "lost", "failure to yield")
  end
end

local function checkVerdict(b, inp, out)
  if inp.verdict and inp.verdict.terminate then
    radio(out, "terminated", fields(b, inp, { reason = "risk too high" }), 4)
    finish(b, out, "terminated", inp.verdict.reason)
    return true
  end
  return false
end

function TICK.pursuit(b, inp, out)
  out.driver, out.lights = { mode = "pursue", gap = pursuitGap(b, inp) }, 2
  if checkVerdict(b, inp, out) then return end
  if not b.evadingBooked and b.t - b.since >= b.cfg.evadingAfterS then
    out.offenses[#out.offenses + 1] = "evading"
    b.evadingBooked = true
  end
  if inp.threat then
    b.stoppedFor = 0 -- still shooting: it has not given up, however still its car stands
  elseif stoppedTimer(b, inp, b.cfg.surrenderNearM, custodyDist(inp)) >= b.cfg.arrestHoldS then
    if (custodyDist(inp) or 1e9) <= b.cfg.arrestNearM then
      radio(out, "arrest", fields(b, inp), 3)
      finish(b, out, "arrest", "stopped with the unit alongside")
    else
      radio(out, "surrender", fields(b, inp), 3)
      finish(b, out, "surrender", "stopped and complied")
    end
    return
  end
  if not inp.seen then
    -- A blink out of sight (a crest, a car between) is not losing it: in-game run 2026-12-11 the pursuit went
    -- to "lost" and back every few seconds, and every unit's role and driving with it.
    b.unseenFor = (b.unseenFor or 0) + (inp.dt or 0)
    if b.unseenFor < b.cfg.lostGraceS - 1e-9 then return end
    radio(out, "lostSight", fields(b, inp), 3)
    enter(b, out, "lost", "lost sight")
    return
  end
  b.unseenFor = 0
  if b.t - b.lastCallout >= b.cfg.pursuitCalloutS then
    b.lastCallout = b.t
    radio(out, "pursuit", fields(b, inp), 1)
  end
end

function TICK.lost(b, inp, out)
  local est = inp.est or {}
  out.driver, out.lights = { mode = "goto", pos = est.pos }, 2
  if checkVerdict(b, inp, out) then return end
  if inp.seen then
    radio(out, "regained", fields(b, inp), 3)
    enter(b, out, "pursuit", "regained sight")
    return
  end
  if est.status == "lost" or est.status == "none" then
    radio(out, "searching", fields(b, inp), 2)
    enter(b, out, "search", "track lost")
  end
end

function TICK.search(b, inp, out)
  local est = inp.est or {}
  out.driver, out.lights = { mode = "goto", pos = est.lastPos or est.pos }, 1
  if inp.seen then
    radio(out, "regained", fields(b, inp), 3)
    enter(b, out, "pursuit", "spotted during search")
    return
  end
  if b.t - b.since >= b.cfg.searchTimeoutS then
    radio(out, "escaped", fields(b, inp), 2)
    finish(b, out, "escape", "no sighting for the search time-out")
  end
end

function TICK.clear(b, _, out)
  out.driver, out.lights = { mode = "patrol" }, 0
  if b.t - b.since >= b.cfg.clearCooldownS then
    b.evadingBooked = false
    enter(b, out, "patrol", "cooldown over")
  end
end

function TICK.disabled(b, _, out)
  out.driver, out.lights = { mode = "hold" }, 1
  if b.t - b.since >= b.cfg.disabledRecoverS then
    out.respawn = true
    enter(b, out, b.resume or "search", "recovered")
  end
end

local ACTIVE = { stop = true, pursuit = true, lost = true, search = true }
local ALERT_RESPONDS = { patrol = true, stop = true, clear = true, search = true }

--- One tick. Returns out (see the header).
function M.tick(b, inp)
  b.t = inp.t
  local out = { radio = {}, offenses = {}, state = b.state }
  if b.forcedFrom then -- forced between ticks (test buttons, wanted level): the caller sees the change now
    if b.forcedFrom ~= b.state then out.changed, out.from = true, b.forcedFrom end
    b.forcedFrom = nil
  end
  if inp.driverAbort == "stuck" and b.state ~= "disabled" and b.state ~= "patrol" and b.state ~= "clear" then
    b.resume = ACTIVE[b.state] and (b.state == "search" and "search" or "lost") or "patrol"
    radio(out, "disabled", fields(b, inp), 3)
    enter(b, out, "disabled", "driver stuck")
  end
  if inp.alert and ALERT_RESPONDS[b.state] then
    enter(b, out, inp.seen and "pursuit" or "lost", inp.alert.why or "shots fired")
  end
  TICK[b.state](b, inp, out) -- on a transition, the new state's driving starts next tick (0.1 s)
  out.state = b.state
  return out
end

--- Force a state (debug console, tests). Returns true if the state exists.
function M.force(b, state, t)
  if not M.STATES[state] then return false end
  b.t = t or b.t
  local from = b.state
  local out = { radio = {}, offenses = {} }
  enter(b, out, state, "forced")
  if out.changed and not b.forcedFrom then b.forcedFrom = from end
  return true
end

return M
