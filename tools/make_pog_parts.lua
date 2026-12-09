#!/usr/bin/env luajit
-- Writes the generated POG jbeam files. Run from the repo root after changing their data:
--   luajit tools/make_pog_parts.lua
-- mod/vehicles/common/pog/pog_kit.jbeam    from the POG item catalogue (pog_parts_kit)
-- mod/vehicles/common/pog/pog_wheels.jbeam from tools/beadlock_wheels.lua (beadlock drag wheels)
-- mod/vehicles/common/licenseplates/pog/*.sktemplate.json from pog_lib/plate_design (street plates)
-- tests/spec/parts_kit_spec.lua, beadlock_wheels_spec.lua and plate_design_spec.lua fail while a committed file
-- is out of date.

local kit = dofile("mod/lua/ge/extensions/pog/parts/kit.lua")
local wheels = dofile("tools/beadlock_wheels.lua")
local plates = dofile("mod/lua/common/pog_lib/plate_design.lua")

local function write(path, text)
  local f = assert(io.open(path, "w"))
  f:write(text)
  f:close()
  print("wrote " .. path)
end

write("mod/vehicles/common/pog/pog_kit.jbeam", kit.jbeamText(kit.items()))
write(wheels.OUT, wheels.jbeamText())
for _, id in ipairs(plates.DESIGN_ORDER) do
  write("mod/" .. plates.path(id), plates.fileText(id))
end
