-- pog_lib/strobe_props: hidden white strobe emitters inside the car's own taillights. Pure.
--
-- Greyson (2026-12-10): the strobes should add hidden white flashers in the rear taillights, "just a
-- light emitter". No car file knows where its taillights are, but every vanilla car already has one
-- light prop per brake bulb: a "props" row with mesh SPOTLIGHT or POINTLIGHT whose func is a brake
-- electric (lowhighBrakeSignal_R_filament, brakelight_filament, ...; vanilla bulb slots set it as
-- $electric). apply() copies each of those rows into a white light driven by our own electrics value
-- pog_strobe_L / pog_strobe_R / pog_strobe_C, so the flasher sits exactly in the bulb, follows its
-- nodes, and breaks with the taillight (deformGroup / breakGroup are kept). With the value at 0 the
-- light is dark, so it is invisible until the strobes run (vehicle extension pog_lights).
--
-- Runs on the unified vehicle table right after jbeam/tableSchema.process (pog_parts_main's table
-- hook, the same point as pog_parts_mount), only for cars with a "pogStrobeLights" section (the
-- strobe parts carry it). Row format: vanilla docs "props" section (documentation.beamng.com,
-- modding/vehicle/sections/props: lightColor, lightIntensityCd for SPOTLIGHT, lightIntensityLm
-- for POINTLIGHT, flareScale, lightCastShadows, lightScaling). Unverified in game.
--
--   local report = strobe_props.apply(vehicle) -- { added = n, sides = {L=, R=, C=} } or nil

local M = {}

M.FUNC = { L = "pog_strobe_L", R = "pog_strobe_R", C = "pog_strobe_C" }
M.LIGHT_MESHES = { SPOTLIGHT = true, POINTLIGHT = true }
M.COLOR = { r = 255, g = 255, b = 255, a = 255 }
M.INTENSITY_CD = 2500          -- SPOTLIGHT, candela (vanilla 21 W reverse bulb ~520 cd: a strobe is brighter)
M.INTENSITY_LM = 2500          -- POINTLIGHT, lumen
M.FLARE_SCALE_MAX = 0.08       -- keep the flare small, like a hidden LED
M.PART = "pog_strobes"         -- partOrigin of the added rows

local applied = setmetatable({}, { __mode = "k" })

-- "L", "R" or nil from an electrics name (signal_L, brakeSignal_R_filament, ...).
function M.sideOfFunc(func)
  if type(func) ~= "string" then return nil end
  local s = func:lower()
  if s:find("_l_", 1, true) or s:sub(-2) == "_l" then return "L" end
  if s:find("_r_", 1, true) or s:sub(-2) == "_r" then return "R" end
  return nil
end

-- True for a brake bulb's light prop.
function M.isBrakeLight(row)
  if type(row) ~= "table" or not M.LIGHT_MESHES[row.mesh] or type(row.func) ~= "string" then return false end
  local f = row.func:lower()
  return f:find("brake", 1, true) ~= nil and f:find("parkingbrake", 1, true) == nil
end

local function copy(t)
  if type(t) ~= "table" then return t end
  local out = {}
  for k, v in pairs(t) do out[k] = copy(v) end
  return out
end

local function nextIndex(t)
  local n = 0
  for k in pairs(t) do
    if type(k) == "number" and k > n then n = k end
  end
  return n + 1
end

-- White strobe row built from a brake bulb row.
function M.strobeRow(row)
  local out = copy(row)
  -- No side in the electric (brakelight_filament): usually the centre third brake light. Node names
  -- are not a safe guess (a centre node can end in "l").
  local side = M.sideOfFunc(row.func) or "C"
  out.func = M.FUNC[side]
  out.lightColor = copy(M.COLOR)
  if row.mesh == "SPOTLIGHT" then out.lightIntensityCd = M.INTENSITY_CD else out.lightIntensityLm = M.INTENSITY_LM end
  out.flareScale = math.min(tonumber(row.flareScale) or M.FLARE_SCALE_MAX, M.FLARE_SCALE_MAX)
  out.lightCastShadows = false
  out.lightScaling = nil       -- plain on/off: no warm-up colour shift of a filament
  out.partOrigin = M.PART
  return out, side
end

function M.apply(vehicle)
  if type(vehicle) ~= "table" or vehicle.pogStrobeLights == nil or applied[vehicle] then return nil end
  applied[vehicle] = true -- no flag on the vehicle table: later loader stages walk its keys
  local report = { added = 0, sides = { L = 0, R = 0, C = 0 } }
  if type(vehicle.props) ~= "table" then return report end
  local found = {}
  for _, row in pairs(vehicle.props) do
    if M.isBrakeLight(row) then found[#found + 1] = row end
  end
  local idx = nextIndex(vehicle.props)
  for _, row in ipairs(found) do
    local out, side = M.strobeRow(row)
    vehicle.props[idx] = out
    idx = idx + 1
    report.added = report.added + 1
    report.sides[side] = report.sides[side] + 1
  end
  return report
end

return M
