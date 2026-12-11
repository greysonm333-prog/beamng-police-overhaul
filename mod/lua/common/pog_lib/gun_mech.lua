--- Gun handling sounds: which recorded event plays when during a reload, after a shot, on a dry trigger and
-- when a gun is drawn, and which spent case drops after a shot (pure, unit-tested).
--
-- Recordings: tools/import_gun_mech.py cuts real handling sounds (Free Firearm Sound Library, CC0) into
-- mech_<set>_<event>.ogg; set = the gun's sound id (ballistics_data WEAPONS[id].sound). Until 2026-12-11 the mod
-- played the game's turn-signal clicks as placeholders. A set's events tell how the gun works:
--   magazine guns  out (old magazine out), insert (fresh one in), rack (slide or bolt sent home: only after the
--                  gun ran empty, its slide or bolt locked back), dry
--   pump shotgun   load (one shell into the tube, per missing shell), pump (after every shot; and to chamber
--                  after loading an empty gun), dry
--   revolver       open (cylinder out), load (per missing round), close, dry; its cases leave on reload, not
--                  after each shot
--   break-open     open, load (per missing shell), close, dry (sawed-off)
--   heavy          load, rack, dry
local Data = require("pog_lib/gun_mech_data")
local D = require("pog_lib/ballistics_data")

local M = {}

M.PUMP_AFTER_SHOT_S = 0.22   -- s after a pump shotgun's shot to its pump stroke
M.MAX_LOADS = 6              -- shells or rounds heard one by one at most (a reload is short in this game)
M.EJECT_SPACING_S = 0.05     -- revolver: cases dropping out of the cylinder, this far apart

-- Spent case per round (pog_lib/impact_sound names); revolvers keep theirs until the reload.
local CASE = {
  ["9mm"] = "brass_small", ["40sw"] = "brass_small", ["38spl"] = "brass_small",
  ["556"] = "brass_large", ["762x39"] = "brass_large", ["308"] = "brass_large", ["50bmg"] = "brass_large",
  ["00buck"] = "shell", slug = "shell",
}

--- Handling set of a weapon (its sound id) or nil when there is no recording for it.
function M.setOf(weaponId)
  local w = D.WEAPONS[weaponId]
  local set = w and w.sound or weaponId
  return Data.LENGTH[set] and set or nil
end

--- File and audible length of an event of a set, nil when the set has no such event.
function M.file(set, event)
  local lens = set and Data.LENGTH[set]
  local len = lens and lens[event]
  if not len then return nil end
  return Data.DIR .. "mech_" .. set .. "_" .. event .. ".ogg", len
end

local function has(set, event) return M.file(set, event) ~= nil end

--- How a set works: "pump", "revolver", "break", "magazine" or "single" (load and rack only).
function M.kind(set)
  if has(set, "pump") then return "pump" end
  if has(set, "open") and has(set, "close") then
    return set == "revolver" and "revolver" or "break"
  end
  if has(set, "out") and has(set, "insert") then return "magazine" end
  return "single"
end

--- The events of a reload, in order: list of { t (s from the start), event }. reloadS = the reload time,
-- missing = rounds to put in, empty = the gun ran dry (its slide or bolt is locked back / nothing chambered).
-- Every event lands inside the reload time.
function M.reloadSteps(set, reloadS, missing, empty)
  local steps = {}
  local function add(share, event)
    if has(set, event) then steps[#steps + 1] = { t = share * reloadS, event = event } end
  end
  local function loads(from, to, n)
    n = math.max(1, math.min(M.MAX_LOADS, n or 1))
    for i = 1, n do add(from + (to - from) * (i - 1) / math.max(1, n - 1), "load") end
  end
  local kind = M.kind(set)
  if kind == "magazine" then
    add(0, "out")
    add(0.5, "insert")
    if empty then add(0.8, "rack") end
  elseif kind == "pump" then
    loads(0.05, empty and 0.6 or 0.8, missing)
    if empty then add(0.82, "pump") end
  elseif kind == "revolver" or kind == "break" then
    add(0, "open")
    loads(0.3, 0.7, missing)
    add(0.86, "close")
  else
    add(0.1, "load")
    add(0.7, "rack")
  end
  return steps
end

--- Event right after a shot (a pump shotgun's pump stroke) and its delay (s), or nil.
function M.afterShot(set)
  if M.kind(set) == "pump" then return "pump", M.PUMP_AFTER_SHOT_S end
  return nil
end

--- Event when the gun is drawn or switched to (the slide or bolt racked, a pump racked), or nil.
function M.drawEvent(set)
  if has(set, "rack") then return "rack" end
  if has(set, "pump") then return "pump" end
  if has(set, "close") then return "close" end
  return nil
end

--- Spent case dropped after each shot of a weapon (impact_sound name), nil for a revolver (cases stay in the
-- cylinder) and unknown rounds.
function M.caseAfterShot(weaponId)
  local w = D.WEAPONS[weaponId]
  if not w or M.kind(M.setOf(weaponId)) == "revolver" then return nil end
  return CASE[w.round]
end

--- Cases dropping on a reload (a revolver's whole cylinder): how many and which sound, or 0.
function M.casesOnReload(weaponId, fired)
  local w = D.weapon(weaponId)
  if not w or M.kind(M.setOf(weaponId)) ~= "revolver" then return 0, nil end
  return math.max(0, math.min(w.magazine or 0, fired or 0)), CASE[w.round]
end

return M
