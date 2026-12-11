-- pog_police_heli: the helicopter glue against the fake engine (model, light, sounds, chase hooks).
local Fake = require("fake_engine")
local load = require("modfile")
local Crew = require("pog_lib/heli_crew")
local Model = require("pog_lib/heli_model_data")
local Sound = require("pog_lib/heli_sound_data")
local Air = require("modfile")("lua/ge/extensions/pog/police/aircraft.lua") -- constants only

local engine, core, heli, ctx, carId, car, chase

local DT = 1 / 60

-- Step the game: the car drives on, the camera rides behind it, the scheduler runs.
local function run(seconds)
  for _ = 1, math.floor(seconds / DT + 0.5) do
    car.pos.x, car.pos.y = car.pos.x + car.vel.x * DT, car.pos.y + car.vel.y * DT
    engine.camera.pos = { x = car.pos.x, y = car.pos.y - 8, z = car.pos.z + 2.5 }
    core.scheduler.update(DT)
  end
end

local function objects(class)
  local list = {}
  for _, o in ipairs(engine.objects) do
    if o.class == class and not o.deleted then list[#list + 1] = o end
  end
  return list
end

-- What can be seen or heard: models not hidden, lights switched on, live sound objects.
local function visible()
  local n = 0
  for _, o in ipairs(engine.objects) do
    if not o.deleted and ((o.class == "TSStatic" and not o.hidden) or o.fields.isEnabled == "true"
      or o.class == "SFXEmitter") then n = n + 1 end
  end
  for _, s in ipairs(engine.audioSources) do
    if not s.deleted then n = n + 1 end
  end
  return n
end

local function body()
  for _, o in ipairs(objects("TSStatic")) do
    if o.fields.shapeName == Model.dir .. Model.body then return o end
  end
end

local function radioKeys()
  local keys = {}
  for _, r in ipairs(chase.radio) do keys[#keys + 1] = r.key end
  return keys
end

local function sounds(pattern)
  local list = {}
  for _, s in ipairs(engine.sounds) do
    if tostring(s.event):find(pattern, 1, true) then list[#list + 1] = s end
  end
  return list
end

-- Bring the helicopter on station over a chase at heat `level`.
local function arrive(level)
  chase.state = { level = level or 4, state = "pursuit", seen = false }
  run(1)
  run(heli._state().crew.eta + 8)
end

before_each(function()
  if heli and ctx then heli.pogStop(ctx) end -- the runner has no after_each
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  chase = { radio = {}, sightings = {}, state = nil }
  _G.pog_chase_main = {
    wanted = function() return chase.state end,
    radioSay = function(speaker, key, fields, priority)
      chase.radio[#chase.radio + 1] = { speaker = speaker, key = key, fields = fields, priority = priority }
      return true
    end,
    airSighting = function(r)
      chase.sightings[#chase.sightings + 1] = r
      return true
    end,
  }
  _G.pog_chase_radio = load("lua/ge/extensions/pog/chase/radio.lua")
  _G.pog_police_aircraft = load("lua/ge/extensions/pog/police/aircraft.lua")
  heli = load("lua/ge/extensions/pog/police/heli.lua")
  carId, car = engine.addVehicle({ model = "etkc", pos = { x = 0, y = 0, z = 0 } })
  car.vel = { x = 0, y = 30, z = 0 }
  engine.playerId = carId
  engine.night = false
  ctx = Fake.context(core)
  core.config.defineAll(heli.SETTINGS)
  heli.pogStart(ctx)
  heli.pogLevelReady(ctx)
end)

describe("police helicopter", function()
  it("stays home below four stars", function()
    chase.state = { level = 3, state = "pursuit", seen = true }
    run(5)
    expect(heli.pogStatus().crew.phase).toBe("idle")
    expect(#chase.radio).toBe(0)
    -- the model was built hidden after the level loaded (its import belongs to the loading, not to a chase)
    expect(#objects("TSStatic")).toBe(3)
    expect(visible()).toBe(0)
    expect(#engine.sounds).toBe(0)
  end)

  it("is launched at four stars with a radio call and an alert, and is not in the sky yet", function()
    chase.state = { level = 4, state = "pursuit", seen = true }
    run(1)
    local st = heli.pogStatus()
    expect(st.crew.phase).toBe("launched")
    expect(st.crew.eta < 60).toBe(true)
    expect(radioKeys()).toEqual({ "heliLaunch", "heliEnroute" })
    expect(chase.radio[1].speaker).toBe("Dispatch")
    expect(chase.radio[2].speaker).toBe(Crew.CALLSIGN)
    expect(engine.messages[#engine.messages]).toContain("POLICE HELICOPTER LAUNCHED")
    -- the model is loaded now, hidden and dark, so the load hitch is not when it appears
    expect(#objects("TSStatic")).toBe(3)
    expect(body().hidden).toBe(true)
    expect(body().moves).toBe(0)
    for _, l in ipairs(objects("PointLight")) do expect(l.fields.isEnabled).toBe("false") end
    expect(heli.pogStatus().spawned).toBe(false)
    expect(heli.uiStatus().etaS > 0).toBe(true)
    -- called off before it took off: it stays hidden, nothing to remove
    chase.state = { level = 0, state = "clear", seen = false }
    run(Crew.DEFAULTS.endGraceS + 0.5)
    expect(heli.pogStatus().crew.phase).toBe("idle")
    expect(visible()).toBe(0)
    expect(chase.radio[#chase.radio].key).toBe("heliCancel")
  end)

  it("appears out of view as a model without collision and arrives within the ETA", function()
    chase.state = { level = 4, state = "pursuit", seen = true }
    run(1)
    local crew = heli._state().crew
    run(crew.spawnT - core.scheduler.time() + 0.2)
    expect(engine.materialFiles[1]).toBe(Model.dir .. "main.materials.json")
    expect(#objects("TSStatic")).toBe(3)
    local b = body()
    expect(b.fields.collisionType).toBe("None")
    expect(b.fields.decalType).toBe("None")
    expect(b.canSave).toBe(false)
    expect(b.hidden).toBe(false)
    -- outside the camera's view cone when it appears (the camera looks north from behind the car)
    local s = heli.pogStatus()
    local dx, dy = s.pos.x - engine.camera.pos.x, s.pos.y - engine.camera.pos.y
    local off = math.deg(math.acos(dy / math.sqrt(dx * dx + dy * dy)))
    expect(off > 68).toBe(true)
    expect(s.distToPlayerM > 500).toBe(true)
    run(Crew.DEFAULTS.approachS + 6)
    s = heli.pogStatus()
    expect(s.crew.phase).toBe("onStation")
    expect(core.scheduler.time() <= 1 + crew.eta + 6.5).toBe(true)
    local found = false
    for _, key in ipairs(radioKeys()) do found = found or key == "heliOnScene" end
    expect(found).toBe(true)
  end)

  it("follows from the side at its altitude, not straight overhead, and moves every frame", function()
    arrive()
    run(20)
    local s = heli.pogStatus()
    expect(s.distToPlayerM > 60 and s.distToPlayerM < 160).toBe(true)
    expect(math.abs(s.heightOverPlayerM - 110) < 12).toBe(true)
    -- to the car's right (east of a northbound car), so the car is off the left door
    expect(s.pos.x - car.pos.x > 50).toBe(true)
    expect(math.abs(s.speedMph - 30 * 2.23694) < 6).toBe(true)
    local b = body()
    local before = b.moves
    run(1)
    expect(b.moves - before).toBe(60)
    -- nose roughly north (along the car's travel): the game quaternion was built from that direction
    expect(b.rot.y > 0.9).toBe(true)
  end)

  it("relays the car to the ground units while it has eyes on, and stops under cover", function()
    arrive()
    local n = #chase.sightings
    run(2)
    expect(#chase.sightings - n >= 18).toBe(true) -- 10 Hz
    local last = chase.sightings[#chase.sightings]
    expect(last.source).toBe(Crew.CALLSIGN)
    expect(math.abs(last.pos.y - car.pos.y) < 4).toBe(true)
    expect(last.speed).toBeNear(30, 1e-6)
    -- a roof over everything (a tunnel): the sight line from the helicopter is cut
    engine.planes = { { p = { x = 0, y = 0, z = 6 }, n = { x = 0, y = 0, z = 1 } } }
    run(Crew.DEFAULTS.graceS + 1)
    n = #chase.sightings
    run(3)
    expect(#chase.sightings).toBe(n)
    expect(heli.pogStatus().crew.track).toBe("searching")
    run(core.config.get("heli.loseAfterS"))
    expect(heli.pogStatus().crew.track).toBe("lost")
    local keys = table.concat(radioKeys(), " ")
    expect(keys).toContain("heliLostVisual")
    expect(keys).toContain("heliLost")
    -- out in the open again and seen by a ground unit: the crew is talked back on
    engine.planes = nil
    chase.state.seen = true
    run(1)
    expect(heli.pogStatus().crew.track).toBe("tracking")
  end)

  it("keeps the searchlight off by day and lights the car at night with a real-size beam", function()
    arrive()
    run(3)
    local light = objects("SpotLight")[1]
    expect(light.fields.isEnabled).toBe("false")
    expect(heli.pogStatus().spotlight).toBe(false)
    engine.night = true
    run(1)
    expect(light.fields.isEnabled).toBe("true")
    expect(tonumber(light.fields.outerAngle)).toBe(8)
    expect(tonumber(light.fields.intensity)).toBeNear(30e6 * (4 / 8) ^ 2, 1)
    -- reach enough for where it flies, not more (frame rate), and no shadows unless asked for
    expect(tonumber(light.fields.range) >= 300 and tonumber(light.fields.range) <= 600).toBe(true)
    expect(light.fields.castShadows).toBe("false")
    -- aimed from the helicopter at the car: the rotation field was built from that direction
    local s = heli.pogStatus()
    local want = { x = car.pos.x - light.pos.x, y = car.pos.y - light.pos.y, z = car.pos.z - light.pos.z }
    local l = math.sqrt(want.x ^ 2 + want.y ^ 2 + want.z ^ 2)
    local x, y, z = light.fields.rotation:match("(%S+) (%S+) (%S+)")
    local dotp = (tonumber(x) * want.x + tonumber(y) * want.y + tonumber(z) * want.z) / l
    expect(dotp > 0.995).toBe(true) -- within about 6 degrees (the operator's hand lags a moving car)
    expect(math.abs(light.pos.z - s.pos.z) < 2).toBe(true)
    -- a wider beam is dimmer at its centre
    core.config.set("heli.beamDeg", 16)
    run(0.5)
    expect(tonumber(light.fields.intensity)).toBeNear(30e6 * (4 / 16) ^ 2, 1)
  end)

  it("calls on the loudspeaker now and then, with a subtitle", function()
    core.config.set("heli.megaphoneGapS", 15)
    arrive()
    run(60)
    local calls = sounds("heli_pa_")
    expect(#calls >= 2 and #calls <= 6).toBe(true)
    expect(heli.pogStatus().megaphoneCalls).toBe(#calls)
    local subtitle = false
    for _, m in ipairs(engine.messages) do subtitle = subtitle or m:find("loudspeaker", 1, true) ~= nil end
    expect(subtitle).toBe(true)
    core.config.set("heli.megaphone", false)
    run(60)
    expect(#sounds("heli_pa_")).toBe(#calls)
  end)

  it("plays the rotor as overlapping chunks whose volume follows the distance (rotorSound chunks)", function()
    core.config.set("heli.rotorSound", "chunks")
    chase.state = { level = 4, state = "pursuit", seen = true }
    run(1)
    local crew = heli._state().crew
    run(crew.spawnT - core.scheduler.time() + 0.5)
    local first = sounds(Sound.rotorChunk)[1]
    local farVolume = first.volume
    run(Crew.DEFAULTS.approachS + 12)
    local chunks = sounds(Sound.rotorChunk)
    local expected = (Crew.DEFAULTS.approachS + 12.5) / Sound.chunkPeriodS
    expect(math.abs(#chunks - expected) <= 1.01).toBe(true)
    expect(chunks[#chunks].volume > farVolume * 2).toBe(true) -- much closer now
    expect(chunks[#chunks].volume <= core.config.get("heli.volume") + 1e-9).toBe(true)
    core.config.set("heli.rotorSound", "off")
    run(0.5)
    expect(chunks[#chunks].stopped).toBe(true)
    core.config.set("heli.rotorSound", "emitter")
    run(0.5)
    local em = objects("SFXEmitter")[1]
    expect(em.fields.fileName).toBe(Sound.dir .. Sound.rotorLoop)
    expect(em.fields.isLooping).toBe("true")
    expect(em.fields.is3D).toBe("true")
  end)

  it("flies off when the chase ends and removes everything once out of view", function()
    arrive()
    chase.state = { level = 0, state = "clear", seen = false }
    run(Crew.DEFAULTS.endGraceS + 1)
    expect(heli.pogStatus().crew.phase).toBe("leaving")
    expect(radioKeys()[#chase.radio]).toBe("heliClear")
    run(4)
    expect(heli.pogStatus().spawned).toBe(true) -- still close: it flies away, it does not pop out of the sky
    expect(heli.pogStatus().distToPlayerM > 150).toBe(true)
    run(30)
    expect(heli.pogStatus().spawned).toBe(false) -- far off and behind the camera
    expect(heli.pogStatus().crew.phase).toBe("idle")
    expect(visible()).toBe(0) -- hidden, dark and silent ...
    expect(#objects("TSStatic")).toBe(3) -- ... but kept for the next flight (no new import)
    expect(#sounds(Sound.rotorChunk)).toBe(0) -- the 3D source played the rotor, no 2D chunks
    -- the next chase brings the same model back
    local made = #engine.objects
    arrive(5)
    expect(heli.pogStatus().spawned).toBe(true)
    expect(body().hidden).toBe(false)
    local models = 0
    for _, o in ipairs(engine.objects) do if o.class == "TSStatic" then models = models + 1 end end
    expect(models).toBe(3) -- no model was created again
    expect(#engine.objects - made <= 1).toBe(true) -- at most the rotor sound's own object
    expect(#engine.materialFiles).toBe(1)
  end)

  it("plays the rotor from a 3D source that follows the helicopter's direction (default auto)", function()
    expect(core.config.get("heli.rotorSound")).toBe("auto")
    chase.state = { level = 4, state = "pursuit", seen = true }
    run(1)
    run(heli._state().crew.spawnT - core.scheduler.time() + 0.5)
    expect(#engine.audioSources).toBe(1)
    local src = engine.audioSources[1]
    expect(src.file).toBe(Sound.dir .. Sound.rotorLoop)
    expect(src.description).toBe("AudioDefaultLoop3D") -- the vehicle sounds' looping 3D description
    expect(src.playing).toBe(true)
    local farVolume = src.volume
    run(Crew.DEFAULTS.approachS + 10)
    -- a few metres from the camera, in the helicopter's direction: the engine pans it, our model sets the volume
    local cam, hp = engine.camera.pos, heli.pogStatus().pos
    local sx, sy, sz = src.pos.x - cam.x, src.pos.y - cam.y, src.pos.z - cam.z
    local hx, hy, hz = hp.x - cam.x, hp.y - cam.y, hp.z - cam.z
    local sl, hl = math.sqrt(sx * sx + sy * sy + sz * sz), math.sqrt(hx * hx + hy * hy + hz * hz)
    expect(math.abs(sl - Air.PROXY_M) < 0.5).toBe(true)
    expect((sx * hx + sy * hy + sz * hz) / (sl * hl) > 0.995).toBe(true)
    expect(src.moves > 1000).toBe(true) -- every frame
    expect(src.volume > farVolume * 2).toBe(true)
    expect(src.volume <= core.config.get("heli.volume") + 1e-9).toBe(true)
    expect(#sounds(Sound.rotorChunk)).toBe(0)
    local info = heli.pogStatus().rotorSound
    expect(info.using).toBe("source")
    expect(info.sourcePlaying).toBe(true)
    chase.state = { level = 0, state = "clear", seen = false }
    run(Crew.DEFAULTS.endGraceS + 3)
    local fading = src.volume
    run(2)
    expect(src.volume < fading).toBe(true) -- fades out as it leaves
    run(40)
    expect(heli.pogStatus().spawned).toBe(false)
    expect(src.deleted).toBe(true)
  end)

  it("falls back to the rotor without direction when the game makes the 3D source but does not play it", function()
    engine.sourceSilent = true -- what the emitter did in game on 2026-12-11
    chase.state = { level = 4, state = "pursuit", seen = true }
    run(1)
    run(heli._state().crew.spawnT - core.scheduler.time() + 0.5)
    expect(#sounds(Sound.rotorChunk)).toBe(0)
    run(Air.SOURCE_CHECK_S + 0.5)
    expect(engine.audioSources[1].deleted).toBe(true)
    expect(#sounds(Sound.rotorChunk) > 0).toBe(true)
    local info = heli.pogStatus().rotorSound
    expect(info.using).toBe("chunks")
    expect(info.fellBack).toBe("is not playing")
    local warned = false
    for _, e in ipairs(core.log.recent()) do
      warned = warned or (e.level == "warn" and tostring(e.message):find("without direction", 1, true) ~= nil)
    end
    expect(warned).toBe(true)
  end)

  it("falls back at once when the 3D source cannot be made, and stays 3D-only when asked to (source)", function()
    engine.failCreateSource = true
    arrive()
    expect(heli.pogStatus().rotorSound.using).toBe("chunks")
    expect(#sounds(Sound.rotorChunk) > 0).toBe(true)
    core.config.set("heli.rotorSound", "source")
    local n = #sounds(Sound.rotorChunk)
    run(3)
    expect(heli.pogStatus().rotorSound.using).toBe("none")
    expect(heli.pogStatus().rotorSound.failures).toBe(1) -- tried once, not every frame
    expect(#sounds(Sound.rotorChunk)).toBe(n)
  end)

  it("can still try the SFXEmitter (emitter), now in a source group and started explicitly", function()
    core.config.set("heli.rotorSound", "emitter")
    arrive()
    local list = objects("SFXEmitter")
    expect(#list).toBe(1)
    local em = list[1]
    expect(em.upcasts).toBe(1)
    expect(em.transform.identity).toBe(true)
    expect(em.playing).toBe(true)
    expect(em.fields.fileName).toBe(Sound.dir .. Sound.rotorLoop)
    expect(em.fields.is3D).toBe("true")
    expect(em.fields.sourceGroup).toBe("AudioChannelEnvironment")
    local pos = heli.pogStatus().pos
    expect(math.abs(em.pos.x - pos.x) < 1e-6 and math.abs(em.pos.y - pos.y) < 1e-6).toBe(true)
    expect(#engine.audioSources).toBe(0)
    engine.failCreateClass = { SFXEmitter = true }
    core.config.set("heli.rotorSound", "chunks")
    run(1)
    expect(em.deleted).toBe(true)
  end)

  it("switches its position lights on only in the dark (they cost frame rate and are not seen by day)", function()
    arrive()
    local function lit()
      local n = 0
      for _, l in ipairs(objects("PointLight")) do
        if l.fields.isEnabled == "true" then n = n + 1 end
      end
      return n
    end
    expect(#objects("PointLight")).toBe(3)
    run(3)
    expect(lit()).toBe(0)
    engine.night = true
    run(0.5)
    expect(lit() >= 2).toBe(true) -- red and green, and the strobe now and then
  end)

  it("goes home on low fuel and stays away for the rest of that chase", function()
    core.config.set("heli.fuelMin", 1)
    arrive()
    run(62)
    expect(table.concat(radioKeys(), " ")).toContain("heliBingo")
    run(Crew.DEFAULTS.leaveTimeoutS + 2)
    expect(heli.pogStatus().spawned).toBe(false)
    local n = #chase.radio
    run(30)
    expect(#chase.radio).toBe(n) -- no second launch while the same chase goes on
  end)

  it("removes everything when the mod stops", function()
    arrive()
    heli.pogStop(ctx)
    for _, class in ipairs({ "TSStatic", "SpotLight", "PointLight", "SFXEmitter" }) do
      expect(#objects(class)).toBe(0)
    end
    expect(heli.pogStatus().running).toBe(false)
    heli.pogStart(ctx)
    heli.pogLevelReady(ctx)
  end)

  it("can be called and sent home from the console without a chase (test)", function()
    expect(heli.launch(4)).toBe(true)
    run(12)
    expect(heli.pogStatus().crew.phase).toBe("onStation")
    expect(#chase.sightings).toBe(0) -- a test flight tells the ground units nothing
    local calls = #sounds("heli_pa_")
    expect(heli.megaphone()).toBe(true)
    expect(#sounds("heli_pa_")).toBe(calls + 1)
    expect(heli.dismiss()).toBe(true)
    run(Crew.DEFAULTS.leaveTimeoutS + 2)
    expect(heli.pogStatus().spawned).toBe(false)
  end)

  it("keeps the searchlight on the car at highway speed, a little ahead of it", function()
    car.vel = { x = 0, y = 35, z = 0 } -- 78 mph
    arrive()
    run(5)
    local st = heli._state()
    expect(st.crew.track).toBe("tracking")
    local ahead = st.aim.y - car.pos.y
    expect(ahead >= 0).toBe(true)  -- never trailing the car (it trailed 12 m before)
    expect(ahead < 9).toBe(true)   -- and the car stays inside the spot (radius about 10 m at 150 m)
    expect(math.abs(st.aim.x - car.pos.x) < 2).toBe(true)
  end)

  it("fades the rotor in after it appears and out as it leaves, and is only removed once quiet", function()
    chase.state = { level = 4, state = "pursuit", seen = false }
    run(1)
    run(heli._state().crew.spawnT - 1 + 0.2)
    expect(heli.pogStatus().spawned).toBe(true)
    local fadeIn = heli._state().craft.fade
    expect(fadeIn < 0.2).toBe(true)
    run(5)
    expect(heli._state().craft.fade).toBe(1)
    run(10)
    chase.state = { level = 0, state = "clear", seen = false }
    run(Crew.DEFAULTS.endGraceS + 1)
    expect(heli.pogStatus().crew.phase).toBe("leaving")
    local fading = heli._state().craft.fade
    expect(fading < 1 and fading > 0).toBe(true)
    run(30)
    expect(heli.pogStatus().spawned).toBe(false)
    expect(heli._state().craft.fade == nil or heli._state().craft.fade <= 0.02).toBe(true)
  end)

  it("plays a loudspeaker line as a sound check with no helicopter in the air, and logs every line", function()
    expect(heli.pogStatus().spawned).toBe(false)
    local calls = #sounds("heli_pa_")
    expect(heli.megaphone("pullOver")).toBe(true)
    expect(#sounds("heli_pa_")).toBe(calls + 1)
    expect(engine.messages[#engine.messages]).toContain("loudspeaker")
    local logged = false
    for _, e in ipairs(core.log.recent()) do
      logged = logged or (tostring(e.message):find("loudspeaker: pullOver", 1, true) ~= nil)
    end
    expect(logged).toBe(true)
    for _, e in ipairs(core.log.recent()) do expect(e.level == "warn" and e.tag == "heli").toBe(false) end
    expect(heli.megaphone("noSuchLine")).toBe(true) -- unknown names fall back to the next moving line
  end)

  it("does not relay from a helicopter the engine could not create", function()
    engine.failCreateClass = { TSStatic = true }
    chase.state = { level = 4, state = "pursuit", seen = false }
    run(70)
    expect(heli.pogStatus().spawned).toBe(false)
    expect(#chase.sightings).toBe(0)
    expect(heli.pogStatus().crew.phase).toBe("idle")
  end)

  it("reports what the engine can make (self-test probe)", function()
    local r = heli.probe()
    expect(r.model).toBe(true)
    expect(r.rotor and r.tail and r.light).toBe(true)
    expect(r.move).toBe(true)
    expect(r.aim).toBe(true)
    expect(r.sound).toBe(true)
    expect(r.emitter).toBe(true)
    expect(r.emitterMove).toBe(true)
    for _, class in ipairs({ "TSStatic", "SpotLight", "PointLight", "SFXEmitter" }) do
      expect(#objects(class)).toBe(0) -- cleaned up again
    end
    engine.failCreateClass = { TSStatic = true }
    expect(type(heli.probe().model)).toBe("string")
  end)

  it("does nothing while switched off, and goes home when switched off in flight", function()
    core.config.set("heli.enabled", false)
    chase.state = { level = 5, state = "pursuit", seen = true }
    run(5)
    expect(heli.pogStatus().crew.phase).toBe("idle")
    core.config.set("heli.enabled", true)
    arrive(5)
    expect(heli.pogStatus().crew.phase).toBe("onStation")
    core.config.set("heli.enabled", false)
    run(1)
    expect(heli.pogStatus().crew.phase).toBe("leaving")
  end)
end)
