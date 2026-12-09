-- pog_parts_tires: the run-flat tyres POG item (GE side). With "Run-flat tyres" fitted in
-- Ctrl+W > POG, the vehicle extension pog_runflat is switched on in the player's car (again after
-- each respawn, which is a new vehicle VM) and off when the item is removed.
--
-- Listens: "parts.loadoutChanged".

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_adapter", "pog_parts_main" }

M.EXTENSION = "pog_runflat"
M.ITEM = "tires"
M.RUNFLAT = "runflat"
local OWNER = "parts.tires"

local state = { ctx = nil, vehId = nil, on = false, sends = 0 }

local function adapter() return rawget(_G, "pog_adapter") end

local function send(vehId, on)
  if not vehId then return end
  state.sends = state.sends + 1
  adapter().callVehicleExtensionEnsure(vehId, M.EXTENSION, "set", on)
end

local function onLoadout(e)
  if type(e) ~= "table" then return end
  local want = type(e.loadout) == "table" and e.loadout[M.ITEM] == M.RUNFLAT
  local sameCar = e.vehId == state.vehId
  if state.on and not want and sameCar then send(state.vehId, false) end
  if want and (not state.on or not sameCar or e.respawned) then send(e.vehId, true) end
  state.vehId, state.on = e.vehId, want
end

function M.pogStart(ctx)
  state.ctx, state.vehId, state.on = ctx, nil, false
  local main = rawget(_G, "pog_parts_main")
  ctx.events.on(main.LOADOUT_EVENT, onLoadout, OWNER)
  local current = main.loadout()
  if current then onLoadout({ vehId = adapter().playerVehicleId(), loadout = current }) end
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  state.vehId, state.on = nil, false
end

function M.pogStop(ctx)
  if not state.ctx then return end
  ctx = ctx or state.ctx
  ctx.events.offOwner(OWNER)
  if state.on then send(state.vehId, false) end
  state.ctx, state.on = nil, false
end

function M.pogStatus()
  return { running = state.ctx ~= nil, vehId = state.vehId, runflat = state.on, sends = state.sends }
end

return M
