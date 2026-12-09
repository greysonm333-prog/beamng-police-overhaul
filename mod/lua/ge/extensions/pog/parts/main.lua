-- pog_parts_main: the POG slot in the vanilla parts editor (Vehicle Config > Parts).
--
-- While the mod is on, every car loaded gets a top-level "POG" slot (pog_parts_kit has the
-- catalogue and the slot logic; pog_adapter.installJbeamPartHook does the engine side).
-- Inside it, one dropdown per POG item (docs/parts.md lists the planned items).
--
-- The player car's choices are read a few times a second. When they change (new car, part
-- swapped in the editor, which respawns the car, or the same car respawned / Ctrl+R), the loadout
-- is announced so the systems behind each item can react (node ids and plate text reset on a respawn).
-- Event emitted: "parts.loadoutChanged" { vehId, loadout = { kit = bool, <item key> = choice },
-- respawned = true when only the spawn changed }.
-- Setting: parts.slot (add the POG slot to cars; takes effect on the next spawn or Ctrl+R).
-- Plates: after every spawn the chosen street design / text and plate cover are put on the plates
-- (pog_lib/plate_design; setting parts.plateText).

local plateDesign = require("pog_lib/plate_design")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_parts_kit", "pog_parts_mount", "pog_parts_plates", "pog_parts_tint" }

M.SETTINGS = {
  ["parts.slot"] = { type = "boolean", default = true,
    description = "Add the POG slot to every car's parts menu (applies on the next spawn or vehicle reload)." },
  ["parts.tintWindshield"] = { type = "boolean", default = false,
    description = "Window tint also darkens the windshield (applies on the next spawn or Ctrl+R)." },
  ["parts.tintMethod"] = { type = "enum", default = "override", values = { "override", "base", "both" },
    description = "Testing: how tinted glass is put on (override = materialOverride, base = deformMaterialBase, "
      .. "both). Try another if tint does not show; applies on Ctrl+R." },
  ["parts.plateText"] = { type = "string", default = "QUIET",
    description = "Text on the POG street plates (up to 8 characters; applies on the next spawn or Ctrl+R)." },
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
  if type(part) == "table" and type(part.partName) == "string" and rawget(_G, "pog_parts_plates").isPlatePart(part) then
    state.plateParts[part.partName] = true
  end
  local k = kit()
  if not k.isMainPart(part) or not kitAvailable(ioCtx, getPart) then return end
  if type(part.partName) == "string" then state.mainParts[part.partName] = true end
  if k.addSlot(part) then state.slotsAdded = state.slotsAdded + 1 end
end

-- The slot label goes on the folder's main part and on every main part the getPart hook gave the
-- slot to (the parts editor reads the vehicle's own main part, which can be a folder's second one).
local function availableHook(result, mainName)
  local names = { mainName }
  for name in pairs(state.mainParts) do
    if type(result) == "table" and result[name] ~= nil and name ~= mainName then names[#names + 1] = name end
  end
  return kit().addSlotInfo(result, names)
end

-- Runs inside the vehicle loader for every car; only cars with a POG item that needs a mount
-- (a pogMounts section) are touched. Keeps the last report for status / the run sheet.
local function tableHook(vehicle)
  local plates = rawget(_G, "pog_parts_plates").apply(vehicle, state.plateParts)
  if plates then
    state.platesHidden = plates.hidden
    logInfo("no plates: %d plate meshes hidden", plates.hidden)
  end
  local flip = rawget(_G, "pog_parts_plates").flipMeshes(vehicle, state.plateParts)
  if flip then
    state.flipMeshes = flip
    logInfo("flip plate: %d plate meshes", #flip)
  end
  local cfg = rawget(_G, "pog_core_config")
  local tint = rawget(_G, "pog_parts_tint").apply(vehicle, {
    windshield = cfg and cfg.get("parts.tintWindshield") == true,
    method = cfg and cfg.get("parts.tintMethod") or nil })
  if tint then
    state.tinted = tint.tinted
    logInfo("window tint %s: %d windows (%s)", tint.level, tint.tinted, tint.method)
  end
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

-- Jbeam table of the chosen choice of an item, or nil.
local function choiceJbeam(key, id)
  for _, item in ipairs(state.items) do
    if item.key == key then
      for _, c in ipairs(item.choices) do
        if c.id == id and type(c.jbeam) == "table" then return c.jbeam end
      end
    end
  end
  return nil
end

-- The level's own plate design, or vanilla's default when the level has none.
local function levelDesignPath()
  local a = adapter()
  local path = plateDesign.levelPath(a.levelName())
  if path and a.readJson(path) then return path end
  return plateDesign.DEFAULT_PATH
end

local function isOurDesign(path)
  return plateDesign.isCoverPath(path)
    or (type(path) == "string" and path:sub(1, #plateDesign.DIR) == plateDesign.DIR)
end

-- Design file with `coverId` painted over `basePath`, written to the user folder; nil on failure.
local function coveredDesign(basePath, coverId)
  local a = adapter()
  local base = a.readJson(basePath)
  local covered = plateDesign.cover(base, coverId)
  local out = plateDesign.coverPath(basePath, coverId)
  if not covered or not out then
    logWarn("plate cover: cannot read design %s", tostring(basePath))
    return nil
  end
  local ok, err = a.writeJson(out, covered)
  if not ok then
    logWarn("plate cover: cannot write %s: %s", out, tostring(err))
    return nil
  end
  return out
end

-- Plate text, street design and cover of the chosen POG parts, set after every spawn: the loader puts
-- the config's own plate back on each spawn (vanilla jbeam/sections/licenseplatesSkins.lua).
local function applyPlate(vehId, loadout)
  local a = adapter()
  local plateJbeam = choiceJbeam("plate", loadout.plate)
  local pogPlates = plateJbeam and plateJbeam.pogPlates
  local text = rawget(_G, "pog_parts_plates").text(pogPlates)
  local street = type(pogPlates) == "table" and plateDesign.DESIGNS[pogPlates.design] and pogPlates.design or nil
  local cover = plateDesign.COVERS[loadout.platecover] and loadout.platecover or nil
  if text then
    local cfg = state.ctx and state.ctx.config
    local ok, wanted = pcall(function() return cfg.get("parts.plateText") end) -- undefined before load
    text = plateDesign.cleanText(ok and wanted or nil, text)
  end
  local current = a.plateDesignPath(vehId)
  local designPath
  if street or cover then
    local base = street and plateDesign.path(street)
      or (current and not isOurDesign(current) and current) or levelDesignPath()
    designPath = cover and coveredDesign(base, cover) or base
  elseif isOurDesign(current) then
    designPath = levelDesignPath() -- POG design taken off: back to the level's plates
  end
  if not text and not designPath then return end
  state.plateDesign = designPath
  local ok, err = a.setPlateText(vehId, text, designPath)
  if not ok then logWarn("plate not set: %s", tostring(err)) end
end

local function poll()
  local a = adapter()
  local vehId = a.playerVehicleId()
  if not vehId then
    state.vehId, state.signature, state.spawn = nil, nil, nil
    return
  end
  local parts, err, spawn = a.vehicleParts(vehId)
  if not parts then
    state.lastError = tostring(err)
    return
  end
  local k = kit()
  local loadout = k.loadout(state.items, parts)
  local signature = k.signature(loadout, state.items)
  if vehId == state.vehId and signature == state.signature and spawn == state.spawn then return end
  local respawned = vehId == state.vehId and signature == state.signature
  state.vehId, state.signature, state.loadout, state.spawn = vehId, signature, loadout, spawn
  state.changes = state.changes + 1
  state.ctx.events.emit(M.LOADOUT_EVENT, { vehId = vehId, loadout = loadout, respawned = respawned })
  applyPlate(vehId, loadout)
end

-- Current player loadout (copy), or nil before the first read.
-- Plate meshes of the last car loaded with the flip plate (fallback when the spawned car's data
-- does not carry pogPlates.meshes).
function M.flipMeshes()
  return state.flipMeshes
end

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
  state.plateParts = state.plateParts or {} -- plate part names seen; names are stable, keep them
  state.mainParts = state.mainParts or {}   -- main parts that got the slot
  state.vehId, state.signature, state.loadout, state.spawn = nil, nil, nil, nil
  if ctx.config.get("parts.slot") ~= false then installHook() end
  ctx.scheduler.every("parts.poll", POLL_HZ, poll, { owner = OWNER, budgetMs = POLL_BUDGET_MS })
  state.settingToken = ctx.events.on("config.changed", function(e)
    if type(e) ~= "table" or e.key ~= "parts.slot" then return end
    if e.value == false then removeHook() else installHook() end
  end, OWNER)
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  state.vehId, state.signature, state.spawn = nil, nil, nil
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
    platesHidden = state.platesHidden, tinted = state.tinted, plateDesign = state.plateDesign,
    vehId = state.vehId, loadout = M.loadout(), changes = state.changes,
    lastError = state.lastError,
  }
end

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

return M
