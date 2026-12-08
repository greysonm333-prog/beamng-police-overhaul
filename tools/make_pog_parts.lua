#!/usr/bin/env luajit
-- Writes mod/vehicles/common/pog/pog_kit.jbeam from the POG item catalogue (pog_parts_kit) and
-- the player gun pool (pog_lib/ballistics_data). Run from the repo root after changing either:
--   luajit tools/make_pog_parts.lua
-- tests/spec/parts_kit_spec.lua fails while the committed file is out of date.

package.path = "./mod/lua/common/?.lua;" .. package.path
local kit = dofile("mod/lua/ge/extensions/pog/parts/kit.lua")
local data = require("pog_lib/ballistics_data")

local OUT = "mod/vehicles/common/pog/pog_kit.jbeam"
local f = assert(io.open(OUT, "w"))
f:write(kit.jbeamText(kit.items(data)))
f:close()
print("wrote " .. OUT)
