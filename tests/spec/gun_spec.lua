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
  engine.mouseHit = nil
  main.pogStart(ctx)
  gun.pogStart(ctx)
end)

-- main.fire wrapped to record the specs the gun sends
local function recordFire()
  local specs = {}
  local real = main.fire
  main.fire = function(spec)
    specs[#specs + 1] = spec
    return real(spec)
  end
  return specs, function() main.fire = real end
end

local function lineCount()
  local n = 0
  for _, d in ipairs(engine.draws) do if d[1] == "line" then n = n + 1 end end
  return n
end

local function lastProbe()
  local probes = named(callsTo(car), "probe")
  return probes[#probes] and probes[#probes].args[1]
end


describe("player gun: out, ammo, reload, fire rate", function()
  it("does nothing while the gun is put away", function()
    local _, why = gun.fire()
    expect(why).toBe("holstered")
    gun.triggerDown()
    gun.triggerUp()
    expect(gun.pogStatus().stats.shots).toBe(0)
  end)

  it("uses a round per shot and reloads when empty, with the reload heard", function()
    gun.setOut(true)
    core.config.set("weapons.weapon", "shotgun") -- 6 rounds, 70 rpm, 2.0 s reload
    for _ = 1, 6 do
      expect(gun.fire()).toBeTruthy()
      frames(60)
    end
    expect(gun.uiState().ammo).toBe(0)
    local sounds = #engine.sounds
    local _, why = gun.fire()
    expect(why).toBe("empty")
    expect(#engine.sounds > sounds).toBeTruthy() -- dry click + magazine out
    expect(gun.uiState().reloading > 1.5).toBeTruthy()
    local _, busy = gun.fire()
    expect(busy).toBe("reloading")
    frames(60 * 2 + 5)
    expect(gun.uiState().reloading).toBe(nil)
    expect(gun.uiState().ammo).toBe(D.HANDLING.shotgun.magazine)
    expect(gun.pogStatus().stats.reloads).toBe(1)
  end)

  it("reloads on the reload key only when the magazine is not full", function()
    gun.setOut(true)
    expect(gun.reload()).toBe(false)
    gun.fire()
    expect(gun.reload()).toBe(true)
    expect(gun.reload()).toBe(false) -- already reloading
  end)

  it("has endless rounds with ammo off", function()
    core.config.set("gun.ammo", false)
    core.config.set("weapons.weapon", "shotgun")
    gun.setOut(true)
    for _ = 1, 10 do
      expect(gun.fire()).toBeTruthy()
      frames(60)
    end
    expect(gun.uiState().ammo).toBe(nil)
  end)

  it("never fires faster than the weapon cycles, however fast the key is pressed", function()
    core.config.set("weapons.weapon", "marksman") -- 120 rpm: 0.5 s
    gun.setOut(true)
    expect(gun.fire()).toBeTruthy()
    local _, why = gun.fire()
    expect(why).toBe("cycling")
    frames(15)
    expect((gun.fire())).toBe(nil)
    frames(20)
    expect(gun.fire()).toBeTruthy()
    expect(gun.uiState().ammo).toBe(8) -- refused shots cost nothing
  end)

  it("ignores a held key's auto-repeat: one shot per press for semi-automatics", function()
    core.config.set("weapons.weapon", "marksman")
    gun.setOut(true)
    for _ = 1, 10 do
      gun.triggerDown() -- what a held key sends over and over
      frames(10)
    end
    expect(gun.pogStatus().stats.shots).toBe(1)
    gun.triggerUp()
    frames(30)
    gun.triggerDown()
    gun.triggerUp()
    expect(gun.pogStatus().stats.shots).toBe(2)
  end)

  it("fires automatics at their rate while held and stops on release", function()
    core.config.set("weapons.weapon", "rifle") -- 750 rpm, 30 rounds
    gun.setOut(true)
    gun.triggerDown()
    frames(60) -- 1 s: the scheduler fires at most once per frame
    gun.triggerUp()
    local shots = gun.pogStatus().stats.shots
    expect(shots >= 10 and shots <= 31).toBeTruthy()
    frames(30)
    expect(gun.pogStatus().stats.shots).toBe(shots)
  end)

  it("sends the old test fire keys through the gun (ammo counts, gun comes out)", function()
    main.triggerDown("mouse")
    main.triggerUp()
    expect(gun.uiState().out).toBe(true)
    expect(gun.uiState().ammo).toBe(D.HANDLING.pistol.magazine - 1)
  end)

  it("plays a quiet brass sound shortly after a shot", function()
    gun.setOut(true)
    gun.fire()
    local before = #engine.sounds
    frames(60)
    local brass = engine.sounds[#engine.sounds]
    expect(#engine.sounds > before).toBeTruthy()
    expect(brass.volume < 0.2).toBeTruthy()
  end)
end)

describe("player gun: first person", function()
  it("fires from the eye along the reticle and lets the round hit its own car", function()
    gun.setOut(true)
    local specs, restore = recordFire()
    gun.fire()
    restore()
    expect(specs[1].hitOwnCar).toBe(true)
    expect(specs[1].shooterId).toBe(car)
    expect(specs[1].rateLimit).toBe(true)
    expect(specs[1].interior).toBe(true) -- the cabin version of the gunshot
    expect(specs[1].origin.y).toBeNear(0.25, 0.01)
  end)

  it("recoil moves the next shot up until the player pulls it back down", function()
    core.config.set("weapons.weapon", "marksman")
    gun.setOut(true)
    frames(2)
    local specs, restore = recordFire()
    gun.fire()
    frames(31) -- the next round chambers; recoil has not fully settled
    gun.fire()
    restore()
    expect(specs[2].dir.z > specs[1].dir.z + 0.005).toBeTruthy()
  end)

  it("draws a reticle every frame while out and nothing once put away", function()
    gun.setOut(true)
    engine.draws = {}
    frames(1)
    expect(lineCount() >= 16).toBeTruthy()
    gun.setOut(false)
    engine.draws = {}
    frames(3)
    expect(#engine.draws).toBe(0)
  end)

  it("shows a muzzle flash for a moment after a shot", function()
    gun.setOut(true)
    frames(1)
    engine.draws = {}
    frames(1)
    local plain = lineCount()
    gun.fire()
    engine.draws = {}
    frames(1)
    expect(lineCount() > plain).toBeTruthy()
  end)

  it("asks its own car about the line of fire from the camera", function()
    gun.setOut(true)
    frames(2)
    local req = lastProbe()
    expect(req.origin.x).toBeNear(-0.4, 1e-6)
    expect(req.target).toBe(nil)
    gun.onProbe({ id = req.id, vehId = car, mode = "fp", status = "glass", kind = "glass" })
    expect(gun.uiState().lineOfFire).toBe("glass")
  end)

  it("greys out and refuses to fire only after two blocked answers in a row", function()
    gun.setOut(true)
    frames(2)
    local req = lastProbe()
    gun.onProbe({ id = req.id, mode = "fp", status = "blocked", kind = "windshield" })
    expect(gun.uiState().lineOfFire).toBe("clear") -- one grey answer (a pillar edge) is not trusted yet
    expect(gun.fire()).toBeTruthy()
    gun.onProbe({ id = req.id, mode = "fp", status = "blocked", kind = "windshield" })
    expect(gun.uiState().lineOfFire).toBe("blocked")
    frames(20)
    gun.onProbe({ id = lastProbe().id, mode = "fp", status = "blocked", kind = "windshield" })
    local _, why = gun.fire()
    expect(why).toBe("blocked")
    expect(gun.pogStatus().stats.refused).toBe(1)
    frames(5)
    gun.onProbe({ id = lastProbe().id, mode = "fp", status = "clear" })
    expect(gun.uiState().lineOfFire).toBe("clear")
    expect(gun.fire()).toBeTruthy()
  end)

  it("does not let an old blocked answer stop the gun (no fresh probes, e.g. a dropped reply)", function()
    gun.setOut(true)
    frames(2)
    local req = lastProbe()
    gun.onProbe({ id = req.id, mode = "fp", status = "blocked" })
    gun.onProbe({ id = req.id, mode = "fp", status = "blocked" })
    local saved = rawget(_G, "pog_adapter").callVehicleExtensionEnsure
    rawget(_G, "pog_adapter").callVehicleExtensionEnsure = function() end -- the car stops answering
    frames(30)
    rawget(_G, "pog_adapter").callVehicleExtensionEnsure = saved
    expect(gun.fire()).toBeTruthy()
  end)

  it("never refuses a shot with reticle colours switched off", function()
    core.config.set("gun.reticleColours", false)
    gun.setOut(true)
    frames(2)
    local req = lastProbe()
    gun.onProbe({ id = req.id, mode = "fp", status = "blocked" })
    gun.onProbe({ id = req.id, mode = "fp", status = "blocked" })
    expect(gun.fire()).toBeTruthy()
  end)
end)

describe("player gun: third person", function()
  before_each(function()
    engine.camera = { pos = { x = 0, y = -8, z = 3 }, fwd = { x = 0, y = 1, z = 0 }, fov = 65, inside = false }
    engine.mouseHit = { pos = { x = 6, y = 20, z = 0.8 }, normal = { x = 0, y = -1, z = 0 }, distance = 28 }
  end)

  it("aims at the mouse cursor and asks the car for the best lean origin", function()
    gun.setOut(true)
    frames(2)
    local req = lastProbe()
    expect(req.target.x).toBe(6)
    expect(req.origin).toBe(nil)
    expect(gun.uiState().mode).toBe("tp")
  end)

  it("shoots from the car's chosen lean origin at the cursor, through its own car", function()
    gun.setOut(true)
    frames(2)
    gun.onProbe({ id = lastProbe().id, mode = "tp", status = "clear", lean = 0.3,
      originRel = { x = -0.9, y = 0.2, z = 1.25 } })
    local specs, restore = recordFire()
    gun.fire()
    restore()
    local carPos = rawget(_G, "pog_adapter").position(car)
    expect(specs[1].origin.x).toBeNear(carPos.x - 0.9, 1e-6)
    expect(specs[1].hitOwnCar).toBe(true)
    expect(specs[1].interior).toBe(false) -- third person hears the outside version
    local d = specs[1].dir
    local want = { x = 6 - specs[1].origin.x, y = 20 - specs[1].origin.y, z = 0.8 - specs[1].origin.z }
    local l = math.sqrt(want.x ^ 2 + want.y ^ 2 + want.z ^ 2)
    expect(d.x).toBeNear(want.x / l, 1e-6)
    expect(gun.uiState().lean).toBe(0.3)
  end)

  it("falls back to the roof line (missing its own car) when the car gave no origin", function()
    gun.setOut(true)
    local specs, restore = recordFire()
    gun.fire()
    restore()
    expect(specs[1].hitOwnCar).toBe(false)
  end)

  it("forgets a lean origin that is too old (the car moved on)", function()
    gun.setOut(true)
    frames(2)
    gun.onProbe({ id = lastProbe().id, mode = "tp", status = "clear", originRel = { x = -0.9, y = 0.2, z = 1.25 } })
    local saved = rawget(_G, "pog_adapter").callVehicleExtensionEnsure
    rawget(_G, "pog_adapter").callVehicleExtensionEnsure = function() end
    frames(60)
    rawget(_G, "pog_adapter").callVehicleExtensionEnsure = saved
    local specs, restore = recordFire()
    gun.fire()
    restore()
    expect(specs[1].hitOwnCar).toBe(false)
  end)

  it("keeps the last cursor target for a moment over the sky, then has no target", function()
    gun.setOut(true)
    frames(2)
    engine.mouseHit = nil
    frames(10)
    expect(gun.fire()).toBeTruthy()
    frames(70)
    local _, why = gun.fire()
    expect(why).toBe("no target")
  end)

  it("shows no muzzle flash and does not kick the reticle in third person", function()
    gun.setOut(true)
    frames(1)
    engine.draws = {}
    frames(1)
    local plain = lineCount()
    gun.fire()
    engine.draws = {}
    frames(1)
    expect(lineCount()).toBe(plain)
  end)

  it("draws the reticle at the target, larger farther away", function()
    gun.setOut(true)
    engine.draws = {}
    frames(1)
    local maxY = -math.huge
    for _, d in ipairs(engine.draws) do
      if d[1] == "line" then maxY = math.max(maxY, d[2].y) end
    end
    expect(maxY).toBeNear(20, 0.5)
  end)

  it("starts fresh when the view changes: a grey first-person answer does not block third person", function()
    engine.camera = { pos = { x = -0.4, y = 0.2, z = 1.2 }, fwd = { x = 0, y = 1, z = 0 }, fov = 65, inside = true }
    gun.setOut(true)
    frames(2)
    local id = lastProbe().id
    gun.onProbe({ id = id, mode = "fp", status = "blocked" })
    gun.onProbe({ id = id, mode = "fp", status = "blocked" })
    expect(gun.uiState().lineOfFire).toBe("blocked")
    engine.camera = { pos = { x = 0, y = -8, z = 3 }, fwd = { x = 0, y = 1, z = 0 }, fov = 65, inside = false }
    frames(1)
    expect(gun.uiState().lineOfFire).toBe("clear")
    gun.onProbe({ id = id, mode = "fp", status = "blocked" }) -- a late first-person reply
    gun.onProbe({ id = id, mode = "fp", status = "blocked" })
    expect(gun.uiState().lineOfFire).toBe("clear")
  end)
end)

describe("player gun: windows", function()
  local function toggleReq()
    local calls = named(callsTo(car), "toggleWindow")
    return calls[#calls] and calls[#calls].args
  end

  it("asks the car to toggle the driver window and fades the glass it names", function()
    expect(gun.window("driver")).toBe(true)
    local args = toggleReq()
    expect(args[1]).toBe("driver")
    gun.onWindow({ id = args[2], vehId = car, which = "driver", found = true, pane = "doorglass_FL_break",
      open = true, meshes = { "car_doorglass_FL" } })
    frames(30)
    expect(engine.vehicle(car).meshAlpha.car_doorglass_FL).toBe(0)
    expect(gun.uiState().driverOpen).toBe(true)
    gun.window("driver")
    args = toggleReq()
    gun.onWindow({ id = args[2], vehId = car, which = "driver", found = true, pane = "doorglass_FL_break",
      open = false, meshes = { "car_doorglass_FL" } })
    frames(30)
    expect(engine.vehicle(car).meshAlpha.car_doorglass_FL).toBe(1)
    expect(gun.uiState().driverOpen).toBe(false)
  end)

  it("ignores a second press before the car answered, but not after", function()
    expect(gun.window("passenger")).toBe(true)
    expect(gun.window("passenger")).toBe(false)
    local args = toggleReq()
    expect(#named(callsTo(car), "toggleWindow")).toBe(0) -- only the first press reached the car
    gun.onWindow({ id = args[2], vehId = car, which = "passenger", found = true, pane = "p", open = true,
      meshes = { "m" } })
    expect(gun.window("passenger")).toBe(true)
  end)

  it("lets the driver and passenger buttons work independently", function()
    expect(gun.window("driver")).toBe(true)
    expect(gun.window("passenger")).toBe(true)
  end)

  it("says so when there is no window or it is broken, and shows glass it had faded", function()
    gun.window("driver")
    local args = toggleReq()
    gun.onWindow({ id = args[2], vehId = car, which = "driver", found = false })
    expect(engine.messages[#engine.messages]).toContain("No driver window")
    gun.window("driver")
    args = toggleReq()
    gun.onWindow({ id = args[2], vehId = car, which = "driver", found = true, pane = "w", open = true,
      meshes = { "car_w" } })
    frames(30)
    frames(40)
    gun.window("driver")
    args = toggleReq()
    gun.onWindow({ id = args[2], vehId = car, which = "driver", found = true, pane = "w", broken = true,
      meshes = { "car_w" } })
    frames(30)
    expect(engine.messages[#engine.messages]).toContain("broken")
    expect(engine.vehicle(car).meshAlpha.car_w).toBe(1)
    expect(gun.uiState().driverOpen).toBe(false)
  end)

  it("puts faded glass back when the car resets", function()
    gun.window("driver")
    local args = toggleReq()
    gun.onWindow({ id = args[2], vehId = car, which = "driver", found = true, pane = "w", open = true,
      meshes = { "car_w" } })
    frames(30)
    expect(engine.vehicle(car).meshAlpha.car_w).toBe(0)
    main.onVehicleReset(car)
    expect(engine.vehicle(car).meshAlpha.car_w).toBe(1)
    expect(gun.uiState().driverOpen).toBe(false)
  end)
end)

describe("player gun: lifecycle", function()
  it("undoes everything on stop, including faded glass", function()
    gun.setOut(true)
    gun.window("driver")
    local calls = named(callsTo(car), "toggleWindow")
    gun.onWindow({ id = calls[1].args[2], vehId = car, which = "driver", found = true, pane = "w", open = true,
      meshes = { "car_w" } })
    frames(30)
    gun.pogStop(ctx)
    local active = 0
    for _, t in ipairs(core.scheduler.stats()) do
      if t.owner == "weapons.gun" then active = active + 1 end
    end
    expect(active).toBe(0)
    expect(gun.pogStatus().running).toBe(false)
    expect(engine.vehicle(car).meshAlpha.car_w).toBe(1)
  end)
end)
