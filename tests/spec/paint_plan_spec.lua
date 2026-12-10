local P = require("modfile")("lua/ge/extensions/pog/spike/paint/plan.lua")

describe("paint spike plan", function()
  describe("cameraCheck", function()
    local vehPos, vehDir, vehUp = { x = 0, y = 0, z = 0.5 }, { x = 1, y = 0, z = 0 }, { x = 0, y = 0, z = 1 }

    it("accepts a camera beside the car looking at its side", function()
      local ok, info = P.cameraCheck({ x = 0, y = -3, z = 1 }, { x = 0, y = 1, z = -0.1 }, vehPos, vehDir, vehUp)
      expect(ok).toBe(true)
      expect(info.distanceM).toBeNear(3.04, 0.01)
      expect(info.offSideDeg < 10).toBeTruthy()
    end)

    it("names the side the camera looks at", function()
      -- vehDir x vehUp = (0, -1, 0) is the car's right: a camera looking along +y stands on the right.
      local _, a = P.cameraCheck({ x = 0, y = -3, z = 1 }, { x = 0, y = 1, z = 0 }, vehPos, vehDir, vehUp)
      local _, b = P.cameraCheck({ x = 0, y = 3, z = 1 }, { x = 0, y = -1, z = 0 }, vehPos, vehDir, vehUp)
      expect(a.side).toBe("right")
      expect(b.side).toBe("left")
    end)

    it("refuses a camera behind the car", function()
      local ok, info = P.cameraCheck({ x = -4, y = 0, z = 1 }, { x = 1, y = 0, z = 0 }, vehPos, vehDir, vehUp)
      expect(ok).toBe(false)
      expect(info.reason).toContain("square-on")
    end)

    it("refuses a camera too close or too far", function()
      local near = P.cameraCheck({ x = 0, y = -0.5, z = 0.5 }, { x = 0, y = 1, z = 0 }, vehPos, vehDir, vehUp)
      local far, info = P.cameraCheck({ x = 0, y = -20, z = 0.5 }, { x = 0, y = 1, z = 0 }, vehPos, vehDir, vehUp)
      expect(near).toBe(false)
      expect(far).toBe(false)
      expect(info.reason).toContain("from the car")
    end)
  end)

  describe("cameraAxes", function()
    it("finds forward, up and right in a Y-forward matrix", function()
      local axes = { { x = 1, y = 0, z = 0 }, { x = 0, y = 1, z = 0 }, { x = 0, y = 0, z = 1 } }
      local pick = P.cameraAxes(axes, { x = 0, y = 1, z = 0 })
      expect(pick.forward).toBe(2)
      expect(pick.up).toBe(3)
      expect(pick.right).toBe(1)
      expect(pick.upSign).toBe(1)
    end)

    it("copes with a Z-forward matrix whose up axis points down", function()
      local axes = { { x = 0, y = 1, z = 0 }, { x = 0, y = 0, z = -1 }, { x = 1, y = 0, z = 0 } }
      local pick = P.cameraAxes(axes, { x = 1, y = 0, z = 0 })
      expect(pick.forward).toBe(3)
      expect(pick.up).toBe(2)
      expect(pick.upSign).toBe(-1)
      expect(pick.right).toBe(1)
    end)

    it("returns nil when no axis is the view direction", function()
      local axes = { { x = 1, y = 0, z = 0 }, { x = 0, y = 1, z = 0 }, { x = 0, y = 0, z = 1 } }
      expect(P.cameraAxes(axes, { x = 0.6, y = 0.6, z = 0.5 })).toBeNil()
    end)
  end)

  describe("stamp layouts", function()
    it("spaces the size row evenly around the centre", function()
      local row = P.scaleRow({ 0.01, 0.02, 0.04, 0.08 }, 0.3, -0.15)
      expect(#row).toBe(4)
      expect(row[1].x).toBeNear(-0.45, 1e-9)
      expect(row[4].x).toBeNear(0.45, 1e-9)
      expect(row[3].scale).toBe(0.04)
      expect(row[2].z).toBe(-0.15)
    end)

    it("keeps a cluster inside its box and repeats for the same seed", function()
      local a = P.cluster(200, 1, -0.1, 0.3, 0.2, 7, 3)
      local b = P.cluster(200, 1, -0.1, 0.3, 0.2, 7, 3)
      expect(#a).toBe(200)
      local seen = {}
      for i, s in ipairs(a) do
        expect(math.abs(s.x - 1) <= 0.3).toBeTruthy()
        expect(math.abs(s.z + 0.1) <= 0.2).toBeTruthy()
        expect(s.variant >= 1 and s.variant <= 3).toBeTruthy()
        expect(s.x).toBe(b[i].x)
        seen[s.variant] = true
      end
      expect(seen[1] and seen[2] and seen[3]).toBeTruthy()
    end)

    it("gives different clusters for different seeds", function()
      local a, b = P.cluster(5, 0, 0, 1, 1, 1, 1), P.cluster(5, 0, 0, 1, 1, 2, 1)
      expect(a[1].x ~= b[1].x).toBeTruthy()
    end)
  end)

  describe("pickMaterials", function()
    local names = { [0] = "roamer_glass", [1] = "roamer", [2] = "roamer_lights", [3] = "pickup_main" }

    it("prefers the materials the paint part lists", function()
      local pick = P.pickMaterials(names, "roamer", { "roamer_lights", "roamer" })
      expect(pick.how).toBe("part")
      expect(pick.indices).toEqual({ 1, 2 })
    end)

    it("falls back to the material named like the model", function()
      local pick = P.pickMaterials(names, "roamer", nil)
      expect(pick.how).toBe("model")
      expect(pick.indices).toEqual({ 1 })
    end)

    it("then to a material ending in main, then body", function()
      expect(P.pickMaterials(names, "etk800", nil)).toEqual({ indices = { 3 }, how = "main" })
      expect(P.pickMaterials({ [4] = "car_body", [5] = "x" }, "car", {})).toEqual({ indices = { 4 }, how = "body" })
    end)

    it("reports none when nothing fits", function()
      expect(P.pickMaterials({ "a", "b" }, "car", nil)).toEqual({ indices = {}, how = "none" })
      expect(P.pickMaterials(nil, "car", nil).how).toBe("none")
    end)
  end)

  describe("small helpers", function()
    it("reads the skin name out of a paint part", function()
      expect(P.skinOfPart("roamer_skin_sheriff", "roamer")).toBe("sheriff")
      expect(P.skinOfPart("roamer_skin_dynamicTextures", "roamer")).toBe("dynamicTextures")
      expect(P.skinOfPart("pickup_skin_camo", "roamer")).toBeNil()
      expect(P.skinOfPart("", "roamer")).toBeNil()
      expect(P.skinOfPart(nil, "roamer")).toBeNil()
    end)

    it("computes mean, p95 and max", function()
      local values = {}
      for i = 1, 100 do values[i] = i end
      local s = P.stats(values)
      expect(s.count).toBe(100)
      expect(s.mean).toBeNear(50.5, 1e-9)
      expect(s.p95).toBe(95)
      expect(s.max).toBe(100)
      expect(P.stats({}).count).toBe(0)
    end)

    it("makes distinct layer ids", function()
      expect(P.uid("d", 1)).toBe("pogd00001")
      expect(P.uid("d", 2) ~= P.uid("d", 1)).toBeTruthy()
    end)

    it("spells out bake status bits", function()
      expect(P.bakeStatusText(0)).toBe("ok")
      expect(P.bakeStatusText(16)).toBe("texture file missing")
      expect(P.bakeStatusText(18)).toBe("error, texture file missing")
      expect(P.bakeStatusText(nil)).toBe("nil")
    end)
  end)

  it("reads the bake status the way the game answers it: a table with a code", function()
    -- in-game run 2026-12-10: bakeLayers returned status = { code = 0 } (vanilla's layerBakingStatusCode
    -- values sit in .code); comparing the table with 0 marked every good bake as failed
    expect(P.bakeCode({ code = 0 })).toBe(0)
    expect(P.bakeCode({ code = 17 })).toBe(17)
    expect(P.bakeCode(16)).toBe(16)
    expect(P.bakeCode(nil)).toBeNil()
    expect(P.bakeCode({})).toBeNil()
    expect(P.bakeStatusText({ code = 0 })).toBe("ok")
    expect(P.bakeStatusText({ code = 17 })).toBe("warning, texture file missing")
  end)
end)
