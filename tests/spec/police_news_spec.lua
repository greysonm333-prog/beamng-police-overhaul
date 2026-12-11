-- pog_police_news: the TV news helicopter against the fake engine (atmosphere only, never helps the police).
local Fake = require("fake_engine")
local load = require("modfile")
local Crew = require("pog_lib/news_crew")
local Model = require("pog_lib/heli_model_data")
local Sound = require("pog_lib/heli_sound_data")

local engine, core, news, ctx, carId, car, chase

local DT = 1 / 60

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

local function newsBody()
  for _, o in ipairs(objects("TSStatic")) do
    if o.fields.shapeName == Model.dir .. Model.newsBody then return o end
  end
end

-- A chase at heat `level` long enough for the news crew to come and be over the car.
local function arrive(level)
  chase.state = { level = level or 5, state = "pursuit", seen = true }
  run(Crew.DEFAULTS.holdS + 1)
  run(news._state().crew.eta + 15)
end

before_each(function()
  if news and ctx then news.pogStop(ctx) end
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
  _G.pog_police_aircraft = load("lua/ge/extensions/pog/police/aircraft.lua")
  local heli = load("lua/ge/extensions/pog/police/heli.lua") -- owns the shared heli.* sound settings
  news = load("lua/ge/extensions/pog/police/news.lua")
  carId, car = engine.addVehicle({ model = "etkc", pos = { x = 0, y = 0, z = 0 } })
  car.vel = { x = 0, y = 30, z = 0 }
  engine.playerId = carId
  engine.night = false
  ctx = Fake.context(core)
  core.config.defineAll(heli.SETTINGS)
  core.config.defineAll(news.SETTINGS)
  news.pogStart(ctx)
  news.pogLevelReady(ctx)
end)

describe("news helicopter", function()
  it("stays away below five stars and for a short burst of heat", function()
    chase.state = { level = 4, state = "pursuit", seen = true }
    run(30)
    expect(news.pogStatus().crew.phase).toBe("idle")
    chase.state = { level = 5, state = "pursuit", seen = true }
    run(Crew.DEFAULTS.holdS - 3)
    chase.state = { level = 4, state = "pursuit", seen = true }
    run(5)
    expect(news.pogStatus().crew.phase).toBe("idle")
    expect(visible()).toBe(0) -- built hidden after the level loaded, nothing shown
  end)

  it("comes to a long high-heat chase out of view, later than the police, and films from high and wide", function()
    chase.state = { level = 5, state = "pursuit", seen = true }
    run(Crew.DEFAULTS.holdS + 1)
    local crew = news._state().crew
    expect(crew.phase).toBe("waiting")
    expect(crew.eta >= Crew.DEFAULTS.etaMinS and crew.eta <= Crew.DEFAULTS.etaMaxS).toBe(true)
    expect(news.pogStatus().spawned).toBe(false)
    run(crew.eta + 15)
    local s = news.pogStatus()
    expect(s.crew.phase).toBe("filming")
    expect(s.spawned).toBe(true)
    expect(s.heightOverPlayerM > 150).toBe(true)
    expect(s.distToPlayerM > 150 and s.distToPlayerM < Crew.DEFAULTS.onSceneM).toBe(true)
    -- off the car's LEFT (it drives +y, so left is -x); the police helicopter flies on its right
    expect(s.pos.x < car.pos.x - 100).toBe(true)
    expect(newsBody() ~= nil).toBe(true)
    -- dispatch tells the units, once and at the lowest priority
    expect(#chase.radio).toBe(1)
    expect(chase.radio[1].key).toBe("newsOverhead")
    expect(chase.radio[1].priority).toBe(1)
  end)

  it("never helps the police: no sightings, no searchlight, no loudspeaker", function()
    engine.night = true
    arrive()
    run(30)
    expect(#chase.sightings).toBe(0)
    expect(#objects("SpotLight")).toBe(0)
    for _, s in ipairs(engine.sounds) do expect(tostring(s.event):find("heli_pa_", 1, true)).toBe(nil) end
  end)

  it("has a rotor sound with a direction that follows it", function()
    arrive()
    expect(#engine.audioSources).toBe(1)
    local src = engine.audioSources[1]
    expect(src.file).toBe(Sound.dir .. Sound.rotorLoop)
    local s = news.pogStatus()
    local cam = engine.camera.pos
    -- it comes from the news helicopter's side of the camera (its left: -x)
    expect(src.pos.x < cam.x).toBe(true)
    expect((s.pos.x - cam.x) * (src.pos.x - cam.x) > 0).toBe(true)
    expect(s.rotorSound.using).toBe("source")
  end)

  it("leaves when the chase is over, removes everything once out of view, and does not return that chase", function()
    arrive()
    chase.state = { level = 0, state = "clear", seen = false }
    run(Crew.DEFAULTS.endGraceS + 1)
    expect(news.pogStatus().crew.phase).toBe("leaving")
    run(Crew.DEFAULTS.leaveTimeoutS + 2)
    expect(news.pogStatus().spawned).toBe(false)
    expect(visible()).toBe(0)
    expect(#objects("TSStatic")).toBe(3) -- kept hidden for the next story
    -- a new big chase brings it again
    arrive()
    expect(news.pogStatus().crew.phase).toBe("filming")
  end)

  it("can be brought and sent home from the console (test) and is switched off by its setting", function()
    expect(news.launch(4)).toBe(true)
    run(20)
    expect(news.pogStatus().crew.phase).toBe("filming")
    expect(news.dismiss()).toBe(true)
    run(Crew.DEFAULTS.leaveTimeoutS + 2)
    expect(news.pogStatus().spawned).toBe(false)
    core.config.set("news.enabled", false)
    chase.state = { level = 5, state = "pursuit", seen = true }
    run(Crew.DEFAULTS.holdS + Crew.DEFAULTS.etaMaxS + 5)
    expect(news.pogStatus().crew.phase).toBe("idle")
  end)

  it("removes everything when the mod stops", function()
    arrive()
    news.pogStop(ctx)
    for _, class in ipairs({ "TSStatic", "PointLight", "SFXEmitter" }) do expect(#objects(class)).toBe(0) end
    expect(news.pogStatus().running).toBe(false)
    news.pogStart(ctx)
    news.pogLevelReady(ctx)
  end)
end)
