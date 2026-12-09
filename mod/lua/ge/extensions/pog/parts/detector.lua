-- pog_parts_detector: the radar detector POG item.
--
-- With "Radar detector" fitted in the POG slot, police radar is scanned 10 times a second and
-- the POG Radar Detector app shows it like a real unit: your speed, an arrow (front / rear / side),
-- the band and frequency, 8 bars, and beeps that speed up as the signal grows
-- (pog_lib/radar_detector has the model). Every active police car from the hidden pool counts
-- as a radar source; the detector hears its beam about twice as far as the radar can read you.
--
-- Listens: "parts.loadoutChanged". Pushes UI event "PogDetector" (payload in pushState below).
-- Settings: parts.detectorVolume, parts.detectorMute, parts.detectorCity (city mode: ignore
-- weak signals).

local det = require("pog_lib/radar_detector")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_parts_main" }

M.SETTINGS = {
  ["parts.detectorVolume"] = { type = "number", default = 0.6, min = 0, max = 1,
    description = "Radar detector beep volume (0 = silent)." },
  ["parts.detectorMute"] = { type = "boolean", default = false,
    description = "Mute the radar detector beeps (the screen still shows alerts)." },
  ["parts.detectorCity"] = { type = "boolean", default = false,
    description = "City mode: ignore signals weaker than 3 bars." },
}

M.UI_EVENT = "PogDetector"
M.ITEM = "detector"

local SCAN_HZ = 10
local SCAN_BUDGET_MS = 0.5
local MPS_TO_MPH = 2.236936
local CITY_MIN_BARS = 3
local OWNER = "parts.detector"

local state = { ctx = nil, vehId = nil, fitted = false, strength = 0, last = nil, alerts = 0, scans = 0 }

local function adapter() return rawget(_G, "pog_adapter") end

-- Police cars on the map: pool vehicles that are active and shown.
local function emitters(a)
  local pool = rawget(_G, "pog_police_pool")
  local out = {}
  if type(pool) ~= "table" or type(pool.isPoolVehicle) ~= "function" then return out end
  for _, id in ipairs(a.vehicleIds()) do
    if pool.isPoolVehicle(id) and a.isActive(id) ~= false and a.isHidden(id) ~= true then
      local p = a.pose(id)
      if p then out[#out + 1] = { id = id, pos = p.pos, dir = p.dir } end
    end
  end
  return out
end

local function radarRange()
  local perception = rawget(_G, "pog_chase_perception")
  return type(perception) == "table" and tonumber(perception.RADAR_RANGE_M) or det.RADAR_RANGE_M
end

local function push(payload)
  adapter().uiTrigger(M.UI_EVENT, payload)
end

local function off()
  state.strength, state.last = 0, nil
  push({ fitted = false })
end

local function scan(dt)
  if not state.fitted then return end
  local a = adapter()
  local vehId = a.playerVehicleId()
  local me = vehId and a.pose(vehId)
  if not me then return end
  state.scans = state.scans + 1
  local hit = det.scan(me, emitters(a), { radarRange = radarRange() })
  local cfg = state.ctx.config
  local raw = hit and hit.strength or 0
  if hit and cfg.get("parts.detectorCity") and hit.bars < CITY_MIN_BARS then raw = 0 end
  local was = state.strength
  state.strength = det.smooth(state.strength, raw, dt or (1 / SCAN_HZ))
  if was <= 0 and state.strength > 0 then state.alerts = state.alerts + 1 end
  if hit then state.last = hit end
  local alert = state.strength > 0 and state.last or nil
  local interval = det.beepInterval(state.strength)
  push({
    fitted = true,
    speed = string.format("%d", math.floor(me.speed * MPS_TO_MPH + 0.5)), speedUnit = "mph",
    alert = alert ~= nil,
    arrow = alert and alert.arrow or nil,
    band = alert and alert.band or nil,
    ghz = alert and string.format("%.3f", alert.ghz) or nil,
    bars = det.bars(state.strength),
    maxBars = det.BARS,
    beepMs = (interval and not cfg.get("parts.detectorMute")) and math.floor(interval * 1000) or nil,
    volume = cfg.get("parts.detectorVolume"),
  })
end

local function onLoadout(e)
  if type(e) ~= "table" then return end
  state.vehId = e.vehId
  local fitted = type(e.loadout) == "table" and e.loadout[M.ITEM] ~= nil
  if state.fitted and not fitted then off() end
  state.fitted = fitted
end

function M.requestState()
  if not state.fitted then push({ fitted = false }) end
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.vehId, state.fitted, state.strength, state.last = nil, false, 0, nil
  ctx.events.on(rawget(_G, "pog_parts_main").LOADOUT_EVENT, onLoadout, OWNER)
  local current = rawget(_G, "pog_parts_main").loadout()
  if current then onLoadout({ vehId = adapter().playerVehicleId(), loadout = current }) end
  ctx.scheduler.every("parts.detector.scan", SCAN_HZ, scan, { owner = OWNER, budgetMs = SCAN_BUDGET_MS })
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  state.strength, state.last = 0, nil
end

function M.pogStop(ctx)
  if not state.ctx then return end
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  ctx.events.offOwner(OWNER)
  if state.fitted then off() end
  state.ctx, state.fitted = nil, false
end

function M.pogStatus()
  return { running = state.ctx ~= nil, fitted = state.fitted, strength = state.strength, alerts = state.alerts,
    scans = state.scans, last = state.last and { arrow = state.last.arrow, distance = state.last.distance,
      id = state.last.id } or nil }
end

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

return M
