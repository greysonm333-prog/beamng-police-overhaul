-- pog_lights: vehicle-side blackout switch and strobes (vehicle VM of the player's car).
--
-- Loaded on demand by the GE subsystem pog_parts_lights:
--   if not pog_lights then extensions.load("pog_lights") end
--   if pog_lights then pog_lights.set({ blackout = true, strobe = "rear" }) end
-- Blackout wins over strobes.
--
-- How (vanilla 0.40.6 lua/vehicle, read from the game files 2026-12-10; see pog_lib/car_lights for the
-- root cause): main.lua runs electrics (custom *_filament values included), then the extensions'
-- updateGFX, then props.updateGFX and material.updateGFX, which read `electrics.values` when they are
-- called. We wrap those two calls: for their duration only, electrics.values is a read-only view of
-- the real table with our overrides on top (pog_lib/car_lights.overrides). The real values, which
-- the engine, sounds and AI read, are never changed, so a blackout cannot stall the engine through
-- "running" / "ignitionLevel". props.reset() puts its own updateGFX back on every reset, so the
-- wrap is checked every frame. The strobe white emitters (pog_lib/strobe_props) read pog_strobe_L/R/C
-- through the same view.
--
-- Vanilla calls: electrics.values, material.updateGFX, props.updateGFX, v.data._materials.triggerList,
-- v.data.props[i].func [verified in code: game files lua/vehicle/{main,material,props,electrics}.lua];
-- the visible result [unverified in game].

-- luacheck: read globals v
-- luacheck: globals electrics
-- luacheck: globals material props

local L = require("pog_lib/car_lights")

local M = {}

local state = { blackout = false, strobe = nil, t = 0 }
local over = {}          -- current overrides (key -> value)
local active = false     -- over holds something this frame
local keys, keysFrom = {}, nil
local real = nil
local view = setmetatable({}, {
  __index = function(_, k)
    local o = over[k]
    if o ~= nil then return o end
    return real and real[k]
  end,
  __newindex = function(_, k, val) if real then real[k] = val end end,
})
local orig = { material = nil, props = nil }
local wrapped = { material = nil, props = nil }

-- Electrics names the car's light materials and light props read (cached per vehicle data table).
local function lightKeys()
  local data = v and v.data
  if data == keysFrom then return keys end
  keysFrom, keys = data, {}
  local seen = {}
  local function add(k)
    if type(k) == "string" and not seen[k] then
      seen[k] = true
      keys[#keys + 1] = k
    end
  end
  local mats = data and data._materials
  for _, k in ipairs(mats and mats.triggerList or {}) do add(k) end
  local ps = data and data.props
  if type(ps) == "table" then
    for _, p in pairs(ps) do
      if type(p) == "table" then add(p.func) end
    end
  end
  for _, k in ipairs(L.OUTSIDE_LIGHTS) do add(k) end
  for _, k in ipairs(L.DRL_SOURCES) do add(k) end
  for _, k in pairs(L.STROBE_FUNCS) do add(k) end
  return keys
end

-- Run fn (no arguments) with electrics.values swapped for the view; always swaps back.
local function withView(fn)
  if not active or type(electrics) ~= "table" or type(electrics.values) ~= "table" then return fn() end
  real = electrics.values
  electrics.values = view
  local ok, err = pcall(fn)
  electrics.values = real
  real = nil
  if not ok then error(err, 0) end
end

local function wrap(name, mod)
  if type(mod) ~= "table" or type(mod.updateGFX) ~= "function" then return end
  if mod.updateGFX == wrapped[name] then return end
  local f = mod.updateGFX
  orig[name] = f
  wrapped[name] = function() return withView(f) end -- both take no arguments (main.lua)
  mod.updateGFX = wrapped[name]
end

local function unwrap(name, mod)
  if type(mod) == "table" and wrapped[name] and mod.updateGFX == wrapped[name] then mod.updateGFX = orig[name] end
  orig[name], wrapped[name] = nil, nil
end

function M.set(s)
  s = type(s) == "table" and s or {}
  state.blackout = s.blackout == true
  state.strobe = L.MODES[s.strobe] and s.strobe or nil
  state.t = 0
end

function M.state()
  return { blackout = state.blackout, strobe = state.strobe, active = active, keys = #keys }
end

function M.updateGFX(dt)
  wrap("material", rawget(_G, "material"))
  wrap("props", rawget(_G, "props"))
  if not state.blackout and not state.strobe then
    -- one more frame with an empty map so the lights see the real values again
    if active then for k in pairs(over) do over[k] = nil end end
    active = false
    return
  end
  state.t = state.t + (dt or 0)
  active = L.overrides(lightKeys(), over, { blackout = state.blackout, strobe = state.strobe, t = state.t }) ~= nil
end

function M.onExtensionUnloaded()
  unwrap("material", rawget(_G, "material"))
  unwrap("props", rawget(_G, "props"))
  active = false
end

return M
