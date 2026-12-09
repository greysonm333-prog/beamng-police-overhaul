-- Beadlock drag wheels (tools/beadlock_wheels.lua -> mod/vehicles/common/pog/pog_wheels.jbeam).

local wheels = dofile("tools/beadlock_wheels.lua")

local function readFile(path)
  local f = assert(io.open(path, "r"))
  local text = f:read("*a")
  f:close()
  return text
end

local function flexRows(part, mesh)
  local out = {}
  for i = 2, #part.flexbodies do
    local row = part.flexbodies[i]
    if row[1] == mesh then out[#out + 1] = row end
  end
  return out
end

local function sideOf(row)
  return row[2][1]:sub(-1) -- "wheel_RR" -> "R", "wheel_RL" -> "L"
end

describe("beadlock wheels: jbeam file", function()
  it("is up to date with the data (run luajit tools/make_pog_parts.lua)", function()
    expect(readFile(wheels.OUT) == wheels.jbeamText()).toBe(true)
  end)

  it("has one part per Dragger rear size, all free and named for the wheel list", function()
    local text = wheels.jbeamText()
    expect(#wheels.WHEELS).toBe(3)
    for _, w in ipairs(wheels.WHEELS) do
      expect(text:find('"' .. wheels.partName(w) .. '"', 1, true) ~= nil).toBe(true)
      local part = wheels.part(w)
      expect(part.slotType).toBe("wheel_R_5")
      expect(part.information.value).toBe(0)
      expect(part.information.name:find("Beadlock", 1, true) ~= nil).toBe(true)
    end
  end)

  it("keeps the vanilla tyre slot and drag tyre of each size", function()
    local want = {
      ["15x10"] = { "tire_R_15x10", "tire_R_28_10_15_drag" },
      ["15x12"] = { "tire_R_15x12_alt", "tire_R_29_12_15_drag" },
      ["15x14"] = { "tire_R_15x14", "tire_R_31_14_15_drag" },
    }
    for _, w in ipairs(wheels.WHEELS) do
      local slot = wheels.part(w).slots[2]
      expect(slot[1]).toBe(want[w.size][1])
      expect(slot[2]).toBe(want[w.size][2])
    end
  end)
end)

describe("beadlock wheels: ring placement", function()
  it("puts the ring's back face on the outer rim lip of the scaled vanilla mesh", function()
    for _, w in ipairs(wheels.WHEELS) do
      local lip = wheels.LIP_X[w.mesh]
      expect(lip ~= nil).toBe(true)
      expect(wheels.ringX(w)).toBeNear(w.posX + lip * w.scale[1], 0.0001)
    end
  end)

  it("mirrors the ring like the wheel: right side negative x and turned 180 degrees", function()
    for _, w in ipairs(wheels.WHEELS) do
      local part = wheels.part(w)
      local rims, rings = flexRows(part, w.mesh), flexRows(part, wheels.RING_MESH)
      expect(#rims).toBe(2)
      expect(#rings).toBe(2)
      for i = 1, 2 do
        local rim, ring = rims[i], rings[i]
        expect(sideOf(ring)).toBe(sideOf(rim))
        expect(ring[2][2]).toBe(rim[2][2]) -- same hub group, so the ring turns and bends with the wheel
        expect(ring[4].rot.z).toBe(rim[4].rot.z)
        expect(ring[4].pos.x * rim[4].pos.x > 0).toBe(true)
        expect(math.abs(ring[4].pos.x)).toBeNear(wheels.ringX(w), 1e-9)
        expect(ring[4].scale.y).toBe(rim[4].scale.y)
        expect(ring[4].scale.x).toBe(1) -- ring thickness is not stretched with the rim width
      end
      expect(sideOf(rims[1])).toBe("R")
      expect(rims[1][4].pos.x < 0 and rims[1][4].rot.z == 180).toBe(true)
    end
  end)
end)

describe("beadlock wheels: physics copied from vanilla", function()
  local function row(rows, id)
    for _, r in ipairs(rows) do
      if r[1] == id then return r end
    end
  end

  local function prop(rows, key)
    for _, r in ipairs(rows) do
      if type(r) == "table" and r[key] ~= nil and #r == 0 then return r[key] end
    end
  end

  it("uses the vanilla hub node positions with link keys on the beam rows", function()
    for _, w in ipairs(wheels.WHEELS) do
      local part = wheels.part(w)
      expect(row(part.nodes, "rw1r")[2]).toBe(-w.hubInnerX)
      expect(row(part.nodes, "rw1ll")[2]).toBe(w.hubOuterX)
      expect(part.beams[1][1]).toBe("id1:")
      expect(part.beams[1][2]).toBe("id2:")
      expect(part.pressureWheels[1][4]).toBe("node1:")
    end
  end)

  it("adds only the ring's weight to the hub nodes", function()
    for _, w in ipairs(wheels.WHEELS) do
      expect(prop(wheels.part(w).nodes, "nodeWeight")).toBeNear(w.nodeWeight + wheels.BEADLOCK_KG, 1e-9)
    end
  end)

  it("keeps vanilla's hub settings per size", function()
    local w = wheels.WHEELS[3]
    local pw = wheels.part(w).pressureWheels
    expect(w.size).toBe("15x14")
    expect(prop(pw, "hubWidth")).toBe(0.375)
    expect(prop(pw, "numRays")).toBe(20)
    expect(prop(pw, "hubRadius")).toBe(0.205)
  end)
end)

describe("beadlock wheels: mesh and materials", function()
  it("ships the ring mesh and its materials", function()
    local dae = readFile("mod/vehicles/common/pog/pog_items.dae")
    local mats = readFile("mod/vehicles/common/pog/main.materials.json")
    expect(dae:find('name="' .. wheels.RING_MESH .. '"', 1, true) ~= nil).toBe(true)
    expect(mats:find('"pog_billet"', 1, true) ~= nil).toBe(true)
    expect(mats:find('"pog_bolt"', 1, true) ~= nil).toBe(true)
  end)
end)
