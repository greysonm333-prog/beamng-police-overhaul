-- pog_lib/plate_design: street plate designs and the smoked plate cover.

local PD = require("pog_lib/plate_design")

local function readFile(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return text
end

local function walk(node, fn)
  fn(node)
  for _, child in ipairs(node.children or {}) do walk(child, fn) end
end

describe("plate design: street designs", function()
  it("has the files in the mod up to date (run luajit tools/make_pog_parts.lua)", function()
    for _, id in ipairs(PD.DESIGN_ORDER) do
      expect(readFile("mod/" .. PD.path(id)) == PD.fileText(id)).toBe(true)
    end
  end)

  it("builds version 3 plate designs for the US and the wide EU plate", function()
    for _, id in ipairs(PD.DESIGN_ORDER) do
      local d = PD.design(id)
      expect(d.version).toBe(3)
      expect(d.type).toBe("licenseplate")
      expect(d.format["30-15"].size).toEqual({ 512, 256 })
      expect(d.format["52-11"].size).toEqual({ 1024, 196 })
      expect(d.vars.plate.maxLength).toBe(PD.MAX_TEXT)
    end
  end)

  it("puts the plate text in every format through the {plate} variable", function()
    for _, id in ipairs(PD.DESIGN_ORDER) do
      for _, fmt in pairs(PD.design(id).format) do
        local found = 0
        walk(fmt.root, function(n)
          if n.text == "{plate}" then found = found + 1 end
        end)
        expect(found).toBe(1)
      end
    end
  end)

  it("keeps every node on the plate except the star cut off at the edge", function()
    for _, id in ipairs(PD.DESIGN_ORDER) do
      for _, fmt in pairs(PD.design(id).format) do
        walk(fmt.root, function(n)
          local s = n.style or {}
          if type(s.left) == "number" and n.name ~= "star" then
            expect(s.left >= 0 and s.left + s.width <= fmt.size[1]).toBe(true)
            expect(s.top >= 0 and s.top + s.height <= fmt.size[2]).toBe(true)
          end
        end)
      end
    end
  end)

  it("ships every image a design uses", function()
    local seen = 0
    for _, id in ipairs(PD.DESIGN_ORDER) do
      for _, fmt in pairs(PD.design(id).format) do
        walk(fmt.root, function(n)
          if n.type == "image" then
            local png = readFile("mod/" .. n.src)
            expect(png ~= nil and png:sub(2, 4) == "PNG").toBe(true)
            seen = seen + 1
          end
        end)
      end
    end
    expect(seen).toBe(9) -- star + outline on the US plate, star on the EU plate, three designs
  end)

  it("frames the black field in the design's accent colour like the reference plate", function()
    local d = PD.design("legacy").format["30-15"]
    expect(d.background).toBe(PD.DESIGNS.legacy.accent)
    expect(d.root.children[1].name).toBe("field")
    expect(d.root.children[1].color).toBe(PD.DESIGNS.legacy.field)
  end)

  it("returns nil for unknown designs", function()
    expect(PD.design("nope")).toBeNil()
    expect(PD.path("nope")).toBeNil()
  end)
end)

describe("plate design: cover", function()
  local function base()
    return { name = "Level", format = {
      ["30-15"] = { size = { 512, 256 }, root = { name = "root", children = { { name = "plate" } } } },
      ["52-11"] = { root = { name = "root" } },
    } }
  end

  it("adds a glossy smoked box over the whole plate in every format", function()
    local d = base()
    local out = PD.cover(d, "smoked")
    local us, eu = out.format["30-15"].root.children, out.format["52-11"].root.children
    expect(#us).toBe(2)
    expect(#eu).toBe(1)
    local box = us[2]
    expect(box.type).toBe("box")
    expect(box.color).toBe("#0a0c0f8c")
    -- sized in pixels to the whole plate from its top-left corner (a "100%" box was off-centre in game)
    expect(box.style.left).toBe(0)
    expect(box.style.top).toBe(0)
    expect(box.style.width).toBe(512)
    expect(box.style.height).toBe(256)
    expect(eu[1].style.width).toBe("100%") -- a format without a size keeps the old fallback
    expect(box.roughness < 0.1).toBe(true)
    expect(#d.format["30-15"].root.children).toBe(1) -- the input is not changed
    expect(out.name).toBe("Level + Smoked plate cover")
  end)

  it("darkens more with the dark cover", function()
    expect(PD.coverNode("dark").color).toBe("#050608cc")
  end)

  it("refuses unknown covers and designs without formats", function()
    expect(PD.cover(base(), "chrome")).toBeNil()
    expect(PD.cover({}, "smoked")).toBeNil()
    expect(PD.cover({ format = { x = {} } }, "smoked")).toBeNil()
  end)

  it("names the covered file after the level design and keeps it in the user folder", function()
    local p = PD.coverPath("vehicles/common/licenseplates/west_coast_usa/licensePlate-default.sktemplate.json", "dark")
    expect(p).toBe("settings/pog/plates/west_coast_usa_licensePlate-default_dark.sktemplate.json")
    expect(PD.isCoverPath(p)).toBe(true)
    expect(PD.isCoverPath(PD.path("lonestar"))).toBe(false)
    expect(PD.coverPath("x.png", "dark")).toBeNil()
  end)

  it("builds alpha colours", function()
    expect(PD.alphaColor("#000000", 1)).toBe("#000000ff")
    expect(PD.alphaColor("#000000", 0)).toBe("#00000000")
    expect(PD.alphaColor("#000000", 2)).toBe("#000000ff")
  end)
end)

describe("plate design: text", function()
  it("uppercases, trims, drops quotes and cuts to 8 characters", function()
    expect(PD.cleanText(" quiet ", "X")).toBe("QUIET")
    expect(PD.cleanText('sh"h', "X")).toBe("SHH")
    expect(PD.cleanText("abcdefghijk", "X")).toBe("ABCDEFGH")
    expect(PD.cleanText("   ", "QUIET")).toBe("QUIET")
    expect(PD.cleanText(nil, "QUIET")).toBe("QUIET")
  end)

  it("gives the level path for the level's own plates", function()
    expect(PD.levelPath("utah")).toBe("vehicles/common/licenseplates/utah/licensePlate-default.sktemplate.json")
    expect(PD.levelPath(nil)).toBeNil()
  end)
end)
