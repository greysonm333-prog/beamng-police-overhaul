local load = require("modfile")
local D = require("pog_lib/ballistics_data")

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
  end)
end)

describe("parts kit: catalogue and loadout", function()
  local items = kit.items(D)

  it("offers the in-game gun menu first, then every gun of the player pool", function()
    local gun = items[1]
    expect(gun.key).toBe("gun")
    expect(gun.slot).toBe("pog_gun")
    expect(gun.choices[1].id).toBe("default")
    expect(#gun.choices).toBe(#D.POOLS.player + 1)
    for i, id in ipairs(D.POOLS.player) do
      expect(gun.choices[i + 1].id).toBe(id)
      expect(gun.choices[i + 1].label).toBe(D.WEAPONS[id].label)
    end
  end)

  it("maps part names to choices both ways", function()
    expect(kit.partName("gun", "ak")).toBe("pog_gun_ak")
    expect(kit.choiceOf("gun", "pog_gun_ak")).toBe("ak")
    expect(kit.choiceOf("gun", "pog_gun_")).toBeNil()
    expect(kit.choiceOf("gun", "pickup_engine_v8")).toBeNil()
    expect(kit.choiceOf("gun", nil)).toBeNil()
  end)

  it("reads the picked gun only while the kit is fitted and the part is known", function()
    expect(kit.loadout(items, { pog = "pog_kit", pog_gun = "pog_gun_ak" })).toEqual({ kit = true, gun = "ak" })
    expect(kit.loadout(items, { pog = "pog_kit", pog_gun = "pog_gun_default" })).toEqual({ kit = true })
    expect(kit.loadout(items, { pog = "pog_kit", pog_gun = "pog_gun_rocket" })).toEqual({ kit = true })
    expect(kit.loadout(items, { pog = "", pog_gun = "pog_gun_ak" })).toEqual({ kit = false })
    expect(kit.loadout(items, nil)).toEqual({ kit = false })
  end)

  it("flattens a parts tree by slot id", function()
    local tree = { children = { pog = { id = "pog", chosenPartName = "pog_kit", children = {
      pog_gun = { id = "pog_gun", chosenPartName = "pog_gun_smg" } } },
      pickup_engine = { id = "pickup_engine", chosenPartName = "pickup_engine_v8" } } }
    expect(kit.flattenTree(tree)).toEqual({ pog = "pog_kit", pog_gun = "pog_gun_smg",
      pickup_engine = "pickup_engine_v8" })
  end)

  it("changes the signature only when a choice changes", function()
    local a = kit.signature({ kit = true, gun = "ak" }, items)
    expect(kit.signature({ kit = true, gun = "ak" }, items)).toBe(a)
    expect(kit.signature({ kit = true, gun = "smg" }, items) ~= a).toBe(true)
    expect(kit.signature({ kit = false }, items) ~= a).toBe(true)
  end)
end)

describe("parts kit: jbeam file", function()
  local items = kit.items(D)

  it("is up to date with the catalogue (run luajit tools/make_pog_parts.lua)", function()
    local f = assert(io.open("mod/vehicles/common/pog/pog_kit.jbeam", "r"))
    local text = f:read("*a")
    f:close()
    expect(text == kit.jbeamText(items)).toBe(true)
  end)

  it("declares the kit, its gun slot and one part per choice", function()
    local text = kit.jbeamText(items)
    expect(text).toContain('"pog_kit": {')
    expect(text).toContain('"slotType": "pog_kit"')
    expect(text).toContain('["pog_gun", ["pog_gun"], [], "pog_gun_default", "Gun"]')
    for _, c in ipairs(items[1].choices) do
      expect(text).toContain('"pog_gun_' .. c.id .. '": {')
    end
    local _, slotTypes = text:gsub('"slotType": "pog_gun"', "")
    expect(slotTypes).toBe(#items[1].choices)
  end)

  it("escapes quotes in labels", function()
    local text = kit.jbeamText({ { key = "x", slot = "pog_x", label = 'A "B"', default = "a",
      choices = { { id = "a", label = 'say "hi"' } } } })
    expect(text).toContain('"name": "say \\"hi\\""')
  end)
end)
