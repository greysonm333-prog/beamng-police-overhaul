-- pog_lights: vehicle-side blackout switch and strobes (vehicle VM of the player's car).
--
-- Loaded on demand by the GE subsystem pog_parts_lights:
--   if not pog_lights then extensions.load("pog_lights") end
--   if pog_lights then pog_lights.set({ blackout = true, strobe = "rear" }) end
-- Each frame it writes the electrics values (pog_lib/car_lights) after vanilla electrics have run
-- and before the lights are drawn (lua/vehicle/main.lua order, 0.40.6). Blackout wins over strobes.
--
-- Vanilla calls: electrics.values [verified in code: vanilla electrics.lua writes the same keys in
-- its ignition-off handler]; extension updateGFX order [verified in code, main.lua]; the visible
-- result [unverified in game].

-- luacheck: read globals electrics

local L = require("pog_lib/car_lights")

local M = {}

local state = { blackout = false, strobe = nil, t = 0 }

function M.set(s)
  s = type(s) == "table" and s or {}
  state.blackout = s.blackout == true
  state.strobe = L.MODES[s.strobe] and s.strobe or nil
  state.t = 0
end

function M.state()
  return { blackout = state.blackout, strobe = state.strobe }
end

function M.updateGFX(dt)
  if not state.blackout and not state.strobe then return end
  local values = electrics and electrics.values
  if type(values) ~= "table" then return end
  if state.blackout then
    L.blackout(values)
    return
  end
  state.t = state.t + (dt or 0)
  L.strobe(values, state.t, state.strobe)
end

return M
