-- pog_parts_lights: the blackout switch and strobes POG items (GE side).
--
-- Keys (Options > Controls > Gameplay, "POG lights: ..."): pog_lights_blackout toggles every outside
-- light off, brake lights and daytime running lights included; pog_lights_strobes toggles the strobes
-- (rear: brake lights flash left/right with hidden white flashers in the taillights; all: the
-- headlights too). Each works only while its item is fitted in Ctrl+W > POG. The vehicle extension
-- pog_lights shows the light overrides to the car's lights every frame (pog_lib/car_lights).
--
-- For the police side: effects() says what is on, dazzle(pose) gives the mild strobe effect on a
-- police driver at that pose (0..0.35; pog_lib/car_lights). The chase decides what to do with it.
--
-- Listens: "parts.loadoutChanged".

local L = require("pog_lib/car_lights")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_adapter", "pog_parts_main" }

M.EXTENSION = "pog_lights"
local OWNER = "parts.lights"
local MESSAGE_S = 2.5

local state = { ctx = nil, vehId = nil, fitted = { blackout = false, strobe = nil }, blackout = false,
  strobe = false, sends = 0, toggles = 0 }

local function adapter() return rawget(_G, "pog_adapter") end

local function strobeMode()
  return (state.strobe and not state.blackout) and state.fitted.strobe or nil
end

local function send()
  if not state.vehId then return end
  state.sends = state.sends + 1
  adapter().callVehicleExtensionEnsure(state.vehId, M.EXTENSION, "set",
    { blackout = state.blackout, strobe = strobeMode() })
end

local function say(text)
  adapter().uiMessage(text, MESSAGE_S, "pog_lights")
end

local function onLoadout(e)
  if type(e) ~= "table" then return end
  local lo = type(e.loadout) == "table" and e.loadout or {}
  local changedCar = e.vehId ~= state.vehId
  state.vehId = e.vehId
  state.fitted.blackout = lo.blackout ~= nil
  state.fitted.strobe = L.MODES[lo.strobes] and lo.strobes or nil
  local was = state.blackout or state.strobe
  if changedCar then state.blackout, state.strobe = false, false end
  if not state.fitted.blackout then state.blackout = false end
  if not state.fitted.strobe then state.strobe = false end
  -- A respawn is a new vehicle VM without our extension: send again if anything is on.
  if state.blackout or state.strobe or (was and not changedCar) or e.respawned then send() end
end

function M.toggleBlackout()
  if not state.ctx then return false end
  if not state.fitted.blackout then
    say("No blackout switch fitted (Ctrl+W > POG > Blackout switch)")
    return false
  end
  state.blackout = not state.blackout
  state.toggles = state.toggles + 1
  send()
  say(state.blackout and "Blackout ON: all outside lights off, DRLs and brake lights too" or "Blackout off")
  return state.blackout
end

function M.toggleStrobes()
  if not state.ctx then return false end
  if not state.fitted.strobe then
    say("No strobes fitted (Ctrl+W > POG > Strobes)")
    return false
  end
  state.strobe = not state.strobe
  state.toggles = state.toggles + 1
  send()
  if state.strobe and state.blackout then
    say("Strobes armed (they stay dark while the blackout is on)")
  else
    say(state.strobe and "Strobes ON" or "Strobes off")
  end
  return state.strobe
end

-- What is on right now: { blackout = bool, strobe = "rear" | "all" | nil }.
function M.effects()
  return { blackout = state.blackout, strobe = strobeMode() }
end

-- Strobe dazzle on a police driver at `pose` ({ pos, dir }): 0..L.DAZZLE_MAX.
function M.dazzle(pose)
  local mode = strobeMode()
  if not mode or not state.vehId then return 0 end
  local me = adapter().pose(state.vehId)
  return me and L.dazzle(me, pose, mode) or 0
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.vehId, state.blackout, state.strobe = nil, false, false
  state.fitted = { blackout = false, strobe = nil }
  local main = rawget(_G, "pog_parts_main")
  ctx.events.on(main.LOADOUT_EVENT, onLoadout, OWNER)
  local current = main.loadout()
  if current then onLoadout({ vehId = adapter().playerVehicleId(), loadout = current }) end
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  state.blackout, state.strobe, state.vehId = false, false, nil
end

function M.pogStop(ctx)
  if not state.ctx then return end
  ctx = ctx or state.ctx
  ctx.events.offOwner(OWNER)
  if state.blackout or state.strobe then
    state.blackout, state.strobe = false, false
    send()
  end
  state.ctx = nil
end

function M.pogStatus()
  return { running = state.ctx ~= nil, vehId = state.vehId, fitted = { blackout = state.fitted.blackout,
    strobe = state.fitted.strobe }, blackout = state.blackout, strobe = strobeMode(), sends = state.sends,
    toggles = state.toggles }
end

return M
