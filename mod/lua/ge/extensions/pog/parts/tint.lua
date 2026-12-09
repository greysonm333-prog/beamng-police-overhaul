-- pog_parts_tint: window tint on every car (POG item "Window tint"). Pure logic, no engine calls.
--
-- Vanilla cars name each window's glass material right in their flexbody rows: a modifier row sets
-- deformGroup (e.g. "doorglass_FL_break") and deformMaterialBase (e.g. "pickup_glass"), and the
-- engine swaps it to deformMaterialDamaged when the window breaks. Read from the 0.40.6 game files
-- (pickup, barstow, roamer, 2026-12-09). Only a few cars ship a tint skin of their own
-- ("<car>_glass.skin_glass.tint"), so we bring our own tinted glass materials (pog_tint_<level>,
-- mod/vehicles/common/pog/main.materials.json) and point the window rows at them while the car loads.
--
-- Which rows: deformGroup names a window (WINDOW_GROUPS; "backlight" is the rear window), the
-- windshield only with opts.windshield, never lights ("headlightglass", "taillight", "signal"...).
-- Only the outer glass is tinted (base material without "_int"), as vanilla tint skins do: the
-- inner mesh tinted too would darken twice. Damaged glass keeps the vanilla shattered look.
--
-- How the tinted material is put on [unverified in game which one the engine honours; setting
-- parts.tintMethod]: "override" adds materialOverride { base -> tint } to the row (vanilla meshs.lua
-- applies it per flexbody), "base" sets deformMaterialBase to the tint, "both" does both.
--
--   tint.apply(vehicle, { windshield = false, method = "override" }) -- { tinted = n, level } or nil

local M = {}

M.LEVELS = { light = "pog_tint_light", dark = "pog_tint_dark", limo = "pog_tint_limo" }
M.METHODS = { override = true, base = true, both = true }

-- Lua patterns on the lower-case deformGroup.
M.WINDOW_GROUPS = { "doorglass", "sideglass", "quarterglass", "backlight", "rearglass", "rearwindow",
  "tailgateglass", "hatchglass", "campershell_glass", "ventglass", "windowglass", "sunroof" }
M.WINDSHIELD_GROUP = "windshield"
M.NOT_GLASS = { "invisible", "mirror", "lightglass", "_dmg", "_int" }

local function anyIn(s, list)
  for _, p in ipairs(list) do
    if s:find(p, 1, true) then return true end
  end
  return false
end

-- True when a flexbody row is the outer glass of a window we tint.
function M.isWindowRow(row, windshield)
  if type(row) ~= "table" then return false end
  local group, base = row.deformGroup, row.deformMaterialBase
  if type(group) ~= "string" or group == "" or type(base) ~= "string" or base == "" then return false end
  group, base = group:lower(), base:lower()
  if not base:find("glass", 1, true) and not base:find("windshield", 1, true) then return false end
  if anyIn(base, M.NOT_GLASS) then return false end
  if group:find(M.WINDSHIELD_GROUP, 1, true) then return windshield == true end
  return anyIn(group, M.WINDOW_GROUPS)
end

function M.apply(vehicle, opts)
  if type(vehicle) ~= "table" or type(vehicle.pogTint) ~= "table" then return nil end
  local level = vehicle.pogTint.level
  local material = M.LEVELS[level]
  if not material then return nil end
  opts = opts or {}
  local method = M.METHODS[opts.method] and opts.method or "override"
  local tinted = 0
  for _, row in pairs(type(vehicle.flexbodies) == "table" and vehicle.flexbodies or {}) do
    if M.isWindowRow(row, opts.windshield) then
      local base = row.deformMaterialBase
      if method ~= "base" then
        local list = type(row.materialOverride) == "table" and row.materialOverride or {}
        list[#list + 1] = { base, material }
        row.materialOverride = list
      end
      if method ~= "override" then row.deformMaterialBase = material end
      tinted = tinted + 1
    end
  end
  return { tinted = tinted, level = level, method = method }
end

return M
