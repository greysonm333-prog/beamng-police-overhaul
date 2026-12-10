-- pog_lib/strobe_props: white strobe emitters copied from the car's brake bulb light props.
local S = require("pog_lib/strobe_props")

local function bulb(func, mesh, ref, extra)
  local row = { func = func, mesh = mesh or "SPOTLIGHT", ["idRef:"] = ref or "tl2r", ["idX:"] = "tl4r",
    ["idY:"] = "tl1r", lightColor = { r = 255, g = 20, b = 0, a = 255 }, lightIntensityCd = 520, flareScale = 0.3,
    lightCastShadows = true, lightScaling = { brightnessMinInput = 0 }, deformGroup = "taillight_R_break",
    partOrigin = "incandescent_red_21W" }
  for k, v in pairs(extra or {}) do row[k] = v end
  return row
end

describe("strobe props", function()
  it("does nothing without the strobe part", function()
    expect(S.apply({ props = { bulb("brakelight_filament") } })).toBeNil()
  end)

  it("adds one white emitter per brake bulb, on its side, breaking with the taillight", function()
    local vehicle = { pogStrobeLights = {}, props = {
      bulb("lowhighBrakeSignal_R_filament"),
      bulb("lowhighBrakeSignal_L_filament", "SPOTLIGHT", "tl2l"),
      bulb("brakelight_filament", "POINTLIGHT", "cbl"),
      bulb("reverselight_filament"),
      bulb("parkingbrakelight"),
      { func = "steering", mesh = "steer_wheel" },
    } }
    local r = S.apply(vehicle)
    expect(r.added).toBe(3)
    expect(r.sides.R).toBe(1)
    expect(r.sides.L).toBe(1)
    expect(r.sides.C).toBe(1)
    local right = vehicle.props[7]
    expect(right.func).toBe("pog_strobe_R")
    expect(right.lightColor).toEqual({ r = 255, g = 255, b = 255, a = 255 })
    expect(right.lightIntensityCd).toBe(S.INTENSITY_CD)
    expect(right.flareScale).toBe(S.FLARE_SCALE_MAX)
    expect(right.lightCastShadows).toBe(false)
    expect(right.lightScaling).toBeNil()
    expect(right.deformGroup).toBe("taillight_R_break")
    expect(right["idRef:"]).toBe("tl2r")
    expect(right.partOrigin).toBe(S.PART)
    expect(vehicle.props[9].lightIntensityLm).toBe(S.INTENSITY_LM)
    expect(vehicle.props[1].lightColor.g).toBe(20) -- the car's own bulb is untouched
    expect(S.apply(vehicle)).toBeNil()             -- once per vehicle table
  end)

  it("puts a bulb whose electric names no side in the centre group", function()
    local _, side = S.strobeRow(bulb("brakelight_filament", "SPOTLIGHT", "tl2l"))
    expect(side).toBe("C")
  end)

  it("copes with a car without props", function()
    expect(S.apply({ pogStrobeLights = {} }).added).toBe(0)
  end)
end)
