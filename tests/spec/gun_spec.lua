local Fake = require("fake_engine")
local load = require("modfile")
local D = require("pog_lib/ballistics_data")

local engine, core, gun, main, ctx, car

local DT = 1 / 60

local function frames(n)
  for _ = 1, n do core.scheduler.update(DT) end
end

-- Calls queued to a car (chunks) -> list of { fn = name, args = {...} } via a stand-in pog_ballistics.
local function callsTo(id)
  local calls = {}
  local saved = rawget(_G, "pog_ballistics")
  local stub = {}
  setmetatable(stub, { __index = function(_, fn)
    return function(...) calls[#calls + 1] = { fn = fn, args = { ... } } end
  end })
  _G.pog_ballistics = stub
  for _, chunk in ipairs(engine.lua[id] or {}) do
    assert(loadstring(chunk))()
  end
  engine.lua[id] = {}
  _G.pog_ballistics = saved
  return calls
end

local function named(calls, fn)
  local out = {}
  for _, c in ipairs(calls) do if c.fn == fn then out[#out + 1] = c end end
  return out
end

before_each(function()
  _G.pog_weapons_main, _G.pog_weapons_gun = nil, nil
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  _G.pog_weapons_holes = load("lua/ge/extensions/pog/weapons/holes.lua")
  main = load("lua/ge/extensions/pog/weapons/main.lua")
  _G.pog_weapons_main = main
  gun = load("lua/ge/extensions/pog/weapons/gun.lua")
  _G.pog_weapons_gun = gun
  core.config.defineAll(main.SETTINGS)
  core.config.defineAll(gun.SETTINGS)
  ctx = Fake.context(core, 5)
  car = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
  engine.playerId = car
  -- driver's eye, left of centre, looking forward
  engine.camera = { pos = { x = -0.4, y = 0.2, z = 1.2 }, fwd = { x = 0, y = 1, z = 0 }, fov = 65, inside = true }
  main.pogStart(ctx)
  gun.pogStart(ctx)
end)

describe("player gun: ammo and reload", function()
  it("uses a round per shot, kicks the reticle up and reloads when empty", function()
    core.config.set("weapons.weapon", "shotgun") -- 6 rounds, 2.0 s reload
    for _ = 1, 6 do expect(gun.fire()).toBeTruthy() end
    expect(gun.uiState().ammo).toBe(0)
    local _, why = gun.fire()
    expect(why).toBe("empty")
    expect(gun.uiState().reloading > 1.5).toBeTruthy()
    local _, busy = gun.fire()
    expect(busy).toBe("reloading")
    frames(60 * 2 + 5)
    expect(gun.uiState().reloading).toBe(nil)
    expect(gun.uiState().ammo).toBe(D.HANDLING.shotgun.magazine)
    expect(gun.pogStatus().stats.reloads).toBe(1)
  end)

  it("has endless rounds with ammo off", function()
    core.config.set("gun.ammo", false)
    core.config.set("weapons.weapon", "shotgun")
    for _ = 1, 10 do expect(gun.fire()).toBeTruthy() end
    expect(gun.uiState().ammo).toBe(nil)
  end)

  it("plays a quiet brass sound shortly after a shot", function()
    gun.fire()
    local before = #engine.sounds
    frames(60)
    local brass = engine.sounds[#engine.sounds]
    expect(#engine.sounds > before).toBeTruthy()
    expect(brass.volume < 0.2).toBeTruthy()
  end)
end)

describe("player gun: shooting from the cabin", function()
  it("fires from the eye in first person and lets the round hit its own car", function()
    local seen
    local real = main.fire
    main.fire = function(spec) seen = spec; return real(spec) end
    gun.fire()
    main.fire = real
    expect(seen.hitOwnCar).toBe(true)
    expect(seen.shooterId).toBe(car)
    expect(seen.origin.y).toBeNear(0.25, 0.01)
  end)

  it("fires from the car's roof line in third person and skips its own car", function()
    engine.camera = { pos = { x = 0, y = -8, z = 3 }, fwd = { x = 0, y = 1, z = 0 }, fov = 65, inside = false }
    local seen
    local real = main.fire
    main.fire = function(spec) seen = spec; return real(spec) end
    gun.fire()
    main.fire = real
    expect(seen.hitOwnCar).toBe(false)
    expect(seen.origin.y > 2).toBeTruthy() -- out of the front of the box, towards the aim point
  end)

  it("recoil moves the next shot up until the player pulls it back down", function()
    gun.setAim(true)
    frames(2)
    core.config.set("weapons.weapon", "marksman")
    local dirs = {}
    local real = main.fire
    main.fire = function(spec) dirs[#dirs + 1] = spec.dir; return real(spec) end
    gun.fire()
    gun.fire()
    main.fire = real
    expect(dirs[2].z > dirs[1].z + 0.02).toBeTruthy()
  end)
end)

describe("player gun: reticle", function()
  it("draws a reticle every frame while aiming and stops when aim is off", function()
    gun.setAim(true)
    engine.draws = {}
    frames(1)
    local lines = 0
    for _, d in ipairs(engine.draws) do if d[1] == "line" then lines = lines + 1 end end
    expect(lines >= 16).toBeTruthy()
    gun.setAim(false)
    engine.draws = {}
    frames(3)
    expect(#engine.draws).toBe(0)
  end)

  it("asks its own car what blocks the line of fire and shows the answer", function()
    gun.setAim(true)
    frames(2)
    local probes = named(callsTo(car), "probe")
    expect(#probes >= 1).toBeTruthy()
    local req = probes[#probes].args[1]
    expect(req.origin.x).toBeNear(-0.4, 1e-6)
    gun.onProbe({ id = req.id, vehId = car, status = "glass", kind = "glass" })
    expect(gun.uiState().lineOfFire).toBe("glass")
    gun.onProbe({ id = req.id - 1, status = "blocked" }) -- stale reply is ignored
    expect(gun.uiState().lineOfFire).toBe("glass")
  end)

  it("does not probe in third person (the shot starts outside the car)", function()
    engine.camera.inside = false
    gun.setAim(true)
    frames(5)
    expect(#named(callsTo(car), "probe")).toBe(0)
    expect(gun.uiState().lineOfFire).toBe("clear")
  end)
end)

describe("player gun: windows", function()
  local function panesInfo()
    return {
      vehId = car, fwd = { x = 0, y = 1, z = 0 }, up = { x = 0, y = 0, z = 1 },
      panes = {
        { name = "doorglass_FL_break", centre = { x = -0.9, y = 0.3, z = 1.2 }, meshes = { "car_doorglass_FL" } },
        { name = "doorglass_FR_break", centre = { x = 0.9, y = 0.3, z = 1.2 }, meshes = { "car_doorglass_FR" } },
        { name = "doorglass_RL_break", centre = { x = -0.9, y = -0.8, z = 1.2 }, meshes = { "car_doorglass_RL" } },
        { name = "sideglass_R_break", centre = { x = 0.9, y = -1.8, z = 1.2 }, meshes = {} },
      },
    }
  end

  it("asks the car for its windows, then opens the driver window and fades its glass out", function()
    expect(gun.window("driver")).toBe(true)
    expect(#named(callsTo(car), "panes")).toBe(1)
    gun.onPanes(panesInfo())
    local open = named(callsTo(car), "setPaneOpen")
    expect(open[1].args[1]).toBe("doorglass_FL_break")
    expect(open[1].args[2]).toBe(true)
    frames(30)
    expect(engine.vehicle(car).meshAlpha.car_doorglass_FL).toBe(0)
    expect(gun.uiState().openWindows[1]).toBe("doorglass_FL_break")
    -- second press closes it again
    gun.window("driver")
    expect(named(callsTo(car), "setPaneOpen")[1].args[2]).toBe(false)
    frames(30)
    expect(engine.vehicle(car).meshAlpha.car_doorglass_FL).toBe(1)
  end)

  it("picks the passenger window across from the driver", function()
    gun.onPanes(panesInfo())
    gun.window("passenger")
    expect(named(callsTo(car), "setPaneOpen")[1].args[1]).toBe("doorglass_FR_break")
  end)

  it("takes the driver side from where the camera is (right-hand drive)", function()
    engine.camera.pos = { x = 0.4, y = 0.2, z = 1.2 }
    local info = panesInfo()
    expect(gun.choosePane(info, "driver", { x = 0, y = 0, z = 0 }, { pos = engine.camera.pos, inside = true }).name)
      .toBe("doorglass_FR_break")
    expect(gun.choosePane(info, "driver", { x = 0, y = 0, z = 0 }, { pos = { x = 0, y = -9, z = 3 } }).name)
      .toBe("doorglass_FL_break") -- third person: US left-hand drive
  end)

  it("refuses a broken window and forgets windows after a reset", function()
    local info = panesInfo()
    info.panes[1].broken = true
    gun.onPanes(info)
    expect(gun.window("driver")).toBe(false)
    main.onVehicleReset(car)
    gun.window("driver")
    expect(#named(callsTo(car), "panes")).toBe(1) -- asks again
  end)
end)

describe("player gun: lifecycle", function()
  it("undoes everything on stop", function()
    gun.setAim(true)
    gun.pogStop(ctx)
    local active = 0
    for _, t in ipairs(core.scheduler.stats()) do
      if t.owner == "weapons.gun" then active = active + 1 end
    end
    expect(active).toBe(0)
    expect(gun.pogStatus().running).toBe(false)
  end)
end)
