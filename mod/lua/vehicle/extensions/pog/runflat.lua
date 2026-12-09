-- pog_runflat: run-flat tyres (vehicle VM of the player's car).
--
-- Loaded on demand by the GE subsystem pog_parts_tires:
--   if not pog_runflat then extensions.load("pog_runflat") end
--   if pog_runflat then pog_runflat.set(true) end
-- Every frame, for each tyre: remember its normal pressure while healthy; once it drops below half of
-- that, hold it there until its run-flat distance is used up (pog_lib/runflat). This runs after
-- vanilla wheels.updateGFX (lua/vehicle/main.lua order), so a spike strip puncture leak, the bullet
-- system's slow leak and a one-beam deflateTire all end at our hold pressure for the frame.
--
-- Vanilla calls [verified in code, 0.40.6 wheels.lua/beamstate.lua use them the same way; unverified in
-- game from an extension]: wheels.wheels[i].pressureGroup / .startingPressure / .name,
-- v.data.pressureGroups, obj:getGroupPressure, obj:setGroupPressure, electrics.values.airspeed,
-- guihooks.message(text, seconds, category).

-- luacheck: read globals wheels electrics v obj guihooks

local R = require("pog_lib/runflat")

local M = {}

local MILES_PER_M = 1 / 1609.344
local MAX_PLAUSIBLE_START = 1e6   -- Pa; vanilla's fallback startingPressure is not a real reading

local state = { enabled = false, tires = {}, saves = 0 }

local function say(text)
  if guihooks and guihooks.message then pcall(guihooks.message, text, 6, "pog_runflat") end
end

local function groupOf(wd)
  local pgs = v and v.data and v.data.pressureGroups
  return wd and wd.pressureGroup and pgs and pgs[wd.pressureGroup] or nil
end

function M.set(on)
  state.enabled = on == true
  state.tires = {}
end

function M.status()
  local out = { enabled = state.enabled, saves = state.saves, tires = {} }
  for wid, t in pairs(state.tires) do
    out.tires[#out.tires + 1] = { wheel = wid, running = t.running, spent = t.spent, leftM = R.left(t) }
  end
  return out
end

function M.updateGFX(dt)
  if not state.enabled or type(wheels) ~= "table" or type(wheels.wheels) ~= "table" then return end
  local speed = electrics and electrics.values and electrics.values.airspeed or 0
  for wid, wd in pairs(wheels.wheels) do
    local pg = groupOf(wd)
    if pg then
      local okP, p = pcall(obj.getGroupPressure, obj, pg)
      if okP and type(p) == "number" then
        local gauge = p - R.ATMOSPHERE
        local t = state.tires[wid]
        if not t then
          local start = tonumber(wd.startingPressure)
          t = R.newTire((start and start < MAX_PLAUSIBLE_START) and (start - R.ATMOSPHERE) or 0)
          state.tires[wid] = t
        end
        R.observe(t, gauge)
        local wasRunning = t.running
        local action, target = R.tick(t, gauge, speed, dt)
        if action == "hold" then
          if gauge < target then pcall(obj.setGroupPressure, obj, pg, R.ATMOSPHERE + target) end
          if not wasRunning then
            state.saves = state.saves + 1
            say(string.format("Run-flat holding the %s tyre: about %d miles left", tostring(wd.name or wid),
              math.floor(R.BUDGET_M * MILES_PER_M + 0.5)))
          end
        elseif action == "release" then
          pcall(obj.setGroupPressure, obj, pg, R.ATMOSPHERE + target)
          say(string.format("Run-flat %s tyre is done: it is going flat", tostring(wd.name or wid)))
        end
      end
    end
  end
end

function M.onReset()
  state.tires = {}
end

return M
