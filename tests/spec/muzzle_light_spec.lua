-- pog_lib/muzzle_light: a short warm light at the muzzle at night (Greyson 2026-12-11).
local L = require("pog_lib/muzzle_light")

describe("muzzle_light", function()
  it("is wanted only at night, when switched on, near the camera", function()
    expect(L.wanted(true, true, 10)).toBeTruthy()
    expect(L.wanted(false, true, 10)).toBeFalsy()
    expect(L.wanted(true, false, 10)).toBeFalsy()
    expect(L.wanted(true, true, L.MAX_CAMERA_M + 1)).toBeFalsy()
    expect(L.wanted(true, true, nil)).toBeTruthy()
  end)

  it("flashes at full strength and is dark after its life", function()
    expect(L.envelope(0)).toBe(1)
    expect(L.envelope(L.LIFE_S * 0.5) < 1).toBeTruthy()
    expect(L.envelope(L.LIFE_S * 0.5) > 0).toBeTruthy()
    expect(L.envelope(L.LIFE_S)).toBe(0)
    expect(L.envelope(-1)).toBe(0)
  end)

  it("uses a small pool: a free light first, else the one lit longest ago", function()
    local p = L.pool(2)
    expect(L.take(p, 0)).toBe(1)
    expect(L.take(p, 0.01)).toBe(2)
    expect(L.take(p, 0.02)).toBe(1) -- both busy: the oldest
    expect(L.take(p, 1)).toBe(2)    -- both free again: slot 2 was lit longest ago
  end)

  it("knows which lights are still lit", function()
    local p = L.pool(3)
    L.take(p, 0)
    L.take(p, 0.03)
    expect(L.lit(p, 0.04)).toBe(2)
    expect(L.lit(p, 0.03 + L.LIFE_S)).toBe(0)
  end)
end)
