-- pog_parts_main: the POG slot in the vanilla parts editor (Vehicle Config > Parts).
--
-- While the mod is on, every car loaded gets a top-level "POG" slot (pog_parts_kit has the
-- catalogue and the slot logic; pog_adapter.installJbeamPartHook does the engine side).
-- Inside it, one dropdown per POG item (docs/parts.md lists the planned items).
--
-- The player car's choices are read a few times a second. When they change (new car, part
-- swapped in the editor, which respawns the car), the loadout is announced so the systems
-- behind each item can react.
-- Event emitted: "parts.loadoutChanged" { vehId, loadout = { kit = bool, <item key> = choice } }.
-- Setting: parts.slot (add the POG slot to cars; takes effect on the next spawn or Ctrl+R).

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_parts_kit", "pog_parts_mount" }

M.SETTINGS = {
  ["parts.slot"] = { type = "boolean", default = true,
    description = "Add the POG slot to every car's parts menu (applies on the next spawn or vehicle reload)." },
}

M.LOADOUT_EVENT = "parts.loadoutChanged"

local POLL_HZ = 2          -- choices only change through the parts editor (a respawn), so 2 Hz is plenty
local POLL_BUDGET_MS = 0.5 -- one getVehicleData + a walk over ~100-300 slots
local OWNER = "parts"

local state = {
  ctx = nil, items = nil, hooked = false, hookError = nil, kitByCtx = nil,
  vehId = nil, signature = nil, loadout = nil, changes = 0, slotsAdded = 0, lastError = nil,
}

local function adapter() return rawget(_G, "pog_adapter") end
local function kit() return rawget(_G, "pog_parts_kit") end

local function logInfo(fmt, ...)
  if state.ctx and state.ctx.log then state.ctx.log.info(OWNER, fmt, ...) end
end

local function logWarn(fmt, ...)
  if state.ctx and state.ctx.log then state.ctx.log.warn(OWNER, fmt, ...) end
end

-- Only add the slot where the kit part can be found (it lives in /vehicles/common/, which the
-- loader always adds, but a context built by other code might not include it). Remembered
-- per io context; weak keys so finished contexts are collected.
local function kitAvailable(ioCtx, getPart)
  if type(ioCtx) ~= "table" then return false end
  local known = state.kitByCtx[ioCtx]
  if known == nil then
    known = getPart(ioCtx, kit().KIT_PART) ~= nil
    state.kitByCtx[ioCtx] = known
  end
  return known
end

local function partHook(part, ioCtx, getPart)
  local k = kit()
  if not k.isMainPart(part) or not kitAvailable(ioCtx, getPart) then return end
  if k.addSlot(part) then state.slotsAdded = state.slotsAdded + 1 end
end

local function availableHook(result, mainName)
  return kit().addSlotInfo(result, mainName)
end

-- Runs inside the vehicle loader for every car; only cars with a POG item that needs a mount
-- (a pogMounts section) are touched. Keeps the last report for status / the run sheet.
local function tableHook(vehicle)
  local report = rawget(_G, "pog_parts_mount").apply(vehicle)
  if not report then return end
  state.mountsApplied = (state.mountsApplied or 0) + 1
  state.lastMount = report
  for key, m in pairs(report.mounts) do
    logInfo("mount %s at (%.2f, %.2f, %.2f), tied to %d car nodes", key, m.spot.x, m.spot.y, m.spot.z, #m.attached)
  end
  for _, e in ipairs(report.errors) do logWarn("mount: %s", e) end
end

local function installHook()
  if state.hooked then return true end
  local ok, err = adapter().installJbeamPartHook({ part = partHook, available = availableHook, table = tableHook })
  if not ok then
    state.hookError = tostring(err)
    logWarn("POG slot not added to cars: %s", state.hookError)
    return false
  end
  state.hooked, state.hookError = true, nil
  local cleared, cerr = adapter().clearVehicleBundleCache()
  if not cleared then logWarn("vehicle bundle cache not cleared: %s", tostring(cerr)) end
  logInfo("POG slot hook installed")
  return true
end

local function removeHook()
  if not state.hooked then return end
  adapter().uninstallJbeamPartHook()
  adapter().clearVehicleBundleCache()
  state.hooked = false
  logInfo("POG slot hook removed")
end

local function poll()
  local a = adapter()
  local vehId = a.playerVehicleId()
  if not vehId then
    state.vehId, state.signature = nil, nil
    return
  end
  local parts, err = a.vehicleParts(vehId)
  if not parts then
    state.lastError = tostring(err)
    return
  end
  local k = kit()
  local loadout = k.loadout(state.items, parts)
  local signature = k.signature(loadout, state.items)
  if vehId == state.vehId and signature == state.signature then return end
  state.vehId, state.signature, state.loadout = vehId, signature, loadout
  state.changes = state.changes + 1
  state.ctx.events.emit(M.LOADOUT_EVENT, { vehId = vehId, loadout = loadout })
end

-- Current player loadout (copy), or nil before the first read.
function M.loadout()
  if not state.loadout then return nil end
  local out = {}
  for k, v in pairs(state.loadout) do out[k] = v end
  return out
end

function M.items()
  return state.items or kit().items()
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.items = kit().items()
  state.kitByCtx = setmetatable({}, { __mode = "k" })
  state.vehId, state.signature, state.loadout = nil, nil, nil
  if ctx.config.get("parts.slot") ~= false then installHook() end
  ctx.scheduler.every("parts.poll", POLL_HZ, poll, { owner = OWNER, budgetMs = POLL_BUDGET_MS })
  state.settingToken = ctx.events.on("config.changed", function(e)
    if type(e) ~= "table" or e.key ~= "parts.slot" then return end
    if e.value == false then removeHook() else installHook() end
  end, OWNER)
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  state.vehId, state.signature = nil, nil
end

function M.pogStop(ctx)
  if not state.ctx then return end
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  ctx.events.offOwner(OWNER)
  removeHook()
  state.ctx, state.settingToken, state.kitByCtx = nil, nil, nil
end

function M.pogStatus()
  local hook = adapter() and adapter().jbeamPartHookStatus() or {}
  return {
    running = state.ctx ~= nil, hooked = state.hooked, hookError = state.hookError, hook = hook,
    slotsAdded = state.slotsAdded, mountsApplied = state.mountsApplied or 0, lastMount = state.lastMount,
    vehId = state.vehId, loadout = M.loadout(), changes = state.changes,
    lastError = state.lastError,
  }
end

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

return M
