-- pog_lib/heli_flight: the police helicopter's station beside the car, its flight and its attitude.
local F = require("pog_lib/heli_flight")

local function car(x, y, vx, vy)
  return { pos = { x = x, y = y, z = 10 }, vel = { x = vx or 0, y = vy or 0 }, groundZ = 10 }
end

local function fly(heli, target, seconds, env)
  local dt = 1 / 60
  for _ = 1, math.floor(seconds / dt) do
    if target.vel then
      target.pos.x = target.pos.x + target.vel.x * dt
      target.pos.y = target.pos.y + target.vel.y * dt
    end
    F.step(heli, dt, F.station(heli, target, dt), env)
  end
end

describe("heli flight", function()
  it("keeps a moving car off its left door: to the car's right, a little behind, at altitude", function()
    local heli = F.new({ x = 100, y = -50, z = 120 })
    local target = car(0, 0, 0, 30) -- northbound at 30 m/s
    local st = F.station(heli, target, 0)
    -- the car's right when it drives north is east (+x)
    expect(st.x).toBeNear(F.DEFAULTS.sideM, 1e-6)
    expect(st.y).toBeNear(-F.DEFAULTS.behindM + 30 * F.DEFAULTS.leadS, 1e-6)
    expect(st.z).toBeNear(10 + F.DEFAULTS.altitudeM, 1e-6)
    expect(st.vy).toBeNear(30, 1e-6)
  end)

  it("follows a car at highway speed and settles at its station", function()
    local heli = F.new({ x = 0, y = -300, z = 130 })
    local target = car(0, 0, 0, 40)
    fly(heli, target, 40)
    local st = F.station(heli, target, 0)
    expect(math.abs(heli.pos.x - st.x) < 8).toBe(true)
    expect(math.abs(heli.pos.y - st.y) < 8).toBe(true)
    expect(math.abs(heli.vel.y - 40) < 1.5).toBe(true)
    -- flying north: nose north (yaw ~ 0), nose down to hold the speed
    expect(math.abs(F.angleDiff(heli.yaw, 0)) < 0.05).toBe(true)
    expect(heli.pitch < 0).toBe(true)
  end)

  it("flies in fast and stops at its station without flying far past it", function()
    local heli = F.new({ x = 0, y = -900, z = 200 })
    heli.vel = { x = 0, y = 65, z = 0 }
    local wp = F.waypoint(0, 0, 120)
    local maxY, dt = -math.huge, 1 / 60
    for _ = 1, 60 * 40 do
      F.step(heli, dt, wp)
      maxY = math.max(maxY, heli.pos.y)
    end
    expect(maxY < 12).toBe(true)                    -- overshoot under 12 m from 65 m/s
    expect(math.abs(heli.pos.y) < 3).toBe(true)
    expect(math.abs(heli.pos.z - 120) < 2).toBe(true)
    expect(math.sqrt(heli.vel.x ^ 2 + heli.vel.y ^ 2) < 0.5).toBe(true)
  end)

  it("orbits a stopped car counter-clockwise (left-hand orbit) at the orbit radius", function()
    local heli = F.new({ x = 120, y = 0, z = 130 })
    local target = car(0, 0)
    fly(heli, target, 30)
    local a1 = math.atan2(heli.pos.y, heli.pos.x)
    fly(heli, target, 5)
    local a2 = math.atan2(heli.pos.y, heli.pos.x)
    expect(F.angleDiff(a2, a1) > 0).toBe(true) -- counter-clockwise
    local r = math.sqrt(heli.pos.x ^ 2 + heli.pos.y ^ 2)
    expect(math.abs(r - F.DEFAULTS.orbitRadiusM) < 15).toBe(true)
  end)

  it("respects its top speed, acceleration and the ground clearance", function()
    local heli = F.new({ x = 0, y = 0, z = 20 })
    local far = F.waypoint(5000, 0, 20)
    local maxSp, maxA = 0, 0
    local dt = 1 / 60
    for _ = 1, 60 * 60 do
      local vx0, vy0 = heli.vel.x, heli.vel.y
      F.step(heli, dt, far, { groundZ = 50 })
      maxSp = math.max(maxSp, math.sqrt(heli.vel.x ^ 2 + heli.vel.y ^ 2))
      maxA = math.max(maxA, math.sqrt((heli.vel.x - vx0) ^ 2 + (heli.vel.y - vy0) ^ 2) / dt)
      expect(heli.pos.z >= 50 + F.DEFAULTS.minClearanceM - 1e-6).toBe(true)
    end
    expect(maxSp <= F.DEFAULTS.maxSpeedMps + 1e-6).toBe(true)
    expect(maxA <= F.DEFAULTS.maxAccelMps2 + 1e-6).toBe(true)
  end)

  it("banks into a turn and turns its nose at a limited rate", function()
    local heli = F.new({ x = 0, y = 0, z = 100 })
    heli.vel = { x = 0, y = 50, z = 0 }
    local before = heli.yaw
    -- hard right: target far east
    F.step(heli, 0.1, F.waypoint(2000, 0, 100))
    expect(math.abs(F.angleDiff(heli.yaw, before)) <= math.rad(F.DEFAULTS.yawRateDegS) * 0.1 + 1e-9).toBe(true)
    for _ = 1, 20 do F.step(heli, 0.05, F.waypoint(2000, 0, 100)) end
    expect(heli.roll > 0.05).toBe(true) -- right side down
  end)

  it("hovering slowly, turns so the car is 90 degrees off its left door", function()
    local heli = F.new({ x = 0, y = 0, z = 100 })
    for _ = 1, 400 do F.step(heli, 0.02, F.waypoint(0, 0, 100), { faceX = 0, faceY = 100 }) end
    -- car due north: nose must point east (yaw -pi/2)
    expect(math.abs(F.angleDiff(heli.yaw, -math.pi / 2)) < 0.02).toBe(true)
  end)

  it("builds quaternions that point the nose and the searchlight where asked", function()
    local q = F.quat(math.pi / 2, 0, 0) -- yaw 90 deg: nose west
    local n = F.rotate(q, { x = 0, y = 1, z = 0 })
    expect(n.x).toBeNear(-1, 1e-9)
    expect(n.y).toBeNear(0, 1e-9)
    local up = F.rotate(F.quat(0, 0.3, 0), { x = 0, y = 1, z = 0 })
    expect(up.z).toBeNear(math.sin(0.3), 1e-9) -- positive pitch: nose up
    local rr = F.rotate(F.quat(0, 0, 0.4), { x = 0, y = 0, z = 1 })
    expect(rr.x).toBeNear(math.sin(0.4), 1e-9) -- positive roll: top leans right, right side down
    local lq, dir = F.lookQuat(3, -4, -12)
    local beam = F.rotate(lq, { x = 0, y = 1, z = 0 })
    expect(beam.x).toBeNear(dir.x, 1e-9)
    expect(beam.y).toBeNear(dir.y, 1e-9)
    expect(beam.z).toBeNear(dir.z, 1e-9)
    local len = math.sqrt(q.x ^ 2 + q.y ^ 2 + q.z ^ 2 + q.w ^ 2)
    expect(len).toBeNear(1, 1e-12)
  end)
end)
