-- pog_police_configs: find police vehicle configs in this install and choose the
-- pool's fleet. Pure functions over the plain data from core_vehicles.getConfigList()
-- (via pog_adapter.configList()); unit-tested in tests/spec/police_configs_spec.lua.
--
-- getConfigList returns {configs, filters, displayInfo}; entries carry `model_key`,
-- `key`, `Name`, and "Config Type" either directly or under `aggregates`. Stock
-- police configs are tagged "Config Type" = "Police" [verified in M0, 1,873 configs].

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

--- Parse a fleet override "model/config, model/config" into a list (invalid parts skipped).
function M.parseFleet(s)
  local out = {}
  if type(s) ~= "string" then
    return out
  end
  for part in string.gmatch(s, "[^,]+") do
    local entry = M.parseOverride((part:gsub("^%s+", ""):gsub("%s+$", "")))
    if entry then
      out[#out + 1] = entry
    end
  end
  return out
end

--- Choose `size` pool cars from the police list.
-- Order of preference: the user's fleet override (repeated to fill the pool), configs
-- tagged Config Type = Police, then name matches. Within a group, models are taken
-- round-robin so the pool mixes vehicles, at most `maxModels` distinct models (each
-- distinct model costs load time and memory). With no police configs at all, the
-- stock fullsize/police fallback is used and marked unverified.
-- Returns an array of { model, config, name, source }.
function M.chooseFleet(policeList, size, override, maxModels)
  local out = {}
  if size <= 0 then
    return out
  end
  maxModels = maxModels or 3
  local overrides = M.parseFleet(override)
  if #overrides > 0 then
    for i = 1, size do
      local o = overrides[(i - 1) % #overrides + 1]
      out[i] = { model = o.model, config = o.config, name = o.config, source = "override" }
    end
    return out
  end
  local tagged, named = {}, {}
  for _, e in ipairs(policeList or {}) do
    if e.reason == "configType" then
      tagged[#tagged + 1] = e
    elseif e.reason == "name" then
      named[#named + 1] = e
    end
  end
  local group = #tagged > 0 and tagged or named
  if #group == 0 then
    for i = 1, size do
      out[i] = {
        model = M.FALLBACK.model, config = M.FALLBACK.config, name = "fallback", source = "fallbackUnverified",
      }
    end
    return out
  end
  -- Bucket by model, stock fallback model first so the best-known car leads.
  local buckets, models = {}, {}
  for _, e in ipairs(group) do
    if not buckets[e.model] then
      buckets[e.model] = {}
      models[#models + 1] = e.model
    end
    table.insert(buckets[e.model], e)
  end
  table.sort(models, function(x, y)
    if (x == M.FALLBACK.model) ~= (y == M.FALLBACK.model) then
      return x == M.FALLBACK.model
    end
    return x < y
  end)
  while #models > maxModels do
    table.remove(models)
  end
  local source = #tagged > 0 and "configType" or "nameMatch"
  local cursor = {}
  for i = 1, size do
    local model = models[(i - 1) % #models + 1]
    local list = buckets[model]
    local k = (cursor[model] or 0) % #list + 1
    cursor[model] = k
    local e = list[k]
    out[i] = { model = e.model, config = e.config, name = e.name, source = source }
  end
  return out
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

return M
