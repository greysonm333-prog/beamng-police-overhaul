-- pog_dragy_store: Dragy run history and personal bests, per car setup. Pure logic;
-- file access is passed in (pog_dragy_main passes pog_adapter.readJson / writeJson).
--
--   local id = store.identify(pog_adapter.vehicleSetup(vehId))  --> { key, name, model, config }
--   local data = store.load(pog_adapter.readJson)                 --> history (never nil)
--   local rec = store.record(data, id, timeslip, os.time())      --> { newBests, bests, ... }
--   store.save(data, pog_adapter.writeJson)
--
-- A car setup is the model plus every part choice and tuning variable. Its key is the
-- model followed by a hash of the sorted "slot=part" and "var=value" pairs, so the same
-- build always gets the same key and any change of part or tuning gets a new one. Its
-- name is readable: the model, the config file name and a short piece of the hash.
--
-- File format (settings/pog/dragy/history.json, version 1):
--   { version = 1, setups = { [key] = {
--       key, name, model, config, created, updated,     -- created/updated: os.time() seconds
--       runs = { { at, kind, endReason, peakMps, rollout, results = { {id, timeS, distM,
--                  trapMps, gradePct, slopeFlag, valid} } }, ... },   -- oldest first
--       bests = { [bestKey] = { id, timeS, distM, trapMps, gradePct, at, rollout, rankBy } } } } }
--   bestKey is the measurement id, plus "@rollout" for standing results timed with the
--   1-foot rollout (those are not comparable with results timed without it).

local M = {}

M.FILE = "settings/pog/dragy/history.json"
M.VERSION = 1
M.MAX_RUNS_PER_SETUP = 50   -- older runs are dropped; bests are kept separately
M.MAX_SETUPS = 100          -- least recently used setups are dropped beyond this
M.ROLLOUT_SUFFIX = "@rollout"
M.HASH_CHARS_IN_NAME = 4

local function finite(x)
  return type(x) == "number" and x == x and x ~= math.huge and x ~= -math.huge
end

-- Hashing ----------------------------------------------------------------------------------------

-- Two 32-bit polynomial hashes of `s`, as 16 hex characters. Pure arithmetic (no bit
-- library): every intermediate stays below 2^53, so doubles hold it exactly.
function M.hash(s)
  local h1, h2 = 5381, 52711
  for i = 1, #s do
    local c = s:byte(i)
    h1 = (h1 * 33 + c) % 4294967296
    h2 = (h2 * 65599 + c) % 4294967296
  end
  return string.format("%08x%08x", h1, h2)
end

local function valueText(v)
  if type(v) == "number" then
    if v == math.floor(v) and math.abs(v) < 1e15 then
      return string.format("%d", v)
    end
    return string.format("%.6g", v)
  end
  return tostring(v)
end

local function sortedPairsText(t)
  local keys = {}
  if type(t) == "table" then
    for k, v in pairs(t) do
      local tv = type(v)
      if tv == "string" or tv == "number" or tv == "boolean" then
        keys[#keys + 1] = tostring(k)
      end
    end
  end
  table.sort(keys)
  local parts = {}
  for i, k in ipairs(keys) do
    parts[i] = k .. "=" .. valueText(t[k])
  end
  return table.concat(parts, ";")
end

-- The canonical text of a setup: "model|slot=part;...|var=value;..." (sorted).
function M.canonical(setup)
  setup = type(setup) == "table" and setup or {}
  return tostring(setup.model or "?") .. "|" .. sortedPairsText(setup.parts) .. "|" .. sortedPairsText(setup.vars)
end

local function configName(path)
  if type(path) ~= "string" or path == "" then
    return nil
  end
  local base = path:match("([^/\\]+)$") or path
  base = base:gsub("%.pc$", "")
  return base ~= "" and base or nil
end

-- Identity of a setup from pog_adapter.vehicleSetup(): { key, name, model, config }.
-- A missing or unreadable setup gets the key "unknown".
function M.identify(setup)
  if type(setup) ~= "table" or setup.model == nil then
    return { key = "unknown", name = "Unknown car", model = nil, config = nil }
  end
  local model = tostring(setup.model)
  local h = M.hash(M.canonical(setup))
  local config = configName(setup.configFile)
  local name = model .. (config and (" " .. config) or "") .. " #" .. h:sub(1, M.HASH_CHARS_IN_NAME)
  return { key = model .. "-" .. h, name = name, model = model, config = config }
end

-- Results and bests ------------------------------------------------------------------------------

-- The key a result's best is stored under (see the file format above).
function M.bestKey(result, rollout)
  local id = tostring(result.id)
  if rollout and result.standing then
    return id .. M.ROLLOUT_SUFFIX
  end
  return id
end

-- Whether a result may become a personal best: valid, not slope-flagged, with a
-- finite ranked value.
function M.qualifies(result)
  if type(result) ~= "table" or result.valid == false or result.slopeFlag == true then
    return false
  end
  return finite(result[result.rankBy or "timeS"])
end

-- Whether `result` beats `best` (lower ranked value; ties keep the old best).
function M.isBetter(result, best)
  if not M.qualifies(result) then
    return false
  end
  if type(best) ~= "table" then
    return true
  end
  local field = result.rankBy or "timeS"
  local old = best[field]
  return not finite(old) or result[field] < old
end

local function compactResult(r)
  return {
    id = r.id, timeS = finite(r.timeS) and r.timeS or nil, distM = finite(r.distM) and r.distM or nil,
    trapMps = finite(r.trapMps) and r.trapMps or nil, gradePct = finite(r.gradePct) and r.gradePct or nil,
    slopeFlag = r.slopeFlag == true, valid = r.valid ~= false, standing = r.standing == true or nil,
    rankBy = r.rankBy,
  }
end

-- History ----------------------------------------------------------------------------------------

-- A new, empty history.
function M.empty()
  return { version = M.VERSION, setups = {} }
end

local function cleanResult(r)
  if type(r) ~= "table" or type(r.id) ~= "string" then
    return nil
  end
  local c = compactResult(r)
  if c.timeS == nil and c.distM == nil then
    return nil
  end
  return c
end

local function cleanSetup(key, s)
  if type(key) ~= "string" or type(s) ~= "table" then
    return nil
  end
  local out = {
    key = key, name = type(s.name) == "string" and s.name or key,
    model = type(s.model) == "string" and s.model or nil, config = type(s.config) == "string" and s.config or nil,
    created = finite(s.created) and s.created or 0, updated = finite(s.updated) and s.updated or 0,
    runs = {}, bests = {},
  }
  if type(s.runs) == "table" then
    for _, run in ipairs(s.runs) do
      if type(run) == "table" and type(run.results) == "table" then
        local results = {}
        for _, r in ipairs(run.results) do
          results[#results + 1] = cleanResult(r)
        end
        out.runs[#out.runs + 1] = {
          at = finite(run.at) and run.at or 0, kind = type(run.kind) == "string" and run.kind or "unknown",
          endReason = type(run.endReason) == "string" and run.endReason or nil,
          peakMps = finite(run.peakMps) and run.peakMps or nil, rollout = run.rollout == true, results = results,
        }
      end
    end
    while #out.runs > M.MAX_RUNS_PER_SETUP do
      table.remove(out.runs, 1)
    end
  end
  if type(s.bests) == "table" then
    for bk, b in pairs(s.bests) do
      local c = type(bk) == "string" and cleanResult(b) or nil
      if c then
        c.at = finite(b.at) and b.at or 0
        c.rollout = b.rollout == true
        out.bests[bk] = c
      end
    end
  end
  return out
end

-- Validate data read from the file. Returns a usable history (never nil) and a
-- warning string when something was wrong. A file from a newer format version is
-- loaded read-only (`readOnly = true`) so it is never overwritten by this version.
function M.sanitize(raw)
  if raw == nil then
    return M.empty(), nil
  end
  if type(raw) ~= "table" then
    return M.empty(), "history file is not a JSON object; starting a new history"
  end
  local version = raw.version
  if not finite(version) then
    return M.empty(), "history file has no version; starting a new history"
  end
  local data = M.empty()
  local warning
  if version > M.VERSION then
    data.readOnly = true
    warning = string.format("history file is version %s, newer than %d; it will not be overwritten",
      tostring(version), M.VERSION)
  end
  local dropped = 0
  if type(raw.setups) == "table" then
    for key, s in pairs(raw.setups) do
      local clean = cleanSetup(key, s)
      if clean then
        data.setups[key] = clean
      else
        dropped = dropped + 1
      end
    end
  end
  if dropped > 0 and not warning then
    warning = string.format("dropped %d unreadable setup entries from the history file", dropped)
  end
  return data, warning
end

-- Read and validate the history with readFn(path) -> table | nil, err. Never fails:
-- a missing or corrupt file gives an empty history. Returns data, warning.
function M.load(readFn)
  if type(readFn) ~= "function" then
    return M.empty(), "no file reader"
  end
  local ok, raw = pcall(readFn, M.FILE)
  if not ok then
    return M.empty(), "could not read " .. M.FILE .. ": " .. tostring(raw)
  end
  return M.sanitize(raw)
end

-- Write the history with writeFn(path, table) -> true | false, err.
-- Returns true, or false and a reason.
function M.save(data, writeFn)
  if type(data) ~= "table" then
    return false, "no history"
  end
  if data.readOnly then
    return false, "history file is from a newer version; not overwriting it"
  end
  if type(writeFn) ~= "function" then
    return false, "no file writer"
  end
  local out = { version = M.VERSION, setups = data.setups }
  local ok, res, err = pcall(writeFn, M.FILE, out)
  if not ok then
    return false, tostring(res)
  end
  if res == false or res == nil then
    return false, tostring(err or "write failed")
  end
  return true
end

local function pruneSetups(data)
  local list = {}
  for key, s in pairs(data.setups) do
    list[#list + 1] = { key = key, updated = s.updated or 0 }
  end
  if #list <= M.MAX_SETUPS then
    return
  end
  table.sort(list, function(a, b)
    if a.updated ~= b.updated then
      return a.updated < b.updated
    end
    return a.key < b.key
  end)
  for i = 1, #list - M.MAX_SETUPS do
    data.setups[list[i].key] = nil
  end
end

-- Record a finished timeslip for a setup identity (from identify()) at time `now`
-- (os.time() seconds). Returns { setup = identity, newBests = { [resultId] = true },
-- bests = { [bestKey] = best }, previous = { [resultId] = old best or nil } }.
function M.record(data, identity, timeslip, now)
  identity = type(identity) == "table" and identity or M.identify(nil)
  now = finite(now) and now or 0
  local key = identity.key
  local s = data.setups[key]
  if not s then
    s = { key = key, name = identity.name, model = identity.model, config = identity.config, created = now,
      updated = now, runs = {}, bests = {} }
    data.setups[key] = s
  end
  s.name = identity.name or s.name
  s.updated = now
  local slip = type(timeslip) == "table" and timeslip or {}
  local results = type(slip.results) == "table" and slip.results or {}
  local run = { at = now, kind = slip.kind, endReason = slip.endReason, peakMps = finite(slip.peakMps)
    and slip.peakMps or nil, rollout = slip.rollout == true, results = {} }
  local newBests, previous = {}, {}
  for _, r in ipairs(results) do
    if type(r) == "table" and type(r.id) == "string" then
      run.results[#run.results + 1] = compactResult(r)
      local bk = M.bestKey(r, slip.rollout)
      previous[r.id] = s.bests[bk]
      if M.isBetter(r, s.bests[bk]) then
        local best = compactResult(r)
        best.at = now
        best.rollout = slip.rollout == true
        s.bests[bk] = best
        newBests[r.id] = true
      end
    end
  end
  s.runs[#s.runs + 1] = run
  while #s.runs > M.MAX_RUNS_PER_SETUP do
    table.remove(s.runs, 1)
  end
  pruneSetups(data)
  return { setup = identity, newBests = newBests, bests = s.bests, previous = previous }
end

-- Bests for a setup key (empty table if none).
function M.bests(data, key)
  local s = type(data) == "table" and data.setups and data.setups[key]
  return s and s.bests or {}
end

-- The stored best that matches a result in a timeslip (same bestKey), or nil.
function M.bestFor(data, key, result, rollout)
  return M.bests(data, key)[M.bestKey(result, rollout)]
end

-- Number of stored runs for a setup key.
function M.runCount(data, key)
  local s = type(data) == "table" and data.setups and data.setups[key]
  return s and #s.runs or 0
end

-- Remove one setup's history ("*" removes everything). Returns true if anything was removed.
function M.clear(data, key)
  if type(data) ~= "table" or type(data.setups) ~= "table" then
    return false
  end
  if key == "*" then
    local any = next(data.setups) ~= nil
    data.setups = {}
    return any
  end
  if data.setups[key] then
    data.setups[key] = nil
    return true
  end
  return false
end

return M
