local view = require("pog_lib/gapcam_view")

local UP = { x = 0, y = 0, z = 1 }

describe("gap camera view", function()
  it("lifts the lens above the tip along the car's up, also on a tilted car", function()
    local p = view.lensPos({ x = 1, y = 2, z = 3 }, UP)
    expect(p.z).toBeNear(3 + view.LENS_UP, 1e-9)
    local tilted = view.lensPos({ x = 0, y = 0, z = 0 }, { x = 0, y = 2, z = 2 })
    expect(tilted.y).toBeNear(view.LENS_UP / math.sqrt(2), 1e-9)
    expect(view.lensPos({ x = 0, y = 0, z = 0 }, nil).z).toBeNear(view.LENS_UP, 1e-9)
  end)

  it("sits the lens where the head model has it", function()
    local f = assert(io.open("tools/make_pog_meshes.py", "r"))
    local src = f:read("*a")
    f:close()
    local baseH, bodyH = src:match("base_h, body_h, body_w, body_d = ([%d%.]+), ([%d%.]+)")
    local drop = src:match("lens_z = base_h %+ body_h %- ([%d%.]+)")
    expect(view.LENS_UP).toBeNear(tonumber(baseH) + tonumber(bodyH) - tonumber(drop), 0.005)
  end)

  it("puts the eye on the pole's line past the tip, so the pole runs straight away from it", function()
    local p = view.axisPos({ x = 0, y = 0, z = 0 }, { x = 0, y = 3, z = 4 })
    expect(p.y).toBeNear(3 + 0.6 * view.LENS_ON_AXIS, 1e-9)
    expect(p.z).toBeNear(4 + 0.8 * view.LENS_ON_AXIS, 1e-9)
    expect(view.axisPos({ x = 1, y = 1, z = 1 }, { x = 1, y = 1, z = 1 })).toBeNil()
  end)
end)
