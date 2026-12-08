-- pog_lib/gun_sound: gunshot files per weapon and the voice pool.
local GS = require("pog_lib/gun_sound")
local Data = require("pog_lib/gun_sound_data")

describe("gun_sound", function()
  it("names an outside and an inside file for every weapon with a sound", function()
    for name, len in pairs(Data.LENGTH) do
      local ext, extLen, extKey = GS.file(name, false)
      local int, intLen, intKey = GS.file(name, true)
      expect(ext).toBe("/art/sound/pog/gun_" .. name .. "_ext.ogg")
      expect(int).toBe("/art/sound/pog/gun_" .. name .. "_int.ogg")
      expect(extLen).toBe(len.ext)
      expect(intLen).toBe(len.int)
      expect(extKey ~= intKey).toBeTruthy()
    end
  end)

  it("has a file on disk for every entry of the generated data", function()
    for name in pairs(Data.LENGTH) do
      for _, kind in ipairs({ "ext", "int" }) do
        local f = io.open("mod/art/sound/pog/gun_" .. name .. "_" .. kind .. ".ogg", "rb")
        expect(f).toBeTruthy()
        if f then f:close() end
      end
    end
  end)

  it("covers every weapon of the game data (slug shares the shotgun)", function()
    local D = require("pog_lib/ballistics_data")
    for id in pairs(D.WEAPONS) do
      expect(GS.file(id, false)).toBeTruthy()
    end
    expect(GS.file("slug", false)).toBe(GS.file("shotgun", false))
    expect(GS.file("nailgun", false)).toBe(nil)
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
end)
