-- pog_parts_dashcam: the dash cam split screen.
--
-- The front dash cam view is a normal vehicle camera (core/cameraModes/pog_dashcam.lua). When the
-- player's car has the rear dash cam too ("Front and rear dash cams" in the POG slot), this
-- subsystem renders a second camera from the rear dash cam (node pog_dcr) into a texture and draws
-- it over the bottom of the screen while the dash cam view is active, fading in from the top edge
-- like the hood reflection melting into the rear camera (pog_lib/dashcam_view has the layout).
-- The second render costs frame time, so it only exists while that view is on screen.
--
-- Listens: "parts.loadoutChanged" (pog_parts_main). Settings: parts.dashcamSplit,
-- parts.rearcamQuality, parts.rearcamFovDeg, parts.rearcamMirror.
-- Unverified in game: the render view and the overlay draw (adapter marks them [unverified]).

local layout = require("pog_lib/dashcam_view")
local view = require("pog_lib/gapcam_view")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_parts_main" }

M.SETTINGS = {
  ["parts.dashcamSplit"] = { type = "boolean", default = true,
    description = "Dash cam view: show the rear dash cam over the bottom half of the screen (needs the rear cam)." },
  ["parts.rearcamQuality"] = { type = "number", default = 0.6, min = 0.25, max = 1,
    description = "Rear dash cam render size as a share of the screen size (lower = faster)." },
  ["parts.rearcamFovDeg"] = { type = "number", default = layout.REAR_FOV_DEG, min = 40, max = 120,
    description = "Rear dash cam field of view in degrees." },
  ["parts.rearcamMirror"] = { type = "boolean", default = false,
    description = "Mirror the rear dash cam picture left to right, like a rear-view mirror." },
}

M.CAMERA = "pog_dashcam"   -- camera mode name (file name in core/cameraModes)
M.VIEW = "pog_rearcam"     -- render view and texture name ("#pog_rearcam")

local FRAME_HZ = 240              -- the scheduler runs a task at most once per frame: every frame
local FRAME_BUDGET_MS = 1.0
local FAIL_LOG_LIMIT = 3          -- log the first few failures, then stay quiet
local OWNER = "parts.dashcam"

local state = {
  ctx = nil, vehId = nil, rear = false, rearCid = nil, frames = 0, failures = 0, lastError = nil,
}

local function adapter() return rawget(_G, "pog_adapter") end

local function logWarn(fmt, ...)
  if state.ctx and state.ctx.log then state.ctx.log.warn("parts", fmt, ...) end
end

local function stopView()
  if adapter().renderViewActive(M.VIEW) then adapter().renderViewDestroy(M.VIEW) end
end

-- A failed render or draw turns the rear view off for this car (no retry every frame); the next
-- loadout change (respawn, Ctrl+R) tries again.
local function fail(err)
  state.failures = state.failures + 1
  state.lastError = tostring(err)
  state.disabled = true
  stopView()
  if state.failures <= FAIL_LOG_LIMIT then logWarn("rear dash cam off for this car: %s", state.lastError) end
end

-- True while the split screen would be drawn for a car with the rear cam (the camera mode reads
-- this to tip the front view down).
function M.splitEnabled()
  return state.ctx ~= nil and state.rear and state.ctx.config.get("parts.dashcamSplit") ~= false
end

local function frame()
  local a = adapter()
  if state.disabled or not M.splitEnabled() or a.activeCameraName() ~= M.CAMERA then
    stopView()
    return
  end
  local vehId = a.playerVehicleId()
  if vehId ~= state.vehId then
    stopView()
    return
  end
  state.rearCid = state.rearCid or a.vehicleNodeCid(vehId, layout.REAR_NODE)
  local pos = state.rearCid and (a.nodePositions(vehId, { state.rearCid }) or {})[1]
  local fwd = a.direction(vehId)
  local w, h = a.viewportSize()
  if not (pos and fwd and w) then
    stopView()
    return
  end
  local cfg = state.ctx.config
  local dir, up = view.direction(fwd, a.vehicleUp(vehId), { pitchDeg = layout.REAR_PITCH_DEG, lookBack = true })
  if not dir then return end
  local rw, rh = layout.rearResolution(w, h, cfg.get("parts.rearcamQuality"), layout.SPLIT)
  local ok, err = a.renderViewUpdate(M.VIEW, { pos = pos, dir = dir, up = up,
    fovDeg = cfg.get("parts.rearcamFovDeg") or layout.REAR_FOV_DEG, width = rw, height = rh })
  if not ok then return fail(err) end
  ok, err = a.drawImageStrips(M.VIEW, layout.strips(w, h, { mirror = cfg.get("parts.rearcamMirror") == true }))
  if not ok then return fail(err) end
  state.frames = state.frames + 1
end

local function onLoadout(e)
  if type(e) ~= "table" then return end
  stopView()
  state.vehId = e.vehId
  state.rear = type(e.loadout) == "table" and e.loadout.dashcam == "both"
  state.rearCid = nil -- node cids change with every respawn
  state.disabled = false
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.vehId, state.rear, state.rearCid = nil, false, nil
  state.frames, state.failures, state.lastError = 0, 0, nil
  ctx.events.on(rawget(_G, "pog_parts_main").LOADOUT_EVENT, onLoadout, OWNER)
  local current = rawget(_G, "pog_parts_main").loadout()
  if current then onLoadout({ vehId = adapter().playerVehicleId(), loadout = current }) end
  ctx.scheduler.every("parts.dashcam.frame", FRAME_HZ, frame, { owner = OWNER, budgetMs = FRAME_BUDGET_MS })
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  stopView()
  state.vehId, state.rear, state.rearCid = nil, false, nil
end

function M.pogStop(ctx)
  if not state.ctx then return end
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  ctx.events.offOwner(OWNER)
  stopView()
  state.ctx = nil
end

function M.pogStatus()
  return {
    running = state.ctx ~= nil, vehId = state.vehId, rear = state.rear, rearNode = state.rearCid,
    viewActive = adapter() and adapter().renderViewActive(M.VIEW) or false, disabled = state.disabled == true,
    frames = state.frames,
    failures = state.failures, lastError = state.lastError,
  }
end

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

return M
