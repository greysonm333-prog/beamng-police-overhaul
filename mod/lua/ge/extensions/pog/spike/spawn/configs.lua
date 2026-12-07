-- pog_spike_spawn_configs: pure helpers for the `spawn` spike: find police vehicle configurations in the
-- data returned by core_vehicles.getConfigList(), and small table utilities.
--
-- getConfigList(array) returns {configs, filters, displayInfo} (beamng-lua-atlas,
-- 0.40.5); `configs` is an array when `array` is true, otherwise a keyed table.
-- Public mods (RLS Career Overhaul, built for v0.40) read entries with `model_key`,
-- `key`, `aggregates` and info fields such as `["Config Type"]`; stock police
-- configs are tagged `"Config Type": "Police"`. The entry fields are unverified.
-- The helpers accept both `{configs = {...}}` and a bare table, and record what
-- they found, so a different shape shows up in the results instead of crashing.
-- Unit-tested in tests/spec/spawn_configs_spec.lua.

-- Loaded in game as a GE extension (a dependency of pog_spike_spawn) and
-- reached through its global.

local M = {}

-- Lower-case words in a config key or name that suggest a police vehicle.
M.NAME_KEYWORDS = { "police", "interceptor", "pursuit", "patrol", "sheriff", "trooper" }

-- Stock config used when the preferred list is empty (fullsize "police" exists in
-- vanilla per RLS's v0.40 fallback group; still verified at runtime by spawning).
M.FALLBACK = { model = "fullsize", config = "police" }

local function lower(s)
  return type(s) == "string" and string.lower(s) or nil
end

-- "Config Type" may be a plain string, or under `aggregates` a set like {Police = true}.
local function configTypeOf(entry)
  local direct = entry["Config Type"] or entry.configType
  if type(direct) == "string" then
    return direct
  end
  local agg = type(entry.aggregates) == "table" and entry.aggregates["Config Type"] or nil
  if type(agg) == "string" then
    return agg
  elseif type(agg) == "table" then
    local keys = {}
    for k in pairs(agg) do
      keys[#keys + 1] = tostring(k)
    end
    table.sort(keys)
    return keys[1]
  end
  return nil
end

--- Turn the raw getConfigList() result into an array of
-- { model, config, name, configType, modelType } sorted by model then config.
-- Entries without both a model and a config key are skipped.
function M.normalizeConfigList(raw)
  local out = {}
  if type(raw) ~= "table" then
    return out
  end
  local source = type(raw.configs) == "table" and raw.configs or raw
  for _, entry in pairs(source) do
    if type(entry) == "table" then
      local model = entry.model_key or entry.model
      local config = entry.key or entry.config
      if type(model) == "string" and type(config) == "string" then
        out[#out + 1] = {
          model = model,
          config = config,
          name = entry.Name or entry.Configuration or config,
          configType = configTypeOf(entry),
          modelType = type(entry.Type) == "string" and entry.Type or nil,
        }
      end
    end
  end
  table.sort(out, function(a, b)
    if a.model ~= b.model then
      return a.model < b.model
    end
    return a.config < b.config
  end)
  return out
end

--- Why an entry looks like a police config: "configType", "name", or nil.
-- "configType" means the config is tagged Config Type = Police (most reliable);
-- "name" means only a keyword matched the config key or display name.
function M.policeReason(entry)
  if lower(entry.configType) == "police" then
    return "configType"
  end
  local haystack = (lower(entry.config) or "") .. " " .. (lower(entry.name) or "")
  for _, word in ipairs(M.NAME_KEYWORDS) do
    if string.find(haystack, word, 1, true) then
      return "name"
    end
  end
  return nil
end

--- Filter a normalized list to police configs. Each result carries `reason`.
function M.findPoliceConfigs(list)
  local out = {}
  for _, e in ipairs(list) do
    local reason = M.policeReason(e)
    if reason then
      out[#out + 1] = {
        model = e.model, config = e.config, name = e.name,
        configType = e.configType, modelType = e.modelType, reason = reason,
      }
    end
  end
  return out
end

--- Parse an override string "model/config" into { model, config }, or nil.
function M.parseOverride(s)
  if type(s) ~= "string" then
    return nil
  end
  local model, config = string.match(s, "^([%w_%-]+)/([%w_%-]+)$")
  if not model then
    return nil
  end
  return { model = model, config = config }
end

--- Pick the config to spawn.
-- Order: a valid override; stock fullsize/police if listed; the first entry tagged
-- by configType; the first entry; finally the fallback (marked unverified).
-- Returns { model, config, source }.
function M.chooseConfig(policeList, override)
  local o = M.parseOverride(override)
  if o then
    return { model = o.model, config = o.config, source = "override" }
  end
  for _, e in ipairs(policeList) do
    if e.model == M.FALLBACK.model and e.config == M.FALLBACK.config then
      return { model = e.model, config = e.config, source = "stockPreferred" }
    end
  end
  for _, e in ipairs(policeList) do
    if e.reason == "configType" then
      return { model = e.model, config = e.config, source = "configType" }
    end
  end
  if policeList[1] then
    return { model = policeList[1].model, config = policeList[1].config, source = "nameMatch" }
  end
  return { model = M.FALLBACK.model, config = M.FALLBACK.config, source = "fallbackUnverified" }
end

--- Sorted names of the function-valued fields of a table (for recording an
-- engine module's API surface). Safe on non-tables and hostile metatables.
function M.functionNames(t)
  local names = {}
  if type(t) ~= "table" then
    return names
  end
  local ok = pcall(function()
    for k, v in pairs(t) do
      if type(v) == "function" then
        names[#names + 1] = tostring(k)
      end
    end
  end)
  if not ok then
    return {}
  end
  table.sort(names)
  return names
end

--- Deep copy of plain data (tables, numbers, strings, booleans), keeping key types,
-- so it can be handed back to the engine later (for example to restore police
-- vars that getPoliceVars() returns by reference). Functions and userdata are
-- skipped; cycles are copied once. Non-tables are returned as they are.
function M.deepCopy(value, seen)
  if type(value) ~= "table" then
    return value
  end
  seen = seen or {}
  if seen[value] then
    return seen[value]
  end
  local out = {}
  seen[value] = out
  for k, v in pairs(value) do
    local tv = type(v)
    if tv == "table" then
      out[k] = M.deepCopy(v, seen)
    elseif tv == "number" or tv == "string" or tv == "boolean" then
      out[k] = v
    end
  end
  return out
end

--- JSON-safe copy of a table's scalar fields (numbers, strings, booleans), one
-- level of nested tables included as their own scalar copies. Non-finite numbers
-- become strings ("inf", "nan") because JSON cannot hold them. Non-tables -> nil.
function M.copyScalars(t, depth)
  if type(t) ~= "table" then
    return nil
  end
  depth = depth or 1
  local out = {}
  for k, v in pairs(t) do
    local tv = type(v)
    if tv == "number" and (v ~= v or v == math.huge or v == -math.huge) then
      out[tostring(k)] = tostring(v) -- JSON has no NaN/inf
    elseif tv == "number" or tv == "string" or tv == "boolean" then
      out[tostring(k)] = v
    elseif tv == "table" and depth > 0 then
      out[tostring(k)] = M.copyScalars(v, depth - 1)
    end
  end
  return out
end

return M
