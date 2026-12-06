-- pog_core_probe: safe feature detection for BeamNG APIs.
--
-- Milestone 0 exists to learn which engine APIs behave as we expect in the
-- installed BeamNG version. Nothing here assumes an API exists: every lookup
-- and call is guarded, and every outcome is returned as data so spikes can
-- record it in their result files.
--
-- This module has no BeamNG dependencies and is unit-tested outside the game.

local M = {}

-- Resolve a dotted path such as "core_vehicles.spawnNewVehicle" starting at
-- `root` (defaults to _G). Returns the value, or nil if any segment is missing.
-- Never raises, even if a segment is a userdata with a throwing __index.
function M.resolve(path, root)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  local current = root or _G
  for segment in string.gmatch(path, "[^%.]+") do
    if current == nil then
      return nil
    end
    local ok, value = pcall(function()
      return current[segment]
    end)
    if not ok then
      return nil
    end
    current = value
  end
  return current
end

-- True if the dotted path resolves to a non-nil value.
function M.has(path, root)
  return M.resolve(path, root) ~= nil
end

-- Describe a dotted path: { path, present, kind }.
-- `kind` is the Lua type name, or "missing".
function M.describe(path, root)
  local value = M.resolve(path, root)
  return {
    path = path,
    present = value ~= nil,
    kind = value == nil and "missing" or type(value),
  }
end

-- Describe a list of dotted paths. Returns an array in the same order.
function M.describeAll(paths, root)
  local out = {}
  for i, path in ipairs(paths) do
    out[i] = M.describe(path, root)
  end
  return out
end

-- Call `fn` with arguments under pcall.
-- Returns a result table: { ok = bool, value = first return, error = string }.
-- `value` holds only the first return value, which covers every use so far.
function M.call(fn, ...)
  if type(fn) ~= "function" then
    return { ok = false, error = "not a function (" .. type(fn) .. ")" }
  end
  local results = { pcall(fn, ...) }
  if results[1] then
    return { ok = true, value = results[2] }
  end
  return { ok = false, error = tostring(results[2]) }
end

-- Resolve a dotted path and call it as a plain function (no self).
function M.callPath(path, ...)
  local fn = M.resolve(path)
  if fn == nil then
    return { ok = false, error = "missing: " .. tostring(path) }
  end
  return M.call(fn, ...)
end

-- Resolve "object.method" and call it with the object as self, the way
-- obj:method(...) would. Use for C++ bound objects such as `be` or `scenetree`.
function M.callMethod(objectPath, methodName, ...)
  local object = M.resolve(objectPath)
  if object == nil then
    return { ok = false, error = "missing: " .. tostring(objectPath) }
  end
  local okLookup, method = pcall(function()
    return object[methodName]
  end)
  if not okLookup or method == nil then
    return { ok = false, error = "missing method: " .. tostring(objectPath) .. ":" .. tostring(methodName) }
  end
  return M.call(method, object, ...)
end

return M
