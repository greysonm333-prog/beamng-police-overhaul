-- pog_lib/kturn: three-point turn legs, driven through a kinematic bicycle model of a patrol car.
local K = require("modfile")("lua/common/pog_lib/kturn.lua")

local WHEELBASE, FRONT_OH, LENGTH, WIDTH = 2.9, 0.95, 4.9, 1.9
local MAX_WHEEL = 0.6   -- rad of front wheel angle at full lock (about a 5 m kerb-to-kerb radius)
local STEER_RATE = 1.2  -- rad/s the wheels turn
local ACCEL, BRAKE = 4.0, 7.0

-- Drive a K-turn on a straight road along +x, `halfWidth` either side of y = 0, the car starting in the right
-- lane heading +x. Returns the last output, the worst bumper-corner overrun past the edge, and the car.
local function run(halfWidth, opts)
  opts = opts or {}
  local car = { x = opts.x or 0, y = opts.y or -halfWidth / 2, th = opts.th or 0, v = opts.v or 0, wheel = 0 }
  local ks = K.new({ ax = 0, ay = 0, ex = 1, ey = 0, halfWidth = halfWidth }, { length = LENGTH, width = WIDTH })
  local dt, o, worst = 0.02, nil, -math.huge
  for _ = 1, 3000 do
    local fx, fy = math.cos(car.th), math.sin(car.th)
    local front = { x = car.x + fx * (WHEELBASE + FRONT_OH), y = car.y + fy * (WHEELBASE + FRONT_OH) }
    o = K.step(ks, { x = front.x, y = front.y, fx = fx, fy = fy, v = car.v }, dt)
    if o.done or o.failed then break end
    -- the car: wheels slew to the lock asked for, pedals push along the direction asked for
    local want = o.steer * MAX_WHEEL
    local dw = want - car.wheel
    car.wheel = car.wheel + math.max(-STEER_RATE * dt, math.min(STEER_RATE * dt, dw))
    local a = o.dir * o.go * ACCEL / K.GO_MAX
    if o.brake > 0 and math.abs(car.v) > 0 then
      local b = math.min(math.abs(car.v), o.brake * BRAKE * dt)
      car.v = car.v - (car.v > 0 and b or -b)
    end
    car.v = car.v + a * dt
    car.th = car.th + car.v / WHEELBASE * math.tan(car.wheel) * dt
    car.x, car.y = car.x + car.v * math.cos(car.th) * dt, car.y + car.v * math.sin(car.th) * dt
    -- corners of the body
    fx, fy = math.cos(car.th), math.sin(car.th)
    local ly = fx
    for _, along in ipairs({ WHEELBASE + FRONT_OH, WHEELBASE + FRONT_OH - LENGTH }) do
      for _, side in ipairs({ WIDTH / 2, -WIDTH / 2 }) do
        local cy = car.y + fy * along + ly * side
        worst = math.max(worst, math.abs(cy) - halfWidth)
      end
    end
  end
  return o, worst, car
end

describe("kturn: turning round on a narrow road", function()
  for _, w in ipairs({ 3.5, 4.5, 6.0 }) do
    it(string.format("turns round on a %.0f m wide road inside the road, in a few legs", 2 * w), function()
      local o, worst, car = run(w)
      expect(o.done).toBe(true)
      expect(o.legs <= 5).toBe(true)
      expect(worst < 0.3).toBe(true) -- no corner more than 0.3 m over the edge (kerb, verge)
      expect(math.cos(car.th) < -0.9).toBe(true) -- pointing back along the road
    end)
  end

  it("slows down in a straight line before the first leg", function()
    local o, worst, car = run(4.5, { v = 12 })
    expect(o.done).toBe(true)
    expect(worst < 0.3).toBe(true)
    expect(math.cos(car.th) < -0.9).toBe(true)
  end)

  it("takes a single sweep when the road is wide enough", function()
    local o = run(9)
    expect(o.done).toBe(true)
    expect(o.legs).toBe(1)
  end)

  it("ends a leg that is blocked (a kerb) and gives up on a car that never moves", function()
    local ks = K.new({ ax = 0, ay = 0, ex = 1, ey = 0, halfWidth = 4 }, { length = LENGTH, width = WIDTH })
    local o
    for _ = 1, 200 do
      o = K.step(ks, { x = 3, y = -2, fx = 1, fy = 0, v = 0 }, 0.02)
    end
    expect(o.failed).toBe(true)
    expect(o.why).toBe("no_drive")
  end)

  it("fails after too long", function()
    local ks = K.new({ ax = 0, ay = 0, ex = 1, ey = 0, halfWidth = 4 }, { length = LENGTH, width = WIDTH })
    local o
    for i = 1, math.floor((K.MAX_S + 1) / 0.1) do
      o = K.step(ks, { x = 3 + i * 0.01, y = -2, fx = 1, fy = 0, v = 1 }, 0.1)
    end
    expect(o.failed).toBe(true)
  end)
end)

describe("kturn: pedals and gears", function()
  local stopped = 0
  it("holds the brake at a standstill to get reverse from an arcade gearbox", function()
    local p = K.pedals({ dir = -1, go = 0.3, brake = 0 }, { index = 1, arcade = true }, stopped)
    expect(p.brake).toBe(1)
    expect(p.shift).toBeNil()
  end)

  it("asks the gearbox for reverse when it is not arcade", function()
    local p = K.pedals({ dir = -1, go = 0.3, brake = 0 }, { index = 1, arcade = false }, stopped)
    expect(p.shift).toBe(-1)
  end)

  it("in reverse with arcade's swapped pedals, the brake drives and the throttle stops", function()
    local p = K.pedals({ dir = -1, go = 0.3, brake = 0 }, { index = -1, arcade = true }, 1)
    expect(p.brake).toBe(0.3)
    expect(p.throttle).toBe(0)
    p = K.pedals({ dir = -1, go = 0.3, brake = 0 }, { index = -1, arcade = true, swapped = false }, 1)
    expect(p.throttle).toBe(0.3)
    p = K.pedals({ dir = 0, go = 0, brake = 1 }, { index = -1, arcade = true }, 1)
    expect(p.throttle).toBe(1)
    expect(p.brake).toBe(0)
  end)

  it("drives forward on the throttle and back to drive from reverse", function()
    local p = K.pedals({ dir = 1, go = 0.4, brake = 0 }, { index = 2 }, 1)
    expect(p.throttle).toBe(0.4)
    p = K.pedals({ dir = 1, go = 0.4, brake = 0 }, { index = -1, arcade = false }, stopped)
    expect(p.shift).toBe(1)
    p = K.pedals({ dir = 1, go = 0.4, brake = 0 }, { index = -1, arcade = true }, stopped)
    expect(p.throttle).toBe(1)
  end)
end)
