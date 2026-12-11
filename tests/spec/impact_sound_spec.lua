-- pog_lib/impact_sound: the mod's own bullet impact sounds (which one for which hit, files, variants).
local IS = require("pog_lib/impact_sound")
local Data = require("pog_lib/impact_sound_data")

describe("impact_sound", function()
  it("has every sound the game side asks for, with at least two variants each", function()
    for _, name in ipairs({ "metal_ext", "metal_int", "ricochet", "ricochet_heavy", "plastic", "tire", "world",
      "snap" }) do
      expect(IS.variants(name) >= 2).toBeTruthy()
    end
    expect(IS.variants("no such sound")).toBe(0)
  end)

  it("names a file on disk with a sane length for every variant in the generated data", function()
    for name, lens in pairs(Data.LENGTH) do
      for n = 1, #lens do
        local file, length, key = IS.file(name, n)
        expect(file).toBe("/art/sound/pog/hit_" .. name .. "_" .. n .. ".ogg")
        expect(length).toBe(lens[n])
        expect(length > 0.05 and length < 1.6).toBeTruthy()
        expect(key).toBe(name .. "_" .. n)
        local f = io.open("mod" .. file, "rb")
        expect(f).toBeTruthy()
        if f then
          expect(f:read(4)).toBe("OggS")
          f:close()
        end
      end
    end
    expect(IS.file("no such sound", 1)).toBeNil()
  end)

  it("picks the sheet-metal hit for steel, the cabin version when the listener sits in the car that is hit",
    function()
      expect(IS.forCarHit("steel", "penetrate", false, false)).toBe("metal_ext")
      expect(IS.forCarHit("steel", "stop", false, false)).toBe("metal_ext")
      expect(IS.forCarHit("steel", "penetrate", false, true)).toBe("metal_int")
      expect(IS.forCarHit("engine", "stop", false, false)).toBe("metal_ext")
    end)

  it("picks the whine for a round that glances off, inside or out", function()
    expect(IS.forCarHit("steel", "ricochet", false, false)).toBe("ricochet")
    expect(IS.forCarHit("steel", "ricochet", false, true)).toBe("ricochet")
    expect(IS.forCarHit("windshield", "ricochet", false, false)).toBe("ricochet")
  end)

  it("picks the dull knock for plastic and the thud for a tyre", function()
    expect(IS.forCarHit("plastic", "penetrate", false, false)).toBe("plastic")
    expect(IS.forCarHit("tire", "penetrate", false, false)).toBe("tire")
  end)

  it("leaves glass, lights and mirrors to the game's own recordings", function()
    expect(IS.forCarHit("glass", "penetrate", false, false)).toBeNil()
    expect(IS.forCarHit("glass", "penetrate", true, true)).toBeNil()
    expect(IS.forCarHit("windshield", "penetrate", false, false)).toBeNil()
    expect(IS.forCarHit("light", "penetrate", false, false)).toBeNil()
    expect(IS.forCarHit("mirror", "penetrate", false, false)).toBeNil()
  end)

  it("picks world sounds: the whine for a ricochet, the crack for a round that stops", function()
    expect(IS.forWorldHit("ricochet")).toBe("ricochet")
    expect(IS.forWorldHit("stop")).toBe("world")
    expect(IS.forWorldHit(nil)).toBe("world")
  end)

  it("gives every sound a volume, the cabin hit the loudest", function()
    for name in pairs(Data.LENGTH) do
      expect(IS.volume(name) > 0 and IS.volume(name) <= 1.5).toBeTruthy()
    end
    expect(IS.volume("metal_int") >= IS.volume("metal_ext")).toBeTruthy()
    expect(IS.volume("unknown")).toBe(1)
  end)

  it("gives heavy rounds their own ricochet and light rounds the ping (Greyson 2026-12-10)", function()
    local B = require("pog_lib/ballistics")
    local D = require("pog_lib/ballistics_data")
    local function ric(id)
      local w = D.weapon(id)
      return IS.ricochetFor(B.energy(w.mass, w.speed))
    end
    for _, id in ipairs({ "glock", "glockauto", "smg", "revolver", "pistol", "pistol40", "sawedoff" }) do
      expect(ric(id)).toBe("ricochet")
    end
    for _, id in ipairs({ "ar15", "ak", "draco", "rifle", "marksman", "slug", "heavy" }) do
      expect(ric(id)).toBe("ricochet_heavy")
    end
    expect(IS.ricochetFor(nil)).toBe("ricochet")
    expect(IS.forWorldHit("ricochet", 2000)).toBe("ricochet_heavy")
    expect(IS.forWorldHit("stop", 2000)).toBe("world")
    expect(IS.forCarHit("steel", "ricochet", false, false, 2000)).toBe("ricochet_heavy")
    expect(IS.forCarHit("steel", "penetrate", false, false, 2000)).toBe("metal_ext")
  end)

  it("holds ricochets down close to the listener and leaves other sounds alone", function()
    expect(IS.nearGain("ricochet", 2)).toBe(IS.RICOCHET_NEAR_GAIN)
    expect(IS.nearGain("ricochet_heavy", IS.RICOCHET_NEAR_M)).toBe(IS.RICOCHET_NEAR_GAIN)
    expect(IS.nearGain("ricochet", IS.RICOCHET_FULL_M)).toBe(1)
    expect(IS.nearGain("ricochet", 500)).toBe(1)
    local mid = IS.nearGain("ricochet", (IS.RICOCHET_NEAR_M + IS.RICOCHET_FULL_M) / 2)
    expect(math.abs(mid - (1 + IS.RICOCHET_NEAR_GAIN) / 2) < 1e-9).toBeTruthy()
    expect(IS.nearGain("world", 2)).toBe(1)
    expect(IS.nearGain("ricochet", nil)).toBe(1)
    expect(IS.volume("ricochet") < IS.volume("world")).toBeTruthy()
  end)
end)
