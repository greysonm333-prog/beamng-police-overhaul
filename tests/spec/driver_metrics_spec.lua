local Mx = require("modfile")("lua/ge/extensions/pog/spike/driver/metrics.lua")
local C = require("modfile")("lua/vehicle/extensions/pog/spike/driverControl.lua")

local CFG = { followGap = 10, pitLateral = 2.2, side = 1, rearAxleFraction = 0.22 }

-- A car pointing along +x with its reference position 1 m behind the front bumper.
local function carAt(frontX, y, length, width)
  local ext = Mx.assumedExtents(length or 4.8, width or 2.0, 0)
  return Mx.carPoints(frontX, y, 1, 0, ext)
end

describe("car geometry", function()
  it("derives extents from bounding-box corners in any heading", function()
    local fx, fy = Mx.unit(0, 1) -- heading +y
    local corners = {}
    for _, s in ipairs({ -3.5, 1.3 }) do
      for _, y in ipairs({ -1, 1 }) do
        for _, z in ipairs({ 0, 1.5 }) do
          -- world = pos + s*f + y*left, with pos = (10, 20) and left = (-1, 0)
          corners[#corners + 1] = { x = 10 - y, y = 20 + s, z = z }
        end
      end
    end
    local ext = Mx.extentsFromCorners(corners, { x = 10, y = 20 }, fx, fy)
    expect(ext.sMin).toBeNear(-3.5, 1e-9)
    expect(ext.sMax).toBeNear(1.3, 1e-9)
    expect(ext.yMin).toBeNear(-1, 1e-9)
    expect(ext.yMax).toBeNear(1, 1e-9)
    local p = Mx.carPoints(10, 20, fx, fy, ext)
    expect(p.frontX).toBeNear(10, 1e-9)
    expect(p.frontY).toBeNear(21.3, 1e-9)
    expect(p.rearY).toBeNear(16.5, 1e-9)
    expect(p.length).toBeNear(4.8, 1e-9)
    expect(p.width).toBeNear(2, 1e-9)
    expect(Mx.extentsFromCorners({}, { x = 0, y = 0 }, 1, 0)).toBeNil()
  end)
end)

describe("errors", function()
  it("is zero at the follow and PIT goals", function()
    local target = carAt(20, 0)                         -- rear bumper at x = 15.2
    local eLat, eLong = Mx.errors(CFG, "follow", carAt(5.2, 0), target)
    expect(eLat).toBeNear(0, 1e-9)
    expect(eLong).toBeNear(0, 1e-9)
    eLat, eLong = Mx.errors(CFG, "pitSetup", carAt(15.2 + 0.22 * 4.8, 2.2), target)
    expect(eLat).toBeNear(0, 1e-9)
    expect(eLong).toBeNear(0, 1e-9)
  end)

  it("signs errors as goal minus actual", function()
    local eLat, eLong = Mx.errors(CFG, "follow", carAt(3.2, -0.5), carAt(20, 0))
    expect(eLat).toBeNear(0.5, 1e-9)   -- must move left
    expect(eLong).toBeNear(2, 1e-9)    -- must move forward
  end)

  it("agrees with the vehicle-side controller's goal definition", function()
    local ccfg = C.newController({ side = -1 }).cfg
    local mcfg = { followGap = ccfg.followGap, pitLateral = ccfg.pitLateral, side = ccfg.side,
      rearAxleFraction = ccfg.rearAxleFraction }
    for _, phase in ipairs({ "warmup", "follow", "pitSetup", "nudge", "release" }) do
      local s1, y1 = C.desiredPosition(ccfg, phase, 4.7)
      local s2, y2 = Mx.desiredPosition(mcfg, phase, 4.7)
      expect(s2).toBeNear(s1, 1e-12)
      expect(y2).toBeNear(y1, 1e-12)
    end
  end)
end)

describe("series", function()
  local function series(values)
    local s = Mx.newSeries()
    for i, v in ipairs(values) do Mx.addSample(s, (i - 1) * 0.5, v[1], v[2]) end
    return s
  end

  it("finds the settle time from the last excursion", function()
    local s = series({ { 2, 0 }, { 1, 0 }, { 0.1, 0 }, { 0.5, 0 }, { 0.1, 0.1 }, { 0, 0 } })
    expect(Mx.settleTime(s, 0.3, 0.75)).toBeNear(2.0, 1e-9)
    expect(Mx.settleTime(series({ { 0, 0 }, { 1, 0 } }), 0.3, 0.75)).toBeNil()
    expect(Mx.settleTime(Mx.newSeries(), 0.3, 0.75)).toBeNil()
  end)

  it("summarises RMS, max and steady-state values", function()
    local s = series({ { 3, 1 }, { -3, -1 }, { 0.2, 0 }, { -0.2, 0 }, { 0.2, 0 } })
    local out = Mx.summarize(s)
    expect(out.samples).toBe(5)
    expect(out.duration).toBeNear(2, 1e-9)
    expect(out.latMax).toBeNear(3, 1e-9)
    expect(out.latRms).toBeNear(math.sqrt((9 + 9 + 0.12) / 5), 1e-3)
    expect(out.latRmsSteady).toBeNear(0.2, 1e-9)
    expect(out.longRmsSteady).toBeNear(0, 1e-9)
    expect(out.settleTime).toBeNear(1, 1e-9)
    expect(Mx.summarize(Mx.newSeries())).toEqual({ samples = 0 })
  end)
end)

describe("rates, yaw and contact", function()
  it("measures an event rate and the worst gap", function()
    local r = Mx.newRate()
    expect(Mx.rateHz(r)).toBeNil()
    for i = 0, 20 do Mx.tick(r, i * 0.05) end
    Mx.tick(r, 1.2)
    expect(Mx.rateHz(r)).toBeNear(21 / 1.2, 1e-9)
    expect(r.maxGap).toBeNear(0.2, 1e-9)
  end)

  it("measures the largest yaw change with wrap-around", function()
    expect(Mx.maxYawChangeDeg(math.pi - 0.01, { math.pi - 0.01, -math.pi + 0.1 })).toBeNear(math.deg(0.11), 1e-6)
    expect(Mx.maxYawChangeDeg(0, {})).toBe(0)
  end)

  it("detects touching and separated cars", function()
    local a = carAt(5, 0)
    expect((Mx.rectsTouch(a, carAt(5, 3)))).toBe(false)          -- 1 m apart side by side
    local touch, gap = Mx.rectsTouch(a, carAt(5, 2.1), 0.15)
    expect(touch).toBe(true)
    expect(gap).toBeNear(0.1, 1e-9)
    expect((Mx.rectsTouch(a, carAt(7, 1.5)))).toBe(true)          -- overlapping
    -- Rotated 90 degrees, centred 3 m ahead: gap = 3 - 2.4 - 1.0 = -0.4 (overlap).
    local b = { centreX = a.centreX + 3, centreY = 0, fx = 0, fy = 1, length = 4.8, width = 2 }
    local hit, depth = Mx.rectsTouch(a, b)
    expect(hit).toBe(true)
    expect(depth).toBeNear(-0.4, 1e-9)
  end)

  it("converts m/s to mph", function()
    expect(13.4112 * Mx.MPS_TO_MPH).toBeNear(30, 1e-3)
  end)
end)

describe("luaLiteral", function()
  it("serialises flat tables safely and identically in both VMs", function()
    local t = { b = 1.5, a = "x\"y\n", ok = true, ["bad key"] = 1, nested = {}, nan = 0 / 0, inf = math.huge }
    local text = Mx.luaLiteral(t)
    expect(text).toBe(C.luaLiteral(t))
    local back = loadstring("return " .. text)()
    expect(back).toEqual({ a = "x\"y\n", b = 1.5, ok = true })
    expect(Mx.luaLiteral({})).toBe("{}")
  end)
end)
