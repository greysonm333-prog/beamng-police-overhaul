-- pog_lib/radar_detector: what the radar detector hears from police radar.
local det = require("pog_lib/radar_detector")

local function v(x, y) return { x = x, y = y, z = 0 } end
local player = { pos = v(0, 0), dir = v(0, 1) }

describe("radar detector: signal", function()
  it("hears a unit pointing its beam at you about twice the radar range away", function()
    local s, d = det.signal(player, { pos = v(0, 500), dir = v(0, -1) }, 250)
    expect(d).toBeNear(500, 1e-9)
    expect(s > 0).toBe(true)
    expect(det.signal(player, { pos = v(0, 560), dir = v(0, -1) }, 250)).toBe(0)
  end)

  it("hears the rear beam too (moving radar reads front and rear)", function()
    expect(det.signal(player, { pos = v(0, 300), dir = v(0, 1) }, 250) > 0).toBe(true)
  end)

  it("only hears weak reflections from a beam that points away to the side", function()
    local inBeam = det.signal(player, { pos = v(0, 150), dir = v(0, -1) }, 250)
    local scatter = det.signal(player, { pos = v(0, 150), dir = v(1, 0) }, 250)
    expect(scatter > 0).toBe(true)
    expect(scatter < inBeam * det.SCATTER_GAIN + 1e-9).toBe(true)
    expect(det.signal(player, { pos = v(0, 300), dir = v(1, 0) }, 250)).toBe(0)
  end)

  it("gets stronger as the unit gets closer", function()
    local far = det.signal(player, { pos = v(0, 400), dir = v(0, -1) }, 250)
    local near = det.signal(player, { pos = v(0, 100), dir = v(0, -1) }, 250)
    expect(near > far).toBe(true)
  end)
end)

describe("radar detector: scan", function()
  it("reports the strongest unit with an arrow, the band and a stable frequency", function()
    local hit = det.scan(player, {
      { id = 1001, pos = v(0, -200), dir = v(0, 1) },   -- behind, beam on us
      { id = 1002, pos = v(0, 450), dir = v(0, -1) },   -- ahead, farther
    }, { radarRange = 250 })
    expect(hit.id).toBe(1001)
    expect(hit.arrow).toBe("rear")
    expect(hit.band).toBe("Ka")
    expect(hit.ghz).toBe(det.frequency(1001))
    expect(det.frequency(1001)).toBe(det.frequency(1001))
    expect(hit.bars >= 1 and hit.bars <= det.BARS).toBe(true)
  end)

  it("returns nil when nothing is in range or the input is bad", function()
    expect(det.scan(player, { { id = 1, pos = v(0, 2000), dir = v(0, -1) } })).toBeNil()
    expect(det.scan(player, {})).toBeNil()
    expect(det.scan(nil, {})).toBeNil()
    expect(det.scan(player, { { id = 1 } })).toBeNil()
  end)

  it("names front, rear and side arrows", function()
    expect(det.arrow(player, v(10, 100))).toBe("front")
    expect(det.arrow(player, v(-10, -100))).toBe("rear")
    expect(det.arrow(player, v(100, 0))).toBe("side")
  end)
end)

describe("radar detector: bars, beeps, smoothing", function()
  it("maps strength to 0..8 bars", function()
    expect(det.bars(0)).toBe(0)
    expect(det.bars(0.01)).toBe(1)
    expect(det.bars(0.5)).toBe(4)
    expect(det.bars(1)).toBe(8)
    expect(det.bars(3)).toBe(8)
  end)

  it("beeps faster as the signal grows and is silent at 0", function()
    expect(det.beepInterval(0)).toBeNil()
    expect(det.beepInterval(0.1) > det.beepInterval(0.9)).toBe(true)
    expect(det.beepInterval(1)).toBeNear(det.BEEP_FAST_S, 1e-9)
  end)

  it("rises fast and falls slowly", function()
    expect(det.smooth(0, 1, 0.1)).toBeNear(0.8, 1e-9)
    expect(det.smooth(1, 0, 0.1)).toBeNear(0.93, 1e-9)
    expect(det.smooth(0.05, 0, 1)).toBe(0)
  end)
end)
