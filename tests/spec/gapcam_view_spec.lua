local view = require("pog_lib/gapcam_view")

local FWD = { x = 0, y = 1, z = 0 }
local UP = { x = 0, y = 0, z = 1 }

describe("gap camera view", function()
  it("looks forward, tipped down by the pitch", function()
    local d, u = view.direction(FWD, UP, { pitchDeg = 30 })
    expect(d.x).toBeNear(0, 1e-9)
    expect(d.y).toBeNear(math.cos(math.rad(30)), 1e-9)
    expect(d.z).toBeNear(-math.sin(math.rad(30)), 1e-9)
    expect(u.z > 0).toBe(true)
    expect(d.x * u.x + d.y * u.y + d.z * u.z).toBeNear(0, 1e-9)
  end)

  it("turns left for positive yaw and backwards for lookBack", function()
    local d = view.direction(FWD, UP, { pitchDeg = 0, yawDeg = 90 })
    expect(d.x).toBeNear(-1, 1e-9) -- forward +Y turned left about +Z is -X
    local back = view.direction(FWD, UP, { pitchDeg = 0, lookBack = true })
    expect(back.y).toBeNear(-1, 1e-9)
  end)

  it("uses the default pitch and clamps extremes", function()
    local d = view.direction(FWD, UP)
    expect(d.z).toBeNear(-math.sin(math.rad(view.DEFAULT_PITCH_DEG)), 1e-9)
    local steep = view.direction(FWD, UP, { pitchDeg = 200 })
    expect(steep.z).toBeNear(-math.sin(math.rad(view.MAX_PITCH_DEG)), 1e-9)
  end)

  it("follows a tilted car frame", function()
    local f = { x = 0, y = math.cos(0.3), z = math.sin(0.3) } -- nose up 0.3 rad
    local u = { x = 0, y = -math.sin(0.3), z = math.cos(0.3) }
    local d = view.direction(f, u, { pitchDeg = 0 })
    expect(d.z).toBeNear(math.sin(0.3), 1e-9)
  end)

  it("returns nil for a degenerate frame and lifts the lens above the tip", function()
    expect(view.direction({ x = 0, y = 0, z = 0 }, UP)).toBeNil()
    expect(view.direction(UP, UP)).toBeNil()
    local p = view.lensPos({ x = 1, y = 2, z = 3 }, UP)
    expect(p.z).toBeNear(3 + view.LENS_UP, 1e-9)
  end)
end)
