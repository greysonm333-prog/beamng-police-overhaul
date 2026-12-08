-- pog_chase_witness: traffic reactions and 911 calls after the player's gunfire.
local W = require("modfile")("lua/ge/extensions/pog/chase/witness.lua")

local ORIGIN = { x = 0, y = 0, z = 1 }
local function shot(over)
  local s = { shooterId = 7, weapon = "glock", origin = ORIGIN }
  for k, v in pairs(over or {}) do s[k] = v end
  return s
end
local function civ(id, x, sees) return { id = id, pos = { x = x, y = 0, z = 0 }, sees = sees } end
local function seq(...)
  local v, i = { ... }, 0
  return function() i = i % #v + 1 return v[i] end
end

describe("chase witness", function()
  it("makes traffic near a shot flee or pull over, once per car for a while", function()
    local st = W.new()
    local r = W.shot(st, 0, shot(), { civ(1, 30), civ(2, 80), civ(3, 400) },
      { rand = seq(0.1, 0.9, 0.9, 0.9, 0.1, 0.9) }) -- per car: flee?, honk?, calls?
    expect(#r).toBe(2) -- car 3 is too far to react
    expect(r[1].action).toBe("flee")
    expect(r[1].honkS).toBe(0)
    expect(r[2].action).toBe("pullOver")
    expect(r[2].honkS).toBe(1.2)
    expect(#W.shot(st, 5, shot(), { civ(1, 30) }, { rand = seq(0.1) })).toBe(0)
    expect(#W.shot(st, 21, shot(), { civ(1, 30) }, { rand = seq(0.1) })).toBe(1)
  end)

  it("hears at half the police range", function()
    expect(W.witnessRange(500)).toBe(250)
    expect(W.witnessRange(900)).toBe(450)
    expect(W.witnessRange(nil)).toBe(250)
  end)

  it("a witness calls 911 after a delay; a close one with a clear view describes the car", function()
    local st = W.new()
    W.shot(st, 0, shot(), { civ(1, 40, true) }, { rand = seq(0), hearRange = 500, dir = "northbound" })
    expect(#W.update(st, 19)).toBe(0)
    local calls = W.update(st, 20.5)
    expect(#calls).toBe(1)
    expect(calls[1].described).toBe(true)
    expect(calls[1].victim).toBe(false)
    expect(calls[1].dir).toBe("northbound")
    expect(#W.update(st, 30)).toBe(0) -- one call per incident
    expect(W.status(st).calls).toBe(1)
  end)

  it("a far or unsighted witness calls without a description; some never call", function()
    local st = W.new()
    W.shot(st, 0, shot(), { civ(1, 200, true) }, { rand = seq(0), hearRange = 500 })
    expect(W.update(st, 60)[1].described).toBe(false)
    local none = W.new()
    W.shot(none, 0, shot(), { civ(1, 40, true) }, { rand = seq(0.9), hearRange = 500 }) -- 0.9 > call chance
    expect(#W.update(none, 100)).toBe(0)
  end)

  it("nobody calls what the police perceived themselves", function()
    local st = W.new()
    W.shot(st, 0, shot(), { civ(1, 40, true) }, { rand = seq(0), policePerceived = true })
    expect(#W.update(st, 100)).toBe(0)
    local later = W.new()
    W.shot(later, 0, shot(), { civ(1, 40, true) }, { rand = seq(0) })
    W.policeAware(later) -- a unit heard the next shot of the same incident
    expect(#W.update(later, 100)).toBe(0)
  end)

  it("a driver whose car is shot flees, honks and calls sooner, describing the car", function()
    local st = W.new()
    W.shot(st, 0, shot(), { civ(1, 400) }, { rand = seq(0.9) }) -- too far to react or call
    local r = W.hit(st, 0.1, { kind = "vehicle", vehId = 1 }, { civ(1, 15) }, { rand = seq(0) })
    expect(r[1].action).toBe("flee")
    expect(r[1].honkS).toBe(1.2)
    local calls = W.update(st, 10.2)
    expect(#calls).toBe(1)
    expect(calls[1].victim).toBe(true)
    expect(calls[1].described).toBe(true)
    expect(#W.hit(st, 1, { kind = "world" }, { civ(1, 15) }, {})).toBe(0)
  end)

  it("starts a new incident after a quiet minute", function()
    local st = W.new()
    W.shot(st, 0, shot(), { civ(1, 40, true) }, { rand = seq(0), policePerceived = true })
    W.shot(st, 70, shot(), { civ(1, 40, true) }, { rand = seq(0) })
    expect(#W.update(st, 91)).toBe(1)
  end)
end)
