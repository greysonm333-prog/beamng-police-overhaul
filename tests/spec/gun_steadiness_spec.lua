-- pog_lib/gun_steadiness: spread factor from a car's speed and jolts.
local S = require("pog_lib/gun_steadiness")

local DT = 1 / 30

local function v(x, y, z) return { x = x, y = y or 0, z = z or 0 } end

--- Drive at a steady speed for `seconds`.
local function cruise(st, speed, seconds)
  for _ = 1, math.floor(seconds / DT + 0.5) do S.update(st, v(speed), DT) end
  return st
end

describe("gun steadiness", function()
  it("leaves the gun alone in a standing car", function()
    local st = cruise(S.new(), 0, 2)
    expect(S.factor(st)).toBe(1)
  end)

  it("opens the group with speed, up to the reference speed", function()
    local slow = S.factor(cruise(S.new(), 10, 2))
    local fast = S.factor(cruise(S.new(), 30, 2))
    local flat = S.factor(cruise(S.new(), S.SPEED_REF, 2))
    local over = S.factor(cruise(S.new(), 70, 2))
    expect(slow > 1 and fast > slow and flat > fast).toBeTruthy()
    expect(slow).toBeNear(1 + S.SPEED_MAX_ADD * 10 / S.SPEED_REF, 1e-9)
    expect(flat).toBeNear(1 + S.SPEED_MAX_ADD, 1e-9)
    expect(over).toBe(flat)
  end)

  it("ignores smooth driving: gentle braking and steering add nothing", function()
    local st = cruise(S.new(), 20, 1)
    local speed = 20
    for _ = 1, 30 do
      speed = speed - 2.0 * DT -- 2 m/s^2 braking, under SMOOTH_ACCEL
      S.update(st, v(speed), DT)
    end
    expect(st.shake).toBe(0)
  end)

  it("jumps on a jolt and settles within about a second", function()
    local st = cruise(S.new(), 20, 1)
    local steady = S.factor(st)
    -- a pothole: 0.5 m/s of vertical speed appears in one sample (15 m/s^2)
    S.update(st, v(20, 0, 0.5), DT)
    local jolted = S.factor(st)
    expect(jolted > steady + 1.5).toBeTruthy()
    cruise(st, 20, 0.5)
    local half = S.factor(st)
    expect(half < jolted and half > steady).toBeTruthy()
    cruise(st, 20, 2)
    expect(S.factor(st)).toBeNear(steady, 0.03)
  end)

  it("keeps the larger of two jolts instead of adding them up", function()
    local st = cruise(S.new(), 20, 1)
    S.update(st, v(20, 0, 0.5), DT)
    local first = st.shake
    S.update(st, v(20, 0, 0.3), DT) -- a smaller wobble right after
    expect(st.shake <= first).toBeTruthy()
    expect(st.shake <= 1).toBeTruthy()
  end)

  it("treats hard cornering as a jolt", function()
    local st = cruise(S.new(), 25, 1)
    local a = 0
    for _ = 1, 15 do
      a = a + 0.4 * DT -- turning at 0.4 rad/s at 25 m/s is 10 m/s^2 sideways
      S.update(st, v(25 * math.cos(a), 25 * math.sin(a)), DT)
    end
    expect(st.shake > 0.4).toBeTruthy()
  end)

  it("never exceeds the cap", function()
    local st = cruise(S.new(), 60, 1)
    S.update(st, v(60, 0, 2), DT)
    expect(S.factor(st)).toBe(S.MAX_FACTOR)
    expect(S.factor(st, 3)).toBe(S.MAX_FACTOR)
  end)

  it("does not take a teleport or a reset for a bump", function()
    local st = cruise(S.new(), 20, 1)
    S.update(st, v(-900), DT) -- garbage reading after a teleport
    expect(st.shake).toBe(0)
    S.update(st, v(0), DT)
    expect(st.shake).toBe(0)
  end)

  it("does not difference against a stale or missing sample", function()
    local st = cruise(S.new(), 20, 1)
    S.update(st, v(5), 2.0) -- two seconds later (the gun was put away)
    expect(st.shake).toBe(0)
    expect(st.speed).toBe(5)
    S.update(st, nil, DT)
    S.update(st, v(12), DT) -- first sample after a gap has nothing to compare with
    expect(st.shake).toBe(0)
  end)

  it("scales and switches off with the setting", function()
    local st = cruise(S.new(), 20, 1)
    local one = S.factor(st, 1)
    expect(S.factor(st, 0)).toBe(1)
    expect(S.factor(st, 2) - 1).toBeNear(2 * (one - 1), 1e-9)
    expect(S.factor(st)).toBe(one)
  end)

  it("forgets its history on reset", function()
    local st = cruise(S.new(), 30, 1)
    S.update(st, v(30, 0, 1), DT)
    S.reset(st)
    expect(S.factor(st)).toBe(1)
    S.update(st, v(30), DT)
    expect(st.shake).toBe(0)
  end)
end)
