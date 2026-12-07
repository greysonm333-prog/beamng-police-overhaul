-- pog_spike_props_candidates: guesses at how a spike strip is deployed and retracted.
--
-- We do not know how the vanilla spike strips (BeamNG v0.37+) are operated
-- remotely. This module turns what the spike discovers about a strip
-- (its input actions, its vehicle controllers and its electrics keys) into an
-- ordered list of deploy/retract "candidates" to try, and turns each action
-- into a small, validated spec the vehicle-side probe can execute.
--
-- Specs (all identifiers validated with isIdentifier):
--   { kind = "controller", controller = "name", fn = "name", args = { literal, ... } }
--   { kind = "electrics", key = "name", value = number }
--
-- No BeamNG dependencies.

local M = {}

-- Word stems that suggest an action deploys, retracts or toggles a strip.
-- Matched against lower-case tokens split from camelCase / snake_case names.
M.DEPLOY_STEMS = { "deploy", "extend", "arm", "launch", "open", "activat", "unfold", "fire", "trigger" }
M.RETRACT_STEMS = { "retract", "disarm", "close", "stow", "fold", "deactivat", "reset", "rewind" }
M.TOGGLE_STEMS = { "toggle" }
-- Words that make a name relevant to spike strips even without an action verb.
M.RELEVANT_STEMS = { "spike", "strip", "scissor", "remote", "launcher", "edge", "flex" }

M.DEFAULT_MAX_CANDIDATES = 6

-- True if s is a plain Lua identifier (safe to embed in generated code).
function M.isIdentifier(s)
  return type(s) == "string" and s:match("^[%a_][%w_]*$") ~= nil
end

-- Split a name into lower-case tokens: "toggleSpike_strip2" -> { "toggle", "spike", "strip2" }.
function M.tokenize(name)
  local tokens = {}
  if type(name) ~= "string" then
    return tokens
  end
  -- Insert separators at camelCase boundaries, then split on anything non-alphanumeric.
  local spaced = name:gsub("(%l)(%u)", "%1 %2"):gsub("(%u)(%u%l)", "%1 %2")
  for token in spaced:gmatch("%w+") do
    tokens[#tokens + 1] = token:lower()
  end
  return tokens
end

local function tokenHasStem(tokens, stems)
  for _, token in ipairs(tokens) do
    for _, stem in ipairs(stems) do
      if token:sub(1, #stem) == stem then
        return true
      end
    end
  end
  return false
end

-- Classify a name as "retract", "toggle", "deploy" or nil.
-- Retract wins over deploy so "disarm" is never read as "arm".
function M.classify(name)
  local tokens = M.tokenize(name)
  if tokenHasStem(tokens, M.RETRACT_STEMS) then
    return "retract"
  end
  if tokenHasStem(tokens, M.TOGGLE_STEMS) then
    return "toggle"
  end
  if tokenHasStem(tokens, M.DEPLOY_STEMS) then
    return "deploy"
  end
  return nil
end

-- True if a name mentions spike-strip words or an action verb.
function M.isRelevant(name)
  return M.classify(name) ~= nil or tokenHasStem(M.tokenize(name), M.RELEVANT_STEMS)
end

-- Parse a comma-separated literal argument list: numbers, true/false, nil and
-- quoted identifier-like strings. Returns an array or nil, reason.
function M.parseArgs(text)
  local args = {}
  text = (text or ""):match("^%s*(.-)%s*$")
  if text == "" then
    return args
  end
  for raw in (text .. ","):gmatch("([^,]*),") do
    local item = raw:match("^%s*(.-)%s*$")
    local num = tonumber(item)
    local str = item:match("^\"([%w_%.%-]*)\"$") or item:match("^'([%w_%.%-]*)'$")
    if num then
      args[#args + 1] = num
    elseif item == "true" then
      args[#args + 1] = true
    elseif item == "false" then
      args[#args + 1] = false
    elseif str then
      args[#args + 1] = str
    else
      return nil, "non-literal argument: " .. item
    end
  end
  return args
end

-- Parse one line of action code (e.g. an input action's onDown string) into a spec.
-- Recognised forms:
--   controller.getControllerSafe("name").fn(args)   (also getController, ':' calls)
--   electrics.values.key = number / electrics.values["key"] = number
-- Returns spec or nil, reason.
function M.parseActionCode(code)
  if type(code) ~= "string" then
    return nil, "no code"
  end
  local ctrl, fn, argText = code:match(
    "controller%.getController%a*%(%s*[\"']([%w_]+)[\"']%s*%)%s*[%.:]%s*([%a_][%w_]*)%s*%(([^%)]*)%)")
  if ctrl then
    local args, err = M.parseArgs(argText)
    if not args then
      return nil, err
    end
    return { kind = "controller", controller = ctrl, fn = fn, args = args }
  end
  local key, value = code:match("electrics%.values%.([%a_][%w_]*)%s*=%s*(%-?[%d%.]+)")
  if not key then
    key, value = code:match("electrics%.values%[%s*[\"']([%w_]+)[\"']%s*%]%s*=%s*(%-?[%d%.]+)")
  end
  if key and tonumber(value) then
    return { kind = "electrics", key = key, value = tonumber(value) }
  end
  return nil, "unrecognised action code"
end

-- Stable text key for a spec, for de-duplication and logs.
function M.specKey(spec)
  if not spec then
    return "none"
  end
  if spec.kind == "electrics" then
    return string.format("electrics.%s=%s", tostring(spec.key), tostring(spec.value))
  end
  local parts = {}
  for i, a in ipairs(spec.args or {}) do
    parts[i] = tostring(a)
  end
  return string.format("%s.%s(%s)", tostring(spec.controller), tostring(spec.fn), table.concat(parts, ","))
end

-- Validate a spec. Returns true or false, reason.
function M.validateSpec(spec)
  if type(spec) ~= "table" then
    return false, "spec is not a table"
  end
  if spec.kind == "electrics" then
    if not M.isIdentifier(spec.key) then
      return false, "bad electrics key"
    end
    if type(spec.value) ~= "number" or spec.value ~= spec.value then
      return false, "bad electrics value"
    end
    return true
  elseif spec.kind == "controller" then
    if not M.isIdentifier(spec.controller) or not M.isIdentifier(spec.fn) then
      return false, "bad controller or function name"
    end
    for _, a in ipairs(spec.args or {}) do
      local t = type(a)
      if t == "string" then
        if not a:match("^[%w_%.%-]*$") then
          return false, "bad string argument"
        end
      elseif t ~= "number" and t ~= "boolean" then
        return false, "bad argument type " .. t
      end
    end
    return true
  end
  return false, "unknown spec kind " .. tostring(spec.kind)
end

local function literal(v)
  local t = type(v)
  if t == "number" then
    if v ~= v or v == math.huge or v == -math.huge then
      return "0"
    end
    return string.format("%.17g", v)
  elseif t == "boolean" then
    return tostring(v)
  end
  return string.format("%q", tostring(v))
end

-- Render a validated spec as a Lua table constructor for queueLuaCommand.
-- Returns the string or nil, reason.
function M.specToLua(spec)
  local ok, err = M.validateSpec(spec)
  if not ok then
    return nil, err
  end
  if spec.kind == "electrics" then
    return string.format("{kind=\"electrics\",key=%q,value=%s}", spec.key, literal(spec.value))
  end
  local parts = {}
  for i, a in ipairs(spec.args or {}) do
    parts[i] = literal(a)
  end
  return string.format("{kind=\"controller\",controller=%q,fn=%q,args={%s}}",
    spec.controller, spec.fn, table.concat(parts, ","))
end

-- Count shared tokens between two names (used to pair deploy with retract).
local function sharedTokens(a, b)
  local set, n = {}, 0
  for _, t in ipairs(M.tokenize(a)) do
    set[t] = true
  end
  for _, t in ipairs(M.tokenize(b)) do
    if set[t] then
      n = n + 1
    end
  end
  return n
end

-- Pair actions within one group. Each action: { name, class, spec, group }.
-- Returns candidates { label, source, deploy, retract }.
local function pairActions(actions, source)
  local out = {}
  local retracts, used = {}, {}
  for _, a in ipairs(actions) do
    if a.class == "retract" then
      retracts[#retracts + 1] = a
    end
  end
  for _, a in ipairs(actions) do
    if a.class == "toggle" then
      out[#out + 1] = { label = source .. ":" .. a.name, source = source, deploy = a.spec, retract = a.spec }
    elseif a.class == "deploy" then
      local best, bestScore = nil, -1
      for i, r in ipairs(retracts) do
        local score = (r.group == a.group) and (1000 + sharedTokens(a.name, r.name)) or sharedTokens(a.name, r.name)
        if not used[i] and score > bestScore then
          best, bestScore = i, score
        end
      end
      local retract = nil
      if best then
        used[best] = true
        retract = retracts[best].spec
      end
      out[#out + 1] = { label = source .. ":" .. a.name, source = source, deploy = a.spec, retract = retract }
    end
  end
  -- Retract-only actions are still worth recording (e.g. a strip that spawns deployed).
  for i, r in ipairs(retracts) do
    if not used[i] then
      out[#out + 1] = { label = source .. ":" .. r.name, source = source, deploy = nil, retract = r.spec }
    end
  end
  return out
end

-- Candidates from input actions: map of actionName -> { onDown = code, onUp = code, ... }.
function M.fromInputActions(actions)
  local list, names = {}, {}
  for name in pairs(actions or {}) do
    names[#names + 1] = name
  end
  table.sort(names)
  for _, name in ipairs(names) do
    local def = actions[name]
    local code = type(def) == "table" and (def.onDown or def.onChange) or nil
    local spec = M.parseActionCode(code)
    local class = M.classify(name) or (type(def) == "table" and M.classify(def.title or "")) or nil
    if spec and class then
      list[#list + 1] = { name = name, class = class, spec = spec, group = spec.controller or spec.key }
    end
  end
  return pairActions(list, "inputAction")
end

-- Candidates from controllers: array of { name = "ctrl", functions = { "fnA", ... } }.
-- Functions are called with no arguments.
function M.fromControllers(controllers)
  local list = {}
  for _, c in ipairs(controllers or {}) do
    if M.isIdentifier(c.name) then
      local relevantController = M.isRelevant(c.name)
      for _, fn in ipairs(c.functions or {}) do
        local class = M.classify(fn)
        -- Skip generic lifecycle hooks (init, reset, update...) unless the controller looks relevant.
        if class and M.isIdentifier(fn) and (relevantController or not fn:match("^on%u")) and fn ~= "reset" then
          list[#list + 1] = {
            name = c.name .. "." .. fn, class = class, group = c.name,
            spec = { kind = "controller", controller = c.name, fn = fn, args = {} },
          }
        end
      end
    end
  end
  return pairActions(list, "controller")
end

-- Candidates from electrics keys: set to 1 to deploy, 0 to retract.
function M.fromElectrics(keys)
  local out = {}
  local sorted = {}
  for _, k in ipairs(keys or {}) do
    sorted[#sorted + 1] = k
  end
  table.sort(sorted)
  for _, k in ipairs(sorted) do
    if M.isIdentifier(k) and M.isRelevant(k) then
      out[#out + 1] = {
        label = "electrics:" .. k, source = "electrics",
        deploy = { kind = "electrics", key = k, value = 1 },
        retract = { kind = "electrics", key = k, value = 0 },
      }
    end
  end
  return out
end

-- Merge candidate lists in priority order, dropping duplicates and capping the count.
-- Input actions come first (they are what the game itself binds), then
-- controller functions, then raw electrics writes.
function M.buildPlan(inputActions, controllers, electricsKeys, maxCandidates)
  maxCandidates = maxCandidates or M.DEFAULT_MAX_CANDIDATES
  local plan, seen = {}, {}
  local all = {}
  for _, group in ipairs({
    M.fromInputActions(inputActions), M.fromControllers(controllers), M.fromElectrics(electricsKeys),
  }) do
    for _, c in ipairs(group) do
      all[#all + 1] = c
    end
  end
  local skipped = 0
  for _, c in ipairs(all) do
    local key = M.specKey(c.deploy) .. "|" .. M.specKey(c.retract)
    if not seen[key] then
      seen[key] = true
      if #plan < maxCandidates then
        plan[#plan + 1] = c
      else
        skipped = skipped + 1
      end
    end
  end
  return plan, skipped
end

return M
