-- pog_spike_propsProbe: vehicle-Lua side of the props spike.
--
-- Loaded into a spawned spike strip (or test car) by the GE spike with
--   veh:queueLuaCommand('extensions.load("pog_spike_propsProbe")')
-- It answers GE requests by reading this vehicle's state and sending it back
-- with obj:queueGameEngineLua(...) to pog_spike_props.onProbeReport(id, tag, json).
--
-- Every engine access is guarded: a missing API becomes a field in the report
-- ("errors" list), never a Lua error. Nothing here changes the vehicle except
-- apply(), which performs one validated deploy/retract action.
--
-- Engine names used here (all unverified for v0.40, see docs/spikes/props.md):
--   obj:queueGameEngineLua, obj:getNodePosition, v.data.nodes, electrics.values,
--   controller.getAllControllers, controller.getControllerSafe/getController,
--   wheels.wheelRotators / wheels.wheels.

local M = {}

local REPORT_TARGET = "pog_spike_props.onProbeReport"
local MAX_POINTS = 120        -- node positions sent for the shape (principal axis) estimate
local MAX_JSON_DEPTH = 8
local TIRE_FIELD_PATTERNS = { "pressure", "deflat", "punct", "leak", "burst", "broken", "flat" }

-- Minimal JSON encoder (numbers, strings, booleans, arrays, objects).
-- Non-finite numbers become null; functions/userdata become their type name.
local function encodeString(s)
  s = s:gsub('[%c"\\]', function(c)
    local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
    return map[c] or string.format("\\u%04x", c:byte())
  end)
  return '"' .. s .. '"'
end

local function isArray(t)
  local n = 0
  for k in pairs(t) do
    if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then
      return false
    end
    n = n + 1
  end
  return n == #t
end

local function encodeValue(value, depth, seen)
  local t = type(value)
  if t == "nil" then
    return "null"
  elseif t == "boolean" then
    return tostring(value)
  elseif t == "number" then
    if value ~= value or value == math.huge or value == -math.huge then
      return "null"
    end
    return string.format("%.10g", value)
  elseif t == "string" then
    return encodeString(value)
  elseif t == "table" then
    if depth > MAX_JSON_DEPTH or seen[value] then
      return '"<cut>"'
    end
    seen[value] = true
    local parts = {}
    if next(value) ~= nil and isArray(value) then
      for i = 1, #value do
        parts[i] = encodeValue(value[i], depth + 1, seen)
      end
      seen[value] = nil
      return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for k in pairs(value) do
      keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b)
      return tostring(a) < tostring(b)
    end)
    for _, k in ipairs(keys) do
      parts[#parts + 1] = encodeString(tostring(k)) .. ":" .. encodeValue(value[k], depth + 1, seen)
    end
    seen[value] = nil
    return "{" .. table.concat(parts, ",") .. "}"
  end
  return encodeString("<" .. t .. ">")
end

-- Encode a Lua value as JSON text.
function M.encode(value)
  return encodeValue(value, 1, {})
end

-- Engine access, replaceable in tests. Each returns nil when the API is absent.
M.engine = {
  globals = function(name)
    return rawget(_G, name)
  end,
  send = function(code)
    local o = rawget(_G, "obj")
    if o == nil then
      return false, "obj missing"
    end
    local ok, err = pcall(function()
      o:queueGameEngineLua(code)
    end)
    return ok, err
  end,
  nodePosition = function(cid)
    local o = rawget(_G, "obj")
    return o:getNodePosition(cid)
  end,
}

local function g(name)
  return M.engine.globals(name)
end

-- Send a report table back to GE.
function M.report(gid, tag, data)
  local code = string.format("if %s then %s(%d,%q,%q) end",
    REPORT_TARGET:match("^[^%.]+"), REPORT_TARGET, tonumber(gid) or -1, tostring(tag), M.encode(data))
  return M.engine.send(code)
end

-- Numeric and boolean electrics values.
function M.collectElectrics(errors)
  local electrics = g("electrics")
  local values = type(electrics) == "table" and electrics.values
  if type(values) ~= "table" then
    errors[#errors + 1] = "electrics.values missing"
    return nil
  end
  local out = {}
  for k, val in pairs(values) do
    local t = type(val)
    if type(k) == "string" and (t == "number" or t == "boolean") then
      out[k] = val
    end
  end
  return out
end

-- Controllers and their function names. Tries controller.getAllControllers().
function M.collectControllers(errors)
  local controller = g("controller")
  if type(controller) ~= "table" or type(controller.getAllControllers) ~= "function" then
    errors[#errors + 1] = "controller.getAllControllers missing"
    return nil
  end
  local ok, all = pcall(controller.getAllControllers)
  if not ok or type(all) ~= "table" then
    errors[#errors + 1] = "controller.getAllControllers failed: " .. tostring(all)
    return nil
  end
  local out = {}
  for key, c in pairs(all) do
    if type(c) == "table" then
      local name = type(key) == "string" and key or c.name
      local functions = {}
      for fk, fv in pairs(c) do
        if type(fv) == "function" and type(fk) == "string" then
          functions[#functions + 1] = fk
        end
      end
      table.sort(functions)
      out[#out + 1] = { name = tostring(name), typeName = c.typeName, functions = functions }
    end
  end
  table.sort(out, function(a, b)
    return a.name < b.name
  end)
  return out
end

-- Node-cloud extents and a subsample of node positions (relative to the
-- vehicle position; assumed to be in world axes).
function M.collectShape(errors)
  local vdata = g("v")
  local nodes = type(vdata) == "table" and type(vdata.data) == "table" and vdata.data.nodes
  if type(nodes) ~= "table" then
    errors[#errors + 1] = "v.data.nodes missing"
    return nil
  end
  local cids = {}
  for k, node in pairs(nodes) do
    local cid = type(node) == "table" and node.cid or k
    if type(cid) == "number" then
      cids[#cids + 1] = cid
    end
  end
  table.sort(cids)
  if #cids == 0 then
    errors[#errors + 1] = "no nodes"
    return nil
  end
  local stride = math.max(1, math.floor(#cids / MAX_POINTS))
  local mn = { x = math.huge, y = math.huge, z = math.huge }
  local mx = { x = -math.huge, y = -math.huge, z = -math.huge }
  local points = {}
  for i, cid in ipairs(cids) do
    local ok, p = pcall(M.engine.nodePosition, cid)
    if not ok or p == nil then
      errors[#errors + 1] = "obj:getNodePosition failed: " .. tostring(p)
      return nil
    end
    mn.x, mn.y, mn.z = math.min(mn.x, p.x), math.min(mn.y, p.y), math.min(mn.z, p.z)
    mx.x, mx.y, mx.z = math.max(mx.x, p.x), math.max(mx.y, p.y), math.max(mx.z, p.z)
    if (i - 1) % stride == 0 and #points < MAX_POINTS then
      points[#points + 1] = { x = p.x, y = p.y }
    end
  end
  return { nodeCount = #cids, extents = { min = mn, max = mx }, points = points }
end

local function isTireField(name)
  local l = name:lower()
  for _, p in ipairs(TIRE_FIELD_PATTERNS) do
    if l:find(p, 1, true) then
      return true
    end
  end
  return false
end

-- Tire-related scalar fields of each wheel. Tries wheels.wheelRotators, then wheels.wheels.
function M.collectTires(errors)
  local wheels = g("wheels")
  if type(wheels) ~= "table" then
    errors[#errors + 1] = "wheels missing"
    return nil
  end
  for _, listName in ipairs({ "wheelRotators", "wheels" }) do
    local list = wheels[listName]
    if type(list) == "table" and next(list) ~= nil then
      local out = { source = "wheels." .. listName, wheels = {}, fieldNames = {} }
      local fieldSeen = {}
      local keys = {}
      for k in pairs(list) do
        keys[#keys + 1] = k
      end
      table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
      end)
      for _, k in ipairs(keys) do
        local w = list[k]
        if type(w) == "table" then
          local fields = {}
          for fk, fv in pairs(w) do
            local t = type(fv)
            if type(fk) == "string" and (t == "number" or t == "boolean") then
              if isTireField(fk) then
                fields[fk] = fv
              end
              if not fieldSeen[fk] then
                fieldSeen[fk] = true
                out.fieldNames[#out.fieldNames + 1] = fk
              end
            end
          end
          out.wheels[#out.wheels + 1] = { name = tostring(w.name or k), fields = fields }
        end
      end
      table.sort(out.fieldNames)
      return out
    end
  end
  errors[#errors + 1] = "no wheel list (wheels.wheelRotators / wheels.wheels)"
  return nil
end

-- Collect a snapshot and report it.
--   opts: { controllers = bool, shape = bool, tires = bool, electrics = bool }
function M.snapshot(gid, tag, opts)
  opts = opts or {}
  local errors = {}
  local data = { errors = errors }
  local function safe(key, fn)
    local ok, value = pcall(fn, errors)
    if ok then
      data[key] = value
    else
      errors[#errors + 1] = key .. ": " .. tostring(value)
    end
  end
  if opts.electrics ~= false then
    safe("electrics", M.collectElectrics)
  end
  if opts.controllers then
    safe("controllers", M.collectControllers)
  end
  if opts.shape then
    safe("shape", M.collectShape)
  end
  if opts.tires then
    safe("tires", M.collectTires)
  end
  M.report(gid, tag, data)
  return data
end

local function isIdentifier(s)
  return type(s) == "string" and s:match("^[%a_][%w_]*$") ~= nil
end

-- Perform one deploy/retract action and report { ok, error, how }.
--   spec: { kind = "electrics", key, value } or { kind = "controller", controller, fn, args }
function M.apply(gid, tag, spec)
  local result = { ok = false }
  if type(spec) ~= "table" then
    result.error = "spec is not a table"
  elseif spec.kind == "electrics" then
    local electrics = g("electrics")
    if not isIdentifier(spec.key) or type(spec.value) ~= "number" then
      result.error = "invalid electrics spec"
    elseif type(electrics) ~= "table" or type(electrics.values) ~= "table" then
      result.error = "electrics.values missing"
    else
      electrics.values[spec.key] = spec.value
      result.ok, result.how = true, "electrics.values"
    end
  elseif spec.kind == "controller" then
    local controller = g("controller")
    if not isIdentifier(spec.controller) or not isIdentifier(spec.fn) then
      result.error = "invalid controller spec"
    elseif type(controller) ~= "table" then
      result.error = "controller missing"
    else
      local c
      for _, getter in ipairs({ "getControllerSafe", "getController" }) do
        if c == nil and type(controller[getter]) == "function" then
          local ok, value = pcall(controller[getter], spec.controller)
          if ok and type(value) == "table" then
            c, result.how = value, "controller." .. getter
          end
        end
      end
      local fn = c and c[spec.fn]
      if type(fn) ~= "function" then
        result.error = "function not found: " .. spec.controller .. "." .. spec.fn
      else
        local ok, err = pcall(fn, unpack(spec.args or {}))
        result.ok, result.error = ok, (not ok) and tostring(err) or nil
      end
    end
  else
    result.error = "unknown spec kind"
  end
  M.report(gid, tag, result)
  return result
end

-- Lightweight readiness ping: reports node count only.
function M.ping(gid, tag)
  local vdata = g("v")
  local count = 0
  if type(vdata) == "table" and type(vdata.data) == "table" and type(vdata.data.nodes) == "table" then
    for _ in pairs(vdata.data.nodes) do
      count = count + 1
    end
  end
  return M.report(gid, tag, { nodes = count })
end

return M
