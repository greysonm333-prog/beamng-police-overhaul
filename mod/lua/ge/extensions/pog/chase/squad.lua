-- pog_chase_squad: backup units and the rolling box. Pure logic.
--
-- Backup: once a pursuit is serious (heat level or age), dispatch sends more units, up to a cap. They
-- drive with their own pog_chase_tactics (no PIT; only the primary unit PITs).
--
-- Rolling box (real tactic for a slow, non-violent pursuit): three units take slots around the
-- suspect, one in front (lead), one beside (side), one behind (rear). Once the box is formed the lead
-- slows down ("squeeze") and the suspect has to brake with it, until it is pinned at a standstill.
--
--   local S = pog_chase_squad
--   local sq = S.new()
--   local n = S.backupsWanted(sq, { state, heatLevel, pursuitAge })
--   local box = S.box(sq, inp)   -- { phase, roles = { [unitId] = { role, side } }, changed, ended, started }
--
-- box inp = {
--   t, enabled, heatLevel, pursuitAge,
--   suspectSpeed,          -- m/s
--   suspectOffroad,        -- the suspect is off the road
--   straightAhead,         -- the road ahead is straight enough to set up a box
--   pitActive,             -- the primary unit is in a PIT (no box meanwhile)
--   standOff,              -- officers keep their distance from a shooter (cautious armed response): no box
--   driverAbort,           -- a box unit's driver gave up this tick
--   units = { { id, along, lateral, dist } ... }  -- every unit with a car; along/lateral in the
--                          -- suspect's frame (along + ahead of its centre, lateral + to its left)
-- }

local M = {}

M.PHASES = { form = true, squeeze = true, pinned = true }

M.DEFAULTS = {
  maxBackups = 2,            -- backup units on top of the primary
  backupMinHeat = 2,         -- heat level that calls backup ...
  backupMinAgeS = 30.0,      -- ... or a pursuit at least this old
  violentExtraBackups = 1,   -- an armed suspect (shots fired) gets this many more, at once
  boxMinHeat = 2,            -- heat level that allows a box ...
  boxMinAgeS = 45.0,         -- ... or a pursuit at least this old
  boxMinSpeed = 3.0,         -- m/s: slower, the units just close in
  boxMaxSpeed = 20.0,        -- m/s (~45 mph): faster, a box is not set up
  boxAbortSpeed = 25.0,      -- m/s: a box in progress is broken off above this
  boxRangeM = 60.0,          -- m: units this close to the suspect can take a slot
  boxCooldownS = 30.0,       -- s after a box ends before the next one
  boxMaxAttempts = 2,        -- boxes per pursuit
  formHoldS = 1.0,           -- s the slots must hold before the squeeze
  formTimeoutS = 30.0,       -- s to form the box
  squeezeTimeoutS = 45.0,    -- s of squeeze before giving up
  pinnedSpeed = 1.0,         -- m/s: the suspect is pinned below this ...
  pinnedHoldS = 1.0,         -- ... for this long
  breakOutSpeed = 4.0,       -- m/s: a pinned suspect faster than this broke out
  -- Formed: slot tolerances in the suspect's frame (m, centre to centre).
  leadMinAlong = 6.0,        -- lead centre at least this far ahead of the suspect centre
  slotMaxLateral = 2.0,      -- lead and rear roughly centred
  sideMinLateral = 1.2,      -- side unit beside, not in line
  sideMaxLateral = 4.5,
  sideMaxAlong = 5.0,
  rearMinAlong = -15.0,      -- rear centre between these (behind)
  rearMaxAlong = -3.0,
}

--- A new squad state. overrides: DEFAULTS keys.
function M.new(overrides)
  local cfg = {}
  for k, v in pairs(M.DEFAULTS) do cfg[k] = v end
  for k, v in pairs(overrides or {}) do
    if M.DEFAULTS[k] ~= nil and type(v) == "number" then cfg[k] = v end
  end
  return { cfg = cfg, box = nil, attempts = 0, lastEnd = -math.huge, lastResult = nil, results = {} }
end

--- Forget the pursuit. Keeps the configuration.
function M.reset(sq)
  sq.box, sq.attempts, sq.lastEnd, sq.lastResult, sq.results = nil, 0, -math.huge, nil, {}
end

local ACTIVE = { pursuit = true, lost = true, search = true }

--- Backup units wanted now. inp = { state (brain state), heatLevel, pursuitAge, maxBackups?, violent? }.
-- violent (shots fired on record): backup at once, violentExtraBackups more than the usual cap.
function M.backupsWanted(sq, inp)
  local c = sq.cfg
  if not ACTIVE[inp.state] then
    return 0
  end
  local base = math.max(0, math.floor(inp.maxBackups or c.maxBackups))
  if inp.violent then
    return base + c.violentExtraBackups
  end
  if (inp.heatLevel or 0) < c.backupMinHeat and (inp.pursuitAge or 0) < c.backupMinAgeS then
    return 0
  end
  return base
end

local function byId(units)
  local out = {}
  for _, u in ipairs(units or {}) do out[u.id] = u end
  return out
end

-- Why a box may not start now (nil = it may), plus the three units to use.
local function startBlocker(sq, inp)
  local c = sq.cfg
  if not inp.enabled then return "disabled" end
  if inp.standOff then return "armed" end -- cautious armed response: nobody drives alongside a shooter
  if (inp.heatLevel or 0) < c.boxMinHeat and (inp.pursuitAge or 0) < c.boxMinAgeS then return "not serious yet" end
  if sq.attempts >= c.boxMaxAttempts then return "attempts used" end
  if inp.t - sq.lastEnd < c.boxCooldownS then return "cooldown" end
  local v = inp.suspectSpeed or 0
  if v < c.boxMinSpeed or v > c.boxMaxSpeed then return "speed" end
  if inp.suspectOffroad then return "off-road" end
  if not inp.straightAhead then return "bend ahead" end
  if inp.pitActive then return "pit" end
  local near = {}
  for _, u in ipairs(inp.units or {}) do
    if u.dist and u.dist <= c.boxRangeM and u.along and u.lateral then near[#near + 1] = u end
  end
  if #near < 3 then return "units" end
  table.sort(near, function(a, b) return a.dist < b.dist end)
  return nil, { near[1], near[2], near[3] }
end

-- Lead = most ahead, rear = most behind, side = the other one (on the side it already is).
local function assign(three)
  local list = { three[1], three[2], three[3] }
  table.sort(list, function(a, b) return a.along > b.along end)
  local lead, side, rear = list[1], list[2], list[3]
  local sideDir = side.lateral >= 0 and "left" or "right"
  return {
    [lead.id] = { role = "lead" },
    [side.id] = { role = "side", side = sideDir },
    [rear.id] = { role = "rear" },
  }
end

local function formed(c, roles, units)
  for id, r in pairs(roles) do
    local u = units[id]
    if r.role == "lead" then
      if u.along < c.leadMinAlong or math.abs(u.lateral) > c.slotMaxLateral then return false end
    elseif r.role == "side" then
      local lat = math.abs(u.lateral)
      if lat < c.sideMinLateral or lat > c.sideMaxLateral or math.abs(u.along) > c.sideMaxAlong then return false end
    elseif u.along < c.rearMinAlong or u.along > c.rearMaxAlong or math.abs(u.lateral) > c.slotMaxLateral then
      return false
    end
  end
  return true
end

local function endBox(sq, t, reason)
  sq.box, sq.lastEnd, sq.lastResult = nil, t, reason
  sq.results[#sq.results + 1] = reason
  if #sq.results > 10 then table.remove(sq.results, 1) end
  return { phase = nil, roles = {}, changed = true, ended = reason }
end

-- Why a box in progress must stop now (nil = carry on).
local function stopper(sq, inp, units)
  local c, b = sq.cfg, sq.box
  if not inp.enabled then return "disabled" end
  if inp.standOff then return "armed" end
  if inp.driverAbort then return "driver abort" end
  for id in pairs(b.roles) do
    if not units[id] then return "unit lost" end
  end
  local v = inp.suspectSpeed or 0
  if v > c.boxAbortSpeed then return "too fast" end
  if inp.suspectOffroad then return "off-road" end
  if b.phase == "form" and inp.t - b.since > c.formTimeoutS then return "form timeout" end
  if b.phase == "squeeze" and inp.t - b.since > c.squeezeTimeoutS then return "squeeze timeout" end
  if b.phase == "pinned" and v > c.breakOutSpeed then return "broke out" end
  return nil
end

--- Plan the box this tick. Returns { phase, roles, changed, ended, started }.
function M.box(sq, inp)
  local c, t = sq.cfg, inp.t
  local units = byId(inp.units)
  local b = sq.box
  if not b then
    local why, three = startBlocker(sq, inp)
    if why then
      sq.blocker = why
      return { phase = nil, roles = {}, changed = false }
    end
    sq.attempts = sq.attempts + 1
    sq.box = { phase = "form", since = t, start = t, hold = 0, pinnedFor = 0, roles = assign(three) }
    sq.blocker = nil
    return { phase = "form", roles = sq.box.roles, changed = true, started = true }
  end
  local stop = stopper(sq, inp, units)
  if stop then
    return endBox(sq, t, stop)
  end
  local changed = false
  if b.phase == "form" then
    b.hold = formed(c, b.roles, units) and b.hold + (inp.dt or 0.1) or 0
    if b.hold >= c.formHoldS - 1e-9 then
      b.phase, b.since, changed = "squeeze", t, true
    end
  elseif b.phase == "squeeze" then
    b.pinnedFor = (inp.suspectSpeed or 0) < c.pinnedSpeed and b.pinnedFor + (inp.dt or 0.1) or 0
    if b.pinnedFor >= c.pinnedHoldS - 1e-9 then
      b.phase, b.since, changed = "pinned", t, true
    end
  end
  return { phase = b.phase, roles = b.roles, changed = changed }
end

--- Is this unit in the box (and its role)?
function M.roleOf(sq, id)
  return sq.box and sq.box.roles[id] or nil
end

--- Status for logs and the overlay.
function M.status(sq)
  local roles = {}
  if sq.box then
    for id, r in pairs(sq.box.roles) do roles[#roles + 1] = { id = id, role = r.role, side = r.side } end
    table.sort(roles, function(a, b) return a.role < b.role end)
  end
  return { phase = sq.box and sq.box.phase or nil, roles = roles, attempts = sq.attempts, lastResult = sq.lastResult,
    blocker = sq.blocker }
end

return M
