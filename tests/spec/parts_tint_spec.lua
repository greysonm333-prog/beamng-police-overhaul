-- pog_parts_tint: which flexbody rows get tinted glass, and how. Rows copied from vanilla 0.40.6
-- jbeam (pickup, barstow, roamer), as tableSchema.process leaves them (modifiers merged into rows).
local load = require("modfile")

local tint = load("lua/ge/extensions/pog/parts/tint.lua")

local function row(group, base, mesh)
  return { mesh = mesh or "m", deformGroup = group, deformMaterialBase = base, deformMaterialDamaged = base .. "_dmg" }
end

local function car(level)
  return { pogTint = level and { level = level } or nil, flexbodies = {
    [1] = { mesh = "pickup_body" },
    [2] = row("doorglass_FL_break", "pickup_glass", "pickup_door_FL_glass"),
    [3] = row("doorglass_FL_break", "pickup_glass_int", "pickup_door_FL_glass_int"),
    [4] = row("backlight_break", "pickup_glass", "pickup_backlight"),
    [5] = row("windshield_break", "pickup_glass", "pickup_windshield"),
    [6] = row("windshield_break", "glass_invisible", "pickup_windshield_dmg"),
    [7] = row("headlightglass_L_break", "pickup_glass", "pickup_headlight_L"),
    [8] = row("foglightglass_L_break", "pickup_glass", "pickup_foglight_L"),
    [9] = row("taillight_L_break", "pickup_lightglass", "pickup_taillight_L"),
    [10] = row("quarterglass_R_break", "barstow_glass", "barstow_quarterglass_R"),
    [12] = row("sideglass_L_break", "roamer_glass", "roamer_sideglass_L"),
    [13] = { mesh = "roamer_wipers", deformGroup = "", deformMaterialBase = "glass_invisible" },
  } }
end

describe("parts tint", function()
  it("tints the outer glass of every window, not lights, inner glass or the windshield", function()
    local v = car("dark")
    local r = tint.apply(v)
    expect(r.tinted).toBe(4)
    expect(r.level).toBe("dark")
    expect(v.flexbodies[2].materialOverride).toEqual({ { "pickup_glass", "pog_tint_dark" } })
    expect(v.flexbodies[4].materialOverride).toEqual({ { "pickup_glass", "pog_tint_dark" } })
    expect(v.flexbodies[10].materialOverride).toEqual({ { "barstow_glass", "pog_tint_dark" } })
    expect(v.flexbodies[12].materialOverride).toEqual({ { "roamer_glass", "pog_tint_dark" } })
    for _, i in ipairs({ 1, 3, 5, 6, 7, 8, 9, 13 }) do
      expect(v.flexbodies[i].materialOverride).toBeNil()
    end
    expect(v.flexbodies[2].deformMaterialBase).toBe("pickup_glass") -- override method leaves it
  end)

  it("tints the windshield only when asked", function()
    local v = car("limo")
    expect(tint.apply(v, { windshield = true }).tinted).toBe(5)
    expect(v.flexbodies[5].materialOverride[1][2]).toBe("pog_tint_limo")
    expect(v.flexbodies[6].materialOverride).toBeNil()
  end)

  it("can set the base material instead, or both", function()
    local v = car("light")
    tint.apply(v, { method = "base" })
    expect(v.flexbodies[2].deformMaterialBase).toBe("pog_tint_light")
    expect(v.flexbodies[2].materialOverride).toBeNil()
    expect(v.flexbodies[2].deformMaterialDamaged).toBe("pickup_glass_dmg")
    local w = car("light")
    tint.apply(w, { method = "both" })
    expect(w.flexbodies[2].deformMaterialBase).toBe("pog_tint_light")
    expect(w.flexbodies[2].materialOverride).toEqual({ { "pickup_glass", "pog_tint_light" } })
  end)

  it("keeps a row's own material overrides and leaves cars without tint alone", function()
    local v = car("dark")
    v.flexbodies[2].materialOverride = { { "a", "b" } }
    tint.apply(v)
    expect(#v.flexbodies[2].materialOverride).toBe(2)
    expect(tint.apply(car(nil))).toBeNil()
    expect(tint.apply(car("rainbow"))).toBeNil()
    expect(tint.apply(nil)).toBeNil()
  end)

  it("ships the three tinted materials and their textures", function()
    local f = assert(io.open("mod/vehicles/common/pog/main.materials.json", "r"))
    local text = f:read("*a")
    f:close()
    for level, name in pairs(tint.LEVELS) do
      expect(text).toContain('"' .. name .. '"')
      local tex = assert(io.open("mod/vehicles/common/pog/pog_tint_" .. level .. "_o.data.png", "rb"))
      expect(tex:read(4)).toBe("\137PNG")
      tex:close()
    end
  end)
end)
