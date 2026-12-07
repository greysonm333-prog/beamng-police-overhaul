-- pog_spike_props_state: pure helpers that turn raw probe data into findings.
--
-- Covers: picking spike-strip models out of the vehicle catalogue, listing
-- their configurations, diffing electrics snapshots, measuring how much a
-- prop's node cloud changed shape (did the scissor extend?), and summarising
-- tire state before and after a drive-over.
--
-- No BeamNG dependencies.

local M = {}

-- Lower-case substrings that identify a spike-strip model or folder.
M.MODEL_PATTERNS = { "spike", "stinger" }

-- Thresholds for deciding that an action changed a strip's state.
M.GEOMETRY_CHANGE_M = 0.25 -- node-cloud extent change that counts as "moved/extended"
M.ELECTRICS_TOLERANCE = 1e-3

-- Field-name fragments (lower case) that identify tire state fields.
M.TIRE_FIELD_PATTERNS = { "pressure", "deflat", "punct", "leak", "burst", "broken", "flat" }

local function lower(s)
  return type(s) == "string" and s:lower() or ""
end

-- True if a model or path name looks like a spike strip.
function M.isSpikeName(name, patterns)
  local l = lower(name)
  for _, p in ipairs(patterns or M.MODEL_PATTERNS) do
    if l:find(p, 1, true) then
      return true
    end
  end
  return false
end

-- Normalise the many plausible shapes of core_vehicles.getModelList() into
-- an array of { name = key, info = table|nil }, sorted by name.
-- Accepted shapes: { models = X } with X being a map name->info or an array of
-- info tables carrying key/model/name; or X directly.
function M.normalizeModelList(raw)
  local out, seen = {}, {}
  if type(raw) ~= "table" then
    return out
  end
  local source = raw.models or raw
  if type(source) ~= "table" then
    return out
  end
  local function add(name, info)
    if type(name) == "string" and name ~= "" and not seen[name] then
      seen[name] = true
      out[#out + 1] = { name = name, info = type(info) == "table" and info or nil }
    end
  end
  for k, v in pairs(source) do
    if type(k) == "string" then
      add(k, v)
    elseif type(v) == "table" then
      add(v.key or v.model or v.name, v)
    elseif type(v) == "string" then
      add(v, nil)
    end
  end
  table.sort(out, function(a, b)
    return a.name < b.name
  end)
  return out
end

-- Pick spike-strip models from a normalised model list. A model matches if
-- its key, or its info.Name / info.Type text, contains a model pattern.
function M.spikeModels(models, patterns)
  local out = {}
  for _, m in ipairs(models or {}) do
    local info = m.info or {}
    if M.isSpikeName(m.name, patterns) or M.isSpikeName(info.Name, patterns) then
      out[#out + 1] = m
    end
  end
  return out
end

-- Model folder name from a path such as "/vehicles/spikestrip/" or
-- "vehicles/spikestrip/flex.pc". Returns nil if the path is not under vehicles/.
function M.modelFromPath(path)
  if type(path) ~= "string" then
    return nil
  end
  return path:gsub("\\", "/"):match("^/?vehicles/([^/]+)")
end

-- Configuration names from .pc paths of one model: "vehicles/m/flex_4m.pc" -> "flex_4m".
-- Returns a sorted array of { name, path } (path normalised without a leading slash).
function M.configsFromPaths(paths, model)
  local out, seen = {}, {}
  for _, p in ipairs(paths or {}) do
    local norm = tostring(p):gsub("\\", "/"):gsub("^/", "")
    local m, cfg = norm:match("^vehicles/([^/]+)/([^/]+)%.pc$")
    if m and (model == nil or m == model) and not seen[cfg] then
      seen[cfg] = true
      out[#out + 1] = { name = cfg, path = norm }
    end
  end
  table.sort(out, function(a, b)
    return a.name < b.name
  end)
  return out
end

-- Configuration names from core_vehicles.getModel(model).configs, which is
-- expected (unverified) to be a map configName -> info.
function M.configsFromModelInfo(modelInfo, model)
  local out = {}
  local configs = type(modelInfo) == "table" and modelInfo.configs
  if type(configs) ~= "table" then
    return out
  end
  for k, v in pairs(configs) do
    local name = type(k) == "string" and k or (type(v) == "table" and (v.key or v.name)) or nil
    if name then
      out[#out + 1] = { name = name, path = string.format("vehicles/%s/%s.pc", model, name) }
    end
  end
  table.sort(out, function(a, b)
    return a.name < b.name
  end)
  return out
end

-- Union of config lists by name (first list wins on conflicts), sorted.
function M.mergeConfigs(a, b)
  local out, seen = {}, {}
  for _, list in ipairs({ a or {}, b or {} }) do
    for _, c in ipairs(list) do
      if not seen[c.name] then
        seen[c.name] = true
        out[#out + 1] = c
      end
    end
  end
  table.sort(out, function(x, y)
    return x.name < y.name
  end)
  return out
end

-- Keep configs whose name contains `filter` (case-insensitive); all if filter is nil/"".
function M.filterConfigs(configs, filter)
  if type(filter) ~= "string" or filter == "" then
    return configs
  end
  local out = {}
  for _, c in ipairs(configs) do
    if lower(c.name):find(lower(filter), 1, true) then
      out[#out + 1] = c
    end
  end
  return out
end

-- Diff two numeric snapshots (maps key -> number|boolean). Booleans count as 0/1.
-- Returns a sorted array of { key, before, after } for keys that changed,
-- appeared or disappeared.
function M.diffValues(before, after, tolerance)
  tolerance = tolerance or M.ELECTRICS_TOLERANCE
  local function num(v)
    if type(v) == "boolean" then
      return v and 1 or 0
    end
    return type(v) == "number" and v or nil
  end
  local keys, seen = {}, {}
  for _, t in ipairs({ before or {}, after or {} }) do
    for k in pairs(t) do
      if not seen[k] then
        seen[k] = true
        keys[#keys + 1] = k
      end
    end
  end
  table.sort(keys, function(a, b)
    return tostring(a) < tostring(b)
  end)
  local out = {}
  for _, k in ipairs(keys) do
    local a, b = num((before or {})[k]), num((after or {})[k])
    if a == nil or b == nil then
      if a ~= b then
        out[#out + 1] = { key = k, before = a, after = b }
      end
    elseif math.abs(a - b) > tolerance then
      out[#out + 1] = { key = k, before = a, after = b }
    end
  end
  return out
end

-- Size of an extents table { min = {x,y,z}, max = {x,y,z} } as { x, y, z }, or nil.
function M.extentSize(ext)
  if type(ext) ~= "table" or type(ext.min) ~= "table" or type(ext.max) ~= "table" then
    return nil
  end
  return {
    x = ext.max.x - ext.min.x,
    y = ext.max.y - ext.min.y,
    z = ext.max.z - ext.min.z,
  }
end

-- Largest absolute change in any extent dimension between two snapshots, or nil.
function M.extentChange(a, b)
  local sa, sb = M.extentSize(a), M.extentSize(b)
  if not sa or not sb then
    return nil
  end
  return math.max(math.abs(sa.x - sb.x), math.abs(sa.y - sb.y), math.abs(sa.z - sb.z))
end

-- Decide whether an action changed the strip.
--   electricsDiff : output of diffValues
--   extentDelta   : output of extentChange (may be nil)
-- Returns { changed, geometryChanged, electricsChanged = count, keys = { changed key names } }.
-- Keys that change every frame on their own (timers, clocks) should be removed
-- from electricsDiff by the caller using a baseline diff (see subtractNoise).
function M.classifyEffect(electricsDiff, extentDelta, geometryThreshold)
  local keys = {}
  for _, d in ipairs(electricsDiff or {}) do
    keys[#keys + 1] = tostring(d.key)
  end
  local geometryChanged = extentDelta ~= nil and extentDelta > (geometryThreshold or M.GEOMETRY_CHANGE_M)
  return {
    changed = geometryChanged or #keys > 0,
    geometryChanged = geometryChanged,
    electricsChanged = #keys,
    keys = keys,
  }
end

-- Remove keys that also changed in a no-action baseline diff (noise).
function M.subtractNoise(diff, noiseDiff)
  local noise = {}
  for _, d in ipairs(noiseDiff or {}) do
    noise[d.key] = true
  end
  local out = {}
  for _, d in ipairs(diff or {}) do
    if not noise[d.key] then
      out[#out + 1] = d
    end
  end
  return out
end

local function isTireField(name)
  local l = lower(name)
  for _, p in ipairs(M.TIRE_FIELD_PATTERNS) do
    if l:find(p, 1, true) then
      return true
    end
  end
  return false
end

M.isTireField = isTireField

-- Summarise tire records from the vehicle probe:
--   wheels : array of { name = string, fields = { fieldName = number|boolean } }
-- Returns { wheelCount, deflatedCount, minPressure, meanPressure, pressureField }.
-- "Deflated" counts wheels with any boolean tire field that is true
-- (e.g. isTireDeflated). Pressure uses the first numeric field containing "pressure".
function M.tireSummary(wheels)
  local summary = { wheelCount = 0, deflatedCount = 0 }
  local sum, n = 0, 0
  for _, w in ipairs(wheels or {}) do
    summary.wheelCount = summary.wheelCount + 1
    local deflated = false
    local names = {}
    for k in pairs(w.fields or {}) do
      names[#names + 1] = k
    end
    table.sort(names)
    local pressureTaken = false
    for _, k in ipairs(names) do
      local v = w.fields[k]
      if type(v) == "boolean" and v and isTireField(k) and not lower(k):find("pressure", 1, true) then
        deflated = true
      elseif type(v) == "number" and not pressureTaken and lower(k):find("pressure", 1, true) then
        pressureTaken = true
        summary.pressureField = summary.pressureField or k
        sum, n = sum + v, n + 1
        summary.minPressure = summary.minPressure and math.min(summary.minPressure, v) or v
      end
    end
    if deflated then
      summary.deflatedCount = summary.deflatedCount + 1
    end
  end
  if n > 0 then
    summary.meanPressure = sum / n
  end
  return summary
end

-- Compare tire records before/after: per wheel, which tire fields changed.
-- Returns an array of { name, changes = diffValues output } for wheels with changes.
function M.compareTires(before, after)
  local byName = {}
  for _, w in ipairs(before or {}) do
    byName[w.name] = w.fields
  end
  local out = {}
  for _, w in ipairs(after or {}) do
    local changes = M.diffValues(byName[w.name] or {}, w.fields or {})
    if #changes > 0 then
      out[#out + 1] = { name = w.name, changes = changes }
    end
  end
  return out
end

-- Basic statistics over an array of numbers: { n, min, max, mean } or { n = 0 }.
function M.stats(values)
  local n, sum, mn, mx = 0, 0, math.huge, -math.huge
  for _, v in ipairs(values or {}) do
    if type(v) == "number" then
      n, sum = n + 1, sum + v
      mn, mx = math.min(mn, v), math.max(mx, v)
    end
  end
  if n == 0 then
    return { n = 0 }
  end
  return { n = n, min = mn, max = mx, mean = sum / n }
end

return M
