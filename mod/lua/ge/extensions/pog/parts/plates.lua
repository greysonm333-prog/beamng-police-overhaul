-- pog_parts_plates: the POG plate choices. Pure logic, no engine calls.
--
-- "No plate" hides the car's own plates; "QUIET" puts that text on them. Only "no plate" gives
-- the police a reason to stop the player (Greyson, 2026-12-08); the chase reads it from
-- pog_parts_main.loadout().plate == "none".
--
-- Hiding works on every car without knowing its parts: vanilla marks plate holder parts with a
-- slot type containing "_licenseplate" (vanilla jbeam/sections/licenseplatesSkins.lua); we match any
-- slot type containing "licenseplate" except plate designs, since the first in-game run hid nothing
-- on etkc. Parts that only carry a licenseplateFormat (e.g. a bumper with the plate) are left alone.
-- pog_parts_main notes those part names as jbeam/io hands them out, and after
-- jbeam/tableSchema.process every flexbody row carries the name of the part it came from
-- (partOrigin, set by jbeam/slotSystem). hide() drops the flexbody rows of plate parts; the
-- loader already skips disabled rows, so gaps in the row list are normal.
-- Unverified in game. Cars whose plate is modelled into a bumper mesh keep it.
--
--   plates.isPlatePart(part)            -- true for a plate holder part
--   plates.apply(vehicle, platePartSet) -- { hidden = n } or nil when the car has no pogPlates.hide
--   plates.flipMeshes(vehicle, platePartSet) -- mesh names of the plates for the flip plate, or nil
--
-- Flip plate: the car keeps its plates; pog_parts_flip hides and shows their meshes live with
-- setMeshAlpha (no respawn). flipMeshes() also stores the list in vehicle.pogPlates.meshes so it
-- travels with the spawned car's data.

local M = {}

M.PLATE_SLOT_MARK = "licenseplate"   -- vanilla tests "_licenseplate"; looser, as etkc hid 0 in game
M.DESIGN_SLOT_MARK = "licenseplate_design"

local function matches(slotType)
  return type(slotType) == "string" and slotType:find(M.PLATE_SLOT_MARK, 1, true) ~= nil
    and slotType:find(M.DESIGN_SLOT_MARK, 1, true) == nil
end

function M.isPlatePart(part)
  if type(part) ~= "table" then return false end
  local st = part.slotType
  if type(st) == "table" then
    for _, s in ipairs(st) do
      if matches(s) then return true end
    end
    return false
  end
  return matches(st)
end

-- Text the plate choice puts on the car's plates, or nil.
function M.text(vehiclePogPlates)
  local t = type(vehiclePogPlates) == "table" and vehiclePogPlates.text or nil
  return type(t) == "string" and t ~= "" and t or nil
end

function M.apply(vehicle, platePartSet)
  if type(vehicle) ~= "table" or type(vehicle.pogPlates) ~= "table" or vehicle.pogPlates.hide ~= true then
    return nil
  end
  local hidden = 0
  local rows = type(vehicle.flexbodies) == "table" and vehicle.flexbodies or {}
  local drop = {}
  for k, row in pairs(rows) do
    if type(row) == "table" and type(row.partOrigin) == "string" and platePartSet[row.partOrigin] then
      drop[#drop + 1] = k
    end
  end
  for _, k in ipairs(drop) do
    rows[k] = nil
    hidden = hidden + 1
  end
  return { hidden = hidden }
end

function M.flipMeshes(vehicle, platePartSet)
  if type(vehicle) ~= "table" or type(vehicle.pogPlates) ~= "table" or vehicle.pogPlates.flip ~= true then
    return nil
  end
  local list, seen = {}, {}
  for _, row in pairs(type(vehicle.flexbodies) == "table" and vehicle.flexbodies or {}) do
    if type(row) == "table" and type(row.mesh) == "string" and type(row.partOrigin) == "string"
        and platePartSet[row.partOrigin] and not seen[row.mesh] then
      seen[row.mesh] = true
      list[#list + 1] = row.mesh
    end
  end
  table.sort(list)
  vehicle.pogPlates.meshes = list
  return list
end

return M
