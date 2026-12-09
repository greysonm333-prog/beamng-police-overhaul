local load = require("modfile")

local plates = load("lua/ge/extensions/pog/parts/plates.lua")

describe("parts plates", function()
  it("recognises plate holder parts like vanilla does, but not plate designs", function()
    expect(plates.isPlatePart({ slotType = "pickup_licenseplate_F" })).toBe(true)
    expect(plates.isPlatePart({ slotType = { "x", "sunburst_licenseplate_R" } })).toBe(true)
    expect(plates.isPlatePart({ slotType = "licenseplate_design_2_1" })).toBe(false)
    expect(plates.isPlatePart({ slotType = "pickup_bumper_R" })).toBe(false)
    expect(plates.isPlatePart({ slotType = "licenseplate_R_eu" })).toBe(true)
    expect(plates.isPlatePart({ slotType = "etkc_bumper_R", licenseplateFormat = "52-11" })).toBe(false)
    expect(plates.isPlatePart(nil)).toBe(false)
  end)

  it("drops only the flexbodies of plate parts, and only when asked", function()
    local set = { car_licenseplate_F = true, car_licenseplate_R = true }
    local function car(hide)
      return { pogPlates = hide and { hide = true } or nil, flexbodies = {
        [1] = { mesh = "body", partOrigin = "car_body" },
        [2] = { mesh = "plate_f", partOrigin = "car_licenseplate_F" },
        [4] = { mesh = "plate_r", partOrigin = "car_licenseplate_R" },
        [5] = { mesh = "bumper" } } }
    end
    local v = car(true)
    expect(plates.apply(v, set).hidden).toBe(2)
    expect(v.flexbodies[1].mesh).toBe("body")
    expect(v.flexbodies[2]).toBeNil()
    expect(v.flexbodies[4]).toBeNil()
    expect(v.flexbodies[5].mesh).toBe("bumper")
    local keep = car(false)
    expect(plates.apply(keep, set)).toBeNil()
    expect(keep.flexbodies[2] ~= nil).toBe(true)
  end)

  it("reads the plate text", function()
    expect(plates.text({ text = "QUIET" })).toBe("QUIET")
    expect(plates.text({ text = "" })).toBeNil()
    expect(plates.text(nil)).toBeNil()
  end)

  it("lists the plate meshes for the flip plate and keeps them on the car", function()
    local set = { car_licenseplate_F = true, car_licenseplate_R = true }
    local v = { pogPlates = { flip = true }, flexbodies = {
      [1] = { mesh = "body", partOrigin = "car_body" },
      [2] = { mesh = "plate_r", partOrigin = "car_licenseplate_R" },
      [3] = { mesh = "plate_f", partOrigin = "car_licenseplate_F" },
      [5] = { mesh = "plate_f", partOrigin = "car_licenseplate_F" } } }
    expect(plates.flipMeshes(v, set)).toEqual({ "plate_f", "plate_r" })
    expect(v.pogPlates.meshes).toEqual({ "plate_f", "plate_r" })
    expect(v.flexbodies[2].mesh).toBe("plate_r")
    expect(plates.flipMeshes({ pogPlates = { hide = true }, flexbodies = {} }, set)).toBeNil()
  end)
end)
