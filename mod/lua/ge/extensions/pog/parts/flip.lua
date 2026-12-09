-- pog_parts_flip: the flip plate POG item (License plates: "Flip plates").
--
-- The key "POG plates: flip" hides the car's plates, and pressing it again brings them back, live
-- and without a respawn: each plate mesh is faded with setMeshAlpha over FLIP_S (the call vanilla
-- partmgmt makes per mesh). The mesh names come from the spawned car's data (vdata.pogPlates.meshes,
-- written while loading by pog_parts_plates.flipMeshes) or from pog_parts_main.flipMeshes().
-- A respawn shows the plates again. While flipped the car counts as having no plates
-- (platesHidden(); the chase's no-plate stop reads it).
--
-- Listens: "parts.loadoutChanged".

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_scheduler", "pog_adapter", "pog_parts_main" }

M.FLIP_S = 0.35            -- fade time of one flip
local FADE_HZ = 30
local OWNER = "parts.flip"
local MESSAGE_S = 2

local state = { ctx = nil, vehId = nil, fitted = false, hidden = false, alpha = 1, meshes = {}, flips = 0 }

local function adapter() return rawget(_G, "pog_adapter") end
local function log() return rawget(_G, "pog_core_log") end

local function meshesOf(vehId)
  local _, _, vdata = adapter().vehicleParts(vehId)
  local pp = type(vdata) == "table" and vdata.pogPlates or nil
  if type(pp) == "table" and type(pp.meshes) == "table" and #pp.meshes > 0 then return pp.meshes, "vdata" end
  local fallback = rawget(_G, "pog_parts_main").flipMeshes()
  return type(fallback) == "table" and fallback or {}, "loader"
end

local function setAlpha(alpha)
  state.alpha = alpha
  for _, mesh in ipairs(state.meshes) do
    adapter().setMeshAlpha(state.vehId, alpha, mesh)
  end
end

local function fade(dt)
  local target = state.hidden and 0 or 1
  if state.alpha == target or not state.vehId then return end
  local step = (dt or 1 / FADE_HZ) / M.FLIP_S
  local a = state.alpha < target and math.min(target, state.alpha + step) or math.max(target, state.alpha - step)
  setAlpha(a)
end

local function onLoadout(e)
  if type(e) ~= "table" then return end
  local fitted = type(e.loadout) == "table" and e.loadout.plate == "flip"
  local reset = e.vehId ~= state.vehId or e.respawned or not fitted
  -- Put the plates back first (harmless when a respawn already did).
  if reset and state.alpha < 1 and state.vehId then setAlpha(1) end
  if reset then state.hidden, state.alpha = false, 1 end
  state.vehId, state.fitted = e.vehId, fitted
  if fitted then
    local src
    state.meshes, src = meshesOf(e.vehId)
    log().info("parts", "flip plate: %d plate meshes (%s)", #state.meshes, src)
  else
    state.meshes = {}
  end
end

function M.toggle()
  if not state.ctx then return false end
  if not state.fitted then
    adapter().uiMessage("No flip plates fitted (Ctrl+W > POG > License plates)", MESSAGE_S, "pog_plates")
    return false
  end
  if #state.meshes == 0 then
    adapter().uiMessage("Flip plates: no plate found on this car", MESSAGE_S, "pog_plates")
    return false
  end
  state.hidden = not state.hidden
  state.flips = state.flips + 1
  adapter().uiMessage(state.hidden and "Plates flipped: hidden" or "Plates back", MESSAGE_S, "pog_plates")
  return state.hidden
end

-- True while the flip plates are turned away (counts as no plates for the police).
function M.platesHidden()
  return state.fitted and state.hidden
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.vehId, state.fitted, state.hidden, state.alpha, state.meshes = nil, false, false, 1, {}
  local main = rawget(_G, "pog_parts_main")
  ctx.events.on(main.LOADOUT_EVENT, onLoadout, OWNER)
  local current = main.loadout()
  if current then onLoadout({ vehId = adapter().playerVehicleId(), loadout = current }) end
  ctx.scheduler.every("parts.flip.fade", FADE_HZ, fade, { owner = OWNER, budgetMs = 0.2 })
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  state.vehId, state.hidden, state.alpha = nil, false, 1
end

function M.pogStop(ctx)
  if not state.ctx then return end
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  ctx.events.offOwner(OWNER)
  if state.alpha < 1 and state.vehId then setAlpha(1) end
  state.ctx, state.hidden = nil, false
end

function M.pogStatus()
  return { running = state.ctx ~= nil, fitted = state.fitted, hidden = state.hidden, meshes = #state.meshes,
    flips = state.flips }
end

return M
