-- pog_lib/impact_sound: the mod's own bullet impact sounds (which one for which hit, files, variants).
local IS = require("pog_lib/impact_sound")
local Data = require("pog_lib/impact_sound_data")

describe("impact_sound", function()
  it("has every sound the game side asks for, with at least two variants each", function()
    for _, name in ipairs({ "panel_ext", "panel_int", "block_ext", "block_int", "radiator_ext", "radiator_int",
      "tank_ext", "tank_int", "rim_ext", "rim_int", "tire_ext", "tire_int", "plastic_ext", "plastic_int",
      "cabin_int", "glassrain_ext", "glassrain_int", "drip_ext", "ricochet", "ricochet_heavy", "world", "snap",
      "brass_small", "brass_large", "shell" }) do
      expect(IS.variants(name) >= 2).toBeTruthy()
    end
    expect(IS.variants("ring")).toBe(1)
    expect(IS.variants("no such sound")).toBe(0)
  end)

  it("names a file on disk with a sane length for every variant in the generated data", function()
    for name, lens in pairs(Data.LENGTH) do
      for n = 1, #lens do
        local file, length, key = IS.file(name, n)
        expect(file).toBe("/art/sound/pog/hit_" .. name .. "_" .. n .. ".ogg")
        expect(length).toBe(lens[n])
        -- the follow-ups (coolant spray, fuel drip) and the ear ring are long, every hit is short
        local long = name:find("radiator") or name:find("drip") or name == "ring"
        expect(length > 0.05 and length < (long and 6.5 or 1.6)).toBeTruthy()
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
      expect(IS.forCarHit("steel", "penetrate", false, false)).toBe("panel_ext")
      expect(IS.forCarHit("steel", "stop", false, false)).toBe("panel_ext")
      expect(IS.forCarHit("steel", "penetrate", false, true)).toBe("panel_int")
    end)

  it("gives every part of a car its own sound (Greyson 2026-12-11: different parts of your car)", function()
    expect(IS.forCarHit("engine", "stop", false, false)).toBe("block_ext")
    expect(IS.forCarHit("oilPan", "stop", false, true)).toBe("block_int")
    expect(IS.forCarHit("radiator", "penetrate", false, false)).toBe("radiator_ext")
    expect(IS.forCarHit("oilRadiator", "penetrate", false, true)).toBe("radiator_int")
    expect(IS.forCarHit("fuelTank", "penetrate", false, false)).toBe("tank_ext")
    expect(IS.forCarHit("tire", "penetrate", false, false)).toBe("tire_ext")
    expect(IS.forCarHit("tire", "penetrate", false, true, 400, true)).toBe("rim_int")
    expect(IS.forCarHit("plastic", "penetrate", false, true)).toBe("plastic_int")
    expect(IS.forCarHit("unknown", "penetrate", false, false)).toBeNil()
    -- every part sound exists in both versions
    for _, part in pairs(IS.PART) do
      expect(IS.variants(part .. "_ext") >= 2).toBeTruthy()
      expect(IS.variants(part .. "_int") >= 2).toBeTruthy()
    end
  end)

  it("picks the whine for a round that glances off, inside or out", function()
    expect(IS.forCarHit("steel", "ricochet", false, false)).toBe("ricochet")
    expect(IS.forCarHit("steel", "ricochet", false, true)).toBe("ricochet")
    expect(IS.forCarHit("windshield", "ricochet", false, false)).toBe("ricochet")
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
    for _, part in pairs(IS.PART) do
      expect(IS.volume(part .. "_int") >= IS.volume(part .. "_ext")).toBeTruthy()
    end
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
    expect(IS.forCarHit("steel", "penetrate", false, false, 2000)).toBe("panel_ext")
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

  describe("followUps", function()
    local function names(list)
      local out = {}
      for i, f in ipairs(list) do out[i] = f.name end
      return table.concat(out, ",")
    end

    it("adds nothing to a lone hit seen from outside", function()
      expect(#IS.followUps({ { kind = "steel", result = "stop" } }, {}, false)).toBe(0)
      expect(#IS.followUps({}, {}, true)).toBe(0)
      expect(#IS.followUps(nil, nil, false)).toBe(0)
    end)

    it("plays the next, different part the round crosses, quieter and where it is", function()
      local list = IS.followUps({ { kind = "steel", result = "penetrate" }, { kind = "steel", result = "penetrate" },
        { kind = "engine", result = "stop" } }, {}, false)
      expect(names(list)).toBe("block_ext")
      expect(list[1].crossing).toBe(3)
      expect(list[1].gain).toBe(IS.NEXT_PART_GAIN)
      expect(list[1].delay > 0).toBeTruthy()
    end)

    it("lets a round through the skin of the car you sit in end in the cabin", function()
      local list = IS.followUps({ { kind = "steel", result = "penetrate" } }, {}, true)
      expect(names(list)).toBe("cabin_int")
      expect(list[1].crossing).toBeNil()
      -- not for a round stopped by the skin, nor heard from outside
      expect(#IS.followUps({ { kind = "steel", result = "stop" } }, {}, true)).toBe(0)
      expect(#IS.followUps({ { kind = "steel", result = "penetrate" } }, {}, false)).toBe(0)
      -- a tyre or the engine does not open into the cabin
      expect(#IS.followUps({ { kind = "tire", result = "penetrate" } }, {}, true)).toBe(0)
    end)

    it("drops glass cubes after a side window shatters, inside or out, not after a windshield", function()
      local e = { { type = "glassShatter", kind = "glass" } }
      expect(names(IS.followUps({ { kind = "glass", result = "penetrate" } }, e, false))).toBe("glassrain_ext")
      expect(names(IS.followUps({ { kind = "glass", result = "penetrate" } }, e, true)))
        .toBe("cabin_int,glassrain_int")
      expect(#IS.followUps({ { kind = "windshield", result = "penetrate" } },
        { { type = "glassShatter", kind = "windshield" } }, false)).toBe(0)
    end)

    it("drips fuel from a holed tank", function()
      local list = IS.followUps({ { kind = "fuelTank", result = "penetrate" } },
        { { type = "breakBeam", kind = "fuelTank" } }, false)
      expect(names(list)).toBe("drip_ext")
      expect(list[1].delay).toBe(IS.DRIP_DELAY)
    end)

    it("never adds more than MAX_FOLLOW_UPS", function()
      local list = IS.followUps({ { kind = "glass", result = "penetrate" }, { kind = "fuelTank", result = "stop" } },
        { { type = "glassShatter", kind = "glass" }, { type = "breakGroup", kind = "fuelTank" } }, true)
      expect(#list).toBe(IS.MAX_FOLLOW_UPS)
    end)
  end)
end)
