-- pog_lib/car_lights: blackout switch and strobe patterns for the player's car, plus the mild dazzle
-- the strobes have on police behind (or ahead). Pure; used by the vehicle extension pog_lights
-- (which shows the result) and by the GE subsystem pog_parts_lights (dazzle).
--
-- Why an override map and not plain electrics writes (root cause, 2026-12-10, from the 0.40.6 game
-- Lua): the glowing light materials and the light emitters do not read brakelights / lowbeam / ...
-- directly. Each car's jbeam defines custom electrics values such as brakelight_filament =
-- electrics.brakelights * electrics.electricalLoadCoef, which vanilla electrics.updateGFXSecondStep
-- computes (electricsCustomValueParser) BEFORE the vehicle extensions' updateGFX. So writing
-- brakelights = 0 in our updateGFX came too late: the filament values were already lit. Daytime
-- running lights are glow maps fed straight from "running" or "ignitionLevel" (e.g. utv_drl,
-- desert pickup running signals), which the engine and sounds also read, so they must not be
-- changed in electrics itself. pog_lights therefore shows these overrides ONLY to the light
-- materials and light props (vanilla material.updateGFX and props.updateGFX read electrics.values
-- at call time), and leaves the real electrics alone.
--
--   L.isLightKey(key)                  -- electrics name that lights something outside
--   L.overrides(keys, out, opts)       -- fills out[key] = value for blackout / strobes
--   L.phase(t)                         -- "L", "R" or nil: which side flashes at time t
--   L.dazzle(player, unit, mode)       -- 0..1, how much the strobes bother a police driver there

local M = {}

-- Electrics values that drive outside lights (vanilla electrics.lua, ignition-off handler list).
M.OUTSIDE_LIGHTS = {
  "lowbeam", "highbeam", "lowhighbeam", "fog", "parking", "lights", "lights_state",
  "brakelights", "parkingbrakelight", "brakelight_signal_L", "brakelight_signal_R",
  "reverse", "reverse_wigwag_L", "reverse_wigwag_R",
  "signal_L", "signal_R", "hazard", "turnsignal",
  "lowhighbeam_signal_L", "lowhighbeam_signal_R", "highbeam_wigwag_L", "highbeam_wigwag_R",
}

-- Daytime running light sources: glow maps read these directly (vanilla utv.jbeam "utv_drl":
-- {"running":0.1, ...}; pickup_desert_taillights.jbeam running signals: {"ignitionLevel":2}).
-- Darkened for the lights only, never in the real electrics.
M.DRL_SOURCES = { "running", "ignitionLevel", "ignition" }

-- Our own white strobe emitters (pog_lib/strobe_props).
M.STROBE_FUNCS = { L = "pog_strobe_L", R = "pog_strobe_R", C = "pog_strobe_C" }

M.MODES = { rear = true, all = true }

-- Strobe pattern: each side flashes FLASHES times, then the other side. One cycle = 2 x side time.
M.FLASH_ON_S = 0.045
M.FLASH_OFF_S = 0.035
M.FLASHES = 3
M.SIDE_GAP_S = 0.06

-- Dazzle: how far and how strongly the strobes bother a police driver. Greyson's rule: mild
-- ("a slight slowdown or a few seconds of lower position confidence"), never a hard counter.
M.DAZZLE_RANGE_M = 90
M.DAZZLE_MAX = 0.35           -- strongest effect, right behind you
M.DAZZLE_CONE_DEG = 40        -- the unit must be within this angle of straight behind (or ahead)
M.FACING_DEG = 50             -- and looking roughly at you

local OUTSIDE, DRL, STROBE = {}, {}, {}
for _, k in ipairs(M.OUTSIDE_LIGHTS) do OUTSIDE[k] = true end
for _, k in ipairs(M.DRL_SOURCES) do DRL[k] = true end
for _, k in pairs(M.STROBE_FUNCS) do STROBE[k] = true end

-- True for an electrics name that lights something on the outside of the car.
function M.isLightKey(key)
  if type(key) ~= "string" then return false end
  if OUTSIDE[key] or DRL[key] or STROBE[key] then return true end
  local s = key:lower()
  return s:sub(-9) == "_filament" or s:find("drl", 1, true) ~= nil or s:find("daytime", 1, true) ~= nil
end

-- "L", "R" or nil from an electrics name (signal_L, brakeSignal_R_filament, ...).
function M.side(key)
  local s = type(key) == "string" and key:lower() or ""
  if s:find("_l_", 1, true) or s:sub(-2) == "_l" then return "L" end
  if s:find("_r_", 1, true) or s:sub(-2) == "_r" then return "R" end
  return nil
end

-- What a strobe does to a light key: "brake" (same side), "cross" (other side) or nil (untouched).
function M.strobeKind(key, mode)
  local s = type(key) == "string" and key:lower() or ""
  if s:find("parkingbrake", 1, true) then return nil end
  if s:find("brake", 1, true) then return "brake" end
  if s:find("reverse", 1, true) then return "cross" end
  if mode == "all" and (s:find("highbeam", 1, true) or s:find("lowhighsignal", 1, true)) then return "cross" end
  return nil
end

local function sideTime()
  return M.FLASHES * (M.FLASH_ON_S + M.FLASH_OFF_S) + M.SIDE_GAP_S
end

-- Which side is lit at time t: "L", "R" or nil (between flashes).
function M.phase(t)
  local side = sideTime()
  local c = (tonumber(t) or 0) % (2 * side)
  local which = c < side and "L" or "R"
  local s = c % side
  if s >= M.FLASHES * (M.FLASH_ON_S + M.FLASH_OFF_S) then return nil end
  if s % (M.FLASH_ON_S + M.FLASH_OFF_S) < M.FLASH_ON_S then return which end
  return nil
end

-- Fill `out` (cleared first) with the values the lights should see. keys = list of electrics names
-- the car's light materials and light props read; opts = { blackout = bool, strobe = mode, t = s }.
-- Blackout: every light key 0 (wins over the strobes). Strobes: brake lights flash on their own
-- side, reverse (and headlights for "all") on the other side, the white emitters crossed with the
-- red so each taillight alternates red / white. Returns out, or nil when nothing is overridden.
function M.overrides(keys, out, opts)
  for k in pairs(out) do out[k] = nil end
  opts = type(opts) == "table" and opts or {}
  if opts.blackout then
    for _, k in ipairs(keys) do
      if M.isLightKey(k) then out[k] = 0 end
    end
    return out
  end
  local mode = M.MODES[opts.strobe] and opts.strobe or nil
  if not mode then return nil end
  local p = M.phase(opts.t)
  local on = { L = p == "L" and 1 or 0, R = p == "R" and 1 or 0 }
  local cross = { L = on.R, R = on.L }
  local any = math.max(on.L, on.R)
  for _, k in ipairs(keys) do
    local kind = M.strobeKind(k, mode)
    if kind then
      local side = M.side(k)
      out[k] = side and (kind == "brake" and on or cross)[side] or any
    end
  end
  out[M.STROBE_FUNCS.L], out[M.STROBE_FUNCS.R], out[M.STROBE_FUNCS.C] = cross.L, cross.R, any
  return out
end

local function angle(ax, ay, bx, by)
  local la, lb = math.sqrt(ax * ax + ay * ay), math.sqrt(bx * bx + by * by)
  if la < 1e-6 or lb < 1e-6 then return 180 end
  local c = (ax * bx + ay * by) / (la * lb)
  return math.deg(math.acos(math.max(-1, math.min(1, c))))
end

-- player = { pos, dir }, unit = { pos, dir }, mode = "rear" | "all" | nil. 0 = no effect.
function M.dazzle(player, unit, mode)
  if not M.MODES[mode] or type(player) ~= "table" or type(unit) ~= "table" then return 0 end
  if not (player.pos and player.dir and unit.pos and unit.dir) then return 0 end
  local dx, dy = unit.pos.x - player.pos.x, unit.pos.y - player.pos.y
  local d = math.sqrt(dx * dx + dy * dy)
  if d >= M.DAZZLE_RANGE_M or d < 1e-6 then return 0 end
  local fromAhead = angle(player.dir.x, player.dir.y, dx, dy)
  local behind = fromAhead >= 180 - M.DAZZLE_CONE_DEG
  local ahead = mode == "all" and fromAhead <= M.DAZZLE_CONE_DEG
  if not behind and not ahead then return 0 end
  if angle(unit.dir.x, unit.dir.y, -dx, -dy) > M.FACING_DEG then return 0 end
  return M.DAZZLE_MAX * (1 - d / M.DAZZLE_RANGE_M)
end

return M
