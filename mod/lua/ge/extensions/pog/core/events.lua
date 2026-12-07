-- pog_core_events: the message bus between pog systems.
--
--   local events = pog_core_events
--   local token = events.on("pool.materialized", function(payload) ... end, "drivers")
--   events.emit("pool.materialized", { slot = 3, vehId = 1234 })
--   events.offOwner("drivers")   -- drop every handler a system registered
--
-- Handlers run in the order they were added. A handler that raises is logged
-- and skipped; the others still run. Handlers added or removed during an emit
-- take effect from the next emit. Event names are dotted strings
-- ("<system>.<what happened>"); the full list lives in docs/architecture.md.
--
-- No BeamNG dependencies; unit-tested outside the game.

local M = {}

M.dependencies = { "pog_core_log" }

local handlers = {}   -- name -> array of { token, fn, owner, once }
local byToken = {}    -- token -> name
local nextToken = 0
local stats = {}      -- name -> { emitted, errors }

local function logger()
  return rawget(_G, "pog_core_log")
end

local function add(name, fn, owner, once)
  assert(type(name) == "string" and name ~= "", "events.on: name must be a non-empty string")
  assert(type(fn) == "function", "events.on: handler must be a function")
  nextToken = nextToken + 1
  local list = handlers[name]
  if not list then
    list = {}
    handlers[name] = list
  end
  list[#list + 1] = { token = nextToken, fn = fn, owner = owner, once = once }
  byToken[nextToken] = name
  return nextToken
end

-- Subscribe. `owner` (any value, usually the system name) allows offOwner().
-- Returns a token for off().
function M.on(name, fn, owner)
  return add(name, fn, owner, false)
end

-- Subscribe for a single delivery.
function M.once(name, fn, owner)
  return add(name, fn, owner, true)
end

-- Unsubscribe by token. Returns true if a handler was removed.
function M.off(token)
  local name = byToken[token]
  if not name then
    return false
  end
  byToken[token] = nil
  local list = handlers[name]
  for i = #list, 1, -1 do
    if list[i].token == token then
      table.remove(list, i)
    end
  end
  if #list == 0 then
    handlers[name] = nil
  end
  return true
end

-- Remove every handler registered with `owner`. Returns how many were removed.
function M.offOwner(owner)
  local tokens = {}
  for _, list in pairs(handlers) do
    for _, h in ipairs(list) do
      if h.owner == owner then
        tokens[#tokens + 1] = h.token
      end
    end
  end
  for _, token in ipairs(tokens) do
    M.off(token)
  end
  return #tokens
end

-- Deliver `payload` to every handler of `name`. Returns the number of handlers called.
function M.emit(name, payload)
  local s = stats[name]
  if not s then
    s = { emitted = 0, errors = 0 }
    stats[name] = s
  end
  s.emitted = s.emitted + 1
  local list = handlers[name]
  if not list then
    return 0
  end
  local snapshot = {}
  for i, h in ipairs(list) do
    snapshot[i] = h
  end
  local called = 0
  for _, h in ipairs(snapshot) do
    if byToken[h.token] then
      if h.once then
        M.off(h.token)
      end
      called = called + 1
      local ok, err = pcall(h.fn, payload, name)
      if not ok then
        s.errors = s.errors + 1
        local log = logger()
        if log then
          log.error("events", "handler for '%s' (owner %s) failed: %s", name, tostring(h.owner), tostring(err))
        end
      end
    end
  end
  return called
end

-- Number of handlers subscribed to `name`.
function M.count(name)
  local list = handlers[name]
  return list and #list or 0
end

-- { [name] = { emitted, errors, handlers } } for status and the debug overlay.
function M.stats()
  local out = {}
  for name, s in pairs(stats) do
    out[name] = { emitted = s.emitted, errors = s.errors, handlers = M.count(name) }
  end
  for name in pairs(handlers) do
    if not out[name] then
      out[name] = { emitted = 0, errors = 0, handlers = M.count(name) }
    end
  end
  return out
end

function M.clear()
  handlers, byToken, stats = {}, {}, {}
end

return M
