#!/usr/bin/env luajit
-- Writes mod/vehicles/common/pog/pog_kit.jbeam from the POG item catalogue (pog_parts_kit).
-- Run from the repo root after changing the catalogue:
--   luajit tools/make_pog_parts.lua
-- tests/spec/parts_kit_spec.lua fails while the committed file is out of date.

local kit = dofile("mod/lua/ge/extensions/pog/parts/kit.lua")

local OUT = "mod/vehicles/common/pog/pog_kit.jbeam"
local f = assert(io.open(OUT, "w"))
f:write(kit.jbeamText(kit.items()))
f:close()
print("wrote " .. OUT)
