-- pog_lib/gun_sound: recorded gunshot files per weapon (variants, inside/outside) and the voice pool.
local GS = require("pog_lib/gun_sound")
local Data = require("pog_lib/gun_sound_data")

describe("gun_sound", function()
  it("names outside and inside files for every variant of every recorded sound", function()
    for name, len in pairs(Data.LENGTH) do
      expect(#len.ext >= 2).toBeTruthy()           -- at least two real shots per gun
      expect(#len.int).toBe(#len.ext)
      for n = 1, #len.ext do
        local ext, extLen, extKey = GS.file(name, false, n)
        local int, intLen, intKey = GS.file(name, true, n)
        expect(ext).toBe("/art/sound/pog/gun_" .. name .. "_ext_" .. n .. ".ogg")
        expect(int).toBe("/art/sound/pog/gun_" .. name .. "_int_" .. n .. ".ogg")
        expect(extLen).toBe(len.ext[n])
        expect(intLen).toBe(len.int[n])
        expect(extLen > 0.3 and extLen < 3).toBeTruthy()
        expect(extKey ~= intKey).toBeTruthy()
      end
    end
  end)

  it("has a file on disk for every entry of the generated data", function()
    for name, len in pairs(Data.LENGTH) do
      for _, kind in ipairs({ "ext", "int", "cab" }) do
        for n = 1, #len[kind] do
          local f = io.open("mod/art/sound/pog/gun_" .. name .. "_" .. kind .. "_" .. n .. ".ogg", "rb")
          expect(f).toBeTruthy()
          if f then f:close() end
        end
      end
    end
  end)

  it("gives every weapon of the game data a recording (weapons share them by WEAPONS[id].sound)", function()
    local D = require("pog_lib/ballistics_data")
    for id, w in pairs(D.WEAPONS) do
      expect(GS.soundOf(id)).toBe(w.sound)
      expect(GS.file(id, false)).toBeTruthy()
      expect(GS.variants(id, true) >= 2).toBeTruthy()
    end
    expect(GS.file("slug", false)).toBe(GS.file("shotgun", false))
    expect(GS.file("glock", true, 2)).toBe(GS.file("pistol", true, 2))
    expect(GS.file("nailgun", false)).toBe(nil)
    expect(GS.variants("nailgun", false)).toBe(0)
  end)

  it("clamps the variant number to the recorded ones", function()
    local n = GS.variants("ak", false)
    expect(GS.file("ak", false, 99)).toBe(GS.file("ak", false, n))
    expect(GS.file("ak", false, 0)).toBe(GS.file("ak", false, 1))
  end)

  it("picks a random variant, never the one played last", function()
    expect(GS.pickVariant(1, 0.9, 1)).toBe(1)
    expect(GS.pickVariant(3, 0)).toBe(1)
    expect(GS.pickVariant(3, 0.999)).toBe(3)
    for _, r in ipairs({ 0, 0.2, 0.49, 0.5, 0.8, 0.9999 }) do
      for last = 1, 3 do
        local n = GS.pickVariant(3, r, last)
        expect(n ~= last).toBeTruthy()
        expect(n >= 1 and n <= 3).toBeTruthy()
      end
    end
    expect(GS.pickVariant(2, 0.7, 1)).toBe(2)
    expect(GS.pickVariant(2, 0.1, 2)).toBe(1)
  end)

  it("jitters the pitch by at most 3 percent", function()
    expect(GS.pitch(0)).toBe(1 - GS.PITCH_JITTER)
    expect(GS.pitch(0.5)).toBe(1)
    expect(GS.pitch(0.999999) < 1 + GS.PITCH_JITTER + 1e-9).toBeTruthy()
  end)

  it("reuses a free voice, grows to VOICES, then steals the voice that frees soonest", function()
    local e = { voices = {} }
    expect(GS.pickVoice(e, 0)).toBe("new")
    for i = 1, GS.VOICES do
      e.voices[i] = { snd = i, busyUntil = 0 }
      GS.occupy(e, i, 0, 1 + i, 1) -- busy until 2, 3, 4
    end
    expect(GS.pickVoice(e, 0.5)).toBe(1)  -- full: the one that frees soonest
    expect(GS.pickVoice(e, 2.5)).toBe(1)  -- free again
    GS.occupy(e, 1, 2.5, 5, 1)            -- busy until 7.5
    expect(GS.pickVoice(e, 2.6)).toBe(2)
    expect(GS.pickVoice(e, 3.5)).toBe(2)
  end)

  it("frees a voice sooner when the shot plays faster (higher pitch)", function()
    local e = { voices = { { snd = 1, busyUntil = 0 } } }
    GS.occupy(e, 1, 0, 2, 2)
    expect(e.voices[1].busyUntil).toBe(1)
  end)

  it("has a window-up cabin version of every gun and falls back to the window-down one without it", function()
    for name, len in pairs(Data.LENGTH) do
      expect(#len.cab).toBe(#len.ext)
      local cab, cabLen, cabKey = GS.file(name, "cab", 1)
      expect(cab).toBe("/art/sound/pog/gun_" .. name .. "_cab_1.ogg")
      expect(cabLen).toBe(len.cab[1])
      expect(cabKey).toBe(name .. "_cab_1")
      expect(GS.file(name, "int", 1)).toBe("/art/sound/pog/gun_" .. name .. "_int_1.ogg")
      expect(GS.variants(name, "cab")).toBe(#len.cab)
    end
    expect(GS.kindOf("pistol9", false)).toBe("ext")
    expect(GS.kindOf("pistol9", true)).toBe("int")
    expect(GS.kindOf("pistol9", "cab")).toBe("cab")
    expect(GS.kindOf("no such sound", "cab")).toBe("int")
  end)
end)
