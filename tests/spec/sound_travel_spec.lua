-- pog_lib/sound_travel: a far shot is heard late (Greyson 2026-12-11 audio audit, step 4).
local T = require("pog_lib/sound_travel")

describe("sound_travel", function()
  it("takes distance over 343 m/s", function()
    expect(T.delay(343)).toBeNear(1, 1e-9)
    expect(T.delay(100)).toBeNear(100 / 343, 1e-9)
  end)

  it("does not delay sounds close to the listener (under a frame or two)", function()
    expect(T.delay(0)).toBe(0)
    expect(T.delay(T.MIN_DISTANCE_M - 0.1)).toBe(0)
    expect(T.delay(nil)).toBe(0)
  end)

  it("caps the delay so a sound never comes absurdly late", function()
    expect(T.delay(1e6)).toBe(T.MAX_DELAY_S)
  end)

  it("lets a far rifle round's crack and hit arrive before its bang", function()
    -- a 900 m/s round 300 m away: it lands in a third of a second, the bang needs almost a second
    local flight = 300 / 900
    expect(flight < T.delay(300)).toBeTruthy()
  end)

  it("is between two points too", function()
    expect(T.between({ x = 0, y = 0, z = 0 }, { x = 0, y = 343, z = 0 })).toBeNear(1, 1e-9)
    expect(T.between(nil, { x = 1, y = 1, z = 1 })).toBe(0)
  end)
end)
