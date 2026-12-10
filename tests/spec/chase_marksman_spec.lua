-- pog_chase_marksman: loose first shots that tighten on a held line; speed, distance, night and juking.
local Mk = require("modfile")("lua/ge/extensions/pog/chase/marksman.lua")

local STILL = { x = 0, y = 0, z = 0 }
local LOS = { x = 1, y = 0 }          -- the officer looks along +x
local PISTOL, RIFLE = 0.35, 0.12      -- spreadDeg of the duty pistol and the patrol rifle
local REAR = { 0.95, 0.7 }            -- half width and height of a car seen from behind, m

-- Hold a clear line for `seconds` at 10 Hz; `over` changes the tracking inputs.
local function hold(aim, seconds, over)
  local inp = { dt = 0.1, holding = true, ownVel = STILL, targetVel = STILL, los = LOS, dist = 30 }
  for k, v in pairs(over or {}) do inp[k] = v end
  for _ = 1, math.floor(seconds * 10 + 0.5) do Mk.track(aim, inp) end
  return aim.settle
end

local function scale(aim, over)
  local inp = { dist = 30, range = 45, targetVel = STILL, ownVel = STILL, los = LOS }
  for k, v in pairs(over or {}) do inp[k] = v end
  return Mk.scale(aim, inp)
end

describe("marksman: loose first, tighter on a held line", function()
  it("starts loose and settles while the officer keeps a clear line", function()
    local aim = Mk.new()
    local first, parts = scale(aim)
    expect(parts.aim).toBe(Mk.LOOSE)
    hold(aim, 2)
    local mid = scale(aim)
    hold(aim, 4)
    local settled, p2 = scale(aim)
    expect(aim.settle).toBe(1)
    expect(p2.aim).toBe(Mk.TIGHT)
    expect(first > mid and mid > settled).toBe(true)
    expect(first / settled).toBeNear(Mk.LOOSE / Mk.TIGHT, 1e-9)
  end)

  it("takes longer to settle at range", function()
    local near, far = Mk.new(), Mk.new()
    hold(near, 4, { dist = 5 })
    hold(far, 4, { dist = 120 })
    expect(near.settle > 0.9).toBe(true)
    expect(far.settle < 0.6).toBe(true)
  end)

  it("throws the aim away within a moment of losing the line", function()
    local aim = Mk.new()
    hold(aim, 5)
    hold(aim, 0.3, { holding = false })
    expect(aim.settle).toBeNear(0.5, 0.01)
    hold(aim, 0.4, { holding = false })
    expect(aim.settle).toBe(0)
  end)

  it("makes juking pay: weaving across the line of sight keeps the aim loose, steady driving does not", function()
    local steady, weaving = Mk.new(), Mk.new()
    -- both targets cross at up to 6 m/s; one holds it, the other swings left and right every 1.6 s
    hold(steady, 6, { targetVel = { x = 20, y = 6, z = 0 } })
    for i = 1, 120 do
      local side = 6 * math.sin(i * 0.05 * 2 * math.pi / 1.6)
      Mk.track(weaving, { dt = 0.05, holding = true, ownVel = STILL, targetVel = { x = 20, y = side, z = 0 },
        los = LOS, dist = 30 })
    end
    expect(steady.settle).toBe(1)
    expect(weaving.settle < 0.5).toBe(true)
    expect(scale(weaving) > 1.5 * scale(steady)).toBe(true)
  end)

  it("ignores a teleport or reset between two ticks", function()
    local aim = Mk.new()
    hold(aim, 6)
    Mk.track(aim, { dt = 0.1, holding = true, ownVel = STILL, targetVel = { x = 0, y = 90, z = 0 }, los = LOS,
      dist = 30 })
    expect(aim.settle).toBe(1)
  end)

  it("forgets everything on reset", function()
    local aim = Mk.new()
    hold(aim, 3)
    Mk.reset(aim)
    expect(aim.settle).toBe(0)
    expect(Mk.status(aim).juke).toBe(0)
  end)
end)

describe("marksman: what makes officers miss more", function()
  local function settled()
    local aim = Mk.new()
    hold(aim, 6)
    return aim
  end

  it("a target crossing the line of sight, not one coming or going", function()
    local aim = settled()
    local away = scale(aim, { targetVel = { x = 25, y = 0, z = 0 } })
    local across, parts = scale(aim, { targetVel = { x = 0, y = 25, z = 0 } })
    expect(parts.crossing).toBeNear(3, 1e-9) -- 25 m/s at 30 m is far over 20 deg/s
    expect(across > 2.5 * away).toBe(true)
    -- alongside at the same speed nothing crosses: the pass is the dangerous shot
    local _, beside = scale(aim, { dist = 4, targetVel = { x = 20, y = 0, z = 0 }, ownVel = { x = 20, y = 0, z = 0 },
      los = { x = 0, y = 1 } })
    expect(beside.crossing).toBe(1)
  end)

  it("speed: the target's, and the officer's own car", function()
    local aim = settled()
    local _, slow = scale(aim, { targetVel = { x = 5, y = 0, z = 0 } })
    local _, fast = scale(aim, { targetVel = { x = 30, y = 0, z = 0 } })
    expect(fast.speed).toBeNear(1.5, 1e-9)
    expect(slow.speed < 1.1).toBe(true)
    local moving = Mk.new()
    hold(moving, 6, { ownVel = { x = 30, y = 0, z = 0 }, targetVel = { x = 30, y = 0, z = 0 } })
    local _, own = scale(moving, { ownVel = { x = 30, y = 0, z = 0 }, targetVel = { x = 30, y = 0, z = 0 } })
    expect(own.own > 2).toBe(true)
  end)

  it("distance, on top of the angle", function()
    local aim = settled()
    local _, near = scale(aim, { dist = 5 })
    local _, edge = scale(aim, { dist = 45 })
    expect(near.distance < 1.02).toBe(true)
    expect(edge.distance).toBeNear(2, 1e-9)
  end)

  it("night, less so when the target shows lights", function()
    local aim = settled()
    local day = scale(aim)
    expect(scale(aim, { night = true, targetLit = true }) / day).toBeNear(Mk.NIGHT_LIT, 1e-9)
    expect(scale(aim, { night = true, targetLit = false }) / day).toBeNear(Mk.NIGHT_DARK, 1e-9)
  end)

  it("the hold and the accuracy setting", function()
    local aim = settled()
    local base = scale(aim)
    expect(scale(aim, { stance = 1.5 }) / base).toBeNear(1.5, 1e-9)
    expect(scale(aim, { accuracy = 2 }) / base).toBeNear(0.5, 1e-9)
  end)

  it("never goes below the weapon's own spread or above the cap", function()
    local aim = settled()
    expect(scale(aim, { dist = 3, accuracy = 3 })).toBe(Mk.MIN_SCALE)
    local wild = Mk.new()
    expect(scale(wild, { dist = 60, targetVel = { x = 0, y = 30, z = 0 }, night = true, stance = 1.6 }))
      .toBe(Mk.MAX_SCALE)
  end)
end)

describe("marksman: what that means in hits (tuning)", function()
  it("hit chance of a round on a rectangle", function()
    expect(Mk.hitChance(0, 30, 1, 1)).toBe(1)
    -- 1 sigma = half width and half height: 68 % x 68 %
    local sigmaDeg = math.deg(math.atan(1 / 30))
    expect(Mk.hitChance(sigmaDeg, 30, 1, 1)).toBeNear(0.6827 * 0.6827, 0.001)
  end)

  it("a pistol at 30 m: about one snap shot in five hits a stopped car, two in three once settled", function()
    local aim = Mk.new()
    local snap = Mk.hitChance(PISTOL * scale(aim), 30, REAR[1], REAR[2])
    hold(aim, 6)
    local held = Mk.hitChance(PISTOL * scale(aim), 30, REAR[1], REAR[2])
    expect(snap > 0.12 and snap < 0.3).toBe(true)
    expect(held > 0.6 and held < 0.8).toBe(true)
  end)

  it("a box-in at 8 m cannot miss; a rifle at 100 m needs the line held", function()
    local aim = Mk.new()
    expect(Mk.hitChance(PISTOL * scale(aim, { dist = 8 }), 8, REAR[1], REAR[2]) > 0.95).toBe(true)
    local snap = Mk.hitChance(RIFLE * scale(aim, { dist = 100, range = 150 }), 100, REAR[1], REAR[2])
    hold(aim, 8, { dist = 100 })
    local held = Mk.hitChance(RIFLE * scale(aim, { dist = 100, range = 150 }), 100, REAR[1], REAR[2])
    expect(snap < 0.2).toBe(true)
    expect(held > 0.55).toBe(true)
  end)

  it("at night at speed from a moving car it is mostly misses", function()
    local aim = Mk.new()
    local v = { x = 30, y = 0, z = 0 }
    hold(aim, 6, { ownVel = v, targetVel = v, dist = 25 })
    local k = scale(aim, { dist = 25, ownVel = v, targetVel = v, night = true, targetLit = true, stance = 1.5 })
    expect(Mk.hitChance(PISTOL * k, 25, REAR[1], REAR[2]) < 0.2).toBe(true)
  end)
end)
