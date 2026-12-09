-- pog_chase_gunfire: what the police make of gunfire. Pure logic, no engine calls.
--
-- The weapons system reports every shot (`weapons.shot`) and every round that reached something
-- (`weapons.hit`). This module decides which of them the police know about and what follows
-- (Greyson's pick 1, 2026-12-08: heat jump, "shots fired" on the radio, more backup, no call-off,
-- units that hear shots go and look). Information, not omniscience:
--   * a unit with eyes on the shooter knows who fired and where;
--   * a unit within hearing range (by weapon class, less with its own siren on) knows roughly where:
--     the position it reports is off by up to HEARD_ERROR of the distance;
--   * a round that hits a police car is shooting at officers; that unit knows the shooter's position
--     roughly (it can tell where the fire came from).
-- Shots no unit perceived change nothing here (witnesses calling it in come separately).
--
-- Shot-up units (Greyson's pick 2, "don't make it too easy to kill cops"): every round in a police car
-- adds damage points by what it broke (engine 40, radiator 30, fuel tank 30, tyre 30, glass 4, anything
-- else 3). At DISABLE_AT x toughness the unit is out of the pursuit: about four rounds into the engine bay,
-- tyres alone never (a car has four), bodywork only after some fifty rounds. The physical damage the
-- rounds do (pog_ballistics) comes on top and can stop a car earlier by itself.
-- Only the player's own rounds count: self-test rounds (tag "selftest:...") and the camera test bench
-- (no shooter) are ignored.
--
--   local G = pog_chase_gunfire
--   local gf = G.new()
--   if G.counts(shot, playerId) then local r = G.shot(gf, t, shot, units, { rand = math.random }) end
--   local r = G.hit(gf, t, hit, units, { shooterPos = pos })
--
-- units = { { id, callsign, pos, seesShooter, siren } ... } (every police car on the map)
-- r = nil when the police know nothing new, else {
--   offenses = { name ... },                     -- for pog_chase_heat.offense
--   alert = { pos, confidence, source, saw },    -- the shooter's position as the police now know it
--   radio = { { speaker (callsign or "Dispatch"), key, priority } ... },
--   sawBy = { id ... }, heardBy = { id ... },
--   hitUnit = id, damage = points this round, unitDamage = the unit's total, disabled = true when this
--   round put it out (G.hit only),
-- }

local M = {}

M.DISPATCH = "Dispatch"

-- Distance at which an officer in a patrol car recognises a shot as gunfire, by weapon class, m. Gunfire
-- carries over a kilometre in the open, but inside a moving car with engine, tyre and radio noise, among
-- buildings, it is heard and placed much closer (Greyson 2026-12-09: units heard shots from too far).
M.HEAR_M = { handgun = 300, shotgun = 400, rifle = 600, heavy = 1000 }
M.DEFAULT_CLASS = "handgun"
M.WEAPON_CLASS = {
  -- player pool
  glock = "handgun", glockauto = "handgun", revolver = "handgun", smg = "handgun",
  draco = "rifle", ak = "rifle", ar15 = "rifle", sawedoff = "shotgun",
  -- police pool
  pistol = "handgun", pistol40 = "handgun", rifle = "rifle", marksman = "rifle", shotgun = "shotgun",
  slug = "shotgun",
  -- test
  heavy = "heavy",
}
M.SIREN_HEAR_FACTOR = 0.6      -- a unit running its own siren hears shots at this fraction of the range
M.HEARD_ERROR = 0.15           -- a heard shot is placed up to this fraction of the distance off
M.HEARD_ERROR_MIN_M = 10       -- m: ... and at least this far off
M.HEARD_CONFIDENCE_MAX = 0.6   -- confidence of a heard shot right next to the unit ...
M.HEARD_CONFIDENCE_MIN = 0.15  -- ... falling to this at the edge of hearing
M.FIRE_CONFIDENCE = 0.5        -- a unit under fire knows roughly where it came from
M.UNIT_RADIO_REPEAT_S = 12     -- s: one unit repeats the same call at most this often
M.DISPATCH_REPEAT_S = 60       -- s: dispatch's "armed suspect" broadcast at most this often
M.SELFTEST_TAG = "selftest:"

-- Damage points of one round in a police car, by what it broke (effect kinds from pog_lib/vehicle_hits).
M.DAMAGE = { engine = 40, radiator = 30, oilPan = 25, oilRadiator = 20, fuelTank = 30, tire = 30, glass = 4,
  other = 3 }
M.DISABLE_AT = 150             -- points that put a unit out of the pursuit (x chase.unitToughness)

--- A new gunfire record. lastThreatT: time of the last shot or hit the police perceived (use of force).
function M.new()
  return { shots = 0, perceived = 0, unitHits = 0, lastSaid = {}, lastDispatch = -math.huge, lastShotT = nil,
    damage = {}, disabled = 0, lastThreatT = nil }
end

--- Does this shot (or hit) count as the player's gunfire? shot = { shooterId, tag }.
function M.counts(shot, playerId)
  if type(shot) ~= "table" or playerId == nil or shot.shooterId ~= playerId then
    return false
  end
  local tag = shot.tag
  return not (type(tag) == "string" and tag:sub(1, #M.SELFTEST_TAG) == M.SELFTEST_TAG)
end

--- Hearing range of a weapon for one unit, m.
function M.hearRange(weaponId, siren)
  local r = M.HEAR_M[M.WEAPON_CLASS[weaponId] or M.DEFAULT_CLASS]
  return siren and r * M.SIREN_HEAR_FACTOR or r
end

local function dist(a, b)
  local dx, dy, dz = a.x - b.x, a.y - b.y, (a.z or 0) - (b.z or 0)
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Queue a call unless this speaker made the same call recently.
local function call(gf, out, t, speaker, key, priority, repeatS)
  local k = speaker .. ":" .. key
  local last = gf.lastSaid[k]
  if last and t - last < repeatS then
    return
  end
  gf.lastSaid[k] = t
  out.radio[#out.radio + 1] = { speaker = speaker, key = key, priority = priority }
end

local function dispatchCall(gf, out, t)
  if t - gf.lastDispatch >= M.DISPATCH_REPEAT_S then
    gf.lastDispatch = t
    out.radio[#out.radio + 1] = { speaker = M.DISPATCH, key = "armedSuspect", priority = 3 }
  end
end

local function newResult()
  return { offenses = {}, radio = {}, sawBy = {}, heardBy = {} }
end

--- A shot by the player. shot = weapons.shot payload ({ origin, weapon, shooterId, tag }); call
-- M.counts first. ctx = { rand = function() -> [0, 1) } (placement error of a heard shot).
-- Returns nil when no unit perceived it, else the result described in the header.
function M.shot(gf, t, shot, units, ctx)
  gf.shots = gf.shots + 1
  gf.lastShotT = t
  if type(shot.origin) ~= "table" then
    return nil
  end
  local out = newResult()
  local closest, closestD, closestRange
  for _, u in ipairs(units or {}) do
    if u.pos then
      local d = dist(u.pos, shot.origin)
      local range = M.hearRange(shot.weapon, u.siren)
      if u.seesShooter then
        out.sawBy[#out.sawBy + 1] = u.id
      elseif d <= range then
        out.heardBy[#out.heardBy + 1] = u.id
        if not closestD or d < closestD then
          closest, closestD, closestRange = u, d, range
        end
      end
    end
  end
  if #out.sawBy == 0 and #out.heardBy == 0 then
    return nil
  end
  gf.perceived = gf.perceived + 1
  gf.lastThreatT = t
  out.offenses[1] = "shotsFired"
  if #out.sawBy > 0 then
    local seer
    for _, u in ipairs(units) do
      if u.id == out.sawBy[1] then seer = u end
    end
    out.alert = { pos = { x = shot.origin.x, y = shot.origin.y, z = shot.origin.z }, confidence = 1,
      source = seer.callsign, saw = true }
    call(gf, out, t, seer.callsign, "shotsFired", 4, M.UNIT_RADIO_REPEAT_S)
  else
    local rand = (ctx and ctx.rand) or function() return 0.5 end
    local err = math.max(M.HEARD_ERROR_MIN_M, M.HEARD_ERROR * closestD) * rand()
    local ang = rand() * 2 * math.pi
    local near = 1 - closestD / closestRange
    out.alert = {
      pos = { x = shot.origin.x + err * math.cos(ang), y = shot.origin.y + err * math.sin(ang), z = shot.origin.z },
      confidence = M.HEARD_CONFIDENCE_MIN + (M.HEARD_CONFIDENCE_MAX - M.HEARD_CONFIDENCE_MIN) * near,
      source = closest.callsign, saw = false,
    }
    call(gf, out, t, closest.callsign, "shotsHeard", 3, M.UNIT_RADIO_REPEAT_S)
  end
  dispatchCall(gf, out, t)
  return out
end

--- Damage points of one round, from the effects the car reported.
function M.roundDamage(effects)
  local d = 0
  for _, e in ipairs(effects or {}) do
    local key
    if e.type == "engineDamage" then key = "engine"
    elseif e.type == "puncture" then key = "tire"
    elseif e.type == "glassCrack" or e.type == "glassShatter" then key = "glass"
    elseif e.kind == "fuelTank" or e.kind == "radiator" or e.kind == "oilPan" or e.kind == "oilRadiator" then
      key = e.kind
    end
    if key then d = d + M.DAMAGE[key] end
  end
  return d > 0 and d or M.DAMAGE.other
end

--- Forget a unit's damage (its car went back to the pool, repaired).
function M.forgetUnit(gf, id)
  gf.damage[id] = nil
end

--- A round of the player's that reached something. hit = weapons.hit payload ({ kind, vehId, shooterId,
-- tag, effects }); call M.counts first. Only hits on a police car count here.
-- ctx = { shooterPos, toughness (default 1), dropOut (default true) }.
function M.hit(gf, t, hit, units, ctx)
  if type(hit) ~= "table" or hit.kind ~= "vehicle" or hit.vehId == nil then
    return nil
  end
  local unit
  for _, u in ipairs(units or {}) do
    if u.id == hit.vehId then unit = u end
  end
  if not unit then
    return nil
  end
  gf.unitHits = gf.unitHits + 1
  gf.lastThreatT = t
  local out = newResult()
  out.hitUnit = unit.id
  out.offenses[1] = "shotsFired"
  out.offenses[2] = "shootingAtPolice"
  local pos = ctx and ctx.shooterPos
  if pos then
    out.alert = { pos = { x = pos.x, y = pos.y, z = pos.z }, confidence = unit.seesShooter and 1 or M.FIRE_CONFIDENCE,
      source = unit.callsign, saw = unit.seesShooter == true }
  end
  if unit.seesShooter then out.sawBy[1] = unit.id else out.heardBy[1] = unit.id end
  local before = gf.damage[unit.id] or 0
  out.damage = M.roundDamage(hit.effects)
  out.unitDamage = before + out.damage
  gf.damage[unit.id] = out.unitDamage
  local limit = M.DISABLE_AT * ((ctx and ctx.toughness) or 1)
  if (ctx == nil or ctx.dropOut ~= false) and before < limit and out.unitDamage >= limit then
    out.disabled = true
    gf.disabled = gf.disabled + 1
    out.radio[#out.radio + 1] = { speaker = unit.callsign, key = "unitDown", priority = 4 }
  else
    call(gf, out, t, unit.callsign, "takingFire", 4, M.UNIT_RADIO_REPEAT_S)
  end
  dispatchCall(gf, out, t)
  return out
end

--- Counters for the status page.
function M.status(gf)
  return { shots = gf.shots, perceived = gf.perceived, unitHits = gf.unitHits, lastShotT = gf.lastShotT,
    disabled = gf.disabled, lastThreatT = gf.lastThreatT }
end

return M
