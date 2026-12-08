local A = require("pog_lib/aim")

local function run(s, seconds, yaw, pitch, ar, au)
  local dt = 1 / 60
  for _ = 1, math.floor(seconds / dt + 0.5) do A.update(s, dt, yaw, pitch, ar, au) end
end

describe("aim model", function()
  it("catches up with a quick 10 degree turn within 0.2 s and does not overshoot (run 4: less drag)", function()
    local s = A.new()
    A.update(s, 1 / 60, 0, 0)
    A.update(s, 1 / 60, 10, 0) -- the view snaps 10 deg right
    local worstOvershoot = 0
    for _ = 1, 12 do -- 0.2 s
      A.update(s, 1 / 60, 10, 0)
      local y = A.offset(s)
      if y > worstOvershoot then worstOvershoot = y end
    end
    expect(math.abs((A.offset(s))) < 0.3).toBeTruthy()
    expect(worstOvershoot < 0.3).toBeTruthy()
  end)

  it("points at the view centre when nothing moves", function()
    local s = A.new()
    run(s, 1, 30, 5)
    local y, p = A.offset(s)
    expect(y).toBeNear(0, 1e-9)
    expect(p).toBeNear(0, 1e-9)
  end)

  it("trails behind a turning view, then settles back on the centre", function()
    local s = A.new()
    A.update(s, 1 / 60, 0, 0)
    local yaw = 0
    for _ = 1, 15 do -- turn right at 60 deg/s for a quarter second
      yaw = yaw + 1
      A.update(s, 1 / 60, yaw, 0)
    end
    local y = A.offset(s)
    expect(y < -0.3).toBeTruthy() -- the gun lags to the left of the view
    run(s, 1.5, yaw, 0)
    expect(math.abs((A.offset(s)))).toBeNear(0, 0.05)
  end)

  it("never lags more than the cap on a sudden flick", function()
    local s = A.new()
    A.update(s, 1 / 60, 0, 0)
    A.update(s, 1 / 60, 90, 0)
    expect(math.abs((A.offset(s))) <= A.DEFAULTS.maxLagDeg + 1e-9).toBeTruthy()
  end)

  it("wraps the view yaw across +-180 degrees", function()
    local s = A.new()
    A.update(s, 1 / 60, 179.5, 0)
    A.update(s, 1 / 60, -179.5, 0)
    expect(math.abs((A.offset(s))) < 2).toBeTruthy()
    expect(A.angleDiff(-179, 179)).toBeNear(2, 1e-9)
  end)

  it("moves the reticle up with recoil, climbs under sustained fire and recovers slowly", function()
    local s = A.new()
    A.update(s, 1 / 60, 0, 0)
    A.kick(s, { pitch = 1.5, yaw = 0.5 }, function() return 0.5 end)
    local _, p1 = A.offset(s)
    expect(p1).toBeNear(1.5, 1e-9)
    for _ = 1, 5 do
      run(s, 0.1, 0, 0)
      A.kick(s, { pitch = 1.5, yaw = 0 })
    end
    local _, p2 = A.offset(s)
    expect(p2 > 4).toBeTruthy()
    run(s, 2, 0, 0)
    local _, p3 = A.offset(s)
    expect(p3 < 0.2 * p2).toBeTruthy()
  end)

  it("sways against the car's acceleration", function()
    local s = A.new()
    A.update(s, 1 / 60, 0, 0)
    run(s, 0.3, 0, 0, 8, 0) -- hard right-hand acceleration
    expect((A.offset(s)) < -0.01).toBeTruthy()
  end)

  it("turns the view direction by the offset", function()
    local f, r, u = { x = 0, y = 1, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 0, y = 0, z = 1 }
    local d = A.direction(f, r, u, 45, 0)
    expect(d.x).toBeNear(math.sqrt(0.5), 1e-9)
    local y, p = A.yawPitch(A.direction(f, r, u, 10, -5))
    expect(y).toBeNear(10, 0.2)
    expect(p).toBeNear(-5, 0.2)
  end)
end)
