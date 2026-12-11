-- pog_lib/hearing: ringing ears after gunfire inside the car (Greyson 2026-12-11).
local Hr = require("pog_lib/hearing")
local B = require("pog_lib/ballistics")
local D = require("pog_lib/ballistics_data")

local function energy(id)
  local w = D.weapon(id)
  return B.energy(w.mass, w.speed)
end

describe("hearing", function()
  it("starts quiet: no whine, no blur, our sounds untouched", function()
    local st = Hr.new()
    expect(Hr.level(st, 5)).toBe(0)
    expect(Hr.ringCue(st, 5)).toBeNil()
    expect(Hr.duck(st, 5)).toBe(1)
    expect(Hr.blur(st, 5)).toBe(0)
  end)

  it("doses bigger guns more, and a sealed cabin more than an open window", function()
    expect(Hr.dose(energy("revolver"), true) < Hr.dose(energy("ar15"), true)).toBeTruthy()
    expect(Hr.dose(energy("ar15"), true) < Hr.dose(energy("heavy"), true)).toBeTruthy()
    expect(Hr.dose(energy("glock"), false) < Hr.dose(energy("glock"), true)).toBeTruthy()
    expect(Hr.dose(1e9, true)).toBe(Hr.DOSE_MAX)
    expect(Hr.dose(energy("glock"), true, 0)).toBe(0)       -- strength 0 = off
    expect(Hr.dose(energy("glock"), true, 2)).toBeNear(2 * Hr.dose(energy("glock"), true), 1e-9)
  end)

  it("rings after a few pistol shots in a closed car and recovers within seconds", function()
    local st = Hr.new()
    local e = energy("glock")
    for i = 0, 4 do Hr.shot(st, i * 0.3, e, true, 1) end
    local l = Hr.level(st, 1.2)
    expect(l > 0.4 and l <= 1).toBeTruthy()
    expect(Hr.ringCue(st, 1.2) > 0).toBeTruthy()
    expect(Hr.blur(st, 1.2) > 0).toBeTruthy()
    expect(Hr.duck(st, 1.2) < 1).toBeTruthy()
    expect(Hr.level(st, 1.2 + 4 * Hr.RECOVER_S) < 0.02).toBeTruthy()
    expect(Hr.blur(st, 1.2 + 4 * Hr.RECOVER_S)).toBe(0)
  end)

  it("does not ring from one quiet shot with the window down", function()
    local st = Hr.new()
    Hr.shot(st, 0, energy("revolver"), false, 1)
    expect(Hr.ringCue(st, 0)).toBeNil()
  end)

  it("starts a new whine only when the level jumps or the last one has faded", function()
    local st = Hr.new()
    local e = energy("ar15")
    Hr.shot(st, 0, e, true, 1)
    expect(Hr.ringCue(st, 0) ~= nil).toBeTruthy()
    expect(Hr.ringCue(st, 0.1)).toBeNil()                    -- no new shot: the whine plays on
    Hr.shot(st, 0.2, e, true, 1)
    expect(Hr.ringCue(st, 0.2) ~= nil).toBeTruthy()           -- a big jump
    Hr.shot(st, 0.3, 50, true, 1)                             -- a tiny dose
    expect(Hr.ringCue(st, 0.3)).toBeNil()
    expect(Hr.ringCue(st, 0.3 + Hr.RING_REPEAT_S) ~= nil).toBeTruthy() -- still loud enough after a while
  end)

  it("caps the level at 1 and forgets everything on reset", function()
    local st = Hr.new()
    for i = 1, 50 do Hr.shot(st, i * 0.05, energy("heavy"), true, 1) end
    expect(Hr.level(st, 2.5)).toBeNear(1, 1e-6)
    expect(Hr.blur(st, 2.5)).toBe(1)
    Hr.reset(st)
    expect(Hr.level(st, 3)).toBe(0)
  end)
end)
