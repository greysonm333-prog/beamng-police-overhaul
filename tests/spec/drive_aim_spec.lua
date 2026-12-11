-- pog_lib/drive_aim: the drive-by aiming rules (crosshair ray, the gun hand, windows, the firing zone).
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

  it("casts the third-person ray through the mouse cursor (inverse of the game's world-to-screen math)", function()
    local cam = { pos = { x = 1, y = 2, z = 3 }, fwd = { x = 0, y = 1, z = 0 }, right = { x = 1, y = 0, z = 0 },
      up = { x = 0, y = 0, z = 1 }, fovDeg = 60 }
    local o, d = DA.cursorRay(cam, 0.5, 0.5, 16 / 9)
    expect(o).toBe(cam.pos)
    expect(near(d.y, 1) and near(d.x, 0) and near(d.z, 0)).toBeTruthy()
    -- top right corner: right by halfTan * aspect, up by halfTan (vertical field of view)
    local _, c = DA.cursorRay(cam, 1, 0, 2)
    local t = math.tan(math.rad(30))
    expect(near(c.x / c.y, t * 2, 1e-9) and near(c.z / c.y, t, 1e-9)).toBeTruthy()
    -- a point projected back to the screen with the game's formula lands on the same cursor fractions
    local _, q = DA.cursorRay(cam, 0.2, 0.7, 16 / 9)
    local nx = (q.x / q.y) / (t * 16 / 9)
    local ny = (q.z / q.y) / t
    expect(near((nx + 1) / 2, 0.2, 1e-9) and near((1 - ny) / 2, 0.7, 1e-9)).toBeTruthy()
    -- no camera basis: straight ahead
    local _, f = DA.cursorRay({ pos = cam.pos, fwd = cam.fwd }, 0.1, 0.1, 1)
    expect(f).toBe(cam.fwd)
  end)

  it("picks the third-person aim mode: cursor, orbit while the mouse swings the camera, centre otherwise", function()
    local base = { enabled = true, locked = false, cursor = true, cursorMovedAt = 1, now = 10 }
    local function mode(over)
      local s = {}
      for k, v in pairs(base) do s[k] = v end
      for k, v in pairs(over or {}) do s[k] = v end
      return DA.thirdPersonMode(s)
    end
    expect(mode()).toBe("cursor")
    expect(mode({ enabled = false })).toBe("centre")
    expect(mode({ cursor = false })).toBe("centre")         -- the game never reported a cursor
    expect(mode({ locked = true })).toBe("orbit")           -- right mouse held: the game locks the mouse
    expect(mode({ rotatedBy = "relative", rotatedAt = 10 - DA.ORBIT_QUIET_S / 2 })).toBe("orbit")
    expect(mode({ rotatedBy = "relative", rotatedAt = 10 - DA.ORBIT_QUIET_S * 2 })).toBe("cursor")
    -- the cursor moved after the last turn: the mouse is pointing again, not swinging (also covers a game
    -- that would report plain mouse moves as camera turns)
    expect(mode({ rotatedBy = "relative", rotatedAt = 9.95, cursorMovedAt = 9.99 })).toBe("cursor")
    expect(mode({ locked = true, cursorMovedAt = 9.99, rotatedAt = 9.95 })).toBe("orbit") -- the lock always wins
    -- pad / keys turned the camera after the mouse last moved: fixed crosshair until the mouse moves again
    expect(mode({ rotatedBy = "absolute", rotatedAt = 5, cursorMovedAt = 4 })).toBe("centre")
    expect(mode({ rotatedBy = "absolute", rotatedAt = 5, cursorMovedAt = 6 })).toBe("cursor")
    expect(mode({ rotatedBy = "absolute", rotatedAt = 9.99, cursorMovedAt = 6 })).toBe("centre") -- no orbit lock
  end)

  it("holds the gun half a foot outside the driver's door glass, level with the head", function()
    local fr = DA.frame({ x = 0, y = 1, z = 0 })
    expect(near(DA.halfWidth(BOX, fr.right), 1)).toBeTruthy()
    local eye = DA.eyeWorld({ x = 0, y = 0, z = 0 }, fr, { f = 0.2, r = -0.4, u = 1.1 }, BOX, -1)
    expect(near(eye.x, -0.4) and near(eye.y, 0.2) and near(eye.z, 1.1)).toBeTruthy()
    -- the car reports its door glass 0.72 m from the centre line: the hand 0.15 m beyond it, level with the eye
    local h = DA.armHand(BOX, fr, eye, -1, { x = 0, y = 0, z = 0 }, 0.72)
    expect(near(h.x, -0.72 - DA.HAND_OUT) and near(h.y, 0.2 + DA.HAND_FWD) and near(h.z, 1.1 - DA.HAND_DOWN))
      .toBeTruthy()
    expect(near(DA.HAND_OUT, 0.15) and DA.HAND_FWD == 0).toBeTruthy() -- Greyson 2026-12-11: half a foot out
    -- no glass reported: GLASS_INSET inside the (mirror-wide) box side
    local guessed = DA.armHand(BOX, fr, eye, -1)
    expect(near(guessed.x, -(1 - DA.GLASS_INSET + DA.HAND_OUT))).toBeTruthy()
    local rhd = DA.armHand(BOX, fr, { x = 0.4, y = 0.2, z = 1.1 }, 1, { x = 0, y = 0, z = 0 }, 0.72)
    expect(near(rhd.x, 0.72 + DA.HAND_OUT)).toBeTruthy()
    local guess = DA.eyeWorld({ x = 0, y = 0, z = 0 }, fr, nil, BOX, -1) -- no eye from the car
    expect(guess.x < 0 and guess.z > BOX.center.z).toBeTruthy()
    local cabin = DA.cabinHand(fr, eye, -1)
    expect(near(cabin.x, -0.4 + DA.CABIN_REACH)).toBeTruthy()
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

  it("finds the face a ray from inside leaves the box through", function()
    local axis, sign = DA.exitFace({ x = 0, y = 0, z = 1 }, { x = 0, y = 1, z = 0 }, BOX)
    expect(axis).toBe(2)
    expect(sign).toBe(1)
    axis, sign = DA.exitFace({ x = 0, y = 0, z = 1 }, { x = -1, y = 0.1, z = 0 }, BOX)
    expect(axis).toBe(1)
    expect(sign).toBe(-1)
    expect(DA.exitFace({ x = 5, y = 0, z = 1 }, { x = 1, y = 0, z = 0 }, BOX)).toBe(nil) -- starts outside
  end)

  describe("the firing zone (Greyson's markup: the arm out of the driver window)", function()
    local fr = DA.frame({ x = 0, y = 1, z = 0 })
    local EYE = { f = 0.2, r = -0.4, u = 1.1 } -- left-hand drive
    local function solve(target, over)
      local a = { box = BOX, fr = fr, carPos = { x = 0, y = 0, z = 0 }, eye = EYE, eyeSide = -1, target = target,
        windows = { driver = false, passenger = false } }
      for k, v in pairs(over or {}) do a[k] = v end
      return DA.solve(a)
    end

    it("shoots anywhere on the driver's side from the hand outside the window, forward included", function()
      local side = solve({ x = -30, y = 0, z = 1 })
      expect(side.status).toBe("clear")
      expect(side.which).toBe("driver")
      expect(side.muzzle.x < -0.85).toBeTruthy() -- outside the glass
      expect(solve({ x = 0, y = 60, z = 1 }).status).toBe("clear")  -- straight ahead, down the road
      expect(solve({ x = 0, y = 60, z = 1 }).which).toBe("driver")
      expect(solve({ x = -3, y = 8, z = 0.5 }).status).toBe("clear") -- ahead-left, close
      expect(solve({ x = 0.3, y = -30, z = 1 }).status).toBe("clear") -- behind, down the road
    end)

    it("is yellow while the window the round passes is closed glass", function()
      expect(solve({ x = -30, y = 0, z = 1 }, { windows = { driver = true } }).status).toBe("glass")
      expect(solve({ x = 30, y = 0.5, z = 1 }, { windows = { passenger = true } }).status).toBe("glass")
    end)

    it("shoots across the cabin out of the passenger window, never through the windshield or rear glass", function()
      local across = solve({ x = 30, y = 0.5, z = 1 })
      expect(across.status).toBe("clear")
      expect(across.which).toBe("passenger")
      expect(math.abs(across.muzzle.x) < 1).toBeTruthy() -- the hand is inside the cabin
      expect(solve({ x = 0.5, y = 4, z = 0.5 }).status).toBe("blocked")  -- through the hood / windshield
      expect(solve({ x = 0.5, y = -4, z = 0.2 }).status).toBe("blocked") -- through the trunk lid
    end)

    it("shoots back over the seat through the rear window, not through the trunk lid", function()
      local back = solve({ x = 1.0, y = -30, z = 1.4 })
      expect(back.which).toBe("rear")
      expect(back.status).toBe("clear")
      expect(solve({ x = 1.0, y = -30, z = 1.4 }, { windows = { rear = true } }).status).toBe("glass")
      expect(solve({ x = 0.5, y = -4, z = 0.2 }).status).toBe("blocked") -- the ground just behind: trunk lid
    end)

    it("will not point the arm in across the car, nor shoot out the passenger side through a pillar", function()
      expect(solve({ x = 40, y = 200, z = 1 }).status).toBe("blocked")   -- far ahead, right of centre
      expect(solve({ x = -10, y = 200, z = 1 }).status).toBe("clear")    -- far ahead, left of centre
      expect(solve({ x = 6, y = 6, z = 1.2 }).status).toBe("blocked")    -- right-front: A-pillar / windshield
      expect(solve({ x = 30, y = 0.5, z = 1.2 }).which).toBe("passenger") -- straight out the passenger window
    end)

    it("mirrors for right-hand drive", function()
      local r = solve({ x = 30, y = 0, z = 1 }, { eye = { f = 0.2, r = 0.4, u = 1.1 }, eyeSide = 1 })
      expect(r.which).toBe("driver")
      expect(r.muzzle.x > 0.85).toBeTruthy()
    end)

    it("keeps the old no-shot cone around straight ahead only when the setting asks for it", function()
      expect(solve({ x = -5, y = 30, z = 1 }).status).toBe("clear")
      expect(solve({ x = -5, y = 30, z = 1 }, { frontBlockDeg = 25 }).status).toBe("blocked")
    end)
  end)

  it("fades the gunshot from inside to outside as the head leans out of the window", function()
    local fr = DA.frame({ x = 0, y = 1, z = 0 })
    expect(DA.outsideMix({ x = -0.4, y = 0.2, z = 1.1 }, BOX, fr)).toBe(0)     -- in the seat
    local half = DA.outsideMix({ x = -0.8, y = 0.2, z = 1.1 }, BOX, fr)
    expect(half > 0.3 and half < 0.8).toBeTruthy()                          -- leaning out
    expect(DA.outsideMix({ x = -1.2, y = 0.2, z = 1.1 }, BOX, fr)).toBe(1)     -- head out
    expect(DA.outsideMix({ x = 0, y = -9, z = 2.5 }, BOX, fr)).toBe(1)         -- chase camera
  end)

  it("turns the spread into a crosshair gap (fraction of half the screen)", function()
    expect(near(DA.spreadFrac(30, 60), 1, 1e-9)).toBeTruthy()
    expect(DA.spreadFrac(0, 60)).toBe(0)
    expect(DA.spreadFrac(1, 30) > DA.spreadFrac(1, 90)).toBeTruthy() -- zoomed in = wider gap
  end)
end)
