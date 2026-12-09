local load = require("modfile")

local kit = load("lua/ge/extensions/pog/parts/kit.lua")

local function mainPart()
  return { slotType = "main", slots2 = { { name = "pickup_engine", allowTypes = { "pickup_engine" },
    denyTypes = {}, default = "pickup_engine_v8", description = "Engine" } } }
end

describe("parts kit: slot on the main part", function()
  it("appends the POG slot with only the five slots2 columns", function()
    local part = mainPart()
    expect(kit.addSlot(part)).toBe(true)
    expect(#part.slots2).toBe(2)
    local slot = part.slots2[2]
    expect(slot.name).toBe("pog")
    expect(slot.allowTypes).toEqual({ "pog_kit" })
    expect(slot.denyTypes).toEqual({})
    expect(slot.default).toBe("pog_kit")
    expect(slot.description).toBe("POG")
    local keys = 0
    for _ in pairs(slot) do keys = keys + 1 end
    expect(keys).toBe(5) -- anything else would be inherited by the child parts as slot options
  end)

  it("does not add the slot twice", function()
    local part = mainPart()
    kit.addSlot(part)
    expect(kit.addSlot(part)).toBe(false)
    expect(#part.slots2).toBe(2)
  end)

  it("leaves non-main parts alone and accepts slotType lists", function()
    local engine = { slotType = "pickup_engine", slots2 = {} }
    expect(kit.addSlot(engine)).toBe(false)
    expect(#engine.slots2).toBe(0)
    local multi = { slotType = { "main", "other" } }
    expect(kit.addSlot(multi)).toBe(true)
    expect(multi.slots2[1].name).toBe("pog") -- a main part without slots gets a slots2 list
    expect(kit.addSlot(nil)).toBe(false)
  end)

  it("adds the slot label to a copy of the available parts, never the cached entry", function()
    local cachedMain = { description = "Pickup", slotInfoUi = { pickup_engine = { name = "pickup_engine" } } }
    local available = { pickup = cachedMain, pickup_engine_v8 = { description = "V8" } }
    local out = kit.addSlotInfo(available, "pickup")
    expect(out.pickup.slotInfoUi.pog.description).toBe("POG")
    expect(out.pickup.slotInfoUi.pickup_engine.name).toBe("pickup_engine")
    expect(out.pickup_engine_v8).toBe(available.pickup_engine_v8)
    expect(cachedMain.slotInfoUi.pog).toBeNil()
    expect(available.pickup).toBe(cachedMain)
    expect(kit.addSlotInfo(available, "missing")).toBe(available)
    local both = kit.addSlotInfo({ a = { slotInfoUi = {} }, b = { slotInfoUi = {} }, c = {} }, { "a", "b" })
    expect(both.a.slotInfoUi.pog ~= nil).toBe(true)
    expect(both.b.slotInfoUi.pog ~= nil).toBe(true)
    expect(both.c.slotInfoUi).toBeNil()
  end)
end)

-- A stand-in catalogue (the real one stays empty until the first item is modeled).
local TEST_ITEMS = {
  { key = "plate", slot = "pog_plate", label = "Plate", default = "stock",
    choices = { { id = "stock", label = "Stock plate" }, { id = "none", label = "No plate" },
      { id = "quiet", label = "QUIET plate" } } },
  { key = "tint", slot = "pog_tint", label = "Window tint", default = "off",
    choices = { { id = "off", label = "No tint" }, { id = "limo", label = "Limo" } } },
}

describe("parts kit: catalogue and loadout", function()
  local items = TEST_ITEMS

  it("keeps the gun out of the parts menu (a part swap respawns the car)", function()
    for _, item in ipairs(kit.items()) do
      expect(item.key ~= "gun").toBe(true)
    end
  end)

  it("maps part names to choices both ways", function()
    expect(kit.partName("plate", "quiet")).toBe("pog_plate_quiet")
    expect(kit.choiceOf("plate", "pog_plate_quiet")).toBe("quiet")
    expect(kit.choiceOf("plate", "pog_plate_")).toBeNil()
    expect(kit.choiceOf("plate", "pickup_engine_v8")).toBeNil()
    expect(kit.choiceOf("plate", nil)).toBeNil()
  end)

  it("reads picks only while the kit is fitted and the part is known", function()
    expect(kit.loadout(items, { pog = "pog_kit", pog_plate = "pog_plate_none", pog_tint = "pog_tint_limo" }))
      .toEqual({ kit = true, plate = "none", tint = "limo" })
    expect(kit.loadout(items, { pog = "pog_kit", pog_plate = "pog_plate_stock" })).toEqual({ kit = true })
    expect(kit.loadout(items, { pog = "pog_kit", pog_plate = "pog_plate_gold" })).toEqual({ kit = true })
    expect(kit.loadout(items, { pog = "", pog_plate = "pog_plate_none" })).toEqual({ kit = false })
    expect(kit.loadout(items, nil)).toEqual({ kit = false })
  end)

  it("flattens a parts tree by slot id", function()
    local tree = { children = { pog = { id = "pog", chosenPartName = "pog_kit", children = {
      pog_plate = { id = "pog_plate", chosenPartName = "pog_plate_none" } } },
      pickup_engine = { id = "pickup_engine", chosenPartName = "pickup_engine_v8" } } }
    expect(kit.flattenTree(tree)).toEqual({ pog = "pog_kit", pog_plate = "pog_plate_none",
      pickup_engine = "pickup_engine_v8" })
  end)

  it("changes the signature only when a choice changes", function()
    local a = kit.signature({ kit = true, plate = "none" }, items)
    expect(kit.signature({ kit = true, plate = "none" }, items)).toBe(a)
    expect(kit.signature({ kit = true, plate = "quiet" }, items) ~= a).toBe(true)
    expect(kit.signature({ kit = false }, items) ~= a).toBe(true)
  end)
end)

describe("parts kit: jbeam file", function()
  it("is up to date with the catalogue (run luajit tools/make_pog_parts.lua)", function()
    local f = assert(io.open("mod/vehicles/common/pog/pog_kit.jbeam", "r"))
    local text = f:read("*a")
    f:close()
    expect(text == kit.jbeamText(kit.items())).toBe(true)
  end)

  it("declares the kit, one slot per item and one part per choice", function()
    local text = kit.jbeamText(TEST_ITEMS)
    expect(text).toContain('"pog_kit": {')
    expect(text).toContain('"slotType": "pog_kit"')
    expect(text).toContain('["pog_plate", ["pog_plate"], [], "pog_plate_stock", "Plate"]')
    expect(text).toContain('["pog_tint", ["pog_tint"], [], "pog_tint_off", "Window tint"]')
    for _, item in ipairs(TEST_ITEMS) do
      for _, c in ipairs(item.choices) do
        expect(text).toContain('"pog_' .. item.key .. '_' .. c.id .. '": {')
      end
    end
    local _, plates = text:gsub('"slotType": "pog_plate"', "")
    expect(plates).toBe(3)
  end)

  it("ships a gap camera whose meshes, mount and sliders line up", function()
    local mountMod = load("lua/ge/extensions/pog/parts/mount.lua")
    local gap
    for _, item in ipairs(kit.items()) do
      if item.key == "gapcam" then gap = item end
    end
    expect(gap ~= nil).toBe(true)
    expect(gap.default).toBe("none")
    local pole = gap.choices[2].jbeam
    expect(pole.pogMounts.gapcam.kind).toBe("gapcam")
    local declared = {}
    for i, row in ipairs(pole.variables) do
      if i > 1 then declared[row[1]] = true end
    end
    for _, v in pairs(pole.pogMounts.gapcam) do
      if type(v) == "string" and v:sub(1, 1) == "$" then expect(declared[v]).toBe(true) end
    end
    local f = assert(io.open("mod/vehicles/common/pog/pog_items.dae", "r"))
    local dae = f:read("*a")
    f:close()
    for i, row in ipairs(pole.flexbodies) do
      if i > 1 then
        local known = false
        for _, mesh in pairs(mountMod.GAPCAM.meshes) do known = known or mesh == row[1] end
        expect(known).toBe(true)
        expect(dae).toContain('<node id="' .. row[1] .. '"')
      end
    end
  end)

  it("ships front and front+rear dash cams with the view entry, mounts and sliders", function()
    local mountMod = load("lua/ge/extensions/pog/parts/mount.lua")
    local dash
    for _, item in ipairs(kit.items()) do
      if item.key == "dashcam" then dash = item end
    end
    expect(dash ~= nil).toBe(true)
    expect(dash.default).toBe("none")
    local front, both = dash.choices[2].jbeam, dash.choices[3].jbeam
    expect(front.cameras.pog_dashcam.pogDashcam).toBe(true)
    expect(front.cameras.pog_dashcam.rear).toBe(false)
    expect(both.cameras.pog_dashcam.rear).toBe(true)
    expect(front.pogMounts.dashcamRear).toBeNil()
    expect(both.pogMounts.dashcamRear.kind).toBe("dashcamRear")
    for _, jb in ipairs({ front, both }) do
      local declared = {}
      for i, row in ipairs(jb.variables) do
        if i > 1 then declared[row[1]] = true end
      end
      for _, spec in pairs(jb.pogMounts) do
        expect(mountMod.KINDS[spec.kind] ~= nil).toBe(true)
        for _, v in pairs(spec) do
          if type(v) == "string" and v:sub(1, 1) == "$" then expect(declared[v]).toBe(true) end
        end
      end
    end
    local f = assert(io.open("mod/vehicles/common/pog/pog_items.dae", "r"))
    local dae = f:read("*a")
    f:close()
    for i, row in ipairs(both.flexbodies) do
      if i > 1 then expect(dae).toContain('<node id="' .. row[1] .. '"') end
    end
    expect(kit.loadout(kit.items(), { pog = "pog_kit", pog_dashcam = "pog_dashcam_both" }).dashcam).toBe("both")
  end)

  it("ships a drag pack and plates whose sections line up", function()
    local mountMod = load("lua/ge/extensions/pog/parts/mount.lua")
    local byKey = {}
    for _, item in ipairs(kit.items()) do byKey[item.key] = item end
    local chute = byKey.dragpack.choices[2].jbeam
    expect(mountMod.KINDS[chute.pogMounts.dragpack.kind] ~= nil).toBe(true)
    local f = assert(io.open("mod/vehicles/common/pog/pog_items.dae", "r"))
    local dae = f:read("*a")
    f:close()
    for i, row in ipairs(chute.flexbodies) do
      if i > 1 then expect(dae).toContain('<node id="' .. row[1] .. '"') end
    end
    expect(byKey.plate.default).toBe("stock")
    expect(byKey.plate.choices[2].jbeam.pogPlates.hide).toBe(true)
    expect(byKey.plate.choices[3].jbeam.pogPlates.text).toBe("QUIET")
  end)

  it("ships the small items with a mount kind, a mesh in the model file and two sliders", function()
    local mountMod = load("lua/ge/extensions/pog/parts/mount.lua")
    local f = assert(io.open("mod/vehicles/common/pog/pog_items.dae", "r"))
    local dae = f:read("*a")
    f:close()
    local byKey = {}
    for _, item in ipairs(kit.items()) do byKey[item.key] = item end
    for _, key in ipairs({ "detector", "jammer", "scanner", "dragy" }) do
      local item = byKey[key]
      expect(item ~= nil).toBe(true, key)
      expect(item.default).toBe("none")
      local jb = item.choices[2].jbeam
      local kind, m = next(jb.pogMounts)
      expect(m.kind).toBe(kind)
      expect(mountMod.KINDS[kind] ~= nil).toBe(true, kind)
      expect(dae).toContain('<node id="' .. jb.flexbodies[2][1] .. '"')
      expect(#jb.variables).toBe(3)
    end
    expect(kit.loadout(kit.items(), { pog = "pog_kit", pog_detector = "pog_detector_radar" }).detector).toBe("radar")
  end)

  it("encodes jbeam values as strict JSON", function()
    expect(kit.encode({ 1, 2.5, "a" })).toBe('[1, 2.5, "a"]')
    expect(kit.encode({ b = true, a = {} })).toBe('{"a": [], "b": true}')
    expect(kit.encode(0.05)).toBe("0.05")
    expect(kit.encode(-0.04)).toBe("-0.04")
  end)

  it("escapes quotes in labels", function()
    local text = kit.jbeamText({ { key = "x", slot = "pog_x", label = 'A "B"', default = "a",
      choices = { { id = "a", label = 'say "hi"' } } } })
    expect(text).toContain('"name": "say \\"hi\\""')
  end)
end)
