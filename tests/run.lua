-- Minimal, dependency-free test runner for the mod's pure-logic modules.
-- Usage (from the repo root): luajit tests/run.lua tests/spec/*_spec.lua
--
-- Provides globals: describe(name, fn), it(name, fn), before_each(fn), expect(value).
-- expect(value) matchers: toBe, toEqual (deep), toBeTruthy, toBeFalsy, toBeNil,
-- toBeNear(expected, tolerance), toContain(substring or element), toThrow().
-- Exits with status 1 if any test fails.

-- mod/lua/common is on package.path in both game VMs (shared pure modules: require("pog_lib/...")).
package.path = "./tests/support/?.lua;./mod/lua/common/?.lua;" .. package.path

local results = { passed = 0, failed = 0, failures = {} }
local stack = {}       -- describe names
local hooks = { {} }   -- before_each functions per describe level

local function fullName(name)
  local parts = {}
  for _, s in ipairs(stack) do parts[#parts + 1] = s end
  parts[#parts + 1] = name
  return table.concat(parts, " > ")
end

local function deepEqual(a, b, seen)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  seen = seen or {}
  if seen[a] == b then return true end
  seen[a] = b
  for k, v in pairs(a) do
    if not deepEqual(v, b[k], seen) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

local function show(v)
  if type(v) == "string" then return string.format("%q", v) end
  if type(v) ~= "table" then return tostring(v) end
  local parts = {}
  for k, val in pairs(v) do
    parts[#parts + 1] = tostring(k) .. "=" .. (type(val) == "table" and "{...}" or show(val))
  end
  table.sort(parts)
  return "{" .. table.concat(parts, ", ") .. "}"
end

local function fail(message)
  local at = debug.getinfo(3, "Sl") -- the spec line that called the matcher
  if at and at.currentline and at.currentline > 0 then
    message = message .. "  (" .. tostring(at.short_src) .. ":" .. at.currentline .. ")"
  end
  error({ testFailure = message }, 3)
end

function _G.expect(actual)
  local m = {}
  function m.toBe(expected)
    if actual ~= expected then fail("expected " .. show(expected) .. ", got " .. show(actual)) end
  end
  function m.toEqual(expected)
    if not deepEqual(actual, expected) then fail("expected " .. show(expected) .. ", got " .. show(actual)) end
  end
  function m.toBeTruthy()
    if not actual then fail("expected truthy, got " .. show(actual)) end
  end
  function m.toBeFalsy()
    if actual then fail("expected falsy, got " .. show(actual)) end
  end
  function m.toBeNil()
    if actual ~= nil then fail("expected nil, got " .. show(actual)) end
  end
  function m.toBeNear(expected, tolerance)
    tolerance = tolerance or 1e-9
    if type(actual) ~= "number" or math.abs(actual - expected) > tolerance then
      fail("expected " .. tostring(expected) .. " +/- " .. tostring(tolerance) .. ", got " .. show(actual))
    end
  end
  function m.toContain(item)
    if type(actual) == "string" then
      if not string.find(actual, item, 1, true) then fail(show(actual) .. " does not contain " .. show(item)) end
    elseif type(actual) == "table" then
      for _, v in pairs(actual) do
        if deepEqual(v, item) then return end
      end
      fail(show(actual) .. " does not contain " .. show(item))
    else
      fail("toContain needs a string or table, got " .. type(actual))
    end
  end
  function m.toThrow()
    local ok = pcall(actual)
    if ok then fail("expected function to throw") end
  end
  return m
end

function _G.describe(name, fn)
  stack[#stack + 1] = name
  hooks[#hooks + 1] = {}
  fn()
  hooks[#hooks] = nil
  stack[#stack] = nil
end

function _G.before_each(fn)
  table.insert(hooks[#hooks], fn)
end

function _G.it(name, fn)
  local label = fullName(name)
  local ok, err = pcall(function()
    for _, level in ipairs(hooks) do
      for _, hook in ipairs(level) do hook() end
    end
    fn()
  end)
  if ok then
    results.passed = results.passed + 1
  else
    results.failed = results.failed + 1
    local message = type(err) == "table" and err.testFailure or tostring(err)
    results.failures[#results.failures + 1] = label .. "\n    " .. message
  end
end

if #arg == 0 then
  io.stderr:write("usage: luajit tests/run.lua tests/spec/*_spec.lua\n")
  os.exit(2)
end

for _, file in ipairs(arg) do
  local chunk, loadErr = loadfile(file)
  if not chunk then
    results.failed = results.failed + 1
    results.failures[#results.failures + 1] = file .. "\n    " .. tostring(loadErr)
  else
    stack = { file:match("([^/]+)_spec%.lua$") or file }
    local ok, runErr = pcall(chunk)
    if not ok then
      results.failed = results.failed + 1
      results.failures[#results.failures + 1] = file .. " (top level)\n    " .. tostring(runErr)
    end
  end
end

for _, f in ipairs(results.failures) do
  io.write("FAIL ", f, "\n")
end
io.write(string.format("%d passed, %d failed\n", results.passed, results.failed))
os.exit(results.failed == 0 and 0 or 1)
