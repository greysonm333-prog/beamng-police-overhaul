-- pog_core_config: validated settings with user overrides saved to disk.
--
-- Each system declares the settings it owns, with a type, default and limits:
--
--   config.define("pool.size", { type = "integer", default = 6, min = 0, max = 12,
--                                description = "Police cars pre-spawned at level load" })
--   config.get("pool.size")            --> 6, or the user's saved value
--   config.set("pool.size", 4)         --> true; emits "config.changed"
--   config.set("pool.size", 99)        --> false, "pool.size: 99 is above the maximum 12"
--
-- Only values that differ from their defaults are written to the user file
-- (settings/pog/config.json in the BeamNG user folder), so changing a default
-- in code reaches every user who never touched that setting. Values in the
-- file that fail validation are ignored with a warning, never applied.
-- A saved value whose key is not defined yet is held until define() runs,
-- so systems can declare their settings in any order.
--
-- Types: "boolean", "number", "integer", "string", "enum" (needs `values`).
-- `slider = true` (number/integer with min and max) shows it as a slider in POG Control > Settings.
-- `session = true` marks a test/debug setting that lasts until the game restarts: it is never saved, and a
-- value for it found in the file is dropped (a run sheet's "trail" driver stayed on for a whole later test).
-- No BeamNG dependencies (file access is injectable); unit-tested outside the game.

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events" }

M.FILE = "settings/pog/config.json"
M.FILE_VERSION = 1

local specs = {}      -- key -> spec
local order = {}      -- keys in definition order
local values = {}     -- key -> current value (only for defined keys)
local pending = {}    -- key -> raw value from the file, waiting for define()
local dirty = false

local io = {
  read = function(path)
    local fn = rawget(_G, "jsonReadFile")
    if type(fn) ~= "function" then
      return nil, "jsonReadFile unavailable"
    end
    local ok, data = pcall(fn, path)
    if not ok then
      return nil, tostring(data)
    end
    return data
  end,
  write = function(path, data)
    local fn = rawget(_G, "jsonWriteFile")
    if type(fn) ~= "function" then
      return false, "jsonWriteFile unavailable"
    end
    local ok, err = pcall(fn, path, data, true)
    if not ok then
      return false, tostring(err)
    end
    return true
  end,
}

local function logger()
  return rawget(_G, "pog_core_log")
end

local function warn(fmt, ...)
  local log = logger()
  if log then
    log.warn("config", fmt, ...)
  end
end

local function emit(name, payload)
  local events = rawget(_G, "pog_core_events")
  if events then
    events.emit(name, payload)
  end
end

local function describeValue(v)
  if type(v) == "string" then
    return string.format("%q", v)
  end
  return tostring(v)
end

-- Check `value` against `spec`. Returns the (possibly normalised) value, or nil and a reason.
local function validate(key, spec, value)
  local t = spec.type
  if t == "boolean" then
    if type(value) ~= "boolean" then
      return nil, string.format("%s: expected true or false, got %s", key, describeValue(value))
    end
    return value
  elseif t == "number" or t == "integer" then
    if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
      return nil, string.format("%s: expected a number, got %s", key, describeValue(value))
    end
    if t == "integer" and value ~= math.floor(value) then
      return nil, string.format("%s: expected a whole number, got %s", key, describeValue(value))
    end
    if spec.min and value < spec.min then
      return nil, string.format("%s: %s is below the minimum %s", key, describeValue(value), tostring(spec.min))
    end
    if spec.max and value > spec.max then
      return nil, string.format("%s: %s is above the maximum %s", key, describeValue(value), tostring(spec.max))
    end
    return value
  elseif t == "string" then
    if type(value) ~= "string" then
      return nil, string.format("%s: expected text, got %s", key, describeValue(value))
    end
    return value
  elseif t == "enum" then
    for _, allowed in ipairs(spec.values) do
      if value == allowed then
        return value
      end
    end
    local names = {}
    for i, allowed in ipairs(spec.values) do
      names[i] = describeValue(allowed)
    end
    return nil, string.format("%s: %s is not one of %s", key, describeValue(value), table.concat(names, ", "))
  end
  return nil, string.format("%s: unknown setting type %s", key, tostring(t))
end

-- Declare a setting. Redefining a key replaces its spec and keeps a still-valid value.
function M.define(key, spec)
  assert(type(key) == "string" and key ~= "", "config.define: key must be a non-empty string")
  assert(type(spec) == "table", "config.define: spec must be a table")
  if spec.type == "enum" then
    assert(type(spec.values) == "table" and #spec.values > 0, "config.define: enum " .. key .. " needs values")
  end
  local default, err = validate(key, spec, spec.default)
  assert(default ~= nil, "config.define: invalid default for " .. key .. ": " .. tostring(err))
  if not specs[key] then
    order[#order + 1] = key
  end
  specs[key] = spec
  local current = values[key]
  if current ~= nil and validate(key, spec, current) == nil then
    current = nil
  end
  if pending[key] ~= nil and spec.session then
    warn("dropping saved value of session-only setting %s (%s)", key, describeValue(pending[key]))
    pending[key] = nil
    dirty = true
  elseif pending[key] ~= nil then
    local fromFile, reason = validate(key, spec, pending[key])
    pending[key] = nil
    if fromFile == nil then
      warn("ignoring saved value: %s", reason)
    else
      current = fromFile
    end
  end
  if current == nil then
    current = default
  end
  values[key] = current
end

-- Define several settings: config.defineAll({ ["a.b"] = spec, ... }) in sorted key order.
function M.defineAll(map)
  local keys = {}
  for key in pairs(map) do
    keys[#keys + 1] = key
  end
  table.sort(keys)
  for _, key in ipairs(keys) do
    M.define(key, map[key])
  end
end

function M.isDefined(key)
  return specs[key] ~= nil
end

-- Current value. Asking for an undefined key is a programming error.
function M.get(key)
  local spec = specs[key]
  if not spec then
    error("config.get: setting '" .. tostring(key) .. "' is not defined", 2)
  end
  return values[key]
end

-- Change a setting. Returns true, or false and a readable reason. Emits
-- "config.changed" { key, value, old } when the value actually changes.
-- The change is saved by the next save() (main saves after UI changes).
function M.set(key, value)
  local spec = specs[key]
  if not spec then
    return false, string.format("unknown setting '%s'", tostring(key))
  end
  local normalised, err = validate(key, spec, value)
  if normalised == nil then
    return false, err
  end
  local old = values[key]
  if old == normalised then
    return true
  end
  values[key] = normalised
  dirty = true
  emit("config.changed", { key = key, value = normalised, old = old })
  return true
end

-- Put a setting back to its default.
function M.reset(key)
  local spec = specs[key]
  if not spec then
    return false, string.format("unknown setting '%s'", tostring(key))
  end
  return M.set(key, spec.default)
end

-- Every defined setting, in definition order: { key, value, default, type, min, max, values, description,
-- slider (a number or integer with min and max that POG Control shows as a slider) }.
function M.describe()
  local out = {}
  for _, key in ipairs(order) do
    local spec = specs[key]
    out[#out + 1] = {
      key = key, value = values[key], default = spec.default, type = spec.type,
      min = spec.min, max = spec.max, values = spec.values, description = spec.description,
      slider = spec.slider == true and spec.min ~= nil and spec.max ~= nil or nil,
    }
  end
  return out
end

-- Values that differ from their defaults (what gets saved), plus pending keys.
function M.overrides()
  local out = {}
  for key, raw in pairs(pending) do
    out[key] = raw
  end
  for key, spec in pairs(specs) do
    if values[key] ~= spec.default and not spec.session then
      out[key] = values[key]
    end
  end
  return out
end

-- Read the user file. Missing file = all defaults. Returns true, or false and a reason.
function M.load()
  local data, err = io.read(M.FILE)
  if data == nil then
    -- A missing file is normal on first run; anything else is worth a warning.
    if err and err ~= "jsonReadFile unavailable" then
      warn("could not read %s: %s", M.FILE, tostring(err))
    end
    dirty = false
    return false, err or "no saved settings"
  end
  if type(data) ~= "table" or type(data.values) ~= "table" then
    warn("%s has no 'values' table; using defaults", M.FILE)
    dirty = false
    return false, "malformed file"
  end
  local dirtyAfterLoad = false
  for key, raw in pairs(data.values) do
    local spec = specs[key]
    if spec and spec.session then
      warn("dropping saved value of session-only setting %s (%s)", key, describeValue(raw))
      dirtyAfterLoad = true
    elseif spec then
      local v, reason = validate(key, spec, raw)
      if v == nil then
        warn("ignoring saved value: %s", reason)
      else
        values[key] = v
      end
    else
      pending[key] = raw
    end
  end
  dirty = dirtyAfterLoad -- rewrite the file without the dropped values on the next save
  return true
end

-- Write overrides to the user file if anything changed (or `force`).
function M.save(force)
  if not dirty and not force then
    return true
  end
  local ok, err = io.write(M.FILE, { version = M.FILE_VERSION, values = M.overrides() })
  if not ok then
    warn("could not write %s: %s", M.FILE, tostring(err))
    return false, err
  end
  dirty = false
  return true
end

function M.isDirty()
  return dirty
end

-- Test hooks.
function M.setIo(read, write)
  io.read = read or io.read
  io.write = write or io.write
end

function M.clear()
  specs, order, values, pending, dirty = {}, {}, {}, {}, false
end

return M
