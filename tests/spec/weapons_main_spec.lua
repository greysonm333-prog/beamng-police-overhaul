local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, main, ctx

local DT = 1 / 60

local function frames(n)
  for _ = 1, n do core.scheduler.update(DT) end
end

-- Run a car's queued chunks against a stand-in pog_ballistics and return the hit requests.
local function requestsTo(id)
  local reqs = {}
  local saved = rawget(_G, "pog_ballistics")
  _G.pog_ballistics = { hit = function(r) reqs[#reqs + 1] = r end, describe = function() end,
    shot = function() end, impactSound = function() end }
  for _, chunk in ipairs(engine.lua[id] or {}) do
    assert(loadstring(chunk))()
  end
  engine.lua[id] = {}
  _G.pog_ballistics = saved
  return reqs
end

before_each(function()
  _G.pog_weapons_gun = nil -- the gun spec leaves its module behind; main's keys must use their own path here
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  _G.pog_weapons_holes = load("lua/ge/extensions/pog/weapons/holes.lua")
  main = load("lua/ge/extensions/pog/weapons/main.lua")
  core.config.defineAll(main.SETTINGS)
  ctx = Fake.context(core, 5)
  engine.camera = { pos = { x = 0, y = -10, z = 1 }, fwd = { x = 0, y = 1, z = 0 }, fov = 65 }
  main.pogStart(ctx)
end)

describe("weapons main: world", function()
  it("flies a camera shot until it drops into the ground, skips and is spent", function()
    expect(main.fireFromCamera()).toBe(1)
    expect(main.pogStatus().inFlight).toBe(1)
    frames(400)
    local st = main.pogStatus()
    expect(st.inFlight).toBe(0)
    expect(st.stats.worldHits >= 1).toBeTruthy()
    expect(st.holes.worldHoles >= 1).toBeTruthy()
  end)

  it("stops in a wall it hits head-on and draws the hole as a decal", function()
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    main.fireFromCamera()
    frames(10)
    local st = main.pogStatus()
    expect(st.stats.worldHits).toBe(1)
    expect(st.stats.stops).toBe(1)
    expect(#engine.decals > 0).toBeTruthy()
    local d = engine.decals[#engine.decals]
    expect(d.position.y).toBeNear(20, 0.01)
    expect(d.normal.y).toBeNear(-1, 1e-6)
    expect(d.texture).toContain("hole_concrete")
  end)

  it("ricochets off the road at a shallow angle and keeps flying", function()
    local d = { x = 0, y = math.cos(math.rad(3)), z = -math.sin(math.rad(3)) }
    main.fire({ origin = { x = 0, y = 0, z = 0.5 }, dir = d, weapon = "rifle", spreadDeg = 0 })
    frames(3)
    local st = main.pogStatus()
    expect(st.stats.ricochets).toBe(1)
    expect(st.inFlight).toBe(1)
  end)

  it("shows a world-hit emitter briefly, then hides it and reuses it instead of creating another", function()
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    main.fireFromCamera()
    frames(8)
    local st = main.pogStatus().stats
    expect(st.fxSpawned).toBe(1)
    expect(st.fxCreated).toBe(1)
    local o = engine.objects[1]
    expect(o.fields.emitter).toBeTruthy()
    expect(o.hidden).toBeFalsy()
    expect(o.active).toBe(true)
    frames(40)
    expect(o.hidden).toBe(true)
    -- hiding alone kept emitting in game: it must also be stopped and parked underground
    expect(o.active).toBe(false)
    expect(o.pos.z < -100).toBeTruthy()
    expect(o.deleted).toBe(false)
    main.fireFromCamera()
    frames(8)
    st = main.pogStatus().stats
    expect(st.fxSpawned).toBe(2)
    expect(st.fxCreated).toBe(1) -- reused
    expect(o.hidden).toBe(false)
    main.pogLevelEnd()
    expect(o.deleted).toBe(true)
  end)

  it("creates a few hidden emitters per kind at level load", function()
    main.pogLevelReady()
    expect(main.pogStatus().stats.fxCreated).toBe(3)
    for _, o in ipairs(engine.objects) do
      expect(o.hidden).toBe(true)
      expect(o.active).toBe(false)
      expect(o.pos.z < -100).toBeTruthy()
    end
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    main.fireFromCamera()
    frames(8)
    expect(main.pogStatus().stats.fxCreated).toBe(3)
    expect(main.pogStatus().stats.fxSpawned).toBe(1)
  end)

  it("draws depth-tested spark slivers for a ricochet instead of an emitter, and they go away", function()
    core.config.set("weapons.tracers", false)
    local d = { x = 0, y = math.cos(math.rad(3)), z = -math.sin(math.rad(3)) }
    main.fire({ origin = { x = 0, y = 0, z = 0.5 }, dir = d, weapon = "pistol", spreadDeg = 0 })
    frames(3)
    local st = main.pogStatus().stats
    expect(st.ricochets).toBe(1)
    expect(st.sparks).toBe(1)
    expect(#engine.objects).toBe(0) -- no emitter for sparks
    local function tris()
      local n = 0
      for _, e in ipairs(engine.draws) do
        if e[1] == "tri" then n = n + 1; expect(e[6]).toBe(true) end
        expect(e[1] ~= "line").toBeTruthy() -- no undepth-tested lines (run 8: seen through walls)
      end
      return n
    end
    engine.draws = {}
    frames(1)
    expect(tris() >= 6).toBeTruthy()
    frames(30)
    main.pogStatus()
    engine.draws = {}
    frames(1)
    expect(tris()).toBe(0)
  end)

  it("puts a world hit where the round hit, not where a stray surface probe landed (run 8)", function()
    core.config.set("weapons.tracers", false)
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    local real = _G.pog_adapter.castRaySurface
    _G.pog_adapter.castRaySurface = function()
      return { pos = { x = 30, y = 80, z = 5 }, normal = { x = 0, y = -1, z = 0 } }
    end
    main.fire({ origin = { x = 0, y = 0, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "pistol", spreadDeg = 0 })
    frames(5)
    _G.pog_adapter.castRaySurface = real
    engine.decals = {}
    frames(1)
    expect(#engine.decals >= 1).toBeTruthy()
    expect(engine.decals[1].position.y).toBeNear(20, 0.05)
    expect(engine.decals[1].position.x).toBeNear(0, 0.05)
  end)

  it("gives up on world effects after repeated failures", function()
    engine.failCreateObject = true
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    for _ = 1, 4 do
      main.fireFromCamera()
      frames(8)
    end
    expect(main.pogStatus().fxDisabled).toBe(true)
  end)

  it("plays a world impact sound, quieter with distance, and none far away", function()
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    main.fireFromCamera()
    frames(8)
    expect(#engine.sounds).toBe(1)
    local near = engine.sounds[1]
    expect(near.channel).toBe("AudioGui")
    expect(near.event).toContain("impact")
    engine.sounds = {}
    engine.planes = { { p = { x = 0, y = 60, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    main.fire({ origin = { x = 0, y = -9, z = 1.5 }, dir = { x = 0, y = 1, z = 0 }, spreadDeg = 0 })
    frames(20)
    expect(#engine.sounds).toBe(1)
    expect(engine.sounds[1].volume < near.volume).toBeTruthy()
    engine.sounds = {}
    core.config.set("weapons.impactSounds", false)
    main.fireFromCamera()
    frames(20)
    expect(#engine.sounds).toBe(0)
  end)

  it("cracks once when a supersonic round passes close to the camera", function()
    -- a rifle round fired from 100 m ahead toward a point 2 m beside the camera
    core.config.set("weapons.weapon", "rifle")
    engine.sounds = {}
    main.fire({ origin = { x = 0, y = 90, z = 1 }, dir = { x = 2 / 100, y = -1, z = 0 }, spreadDeg = 0 })
    frames(30)
    local cracks = 0
    for _, snd in ipairs(engine.sounds) do if snd.pitch > 2 then cracks = cracks + 1 end end
    expect(cracks).toBe(1)
    expect(main.pogStatus().stats.nearMisses).toBe(1)
  end)

  it("makes no crack for subsonic rounds or for the player's own shots", function()
    core.config.set("weapons.weapon", "pistol40") -- 300 m/s
    main.fire({ origin = { x = 0, y = 90, z = 1 }, dir = { x = 2 / 100, y = -1, z = 0 }, spreadDeg = 0 })
    core.config.set("weapons.weapon", "rifle")
    main.fireFromCamera()
    frames(30)
    expect(main.pogStatus().stats.nearMisses).toBe(0)
  end)

  it("does not move rounds while physics is paused", function()
    engine.physicsRunning = false
    main.fireFromCamera()
    frames(30)
    expect(main.pogStatus().inFlight).toBe(1)
    expect(main.pogStatus().stats.worldHits).toBe(0)
  end)

  it("fires nine pellets for buckshot", function()
    main.fire({ origin = { x = 0, y = 0, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "shotgun" })
    expect(main.pogStatus().inFlight).toBe(9)
    expect(main.pogStatus().stats.shots).toBe(1)
  end)

  it("drops the oldest rounds beyond the cap", function()
    core.config.set("weapons.maxBullets", 3)
    for _ = 1, 5 do main.fireFromCamera() end
    expect(main.pogStatus().inFlight).toBe(3)
    expect(main.pogStatus().stats.dropped).toBe(2)
  end)
end)

describe("weapons main: shooter steadiness", function()
  it("multiplies the weapon's own spread by spreadScale, but leaves an explicit spread alone", function()
    local o, d = { x = 0, y = 0, z = 50 }, { x = 0, y = 1, z = 0 }
    main.fire({ origin = o, dir = d, weapon = "pistol" })
    local base = main.uiState().spreadDeg
    frames(120) -- recoil bloom settles
    main.fire({ origin = o, dir = d, weapon = "pistol", spreadScale = 3 })
    expect(main.uiState().spreadDeg).toBeNear(base * 3, base * 0.05)
    main.fire({ origin = o, dir = d, weapon = "pistol", spreadDeg = 0.5, spreadScale = 3 })
    expect(main.uiState().spreadDeg).toBe(0.5)
  end)
end)

describe("weapons main: cars", function()
  local car

  before_each(function()
    car = engine.addVehicle({ pos = { x = 0, y = 10, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    local veh = engine.vehicle(car)
    veh.nodes = { [101] = { x = 0, y = 8, z = 0.5 },
      [102] = { x = 1, y = 8, z = 0.5 }, [103] = { x = 0, y = 8, z = 1.5 } }
    core.scheduler.update(0.6) -- refresh the vehicle list
  end)

  it("hands a round that enters a car's box to that car's VM", function()
    main.fireFromCamera()
    frames(3)
    local reqs = requestsTo(car)
    expect(#reqs).toBe(1)
    local r = reqs[1]
    expect(r.id).toBe(1)
    expect(r.dir.y).toBeNear(1, 0.01)
    expect(r.length > 4).toBeTruthy()
    expect(r.mass > 0 and r.diameter > 0 and r.speed > 300).toBeTruthy()
    expect(r.settings.dentScale).toBe(1)
    -- side windows stand six rounds by default (Greyson, first run): hits and energy budget go to the car
    expect(r.settings.sideGlassMinHits).toBe(6)
    expect(r.settings.sideGlassShatterJ).toBe(3000)
    expect(r.vehPos.y).toBe(10)
    expect(main.pogStatus().pending).toBe(1)
  end)

  it("records car holes but draws no car decals by default (invisible on cars in 0.40.6, ~2 ms)", function()
    main.fireFromCamera()
    frames(3)
    local r = requestsTo(car)[1]
    main.onVehicleResult({ id = r.id, vehId = car, ok = true, stopped = true, ms = 0.4,
      crossings = { { pos = { x = 0.2, y = 8, z = 0.8 }, kind = "steel", result = "stop", speedIn = 350,
        speedOut = 0 } },
      holes = { { nodes = { 101, 102, 103 }, bary = { 0.5, 0.25, 0.25 }, kind = "steel", normalSign = 1 } } })
    engine.decals = {}
    frames(2)
    expect(main.pogStatus().holes.carHoles).toBe(1)
    expect(#engine.decals).toBe(0)
  end)

  it("draws car holes as small shapes anchored to the car's nodes, only facing the camera", function()
    main.fireFromCamera()
    frames(3)
    local r = requestsTo(car)[1]
    local function result(id, sign)
      main.onVehicleResult({ id = id, vehId = car, ok = true, stopped = true, ms = 0.4,
        crossings = { { pos = { x = 0.2, y = 8, z = 0.8 }, kind = "steel", result = "stop", speedIn = 350,
          speedOut = 0 } },
        holes = { { nodes = { 101, 102, 103 }, bary = { 0.5, 0.25, 0.25 }, kind = "steel", normalSign = sign } } })
    end
    result(r.id, 1)
    local function tris()
      engine.draws = {}
      frames(1)
      local n = 0
      for _, d in ipairs(engine.draws) do if d[1] == "tri" then n = n + 1 end end
      return n
    end
    local facing = tris()
    if facing > 0 then
      core.config.set("weapons.carHoleRing", true)
      expect(tris()).toBe(36) -- with the chipped ring: 6 hole + 12 ring triangles, both windings
      core.config.set("weapons.carHoleRing", false)
      core.config.set("weapons.carHoleMaxDrawn", 0)
      expect(tris()).toBe(0) -- over the per-frame budget
      core.config.set("weapons.carHoleMaxDrawn", 40)
      core.config.set("weapons.carHoleDrawDistance", 5)
      expect(tris()).toBe(0) -- the car is further than the car-hole draw distance
      core.config.set("weapons.carHoleDrawDistance", 30)
    end
    main.clearHoles()
    main.fireFromCamera()
    frames(3)
    result(requestsTo(car)[1].id, -1)
    local other = tris()
    -- one of the two sides faces the camera: 6 hole triangles, both windings (ring off by default)
    expect(math.max(facing, other)).toBe(12)
    expect(math.min(facing, other)).toBe(0)
    expect(main.pogStatus().stats.holesDrawn).toBe(other > 0 and 1 or 0)
    core.config.set("weapons.carHoleShapes", false)
    expect(tris()).toBe(0)
  end)

  it("stops the round and anchors the hole to the car's nodes when the car reports a stop", function()
    core.config.set("weapons.carHoleDecals", true)
    main.fireFromCamera()
    frames(3)
    local r = requestsTo(car)[1]
    main.onVehicleResult({ id = r.id, vehId = car, ok = true, stopped = true, ms = 0.4,
      crossings = { { pos = { x = 0.2, y = 8, z = 0.8 },
        kind = "steel", result = "stop", speedIn = 350, speedOut = 0 } },
      holes = { { nodes = { 101, 102, 103 }, bary = { 0.5, 0.25, 0.25 }, kind = "steel", normalSign = 1 } },
      effects = { { type = "dent" } } })
    local st = main.pogStatus()
    expect(st.inFlight).toBe(0)
    expect(st.stats.vehicleHits).toBe(1)
    expect(st.holes.carHoles).toBe(1)
    engine.decals = {}
    frames(1)
    expect(#engine.decals).toBe(1)
    local d = engine.decals[1]
    expect(d.position.x).toBeNear(0.25, 1e-9)
    expect(d.position.z).toBeNear(0.75, 1e-9)
    expect(d.texture).toContain("hole_metal")
    -- the hole follows the car
    local veh = engine.vehicle(car)
    for _, p in pairs(veh.nodes) do p.x = p.x + 2 end
    engine.decals = {}
    frames(1)
    expect(engine.decals[1].position.x).toBeNear(2.25, 1e-9)
  end)

  it("removes a pane's holes when the pane breaks, and adds none for the breaking round", function()
    local hole = { nodes = { 101, 102, 103 }, bary = { 0.5, 0.25, 0.25 }, kind = "windshield", group = "windshield",
      normalSign = 1 }
    local crossing = { pos = { x = 0.2, y = 8, z = 0.8 }, kind = "windshield", result = "stop", speedIn = 300,
      speedOut = 0 }
    for _ = 1, 2 do
      main.fireFromCamera()
      frames(3)
      local r = requestsTo(car)[1]
      main.onVehicleResult({ id = r.id, vehId = car, ok = true, stopped = true, crossings = { crossing },
        holes = { hole }, effects = {} })
    end
    expect(main.pogStatus().holes.carHoles).toBe(2)
    main.fireFromCamera()
    frames(3)
    local r = requestsTo(car)[1]
    main.onVehicleResult({ id = r.id, vehId = car, ok = true, stopped = true, crossings = { crossing },
      holes = { hole }, effects = { { type = "breakGroup", group = "windshield", kind = "windshield" } } })
    expect(main.pogStatus().holes.carHoles).toBe(0)
  end)

  it("flies on from the exit point and ignores the car it just left", function()
    main.fireFromCamera()
    frames(3)
    local r = requestsTo(car)[1]
    main.onVehicleResult({ id = r.id, vehId = car, ok = true, stopped = false,
      crossings = { { pos = { x = 0, y = 8, z = 1 },
        kind = "steel", result = "penetrate", speedIn = 350, speedOut = 300 } },
      holes = {}, exit = { pos = { x = 0, y = 12.6, z = 1 }, dir = { x = 0, y = 1, z = 0 }, speed = 300 } })
    expect(main.pogStatus().inFlight).toBe(1)
    expect(main.pogStatus().pending).toBe(0)
    frames(2)
    expect(#requestsTo(car)).toBe(0)
  end)

  it("counts a car that never answers as a miss and flies on", function()
    main.fireFromCamera()
    frames(3)
    requestsTo(car)
    frames(40)
    local st = main.pogStatus()
    expect(st.stats.timeouts).toBe(1)
    expect(st.pending).toBe(0)
  end)

  it("ignores the shooter's own car and fires from vehicle to vehicle", function()
    local shooter = engine.addVehicle({ pos = { x = 0, y = -20, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    core.scheduler.update(0.6)
    expect(main.fireFromVehicle(shooter, car)).toBe(1)
    frames(5)
    expect(#requestsTo(shooter)).toBe(0)
    expect(#requestsTo(car)).toBe(1)
  end)

  it("a round passes the cars it was told to ignore (police rounds and other police cars)", function()
    local shooter = engine.addVehicle({ pos = { x = 0, y = -20, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    local other = engine.addVehicle({ pos = { x = 0, y = -5, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    core.scheduler.update(0.6)
    expect(main.fireFromVehicle(shooter, car, "pistol", { ignoreIds = { other } })).toBe(1)
    frames(5)
    expect(#requestsTo(other)).toBe(0)
    expect(#requestsTo(car)).toBe(1)
  end)

  it("passes a police officer's spread and tag on from vehicle to vehicle", function()
    local shooter = engine.addVehicle({ pos = { x = 0, y = -20, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    core.scheduler.update(0.6)
    local shots = {}
    core.events.on("weapons.shot", function(p) shots[#shots + 1] = p end)
    main.fireFromVehicle(shooter, car, "pistol", { spreadScale = 2, tag = "police:Adam-12" })
    expect(shots[1].tag).toBe("police:Adam-12")
    expect(shots[1].shooterId).toBe(shooter)
    expect(main.uiState().spreadDeg).toBeNear(0.35 * 2, 0.35 * 2 * 0.5) -- base spread (bloom may add)
  end)

  it("plays the gunshot at the shooter's car and nowhere else", function()
    local shooter = engine.addVehicle({ pos = { x = 0, y = -20, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    core.scheduler.update(0.6)
    main.fireFromVehicle(shooter, car)
    local shots = {}
    local savedExt = rawget(_G, "pog_ballistics")
    _G.pog_ballistics = { hit = function() end,
      shot = function(...) shots[#shots + 1] = { ... } end }
    for _, chunk in ipairs(engine.lua[shooter] or {}) do assert(loadstring(chunk))() end
    _G.pog_ballistics = savedExt
    expect(#shots).toBe(1)
    expect(shots[1][1]).toContain("event:>")
    expect(shots[1][3]).toBe(1.6) -- placeholder pitch for the pistol
    expect(shots[1][4]).toBe("pistol") -- the car plays this weapon's own file
    expect(shots[1][5]).toBe(false)    -- not fired from inside the camera's car
    expect(shots[1][6]).toBe(true)     -- weapons.gunSoundFiles default
    core.config.set("weapons.shotSound", false)
    engine.lua[shooter] = {}
    main.fireFromVehicle(shooter, car)
    expect(#(engine.lua[shooter] or {})).toBe(0)
  end)

  it("drops a car's holes when the car resets", function()
    main.fireFromCamera()
    frames(3)
    local r = requestsTo(car)[1]
    main.onVehicleResult({ id = r.id, vehId = car, ok = true, stopped = true,
      crossings = { { pos = { x = 0, y = 8, z = 1 }, kind = "steel", result = "stop", speedIn = 350, speedOut = 0 } },
      holes = { { nodes = { 101, 102, 103 }, bary = { 0.4, 0.3, 0.3 }, kind = "steel" } } })
    main.onVehicleReset(car)
    expect(main.pogStatus().holes.carHoles).toBe(0)
  end)

  it("leaves a shattered window to the vanilla break (no meshes hidden)", function()
    main.fireFromCamera()
    frames(3)
    local r = requestsTo(car)[1]
    main.onVehicleResult({ id = r.id, vehId = car, ok = true, stopped = true,
      crossings = { { pos = { x = 0, y = 8, z = 1.3 }, kind = "glass", result = "stop", speedIn = 350,
        speedOut = 0, shattered = true } },
      holes = {}, effects = { { type = "glassShatter", kind = "glass", group = "doorglass_RR_break" } } })
    expect(next(engine.vehicle(car).meshAlpha)).toBe(nil)
  end)

  it("treats an error reply as a miss", function()
    main.fireFromCamera()
    frames(3)
    local r = requestsTo(car)[1]
    main.onVehicleResult({ id = r.id, vehId = car, ok = false, error = "boom" })
    local st = main.pogStatus()
    expect(st.stats.vehicleErrors).toBe(1)
    expect(st.stats.lastVehicleError).toBe("boom")
    expect(st.inFlight).toBe(1)
  end)

  it("runs a turret for a few seconds at the weapon's rate", function()
    local shooter = engine.addVehicle({ pos = { x = 0, y = -20, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    core.config.set("weapons.weapon", "rifle")
    main.startTurret(shooter, car, 1)
    frames(90)
    local shots = main.pogStatus().stats.shots
    expect(shots >= 10 and shots <= 14).toBeTruthy() -- 750 rpm for 1 s (one shot per frame at 60 fps)
  end)
end)

describe("weapons main: ui and lifecycle", function()
  it("changes settings and cycles weapons from the app", function()
    expect(main.uiAction("set", { key = "weapons.dentScale", value = 5 })).toBe(true)
    expect(core.config.get("weapons.dentScale")).toBe(5)
    main.uiAction("cycleWeapon")
    expect(core.config.get("weapons.weapon")).toBe("pistol40")
    expect(main.uiAction("nope")).toBe(false)
    local ui = main.uiState()
    expect(ui.running).toBe(true)
    expect(#ui.weapons).toBe(#require("pog_lib/ballistics_data").WEAPON_ORDER)
    expect(#ui.settings > 10).toBeTruthy()
  end)

  it("holds fire for automatic weapons and stops on release", function()
    core.config.set("weapons.weapon", "rifle")
    main.triggerDown("camera")
    frames(30)
    main.triggerUp()
    local n = main.pogStatus().stats.shots
    expect(n > 5).toBeTruthy()
    frames(30)
    expect(main.pogStatus().stats.shots).toBe(n)
  end)

  it("opens the spread while holding automatic fire, and not with bloom switched off", function()
    core.config.set("weapons.weapon", "rifle")
    main.fireFromCamera()
    local first = main.uiState().spreadDeg
    main.triggerDown("camera")
    frames(60)
    main.triggerUp()
    local held = main.uiState().spreadDeg
    expect(first).toBeNear(0.12, 1e-9)
    expect(held > first * 2).toBeTruthy()
    core.config.set("weapons.recoilBloom", false)
    main.fireFromCamera()
    expect(main.uiState().spreadDeg).toBeNear(0.12, 1e-9)
  end)

  it("fires once per press for semi-automatic weapons", function()
    main.triggerDown("camera")
    frames(30)
    main.triggerUp()
    expect(main.pogStatus().stats.shots).toBe(1)
  end)

  it("writes a report with counters and hit details, and again automatically when the level ends", function()
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    main.fireFromCamera()
    frames(10)
    expect(main.uiAction("saveReport")).toBe(true)
    local r = engine.files[main.REPORT_FILE]
    expect(r).toBeTruthy()
    expect(r.stats.shots).toBe(1)
    expect(#r.hits).toBe(1)
    expect(r.hits[1].kind).toBe("world")
    expect(#r.settings > 10).toBeTruthy()
    engine.files[main.REPORT_FILE] = nil
    main.pogLevelEnd()
    expect(engine.files[main.REPORT_FILE].stats.shots).toBe(1)
  end)

  it("writes no report on level end when nothing was fired", function()
    main.pogLevelEnd()
    expect(engine.files[main.REPORT_FILE]).toBeNil()
  end)

  it("draws no tracer on ball rounds by default (realistic)", function()
    core.config.set("weapons.weapon", "pistol")
    main.fireFromCamera()
    frames(4)
    local lines = 0
    for _, d in ipairs(engine.draws) do if d[1] == "line" then lines = lines + 1 end end
    expect(lines).toBe(0)
  end)

  it("draws tracers as the path covered each frame, invisible near the muzzle", function()
    core.config.set("weapons.tracers", true)
    core.config.set("weapons.weapon", "pistol")
    main.fireFromCamera()
    local segs = {}
    for _ = 1, 8 do
      engine.draws = {}
      frames(1)
      for _, d in ipairs(engine.draws) do if d[1] == "line" then segs[#segs + 1] = d end end
    end
    expect(#segs >= 3).toBeTruthy()
    -- consecutive streaks join up: no gaps between frames
    for i = 2, #segs do
      expect(segs[i][2].y).toBeNear(segs[i - 1][3].y, 1e-6)
    end
    -- nothing drawn until the round is 15 m from the muzzle
    local muzzleY = engine.camera.pos.y + 0.6
    expect(segs[1][3].y - muzzleY > 15).toBeTruthy()
    expect(main.tracerAlpha(5)).toBe(0)
    expect(main.tracerAlpha(37.5)).toBeNear(0.5, 1e-9)
    expect(main.tracerAlpha(100)).toBe(1)
  end)

  it("refuses a rate-limited shot sooner than the weapon cycles", function()
    core.config.set("weapons.weapon", "pistol")
    local cam = rawget(_G, "pog_adapter").camera()
    local spec = { origin = cam.pos, dir = cam.fwd, rateLimit = true }
    expect(main.fire(spec)).toBeTruthy()
    local _, why = main.fire(spec)
    expect(why).toBe("cycling")
    frames(30) -- 0.5 s: a pistol cycles in 0.15 s
    expect(main.fire(spec)).toBeTruthy()
  end)

  it("keeps drawing holes when a debug label fails, and logs the failure once", function()
    core.config.set("weapons.debug", true)
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    main.fireFromCamera()
    frames(10)
    local a = rawget(_G, "pog_adapter")
    local savedText = a.drawText
    a.drawText = function() error("broken text") end
    local before = #engine.decals
    frames(10)
    a.drawText = savedText
    expect(#engine.decals > before).toBeTruthy()
    expect(main.pogStatus().stats.lastDrawError).toContain("broken text")
  end)

  it("draws a debug label with a valid background colour", function()
    core.config.set("weapons.debug", true)
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    main.fireFromCamera()
    frames(10)
    local texts = 0
    for _, d in ipairs(engine.draws) do if d[1] == "text" then texts = texts + 1 end end
    expect(texts >= 1).toBeTruthy()
    expect(main.pogStatus().stats.lastDrawError).toBeNil()
  end)

  it("starts a fresh draw task after the scheduler stopped the old one", function()
    main.fireFromCamera()
    frames(1)
    core.scheduler.cancelOwner("weapons") -- same state as a task stopped after repeated errors
    main.fireFromCamera()
    frames(1)
    local names = {}
    for _, t in ipairs(core.scheduler.stats()) do names[t.name] = true end
    expect(names["weapons.draw"]).toBe(true)
    expect(names["weapons.step"]).toBe(true)
  end)

  it("draws a 1 m test decal where the camera points, then stops", function()
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    expect(main.uiAction("decalTest")).toBe(true)
    frames(2)
    local d = engine.decals[#engine.decals]
    expect(d.position.y).toBeNear(20, 0.01)
    expect(d.scale.x).toBeNear(1, 1e-6)
    frames(60 * 16)
    local n = #engine.decals
    frames(5)
    expect(#engine.decals).toBe(n)
  end)

  it("puts a car decal test on the camera side of the player's car", function()
    local id = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    engine.playerId = id
    engine.camera = { pos = { x = 10, y = 0, z = 1.5 }, fwd = { x = -1, y = 0, z = 0 }, fov = 65 }
    expect(main.uiAction("carDecalTest")).toBe(true)
    frames(2)
    local d = engine.decals[#engine.decals]
    expect(d.position.x).toBeNear(1.0, 0.01) -- right side face of a 2 m wide car, towards the camera
    expect(d.normal.x).toBeNear(1, 1e-6)
    expect(d.scale.x).toBeNear(0.5, 1e-6)
    expect(main.pogStatus().stats.carDecalTests).toBe(1)
  end)

  it("autosaves the report every 30 s while there are new hits", function()
    engine.planes = { { p = { x = 0, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    main.fireFromCamera()
    frames(60 * 31)
    local r = engine.files[main.REPORT_FILE]
    expect(r).toBeTruthy()
    expect(r.stats.worldHits).toBe(1)
    local saved = main.pogStatus().stats.reportsSaved
    frames(60 * 31)
    expect(main.pogStatus().stats.reportsSaved).toBe(saved) -- nothing new, no rewrite
  end)

  it("undoes everything on stop", function()
    main.fireFromCamera()
    main.pogStop(ctx)
    expect(main.pogStatus().running).toBe(false)
    expect(main.fireFromCamera()).toBeNil()
    local active = 0
    for _, t in ipairs(core.scheduler.stats and core.scheduler.stats() or {}) do
      if t.owner == "weapons" then active = active + 1 end
    end
    expect(active).toBe(0)
  end)
end)

describe("weapons main: police rounds on the player's car", function()
  local mine, cop

  before_each(function()
    mine = engine.addVehicle({ pos = { x = 0, y = 10, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    cop = engine.addVehicle({ pos = { x = 0, y = -30, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    engine.playerId = mine
    core.scheduler.update(0.6) -- refresh the vehicle list
  end)

  local function shootMine(shooterId)
    main.fire({ origin = { x = 0, y = -10, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "pistol",
      shooterId = shooterId, spreadDeg = 0 })
    frames(3)
    return requestsTo(mine)[1]
  end

  it("asks the player's car for the softer damage rules when someone else's round hits it", function()
    expect(shootMine(cop).settings.profile).toBe("normal")
  end)

  it("follows the weapons.policeDamage setting, and full means no softening", function()
    core.config.set("weapons.policeDamage", "light")
    expect(shootMine(cop).settings.profile).toBe("light")
    core.config.set("weapons.policeDamage", "full")
    expect(shootMine(cop).settings.profile).toBeNil()
  end)

  it("gives full damage to the player's own rounds and to every other car", function()
    main.fire({ origin = { x = 0, y = -10, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "pistol",
      shooterId = mine, hitOwnCar = true, spreadDeg = 0 })
    frames(3)
    expect(requestsTo(mine)[1].settings.profile).toBeNil()
    engine.playerId = cop
    core.scheduler.update(0.6)
    expect(shootMine(nil).settings.profile).toBeNil()      -- `mine` is no longer the player's car
  end)

  local function reply(r, effects, shooterTag)
    main.onVehicleResult({ id = r.id, vehId = mine, ok = true, stopped = true, ms = 0.3, tag = shooterTag,
      crossings = { { pos = { x = 0, y = 8, z = 0.8 }, normal = { x = 0, y = -1, z = 0 }, kind = "steel",
        result = "penetrate", speedIn = 350, speedOut = 200 } }, holes = {}, effects = effects })
  end

  it("tells the driver what a police round hit, worst first", function()
    local r = shootMine(cop)
    reply(r, { { type = "puncture", wheelId = 1 }, { type = "fuelLeak", kind = "fuelTank", holes = 1 } })
    expect(engine.messages[#engine.messages]).toBe("Fuel tank hit: leaking. Tire hit: losing air")
  end)

  it("says nothing for cosmetic hits, for a part that held, or with the messages switched off", function()
    local before = #engine.messages
    reply(shootMine(cop), { { type = "dent" }, { type = "spared", kind = "radiator", hits = 1, needed = 2 } })
    expect(#engine.messages).toBe(before)
    core.config.set("weapons.playerHitMessages", false)
    reply(shootMine(cop), { { type = "engineDamage", device = "mainEngine" } })
    expect(#engine.messages).toBe(before)
  end)

  it("does not repeat the same line while it is still on screen", function()
    reply(shootMine(cop), { { type = "puncture", wheelId = 1 } })
    local n = #engine.messages
    reply(shootMine(cop), { { type = "puncture", wheelId = 2 } })
    expect(#engine.messages).toBe(n)
    frames(60 * 6)
    reply(shootMine(cop), { { type = "puncture", wheelId = 2 } })
    expect(#engine.messages).toBe(n + 1)
  end)

  it("emits weapons.playerHit with the effects so other systems can react", function()
    local got
    core.events.on("weapons.playerHit", function(p) got = p end)
    reply(shootMine(cop), { { type = "engineDamage", device = "mainEngine" } })
    expect(got.vehId).toBe(mine)
    expect(got.shooterId).toBe(cop)
    expect(got.lines).toEqual({ "Engine hit" })
  end)

  it("fires a police test volley at the player's car from beside it", function()
    local n = main.policeTest({ rounds = 6, weapon = "rifle" })
    expect(n).toBe(6)
    frames(200) -- rounds leave one after another
    local reqs = requestsTo(mine)
    expect(#reqs >= 4).toBeTruthy()                 -- most of a 6-round volley from 15 m lands on the car
    for _, r in ipairs(reqs) do expect(r.settings.profile).toBe("normal") end
    expect(main.uiAction("policeTest", 3)).toBe(true)
  end)

  it("refuses the police test without a car to shoot at", function()
    engine.playerId = nil
    local n, err = main.policeTest({})
    expect(n).toBeNil()
    expect(err).toBe("no player car")
  end)
end)

describe("weapons main: debris off car hits", function()
  local car

  before_each(function()
    car = engine.addVehicle({ pos = { x = 0, y = 10, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    engine.vehicle(car).obj.color = { x = 0.5, y = 0.02, z = 0.02, w = 1 }
    core.scheduler.update(0.6) -- refresh the vehicle list
  end)

  local function hitCar(extra)
    main.fireFromCamera()
    frames(3)
    local r = requestsTo(car)[1]
    local reply = { id = r.id, vehId = car, ok = true, stopped = true, ms = 0.3, holes = {}, effects = {},
      crossings = { { pos = { x = 0.2, y = 8, z = 0.8 }, normal = { x = 0, y = -1, z = 0 }, kind = "steel",
        result = "stop", speedIn = 350, speedOut = 0, absorbed = 400 } } }
    for k, v in pairs(extra or {}) do reply[k] = v end
    main.onVehicleResult(reply)
  end

  local function tris()
    local n = 0
    for _, d in ipairs(engine.draws) do if d[1] == "tri" then n = n + 1 end end
    return n
  end

  it("throws paint chips and sparks off a car hit and draws them while they live", function()
    hitCar()
    local n = main.pogStatus().debris
    expect(n >= 5).toBeTruthy()
    engine.draws = {}
    frames(1)
    expect(tris() >= 2 * n).toBeTruthy()             -- each bit drawn from both sides
    frames(90)                                        -- 1.5 s: every bit has landed or burnt out
    expect(main.pogStatus().debris).toBe(0)
    engine.draws = {}
    frames(1)
    expect(tris()).toBe(0)
  end)

  it("adds the exit burst when the round leaves the car again", function()
    hitCar()
    local entryOnly = main.pogStatus().debris
    frames(120)
    local far = { pos = { x = 0.2, y = 12, z = 0.8 }, normal = { x = 0, y = -1, z = 0 }, kind = "steel",
      result = "penetrate", speedIn = 200, speedOut = 120, absorbed = 200 }
    hitCar({ stopped = false, exit = { pos = { x = 0.2, y = 12.1, z = 0.8 }, dir = { x = 0, y = 1, z = 0 },
      speed = 120 }, crossings = { { pos = { x = 0.2, y = 8, z = 0.8 }, normal = { x = 0, y = -1, z = 0 },
        kind = "steel", result = "penetrate", speedIn = 350, speedOut = 200, absorbed = 400 }, far } })
    expect(main.pogStatus().debris > entryOnly).toBeTruthy()
  end)

  it("makes none with weapons.carImpactFx off, or for a hit too far away to see", function()
    core.config.set("weapons.carImpactFx", false)
    hitCar()
    expect(main.pogStatus().debris).toBe(0)
    core.config.set("weapons.carImpactFx", true)
    engine.camera.pos = { x = 0, y = -400, z = 1 }
    frames(2)
    main.onVehicleResult({ id = 999, vehId = car, ok = true }) -- unknown round: ignored
    main.fire({ origin = { x = 0, y = 0, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "pistol", spreadDeg = 0 })
    frames(3)
    local r = requestsTo(car)[1]
    main.onVehicleResult({ id = r.id, vehId = car, ok = true, stopped = true, holes = {}, effects = {},
      crossings = { { pos = { x = 0.2, y = 8, z = 0.8 }, normal = { x = 0, y = -1, z = 0 }, kind = "steel",
        result = "stop", speedIn = 350, speedOut = 0, absorbed = 400 } } })
    expect(main.pogStatus().debris).toBe(0)
  end)

  it("drops the debris when the level ends", function()
    hitCar()
    main.pogLevelEnd()
    expect(main.pogStatus().debris).toBe(0)
  end)
end)

describe("weapons main: impact sound files", function()
  local mine, other

  -- Run the queued chunks of a car against a stand-in pog_ballistics; returns hit requests and sound calls.
  local function callsTo(id)
    local hits, played = {}, {}
    local saved = rawget(_G, "pog_ballistics")
    _G.pog_ballistics = { hit = function(r) hits[#hits + 1] = r end, describe = function() end,
      shot = function() end,
      impactSound = function(name, volume, pitch, inside)
        played[#played + 1] = { name = name, volume = volume, pitch = pitch, inside = inside }
      end }
    for _, chunk in ipairs(engine.lua[id] or {}) do assert(loadstring(chunk))() end
    engine.lua[id] = {}
    _G.pog_ballistics = saved
    return hits, played
  end

  before_each(function()
    mine = engine.addVehicle({ pos = { x = 0, y = 10, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    other = engine.addVehicle({ pos = { x = 30, y = 10, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    engine.playerId = mine
    core.scheduler.update(0.6) -- refresh the vehicle list
  end)

  it("asks a car to play the mod's impact files, the cabin version only for the car the camera sits in", function()
    engine.camera.inside = true
    main.fire({ origin = { x = 0, y = -10, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "pistol", spreadDeg = 0 })
    main.fire({ origin = { x = 30, y = -10, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "pistol",
      spreadDeg = 0 })
    frames(3)
    local toMine, toOther = callsTo(mine), callsTo(other)
    expect(toMine[1].settings.impactFiles).toBe(true)
    expect(toMine[1].settings.listenerInside).toBe(true)
    expect(toOther[1].settings.impactFiles).toBe(true)
    expect(toOther[1].settings.listenerInside).toBe(false)
  end)

  it("says outside when the camera is not in the car, and no files with the setting off", function()
    engine.camera.inside = false
    core.config.set("weapons.impactSoundFiles", false)
    main.fire({ origin = { x = 0, y = -10, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "pistol", spreadDeg = 0 })
    frames(3)
    local toMine = callsTo(mine)
    expect(toMine[1].settings.impactFiles).toBe(false)
    expect(toMine[1].settings.listenerInside).toBe(false)
  end)

  it("plays a world hit through the player's car as the mod's own sound, quieter with distance", function()
    engine.planes = { { p = { x = -20, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    engine.sounds = {}
    main.fire({ origin = { x = -20, y = -10, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "pistol",
      spreadDeg = 0 })
    frames(10)
    local _, played = callsTo(mine)
    expect(#played).toBe(1)
    expect(played[1].name).toBe("world")
    expect(played[1].volume > 0.02 and played[1].volume < 0.6).toBeTruthy()
    expect(played[1].inside).toBe(false)
    expect(#engine.sounds).toBe(0)                    -- not the placeholder event as well
  end)

  it("plays a ricochet off the road as the whine", function()
    local d = { x = 0, y = math.cos(math.rad(3)), z = -math.sin(math.rad(3)) }
    main.fire({ origin = { x = -20, y = 0, z = 0.5 }, dir = d, weapon = "rifle", spreadDeg = 0 })
    frames(3)
    local _, played = callsTo(mine)
    expect(played[1].name).toBe("ricochet")
  end)

  it("snaps when a supersonic round passes the camera", function()
    engine.camera = { pos = { x = 0, y = -10, z = 1 }, fwd = { x = 0, y = 1, z = 0 }, fov = 65 }
    main.fire({ origin = { x = 2, y = -60, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "rifle", spreadDeg = 0,
      shooterId = other, ignoreIds = { mine } })
    frames(8)
    local _, played = callsTo(mine)
    local snaps = 0
    for _, s in ipairs(played) do if s.name == "snap" then snaps = snaps + 1 end end
    expect(snaps).toBe(1)
  end)

  it("keeps the placeholder events with the setting off", function()
    core.config.set("weapons.impactSoundFiles", false)
    engine.planes = { { p = { x = -20, y = 20, z = 0 }, n = { x = 0, y = -1, z = 0 } } }
    engine.sounds = {}
    main.fire({ origin = { x = -20, y = -10, z = 1 }, dir = { x = 0, y = 1, z = 0 }, weapon = "pistol",
      spreadDeg = 0 })
    frames(10)
    local _, played = callsTo(mine)
    expect(#played).toBe(0)
    expect(#engine.sounds).toBe(1)
  end)
end)
