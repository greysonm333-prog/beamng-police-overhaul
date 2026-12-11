-- pog_weapons_audio: far shots heard late, ringing ears, muzzle light at night, how world sounds are placed
-- (Greyson 2026-12-11 audio audit, all steps).
local Fake = require("fake_engine")
local load = require("modfile")
local Hr = require("pog_lib/hearing")
local L = require("pog_lib/muzzle_light")

local engine, core, audio, ctx, car

local DT = 1 / 60

local function frames(n)
  for _ = 1, n do
    core.scheduler.update(DT)
    core.scheduler.render()
  end
end

local function seconds(s) frames(math.ceil(s / DT)) end

local function soundsOf(pattern, channel)
  local out = {}
  for _, snd in ipairs(engine.sounds) do
    if tostring(snd.event):find(pattern) and (channel == nil or snd.channel == channel) then out[#out + 1] = snd end
  end
  return out
end

local function objectsOf(class, alive)
  local out = {}
  for _, o in ipairs(engine.objects) do
    if o.class == class and (not alive or not o.deleted) then out[#out + 1] = o end
  end
  return out
end

local function insideShot(weapon, sealed)
  core.events.emit("weapons.shot", { shotId = 1, weapon = weapon or "glock", shooterId = car, pellets = 1,
    origin = { x = -1.2, y = 0.3, z = 1.2 }, interior = true, sealed = sealed ~= false })
end

before_each(function()
  if audio and ctx then audio.pogStop(ctx) end
  _G.pog_weapons_audio = nil
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  audio = load("lua/ge/extensions/pog/weapons/audio.lua")
  _G.pog_weapons_audio = audio
  core.config.defineAll(audio.SETTINGS)
  ctx = Fake.context(core, 3)
  car = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
  engine.playerId = car
  engine.camera = { pos = { x = 0, y = 0, z = 1.2 }, fwd = { x = 0, y = 1, z = 0 }, fov = 65, inside = true }
  engine.night = false
  audio.pogStart(ctx)
end)

describe("far shots", function()
  it("are heard distance / 343 m/s late, and at once when close or switched off", function()
    expect(audio.delayFrom({ x = 0, y = 343, z = 1.2 })).toBeNear(1, 1e-9)
    expect(audio.delayFrom({ x = 0, y = 3, z = 1.2 })).toBe(0)
    core.config.set("weapons.soundDelay", false)
    expect(audio.delayFrom({ x = 0, y = 343, z = 1.2 })).toBe(0)
  end)

  it("play a far world sound late, at the spot", function()
    local ok = audio.playWorld("/art/sound/pog/x.ogg", { x = 0, y = 171.5, z = 1.2 }, 1, 0.5, 1)
    expect(ok).toBeTruthy()
    expect(#soundsOf("x%.ogg")).toBe(0)
    seconds(0.45)
    expect(#soundsOf("x%.ogg")).toBe(0)
    seconds(0.1)
    local s = soundsOf("x%.ogg")
    expect(#s).toBe(1)
    expect(s[1].volume).toBeNear(0.5, 1e-9) -- ui channel: our distance falloff
    expect(s[1].position.y).toBeNear(171.5, 1e-9)
  end)
end)

describe("world sound placement", function()
  it("uses the game's 3D sound description on channel3d, without our falloff", function()
    core.config.set("weapons.worldSound", "channel3d")
    audio.playWorld("/art/sound/pog/x.ogg", { x = 3, y = 0, z = 1 }, 0.8, 0.25, 1)
    local s = soundsOf("x%.ogg", "AudioDefault3D")
    expect(#s).toBe(1)
    expect(s[1].volume).toBeNear(0.8, 1e-9)
  end)

  it("falls back to the ui channel when a 3D way fails", function()
    core.config.set("weapons.worldSound", "emitter")
    engine.failCreateClass = { SFXEmitter = true }
    audio.playWorld("/art/sound/pog/x.ogg", { x = 3, y = 0, z = 1 }, 0.8, 0.25, 1)
    local s = soundsOf("x%.ogg", "AudioGui")
    expect(#s).toBe(1)
    expect(s[1].volume).toBeNear(0.2, 1e-9)
    expect(audio.pogStatus().stats.lastError).toBeTruthy()
  end)

  it("plays a one-shot emitter at the spot and removes it after the sound", function()
    core.config.set("weapons.worldSound", "emitter")
    audio.playWorld("/art/sound/pog/x.ogg", { x = 3, y = 0, z = 1 }, 0.8, 0.25, 1.1)
    local em = objectsOf("SFXEmitter", true)
    expect(#em).toBe(1)
    expect(em[1].fields.isLooping).toBe("false")
    expect(em[1].fields.fileName).toBe("/art/sound/pog/x.ogg")
    expect(em[1].fields.pitch).toBe("1.1")
    expect(em[1].pos.x).toBeNear(3, 1e-9)
    seconds(5.2)
    expect(#objectsOf("SFXEmitter", true)).toBe(0)
    expect(audio.pogStatus().emitters).toBe(0)
  end)

  it("runs a direction test: one shot to the camera's left per way, a message each", function()
    local ok = audio.soundDirectionTest()
    expect(ok).toBeTruthy()
    seconds(6)
    local guiShots = soundsOf("gun_", "AudioGui")
    local shots3d = soundsOf("gun_", "AudioDefault3D")
    expect(#guiShots).toBe(1)
    expect(#shots3d).toBe(1)
    expect(#objectsOf("SFXEmitter")).toBe(1)
    expect(guiShots[1].position.x < -10).toBeTruthy() -- the camera looks along +y: left is -x
    expect(#engine.messages).toBe(3)
  end)
end)

describe("ringing ears", function()
  it("ring after a few shots in a closed car, muffle the game, and recover", function()
    for _ = 1, 3 do
      insideShot("glock")
      frames(10)
    end
    expect(#soundsOf("hit_ring_1") > 0).toBeTruthy()
    expect(audio.duck() < 1).toBeTruthy()
    expect(((engine.audioParams or {}).g_GameAudioBlur or 0) > 0).toBeTruthy()
    seconds(25)
    expect(audio.hearingLevel()).toBe(0)
    expect(audio.duck()).toBe(1)
    local writes = engine.audioParamWrites
    frames(30)
    expect(engine.audioParamWrites).toBe(writes) -- nothing written once the ears recovered
  end)

  it("ring sooner for a rifle than for a pistol, and harder with the window up", function()
    insideShot("ar15", true)
    local sealed = audio.hearingLevel()
    audio.pogStop(ctx)
    audio.pogStart(ctx)
    insideShot("ar15", false)
    local open = audio.hearingLevel()
    audio.pogStop(ctx)
    audio.pogStart(ctx)
    insideShot("glock", true)
    local pistol = audio.hearingLevel()
    expect(sealed > open).toBeTruthy()
    expect(sealed > pistol).toBeTruthy()
  end)

  it("do not ring for shots outside the car or by someone else, nor when switched off", function()
    core.events.emit("weapons.shot", { weapon = "ar15", shooterId = car, origin = { x = 0, y = 0, z = 1 },
      interior = false })
    core.events.emit("weapons.shot", { weapon = "ar15", shooterId = 999, origin = { x = 0, y = 0, z = 1 },
      interior = true })
    expect(audio.hearingLevel()).toBe(0)
    core.config.set("weapons.earRing", false)
    insideShot("ar15")
    expect(audio.hearingLevel()).toBe(0)
    expect(#soundsOf("hit_ring")).toBe(0)
  end)

  it("stop the whine and the muffling when switched off while ringing", function()
    for _ = 1, 3 do insideShot("ar15") end
    frames(2)
    expect(#soundsOf("hit_ring") > 0).toBeTruthy()
    core.config.set("weapons.earRing", false)
    local ring = soundsOf("hit_ring")[#soundsOf("hit_ring")]
    expect(ring.stopped).toBeTruthy()
    local writes = engine.audioParamWrites
    frames(5)
    expect(engine.audioParamWrites).toBe(writes)
  end)

  it("turn our own sounds down while they ring", function()
    for _ = 1, 4 do insideShot("ar15") end
    audio.playWorld("/art/sound/pog/x.ogg", { x = 3, y = 0, z = 1 }, 1, 1, 1)
    local s = soundsOf("x%.ogg")
    expect(s[1].volume < 1 - Hr.DUCK * 0.5).toBeTruthy()
  end)
end)

describe("muzzle light", function()
  it("lights the muzzle for a moment at night, without shadows", function()
    engine.night = true
    insideShot("glock")
    local lights = objectsOf("PointLight", true)
    expect(#lights).toBe(1)
    expect(lights[1].fields.castShadows).toBe("false")
    expect(lights[1].fields.isEnabled).toBe("true")
    expect(tonumber(lights[1].fields.range)).toBe(L.RANGE_M)
    expect(lights[1].pos.x).toBeNear(-1.2, 1e-9)
    seconds(L.LIFE_S + 0.05)
    expect(lights[1].fields.isEnabled).toBe("false")
    expect(audio.pogStatus().lightsLit).toBe(0)
  end)

  it("reuses a small pool for a burst", function()
    engine.night = true
    for _ = 1, 8 do
      core.events.emit("weapons.shot", { weapon = "ar15", shooterId = 999, origin = { x = 5, y = 5, z = 1 } })
      frames(1)
    end
    expect(#objectsOf("PointLight", true)).toBe(L.POOL)
  end)

  it("stays dark by day, far from the camera, and when switched off", function()
    insideShot("glock")
    engine.night = true
    seconds(2.1) -- the night check is cached for a moment
    core.events.emit("weapons.shot", { weapon = "ar15", shooterId = 999, origin = { x = 0, y = 400, z = 1 } })
    core.config.set("weapons.muzzleLight", false)
    insideShot("glock")
    expect(#objectsOf("PointLight")).toBe(0)
  end)

  it("removes its lights when the subsystem stops", function()
    engine.night = true
    insideShot("glock")
    audio.pogStop(ctx)
    expect(#objectsOf("PointLight", true)).toBe(0)
    audio.pogStart(ctx)
  end)
end)

describe("handling and cabin loudness", function()
  it("plays handling sounds at the handling volume", function()
    core.config.set("weapons.handlingVolume", 2)
    expect(audio.playUi("/art/sound/pog/mech_pistol9_out.ogg", 0.4, 1)).toBeTruthy()
    local s = soundsOf("mech_pistol9_out")
    expect(s[1].volume).toBeNear(0.8, 1e-9)
    expect(s[1].position).toBeNil()
  end)

  it("gives the cabin gunshot its own loudness", function()
    core.config.set("weapons.cabinShotVolume", 3)
    expect(audio.cabinVolume()).toBe(3)
  end)
end)
