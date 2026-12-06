-- pog_spike_spawnProbe: vehicle-Lua side of the `spawn` spike (one copy per vehicle).
--
-- Loaded from GE with veh:queueLuaCommand("extensions.load('pog_spike_spawnProbe')").
-- Every action runs under pcall and reports its outcome back to the GE spike with
-- obj:queueGameEngineLua("pog_spike_spawn.onVehicleReport(id, tag, {...})").
-- Reports carry only numbers, booleans and short strings built here, never
-- untrusted text, and strings are quoted with %q.
--
-- Unverified in v0.40 (that is what the spike checks):
--   electrics.set_lightbar_signal(mode)  -- 0 off, 1 lights, 2 lights + siren (from
--                                           vanilla traffic police role, as forked by RLS)
--   obj:applyClusterVelocityScaleAdd(node, scale, x, y, z)  -- known on the GE object;
--                                           whether the vehicle-side obj has it is unknown
--   ai.setMode / ai.setSpeedMode / ai.setSpeed / ai.driveInLane  -- vehicle ai module

-- luacheck: read globals obj electrics ai beamstate

local M = {}

-- Electrics keys reported for light bar discovery: any key containing one of these.
local ELECTRICS_KEY_PATTERNS = { "lightbar", "siren", "light" }
-- Cap on reported electrics keys so a report stays small.
local MAX_ELECTRICS_KEYS = 40

-- Serialise a flat table of scalars into a Lua table literal.
local function literal(t)
  local parts = {}
  local keys = {}
  for k in pairs(t) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local v = t[k]
    local tv = type(v)
    local s
    if tv == "number" then
      if v == v and v ~= math.huge and v ~= -math.huge then
        s = string.format("%.6g", v)
      end
    elseif tv == "boolean" then
      s = tostring(v)
    elseif tv == "string" then
      s = string.format("%q", string.sub(v, 1, 200))
    end
    if s then
      parts[#parts + 1] = string.format("[%q]=%s", tostring(k), s)
    end
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

local function report(tag, payload)
  local cmd = string.format(
    "if pog_spike_spawn then pog_spike_spawn.onVehicleReport(%d, %q, %s) end",
    obj:getID(), tag, literal(payload)
  )
  obj:queueGameEngineLua(cmd)
end

-- True if obj has a method `name`. obj is engine userdata, so the lookup is guarded.
local function objHas(name)
  local ok, value = pcall(function()
    return obj[name]
  end)
  return ok and value ~= nil
end

-- Run fn under pcall and store ok/error under `name` in the payload.
local function attempt(payload, name, fn)
  local ok, err = pcall(fn)
  payload[name .. "Ok"] = ok
  if not ok then
    payload[name .. "Error"] = tostring(err)
  end
  return ok
end

--- Tell GE the extension loaded, and which APIs exist on this side.
function M.hello()
  report("hello", {
    hasSetLightbarSignal = type(electrics) == "table" and type(electrics.set_lightbar_signal) == "function",
    hasElectricsValues = type(electrics) == "table" and type(electrics.values) == "table",
    hasAi = type(ai) == "table",
    hasAiSetMode = type(ai) == "table" and type(ai.setMode) == "function",
    hasObjApplyClusterVelocity = objHas("applyClusterVelocityScaleAdd"),
    hasObjSetVelocity = objHas("setVelocity"),
  })
end

--- Switch the light bar: 0 off, 1 lights only, 2 lights and siren.
function M.setLightbar(mode)
  local payload = { mode = mode }
  attempt(payload, "setLightbarSignal", function()
    electrics.set_lightbar_signal(mode)
  end)
  report("lightbarSet", payload)
end

--- Report electrics values whose key mentions lights or sirens.
function M.reportElectrics(tag)
  local payload = {}
  local count = 0
  if type(electrics) == "table" and type(electrics.values) == "table" then
    for k, v in pairs(electrics.values) do
      local key = string.lower(tostring(k))
      for _, pattern in ipairs(ELECTRICS_KEY_PATTERNS) do
        if count < MAX_ELECTRICS_KEYS and string.find(key, pattern, 1, true)
            and (type(v) == "number" or type(v) == "boolean") then
          payload["e_" .. tostring(k)] = v
          count = count + 1
          break
        end
      end
    end
  end
  payload.keyCount = count
  report(tag or "electrics", payload)
end

--- Try to set the vehicle's velocity from the vehicle side (world-space m/s).
-- Tries obj:applyClusterVelocityScaleAdd(refNode, 0, x, y, z) first (scale 0 =
-- replace the current velocity, as GE callers use it), then obj:setVelocity(x, y, z).
function M.trySetVelocity(x, y, z)
  local payload = {}
  local done = false
  if objHas("applyClusterVelocityScaleAdd") then
    done = attempt(payload, "applyClusterVelocityScaleAdd", function()
      obj:applyClusterVelocityScaleAdd(obj:getRefNodeId(), 0, x, y, z)
    end)
  else
    payload.applyClusterVelocityScaleAddOk = false
    payload.applyClusterVelocityScaleAddError = "missing"
  end
  if not done then
    if objHas("setVelocity") then
      done = attempt(payload, "setVelocity", function()
        obj:setVelocity(x, y, z)
      end)
    else
      payload.setVelocityOk = false
      payload.setVelocityError = "missing"
    end
  end
  payload.anyOk = done
  report("velocitySet", payload)
end

--- Put the AI in traffic mode driving at `speed` m/s (as a speed limit), in lane.
function M.aiDrive(speed)
  local payload = { speed = speed }
  attempt(payload, "setMode", function()
    ai.setMode("traffic")
  end)
  attempt(payload, "setSpeedMode", function()
    ai.setSpeedMode("limit")
  end)
  attempt(payload, "setSpeed", function()
    ai.setSpeed(speed)
  end)
  attempt(payload, "driveInLane", function()
    ai.driveInLane("on")
  end)
  report("aiDrive", payload)
end

--- Report damage (if the beamstate module exposes it) for detecting that a
-- velocity change broke the vehicle.
function M.reportDamage()
  local payload = {}
  if type(beamstate) == "table" and type(beamstate.damage) == "number" then
    payload.damage = beamstate.damage
  else
    payload.damageUnavailable = true
  end
  report("damage", payload)
end

return M
