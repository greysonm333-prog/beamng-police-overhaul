-- pog_lib/drive_aim: the drive-by aiming rules (crosshair ray, hidden muzzle, window, zones).
local DA = require("pog_lib/drive_aim")

local function near(a, b, tol) return math.abs(a - b) <= (tol or 1e-9) end

-- a car-sized box at the origin facing +y: 2 m wide, 5 m long, 1.5 m high (z 0..1.5)
local BOX = { center = { x = 0, y = 0, z = 0.75 }, axes = { { x = 1, y = 0, z = 0 }, { x = 0, y = 1, z = 0 },
  { x = 0, y = 0, z = 1 } }, half = { 1, 2.5, 0.75 } }

describe("drive_aim", function()
  it("builds a level car frame: forward, right, up", function()
    local fr = DA.frame({ x = 0, y = 1, z = 0.2 }) -- nose up: still level
    expect(near(fr.fwd.y, 1) and near(fr.fwd.z, 0)).toBeTruthy()
    expect(near(fr.right.x, 1)).toBeTruthy()
    expect(near(fr.up.z, 1)).toBeTruthy()
    local f, r, u = DA.toLocal(DA.fromLocal(fr, 1, 2, 3), fr)
    expect(near(f, 1) and near(r, 2) and near(u, 3)).toBeTruthy()
  end)

  it("measures yaw from the nose, positive to the right", function()
    local fr = DA.frame({ x = 0, y = 1, z = 0 })
    expect(near(DA.yawDeg({ x = 1, y = 0, z = 0 }, fr), 90)).toBeTruthy()
    expect(near(DA.yawDeg({ x = -1, y = 1, z = 0 }, fr), -45)).toBeTruthy()
    expect(near(math.abs(DA.yawDeg({ x = 0, y = -1, z = 0 }, fr)), 180)).toBeTruthy()
  end)

  it("aims through the screen centre in first person and a raised point in third person", function()
    local cam = { pos = { x = 0, y = 0, z = 0 }, fwd = { x = 0, y = 1, z = 0 }, up = { x = 0, y = 0, z = 1 },
      fovDeg = 60 }
    local _, d1 = DA.aimRay(cam, true, 0.5)
    expect(d1).toBe(cam.fwd)
    local _, d2 = DA.aimRay(cam, false, 0.5)
    expect(near(d2.z / d2.y, 0.5 * math.tan(math.rad(30)), 1e-9)).toBeTruthy()
    local _, d3 = DA.aimRay(cam, false, 0)
    expect(near(d3.z, 0)).toBeTruthy()
  end)

  it("puts the muzzle just outside the box side, at the driver's eye height", function()
    local fr = DA.frame({ x = 0, y = 1, z = 0 })
    local hw = DA.halfWidth(BOX, fr.right)
    expect(near(hw, 1)).toBeTruthy()
    local m = DA.muzzle({ x = 0, y = 0, z = 0 }, fr, { f = 0.2, u = 1.1 }, -1, hw)
    expect(near(m.x, -1 - DA.MUZZLE_OUT) and near(m.y, 0.2) and near(m.z, 1.1 + DA.MUZZLE_UP)).toBeTruthy()
    local guess = DA.muzzle({ x = 0, y = 0, z = 0 }, fr, nil, 1, hw)
    expect(near(guess.x, 1 + DA.MUZZLE_OUT)).toBeTruthy()
  end)

  it("names the driver window on the eye's side (left-hand drive by default)", function()
    expect(DA.windowFor(-1, nil)).toBe("driver")
    expect(DA.windowFor(1, nil)).toBe("passenger")
    expect(DA.windowFor(1, 1)).toBe("driver")   -- right-hand drive
    expect(DA.windowFor(-1, 1)).toBe("passenger")
  end)

  it("sees its own car in the way only when the line runs through the (slightly smaller) box", function()
    local muzzle = { x = 1.25, y = -0.3, z = 0.98 }
    expect(DA.crossesBox(muzzle, { x = 0, y = -5, z = 0 }, BOX)).toBe(true)   -- ground right behind
    expect(DA.crossesBox(muzzle, { x = 30, y = 0, z = 1 }, BOX)).toBe(false)  -- out to the side
    expect(DA.crossesBox(muzzle, { x = 1.2, y = 30, z = 1 }, BOX)).toBe(false) -- along the side
    expect(DA.crossesBox(muzzle, muzzle, BOX)).toBe(false)
  end)

  it("blocks the front cone and own-car lines, yellow over closed glass, else clear", function()
    expect(DA.status({ yawDeg = 10, frontBlockDeg = 25, windowIntact = false })).toBe("blocked")
    expect(DA.status({ yawDeg = -24.9, windowIntact = false })).toBe("blocked") -- default cone
    expect(DA.status({ yawDeg = 10, frontBlockDeg = 0, windowIntact = true })).toBe("glass")
    expect(DA.status({ yawDeg = 90, crossesOwn = true })).toBe("blocked")
    expect(DA.status({ yawDeg = 90, windowIntact = true })).toBe("glass")
    expect(DA.status({ yawDeg = -170, windowIntact = false })).toBe("clear")
  end)

  it("turns the spread into a crosshair gap (fraction of half the screen)", function()
    expect(near(DA.spreadFrac(30, 60), 1, 1e-9)).toBeTruthy()
    expect(DA.spreadFrac(0, 60)).toBe(0)
    expect(DA.spreadFrac(1, 30) > DA.spreadFrac(1, 90)).toBeTruthy() -- zoomed in = wider gap
  end)
end)
