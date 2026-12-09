-- pog_chase_lightbar: reaction delay and silent approach.
local L = require("modfile")("lua/ge/extensions/pog/chase/lightbar.lua")

local function half() return 0.5 end

describe("pog_chase_lightbar", function()
  it("waits a reaction time before lights and siren come on", function()
    local lb = L.new()
    expect(L.lights(lb, 1, 0, 2, { rand = half })).toBe(0)
    expect(L.lights(lb, 1, 1.0, 2, { rand = half })).toBe(0) -- 0.8 + 0.7 = 1.5 s
    expect(L.lights(lb, 1, 1.5, 2, { rand = half })).toBe(2)
  end)

  it("turns them off at once", function()
    local lb = L.new()
    L.lights(lb, 1, 0, 2, { rand = half })
    L.lights(lb, 1, 2, 2, { rand = half })
    expect(L.lights(lb, 1, 2.1, 0)).toBe(0)
  end)

  it("restarts the wait when the wanted level changes, and keeps it while it does not", function()
    local lb = L.new()
    L.lights(lb, 1, 0, 1, { rand = function() return 0 end }) -- due at 0.8
    expect(L.lights(lb, 1, 0.5, 1, { rand = function() return 1 end })).toBe(0)
    expect(L.lights(lb, 1, 0.8, 1)).toBe(1)
    expect(L.lights(lb, 1, 0.9, 2, { rand = function() return 0 end })).toBe(1) -- siren due at 1.7
    expect(L.lights(lb, 1, 1.7, 2)).toBe(2)
  end)

  it("keeps every unit dark during a silent approach until one makes contact", function()
    local lb = L.new()
    L.setSilent(lb, true)
    expect(L.lights(lb, 1, 0, 2, { dist = 600, rand = half })).toBe(0)
    expect(L.lights(lb, 2, 0, 2, { dist = 400, rand = half })).toBe(0)
    expect(L.lights(lb, 1, 5, 2, { dist = 400, rand = half })).toBe(0)
    -- unit 2 sees the suspect: everyone may light up, after the reaction time
    expect(L.lights(lb, 2, 6, 2, { sees = true, dist = 300, rand = half })).toBe(0)
    expect(lb.silent).toBe(false)
    expect(L.lights(lb, 1, 6, 2, { dist = 400, rand = half })).toBe(0)
    expect(L.lights(lb, 1, 7.5, 2, { dist = 400, rand = half })).toBe(2)
    expect(L.lights(lb, 2, 7.5, 2, { rand = half })).toBe(2)
  end)

  it("ends the silence when a unit gets close to where the suspect is believed to be", function()
    local lb = L.new()
    L.setSilent(lb, true)
    L.lights(lb, 1, 0, 2, { dist = 151 })
    expect(lb.silent).toBe(true)
    L.lights(lb, 1, 1, 2, { dist = 149 })
    expect(lb.silent).toBe(false)
  end)

  it("forgets units and resets", function()
    local lb = L.new()
    L.lights(lb, 1, 0, 2, { rand = half })
    L.lights(lb, 1, 2, 2)
    L.forget(lb, 1)
    expect(L.lights(lb, 1, 2, 2, { rand = half })).toBe(0)
    L.setSilent(lb, true)
    L.reset(lb)
    expect(lb.silent).toBe(false)
    expect(lb.units[1]).toBeNil()
  end)
end)
