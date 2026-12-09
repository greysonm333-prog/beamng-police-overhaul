--- Softer damage rules for the car the player drives (pure, unit-tested).
--
-- Greyson's pick 6 (2026-12-09): police rounds damage the car you drive, "tuned so two hits don't end your
-- run". A round is traced through the player's car exactly like through any other (pog_lib/vehicle_hits);
-- this module then rewrites the damaging effects of that one hit by a profile (setting weapons.policeDamage):
--
--   full    no change: the player's car takes what police cars take;
--   normal  tyres only leak slowly and take tireTauScale times as long; the radiator, oil pan and oil cooler
--           shrug off their first hit(s) (leakHits) and leak from then on; an engine hit does engineScale of
--           the damage; a fuel tank hit is a leak that empties a full tank in fuelDrainS seconds per hole (up
--           to fuelMaxHoles holes) instead of vanilla's "all fuel gone in 60 s";
--   light   the same with more forgiving numbers.
--
-- Glass, lights, mirrors, dents and holes are never changed: the car looks as shot up as it is. Only a round
-- fired by someone else gets a profile (profileFor): the player shooting their own car gets full damage, and
-- so does every other car.
--
--   local out = T.temper(effects, profile, counters)   -- counters: one table per car, T.reset on repair
--
-- New effect types this produces (applied by the vehicle extension pog_ballistics):
--   { type = "spared", kind, hits, needed }            the part took a hit and holds (nothing to apply)
--   { type = "fuelLeak", kind = "fuelTank", storage, holes, drainS }   leak rate = capacity / drainS
-- Changed effects: puncture gets leak = "slow" and tauScale; engineDamage gets scale.
local M = {}

M.ENGINE_HIT_MAX_J = 400   -- J of one hit that count as engine damage at most (pog_ballistics caps there)
M.ENGINE_DEAD_J = 1000     -- J of counted engine damage that kill an engine (vanilla "main" damage 0.01)

M.PROFILES = {
  normal = {
    tireTauScale = 3,        -- x the slow-leak time (a 9 mm hole: ~75 s instead of ~25 s)
    leakHits = { radiator = 2, oilPan = 2, oilRadiator = 2 }, -- hit number from which the part leaks
    engineScale = 0.3,       -- share of the engine damage (about 9 solid hits instead of 3)
    fuelDrainS = 420,        -- s one hole takes to empty a full tank
    fuelMaxHoles = 3,        -- more holes than this do not leak faster
    fuelBreakHits = 3,       -- a tank we cannot leak slowly (no storage known) breaks at this hit
  },
  light = {
    tireTauScale = 6,
    leakHits = { radiator = 4, oilPan = 4, oilRadiator = 4 },
    engineScale = 0.15,
    fuelDrainS = 900,
    fuelMaxHoles = 2,
    fuelBreakHits = 6,
  },
}

--- Profile names for the setting, mildest damage first.
M.PROFILE_ORDER = { "light", "normal", "full" }

local function copy(e)
  local out = {}
  for k, v in pairs(e) do out[k] = v end
  return out
end

--- Profile name for one hit, or nil for full damage: victim and player are vehicle ids, shooter the id of
-- the car the round came from (nil = nobody's car), setting the weapons.policeDamage value.
function M.profileFor(victimId, playerId, shooterId, setting)
  if playerId == nil or victimId ~= playerId or shooterId == playerId then return nil end
  if not M.PROFILES[setting] then return nil end
  return setting
end

--- Forget a car's hit counts (repair, reset).
function M.reset(counters)
  for k in pairs(counters) do counters[k] = nil end
end

--- The effects of one hit under a profile. Returns `effects` itself when the profile changes nothing, else a
-- new list (the given effect tables are never modified). `counters` carries the car's hit counts between hits.
function M.temper(effects, profile, counters)
  local p = profile and M.PROFILES[profile]
  if not p then return effects end
  local out = {}
  for i, e in ipairs(effects) do
    local kind = e.kind
    if e.type == "puncture" then
      local c = copy(e)
      c.leak, c.tauScale = "slow", p.tireTauScale
      out[i] = c
    elseif e.type == "deformBeam" and p.leakHits[kind] then
      local key = "hits_" .. kind
      counters[key] = (counters[key] or 0) + 1
      if counters[key] < p.leakHits[kind] then
        out[i] = { type = "spared", kind = kind, hits = counters[key], needed = p.leakHits[kind] }
      else
        out[i] = e
      end
    elseif e.type == "engineDamage" then
      local c = copy(e)
      c.scale = p.engineScale
      out[i] = c
    elseif kind == "fuelTank" and (e.type == "breakBeam" or e.type == "breakGroup") then
      counters.fuelHoles = (counters.fuelHoles or 0) + 1
      if e.storage then
        local holes = math.min(counters.fuelHoles, p.fuelMaxHoles)
        out[i] = { type = "fuelLeak", kind = "fuelTank", storage = e.storage, holes = holes,
          drainS = p.fuelDrainS / holes }
      elseif counters.fuelHoles < p.fuelBreakHits then
        out[i] = { type = "spared", kind = kind, hits = counters.fuelHoles, needed = p.fuelBreakHits }
      else
        out[i] = e
      end
    else
      out[i] = e
    end
  end
  return out
end

-- What the driver is told, worst first. A part that held ("spared") and cosmetic hits say nothing.
local LINES = {
  { text = "Fuel tank hit: leaking", match = function(e)
    return e.type == "fuelLeak" or (e.kind == "fuelTank" and (e.type == "breakBeam" or e.type == "breakGroup"))
  end },
  { text = "Radiator hit: losing coolant", match = function(e)
    return e.type == "deformBeam" and e.kind == "radiator"
  end },
  { text = "Oil pan hit: losing oil", match = function(e)
    return e.type == "deformBeam" and (e.kind == "oilPan" or e.kind == "oilRadiator")
  end },
  { text = "Engine hit", match = function(e) return e.type == "engineDamage" end },
  { text = "Tire hit: losing air", match = function(e) return e.type == "puncture" end },
}

--- Short lines for the driver about the (tempered) effects of a hit, worst first, each at most once.
function M.describe(effects)
  local lines = {}
  for _, line in ipairs(LINES) do
    for _, e in ipairs(effects or {}) do
      if line.match(e) then
        lines[#lines + 1] = line.text
        break
      end
    end
  end
  return lines
end

return M
