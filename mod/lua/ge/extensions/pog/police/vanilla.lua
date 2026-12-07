-- pog_police_vanilla: switches vanilla police fully off while the mod is on, and back after.
--
-- Three layers, because vanilla police come from three places:
--   1. gameplay_police.enabled = false stops vanilla pursuits, arrests and roadblocks
--      [verified in M0]. Re-applied on every level load (vanilla resets on level end).
--   2. Traffic police: gameplay_police registers a "police" special-vehicle provider with
--      gameplay_traffic on the hook onTrafficSpecialVehiclesProviders. Hooks run in
--      extension name order, so our handler (pog_...) runs after gameplay_police's and
--      unregisters the provider: new traffic spawns no police cars. [unverified]
--   3. Police cars already in traffic (traffic spawned before the mod was switched on, or
--      layer 2 not taking effect): a 1 Hz sweep removes any traffic vehicle whose role is
--      "police" from traffic and deletes it. [unverified: removeTraffic]
--
-- pogStop restores gameplay_police.enabled. The provider is registered again by vanilla
-- the next time traffic is set up; deleted traffic police cars are not respawned (the
-- player can respawn traffic from the menu) — logged so it is never a surprise.

local M = {}

M.dependencies = { "pog_core_log", "pog_adapter" }

local SWEEP_HZ = 1
local SWEEP_BUDGET_MS = 0.5
local POLICE_ROLE = "police"
local PROVIDER = "police"

local state = {
  active = false,
  ctx = nil,
  savedEnabled = nil,   -- gameplay_police.enabled before we changed it (nil = module missing)
  providerRemovals = 0,
  removedCars = 0,
  lastSweepFound = 0,
}

local function adapter() return rawget(_G, "pog_adapter") end
local function log() return rawget(_G, "pog_core_log") end

local function isPoolCar(id)
  local pool = rawget(_G, "pog_police_pool")
  return type(pool) == "table" and type(pool.isPoolVehicle) == "function" and pool.isPoolVehicle(id)
end

local function disableVanillaPolice()
  local a = adapter()
  if a.vanillaPoliceEnabled() ~= nil then
    a.setVanillaPoliceEnabled(false)
  end
end

local function removeProvider()
  local ok, err = adapter().unregisterTrafficProvider(PROVIDER)
  if ok then
    state.providerRemovals = state.providerRemovals + 1
  else
    log().warn("vanilla", "could not remove the traffic police provider: %s", tostring(err))
  end
end

-- Remove every traffic vehicle with the police role. Returns how many were found.
function M.sweep()
  if not state.active then
    return 0
  end
  local data = adapter().trafficData()
  if not data then
    return 0
  end
  local found = {}
  for id, entry in pairs(data) do
    if type(entry) == "table" and entry.roleName == POLICE_ROLE and not isPoolCar(id) then
      found[#found + 1] = id
    end
  end
  for _, id in ipairs(found) do
    adapter().removeFromTraffic(id)
    local ok, err = adapter().deleteVehicle(id)
    if ok then
      state.removedCars = state.removedCars + 1
      log().info("vanilla", "removed vanilla traffic police car %s", tostring(id))
    else
      log().warn("vanilla", "could not delete traffic police car %s: %s", tostring(id), tostring(err))
    end
  end
  state.lastSweepFound = #found
  return #found
end

-- Subsystem ------------------------------------------------------------------------------------

function M.pogStart(ctx)
  state.ctx = ctx
  state.active = true
  state.savedEnabled = adapter().vanillaPoliceEnabled()
  disableVanillaPolice()
  removeProvider()
  ctx.scheduler.every("vanilla.sweep", SWEEP_HZ, M.sweep, { owner = "vanilla", budgetMs = SWEEP_BUDGET_MS })
  log().info("vanilla", "vanilla police off (was %s)", tostring(state.savedEnabled))
end

function M.pogLevelReady()
  disableVanillaPolice()
  M.sweep()
end

function M.pogStop(ctx)
  if not state.active then
    return
  end
  state.active = false
  ctx.scheduler.cancelOwner("vanilla")
  if state.savedEnabled ~= nil then
    adapter().setVanillaPoliceEnabled(state.savedEnabled)
  end
  if state.removedCars > 0 then
    log().info("vanilla", "vanilla police restored; %d traffic police cars were removed this session and "
      .. "come back when traffic is respawned", state.removedCars)
  else
    log().info("vanilla", "vanilla police restored")
  end
end

function M.pogStatus()
  return {
    active = state.active, savedEnabled = state.savedEnabled, vanillaEnabledNow = adapter().vanillaPoliceEnabled(),
    providerRemovals = state.providerRemovals, removedCars = state.removedCars, lastSweepFound = state.lastSweepFound,
  }
end

-- BeamNG hooks ---------------------------------------------------------------------------------

-- gameplay_traffic asks providers to register while setting up traffic.
function M.onTrafficSpecialVehiclesProviders()
  if state.active then
    removeProvider()
  end
end

function M.onTrafficStarted()
  if state.active then
    M.sweep()
  end
end

function M.onTrafficVehicleAdded()
  if state.active and state.ctx then
    -- Not inside the traffic system's own loop: sweep on the next frame.
    state.ctx.scheduler.nextFrame(M.sweep, { owner = "vanilla", name = "vanilla.sweepAdded" })
  end
end

-- Test hook.
function M._state() return state end

return M
