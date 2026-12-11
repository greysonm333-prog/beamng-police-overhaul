-- pog_chase_force: the use-of-force ladder. When officers have their guns out, and when they may fire.
-- Pure logic, no engine calls.
--
-- Greyson's pick (2026-12-10): no guns for traffic stuff; guns come out once you shoot, ram a cop or reach
-- a high heat level, and backup arrives armed. Three rungs:
--
--   0 holstered  traffic stops and ordinary pursuits. Nobody draws, nobody fires.
--   1 drawn      a felony-level chase (heat level DRAWN_LEVEL), a suspect on record as armed, or one who
--                has rammed a unit: guns are out and officers are ready (their first shot comes sooner once
--                they are cleared), but they hold fire. Backup sent from now on comes with two officers and
--                a patrol rifle (loadout).
--   2 free       cleared to fire, for one of three reasons:
--                  shots  the police saw or heard the suspect fire a moment ago (pog_chase_shooting.threat)
--                  ram    the suspect used the car as a weapon: one hard ram into a unit, or RAMS_FOR_FORCE
--                         within RAM_MEMORY_S; holds RAM_FREE_S after the last ram
--                  heat   the heat level reached freeLevel (setting chase.weaponsFreeLevel) in a live chase
--                Each officer still follows his own rules (pog_chase_shooting: eyes on, range, a safe line,
--                a position he can fire from).
--
-- The ladder steps down again (free -> drawn after STEP_DOWN_S without a reason), never below what the
-- record justifies, and resets with the heat record.
--
-- Rams are found here too (rams): a unit and the suspect touch, and it is the suspect who drove into the
-- unit (its own speed toward the unit, not the unit's toward it), outside police manoeuvres where contact
-- is the plan (PIT, rolling box, blocking in). A unit that drove into the suspect itself (head-on, T-bone)
-- or pulled out across its path is the unit's fault, not a ram.
--
--   local Fo = pog_chase_force
--   local fs = Fo.new()
--   for _, ram in ipairs(Fo.rams(fs, { t, dt, suspect, units })) do ... end     -- every chase tick
--   local f = Fo.update(fs, { t, enabled, active, heatLevel, armed, threat, freeLevel, ramForce })
--   -- f = { level, name, reason, changed, radio }
--   local kit = Fo.loadout(fs, rand)      -- for a unit dispatched now: { rifle, partner }

local M = {}

M.LEVELS = { [0] = "holstered", [1] = "drawn", [2] = "free" }
M.HOLSTERED, M.DRAWN, M.FREE = 0, 1, 2

M.DRAWN_LEVEL = 3          -- heat level from which officers have their guns out
M.FREE_LEVEL = 5           -- default heat level that clears them to fire (setting chase.weaponsFreeLevel)
M.NEVER_LEVEL = 6          -- a freeLevel this high switches the heat reason off (there is no level 6)
M.STEP_DOWN_S = 3.0        -- s without a reason before "free" steps down (no flapping at a threshold)
M.CONTACT_GAP_M = 0.3      -- m between the two bodies that counts as touching
M.APPROACH_M = 3.0         -- m: closer than this, the speeds before the impact are remembered
M.RAM_MIN = 3.0            -- m/s (7 mph): the suspect's speed into the unit that makes a contact a ram
M.HARD_RAM = 9.0           -- m/s (20 mph): one ram this hard is deadly force with a car
M.RAM_SHARE = 0.4          -- the suspect's part of the closing speed must be at least this (0.5 = head-on)
M.RAM_REPEAT_S = 3.0       -- s: one unit is rammed at most once in this time (a long scrape is one ram)
-- Whose fault (Greyson 2026-12-11: "even if the cop crashes into me, it counts it as a ram"): no ram when ...
M.RAM_UNIT_INTO_MAX = 3.0  -- ... the unit drove toward the suspect faster than this (m/s: head-on, T-bone) ...
M.RAM_CUT_IN_SPEED = 3.0   -- ... or, ahead of the suspect, moved across its path faster than this (m/s: pulled out)
M.RAM_AHEAD_COS = 0.8      -- a unit within 37 degrees of the suspect's direction of travel is ahead of it
M.RAMS_FOR_FORCE = 2       -- lighter rams within RAM_MEMORY_S that clear officers to fire
M.RAM_MEMORY_S = 60.0      -- s
M.RAM_FREE_S = 25.0        -- s after the last ram that the clearance holds
M.PARTNER_SHARE = 0.5      -- share of units with a second officer before anyone has drawn
M.RIFLE_SHARE = 0.35       -- share of units with a patrol rifle before anyone has drawn

-- Radio line (pog_chase_radio template) for a step of the ladder. Cleared because of shots has none: the
-- units' own "shots fired" and "returning fire" calls already say it.
M.RADIO = { drawn = "forceDrawn", ram = "forceFreeRam", heat = "forceFreeHeat", hold = "forceHold" }

--- A new ladder (one per heat record).
function M.new()
  return { level = 0, reason = nil, freeUntil = nil, rams = {}, contact = {}, everDrawn = false,
    rammed = 0, steps = 0 }
end

--- Forget everything (the record was dealt with: arrest, a new level).
function M.reset(fs)
  fs.level, fs.reason, fs.freeUntil, fs.rams, fs.contact = 0, nil, nil, {}, {}
  fs.everDrawn, fs.rammed, fs.steps = false, 0, 0
end

-- Rams -------------------------------------------------------------------------------------------------

local function unit2(x, y)
  local l = math.sqrt(x * x + y * y)
  if l < 1e-6 then return nil end
  return x / l, y / l
end

-- Half extent of an oriented rectangle along the unit axis (ax, ay).
local function extent(r, ax, ay)
  local fx, fy = unit2(r.dir.x, r.dir.y)
  if not fx then fx, fy = 0, 1 end
  return math.abs(fx * ax + fy * ay) * r.length / 2 + math.abs(-fy * ax + fx * ay) * r.width / 2
end

--- Room (m) between two car bodies seen from above; 0 when they overlap. a, b = { pos, dir, length, width }.
-- Separating-axis test over both cars' axes: exact when one car's side faces the other, a little short
-- corner to corner (which is the safe side for "about to touch").
function M.bodyGap(a, b)
  local dx, dy = b.pos.x - a.pos.x, b.pos.y - a.pos.y
  local best = 0
  for _, r in ipairs({ a, b }) do
    local fx, fy = unit2(r.dir.x, r.dir.y)
    if not fx then fx, fy = 0, 1 end
    for _, axis in ipairs({ { fx, fy }, { -fy, fx } }) do
      local sep = math.abs(dx * axis[1] + dy * axis[2]) - extent(a, axis[1], axis[2]) - extent(b, axis[1], axis[2])
      if sep > best then best = sep end
    end
  end
  return best
end

--- Rams this tick. inp = { t, dt, suspect = { pos, vel, dir, length, width },
--   units = { { id, pos, vel, dir, length, width, expected (contact is part of a police manoeuvre) }, ... } }.
-- Returns a list of { id, speed (m/s the suspect drove into the unit), hard }, and records each one.
function M.rams(fs, inp)
  local out = {}
  local s = inp.suspect
  if not s then return out end
  local dt = math.max(0, inp.dt or 0)
  local seen = {}
  for _, u in ipairs(inp.units or {}) do
    seen[u.id] = true
    local c = fs.contact[u.id] or { into = 0, closing = 0, lastRam = -math.huge }
    fs.contact[u.id] = c
    local nx, ny = unit2(u.pos.x - s.pos.x, u.pos.y - s.pos.y)
    local gap = M.bodyGap(s, u)
    if not nx or gap > M.APPROACH_M then
      c.into, c.closing, c.unitInto, c.cross = 0, 0, 0, 0
    else
      local into = s.vel.x * nx + s.vel.y * ny            -- the suspect's speed toward the unit
      local unitInto = -(u.vel.x * nx + u.vel.y * ny)      -- the unit's speed toward the suspect
      local closing = into + unitInto
      -- Across the suspect's path: the unit's speed sideways to the suspect's travel, when it is ahead of it.
      local cross = 0
      local sx, sy = unit2(s.vel.x, s.vel.y)
      if sx and nx * sx + ny * sy >= M.RAM_AHEAD_COS then
        cross = math.abs(u.vel.x * sy - u.vel.y * sx)
      end
      -- the impact itself takes the speed off both cars: judge it by the faster of this tick and the last
      local peakInto, peakClosing = math.max(into, c.into), math.max(closing, c.closing)
      local peakUnit, peakCross = math.max(unitInto, c.unitInto or 0), math.max(cross, c.cross or 0)
      local touching = gap <= math.max(M.CONTACT_GAP_M, peakClosing * dt)
      local unitsFault = peakUnit > M.RAM_UNIT_INTO_MAX or peakCross > M.RAM_CUT_IN_SPEED
      if touching and not u.expected and not unitsFault and peakInto >= M.RAM_MIN
          and peakInto >= M.RAM_SHARE * peakClosing and inp.t - c.lastRam >= M.RAM_REPEAT_S then
        c.lastRam = inp.t
        local ram = { id = u.id, speed = peakInto, hard = peakInto >= M.HARD_RAM }
        out[#out + 1] = ram
        fs.rams[#fs.rams + 1] = { t = inp.t, hard = ram.hard }
        fs.rammed = fs.rammed + 1
      end
      c.into, c.closing, c.unitInto, c.cross = into, closing, unitInto, cross
    end
  end
  for id in pairs(fs.contact) do
    if not seen[id] then fs.contact[id] = nil end
  end
  return out
end

-- Until when the rams on record clear officers to fire (nil: they do not).
local function ramClearance(fs, t)
  local last, recent, hard = nil, 0, false
  for i = #fs.rams, 1, -1 do
    local r = fs.rams[i]
    if t - r.t > M.RAM_MEMORY_S then
      table.remove(fs.rams, i)
    else
      last = math.max(last or r.t, r.t)
      recent = recent + 1
      if r.hard and t - r.t <= M.RAM_FREE_S then hard = true end
    end
  end
  if last and (hard or recent >= M.RAMS_FOR_FORCE) and t - last <= M.RAM_FREE_S then
    return last + M.RAM_FREE_S
  end
  return nil
end

-- The ladder --------------------------------------------------------------------------------------------

--- One step of the ladder. inp = { t, enabled (officers may shoot at all: chase.policeShoot),
--   active (a chase is on: pursuit, lost or search), engaged (officers are dealing with the suspect: a
--   chase or a stop; default: active), heatLevel, armed (shots on the record),
--   threat (the police perceived a shot a moment ago), freeLevel (default FREE_LEVEL),
--   ramForce (rams may clear officers to fire; default true) }.
-- Returns { level, name, reason ("shots" | "ram" | "heat" | nil), changed, radio (template key or nil) }.
function M.update(fs, inp)
  local t = inp.t
  local before = fs.level
  local reason
  local ramUntil = ramClearance(fs, t)
  if inp.enabled then
    if inp.threat then
      reason = "shots"
    elseif inp.ramForce ~= false and ramUntil then
      reason = "ram"
    elseif inp.active and (inp.heatLevel or 0) >= (inp.freeLevel or M.FREE_LEVEL) then
      reason = "heat"
    end
  end
  local level
  local engaged = inp.engaged
  if engaged == nil then engaged = inp.active end
  if reason then
    level = M.FREE
    fs.reason, fs.freeUntil = reason, t + M.STEP_DOWN_S
  elseif before == M.FREE and fs.freeUntil and t < fs.freeUntil and inp.enabled and engaged then
    -- The reason has just gone: officers do not lower their guns the same instant. (Not once the chase is over:
    -- a unit test caught an officer firing on a car that had just surrendered.)
    level = M.FREE
  else
    -- guns are out only while officers deal with the suspect: nobody patrols with a gun in his hand
    local drawn = inp.enabled and engaged and (inp.armed == true or fs.rammed > 0
      or (inp.heatLevel or 0) >= M.DRAWN_LEVEL)
    level = drawn and M.DRAWN or M.HOLSTERED
    fs.reason, fs.freeUntil = nil, nil
  end
  fs.level = level
  if level >= M.DRAWN then fs.everDrawn = true end
  local radio
  if level ~= before then
    fs.steps = fs.steps + 1
    if level == M.FREE then
      radio = M.RADIO[fs.reason]
    elseif before == M.FREE then
      radio = M.RADIO.hold
    elseif level == M.DRAWN then
      radio = M.RADIO.drawn
    end
  end
  return { level = level, name = M.LEVELS[level], reason = level == M.FREE and fs.reason or nil,
    changed = level ~= before, radio = radio }
end

--- What a unit sent out now carries. Once guns are out, backup arrives armed: two officers and a patrol
-- rifle. Before that some units are doubled up or carry a rifle by chance. rand () -> [0, 1).
function M.loadout(fs, rand)
  if fs.level >= M.DRAWN or fs.everDrawn then
    return { rifle = true, partner = true }
  end
  return { rifle = rand() < M.RIFLE_SHARE, partner = rand() < M.PARTNER_SHARE }
end

--- For status pages.
function M.status(fs)
  return { level = fs.level, name = M.LEVELS[fs.level], reason = fs.level == M.FREE and fs.reason or nil,
    rams = fs.rammed, steps = fs.steps }
end

return M
