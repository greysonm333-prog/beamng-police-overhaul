local Fake = require("fake_engine")
local load = require("modfile")
local D = require("pog_lib/ballistics_data")
local DA = require("pog_lib/drive_aim")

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
  _G.pog_weapons_main, _G.pog_weapons_gun, _G.pog_weapons_audio = nil, nil, nil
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
  core.config.set("weapons.tracers", false) -- the muzzle flash checks count triangles; tracers are main's specs
  ctx = Fake.context(core, 5)
  car = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
  engine.playerId = car
  -- driver's eye, left of centre (left-hand drive), looking out of the driver window (-x)
  engine.camera = { pos = { x = -0.4, y = 0.2, z = 1.2 }, fwd = { x = -1, y = 0, z = 0 }, fov = 65, inside = true }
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

local function triCount()
  local n = 0
  for _, d in ipairs(engine.draws) do if d[1] == "tri" then n = n + 1 end end
  return n
end

local function near(a, b, tol)
  return math.abs(a - b) <= (tol or 1e-6)
end

local function look(pos, fwd, inside)
  local l = math.sqrt(fwd.x ^ 2 + fwd.y ^ 2 + fwd.z ^ 2)
  engine.camera = { pos = pos, fwd = { x = fwd.x / l, y = fwd.y / l, z = fwd.z / l }, fov = 65,
    inside = inside ~= false }
end

-- a wall facing +x or -x at x = at
local function wallAt(at)
  engine.planes = { { p = { x = at, y = 0, z = 0 }, n = { x = at < 0 and 1 or -1, y = 0, z = 0 } } }
end

-- where the round (origin, dir) crosses the plane x = at
local function landsAt(spec, at)
  local t = (at - spec.origin.x) / spec.dir.x
  return { x = at, y = spec.origin.y + spec.dir.y * t, z = spec.origin.z + spec.dir.z * t }
end

local function aimNow()
  frames(3) -- the crosshair updates at 30 Hz
  return gun.aimState()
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
    core.config.set("gun.weapon", "revolver") -- 5 rounds, 220 rpm, 2.2 s reload
    for _ = 1, 5 do
      expect(gun.fire()).toBeTruthy()
      frames(30)
    end
    expect(gun.uiState().ammo).toBe(0)
    local sounds = #engine.sounds
    local _, why = gun.fire()
    expect(why).toBe("empty")
    expect(#engine.sounds > sounds).toBeTruthy() -- dry click + magazine out
    expect(gun.uiState().reloading > 1.5).toBeTruthy()
    expect(gun.aimState().status).toBe("reload")
    local _, busy = gun.fire()
    expect(busy).toBe("reloading")
    frames(math.ceil(60 * D.HANDLING.revolver.reloadS) + 5)
    expect(gun.uiState().reloading).toBe(nil)
    expect(gun.uiState().ammo).toBe(D.HANDLING.revolver.magazine)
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
    core.config.set("gun.weapon", "sawedoff")
    gun.setOut(true)
    for _ = 1, 10 do
      expect(gun.fire()).toBeTruthy()
      frames(60)
    end
    expect(gun.uiState().ammo).toBe(nil)
  end)

  it("never fires faster than the weapon cycles, however fast the key is pressed", function()
    core.config.set("gun.weapon", "revolver") -- 220 rpm: 0.27 s
    gun.setOut(true)
    expect(gun.fire()).toBeTruthy()
    local _, why = gun.fire()
    expect(why).toBe("cycling")
    frames(10)
    expect((gun.fire())).toBe(nil)
    frames(10)
    expect(gun.fire()).toBeTruthy()
    expect(gun.uiState().ammo).toBe(3) -- refused shots cost nothing
  end)

  it("ignores a held key's auto-repeat: one shot per press for semi-automatics", function()
    core.config.set("gun.weapon", "revolver")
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
    core.config.set("gun.weapon", "ak") -- 600 rpm, 30 rounds
    gun.setOut(true)
    gun.triggerDown()
    frames(60) -- 1 s
    gun.triggerUp()
    local shots = gun.pogStatus().stats.shots
    expect(shots >= 8 and shots <= 11).toBeTruthy()
    frames(30)
    expect(gun.pogStatus().stats.shots).toBe(shots)
  end)

  it("sends the old test fire keys through the gun (ammo counts, gun comes out)", function()
    main.triggerDown("mouse")
    main.triggerUp()
    expect(gun.uiState().out).toBe(true)
    expect(gun.uiState().ammo).toBe(D.HANDLING.glock.magazine - 1)
  end)

  it("drops a spent case after every other shot, quietly (Greyson: half the volume, half as often)", function()
    gun.setOut(true)
    local before = #engine.sounds
    for _ = 1, 4 do
      gun.fire()
      frames(60)
    end
    local cases = {}
    for i = before + 1, #engine.sounds do
      if engine.sounds[i].event:find("/hit_brass_small_%d%.ogg$") then cases[#cases + 1] = engine.sounds[i] end
    end
    expect(#cases).toBe(2)
    expect(cases[1].volume < 0.3).toBeTruthy()
  end)
end)

-- Sound files played after now (engine.sounds index from), by name pattern, in order.
local function playedSince(from, pattern)
  local out = {}
  for i = from + 1, #engine.sounds do
    local e = tostring(engine.sounds[i].event)
    if e:find(pattern) then out[#out + 1] = e:match("([%w_]+)%.ogg$") or e end
  end
  return out
end

describe("player gun: handling sounds", function()
  it("reloads an empty Glock with its own recordings: dry trigger, magazine out, in, slide forward", function()
    gun.setOut(true)
    for _ = 1, D.HANDLING.glock.magazine do
      gun.fire()
      frames(10)
    end
    frames(60)
    local from = #engine.sounds
    local _, why = gun.fire()
    expect(why).toBe("empty")
    frames(math.ceil(60 * D.HANDLING.glock.reloadS) + 5)
    expect(table.concat(playedSince(from, "mech_"), ",")).toBe(
      "mech_pistol9_dry,mech_pistol9_out,mech_pistol9_insert,mech_pistol9_rack")
  end)

  it("does not rack the slide on a reload before the magazine ran dry", function()
    gun.setOut(true)
    gun.fire()
    frames(60)
    local from = #engine.sounds
    expect(gun.reload()).toBe(true)
    frames(math.ceil(60 * D.HANDLING.glock.reloadS) + 5)
    expect(table.concat(playedSince(from, "mech_"), ",")).toBe("mech_pistol9_out,mech_pistol9_insert")
  end)

  it("pumps a shotgun after each shot, and the shell drops after the pump", function()
    core.config.set("gun.weapon", "shotgun")
    gun.setOut(true)
    frames(60)
    local from = #engine.sounds
    gun.fire()
    frames(90)
    local list = playedSince(from, "mech_shotgun_pump")
    expect(#list).toBe(1)
    local shells = playedSince(from, "hit_shell_")
    expect(#shells).toBe(1)
  end)

  it("keeps a revolver's cases until the reload, then drops them before loading", function()
    core.config.set("gun.weapon", "revolver")
    gun.setOut(true)
    frames(60)
    local from = #engine.sounds
    gun.fire()
    frames(30)
    gun.fire()
    frames(60)
    expect(#playedSince(from, "hit_brass")).toBe(0)
    from = #engine.sounds
    gun.reload()
    frames(math.ceil(60 * D.HANDLING.revolver.reloadS) + 5)
    local all = playedSince(from, "_")
    local names = {}
    for _, n in ipairs(all) do names[#names + 1] = n:gsub("_%d$", "") end
    expect(table.concat(names, ",")).toBe("mech_revolver_open,hit_brass_small,"
      .. "mech_revolver_load,mech_revolver_load,mech_revolver_close")
  end)

  it("racks the new gun when switching, and a switch stops the reload's sounds", function()
    gun.setOut(true)
    gun.fire()
    frames(60)
    gun.reload()
    frames(5)
    local from = #engine.sounds
    gun.selectWeapon("ar15")
    frames(120)
    expect(table.concat(playedSince(from, "mech_"), ",")).toBe("mech_ar15_rack")
  end)

  it("tells the shot whether every window is up (a louder blast in the ears)", function()
    local specs, restore = recordFire()
    gun.setOut(true)
    gun.fire()
    frames(30)
    gun.window("driver")
    frames(60)
    gun.fire()
    restore()
    expect(specs[1].sealed).toBe(true)
    expect(specs[2].sealed).toBe(false)
  end)
end)

describe("player gun: weapon pool", function()
  it("starts with a Glock and cycles every weapon both ways, wrapping around", function()
    expect(gun.uiState().weaponId).toBe("glock")
    expect(gun.nextWeapon(1)).toBe(D.GUN_ORDER[2])
    expect(core.config.get("gun.weapon")).toBe(D.GUN_ORDER[2])
    expect(gun.nextWeapon(-1)).toBe("glock")
    expect(gun.nextWeapon(-1)).toBe(D.GUN_ORDER[#D.GUN_ORDER])
    expect(gun.nextWeapon(1)).toBe("glock")
    expect(engine.messages[#engine.messages]).toContain("Glock")
    expect(gun.pogStatus().stats.switches).toBe(4)
  end)

  it("offers every weapon: street guns first, then police duty guns, then test guns", function()
    expect(#D.GUN_ORDER).toBe(#D.WEAPON_ORDER)
    expect(D.GUN_ORDER[1]).toBe(D.POOLS.player[1])
    expect(D.GUN_ORDER[#D.POOLS.player + 1]).toBe(D.POOLS.police[1])
    expect(D.GUN_ORDER[#D.GUN_ORDER]).toBe(D.POOLS.test[#D.POOLS.test])
    expect(gun.SETTINGS["gun.weapon"].values).toBe(D.GUN_ORDER)
    expect(#gun.uiState().pool).toBe(#D.GUN_ORDER)
  end)

  it("keeps each weapon's magazine and stops a reload when switching", function()
    gun.setOut(true)
    gun.fire()
    gun.fire() -- cycling: refused, costs nothing
    frames(30)
    gun.fire()
    expect(gun.uiState().ammo).toBe(D.HANDLING.glock.magazine - 2)
    gun.reload()
    gun.nextWeapon(1)
    expect(gun.uiState().reloading).toBe(nil)
    expect(gun.uiState().ammo).toBe(D.HANDLING[D.POOLS.player[2]].magazine)
    frames(60 * 3) -- the old reload timer must not refill anything
    gun.nextWeapon(-1)
    expect(gun.uiState().ammo).toBe(D.HANDLING.glock.magazine - 2)
  end)

  it("stops an automatic burst when switching", function()
    core.config.set("gun.weapon", "smg")
    gun.setOut(true)
    gun.triggerDown()
    frames(10)
    gun.nextWeapon(1)
    local shots = gun.pogStatus().stats.shots
    frames(30)
    expect(gun.pogStatus().stats.shots).toBe(shots)
  end)
end)

describe("player gun: HUD picker and one gun per car", function()
  it("picks a weapon by id from the HUD list without touching the car", function()
    local list = gun.uiState().weapons
    expect(#list).toBe(#D.GUN_ORDER)
    expect(list[1].id).toBe("glock")
    expect(list[1].label).toBe(D.weapon("glock").label)
    local spawns = engine.spawnCalls
    gun.uiAction("selectWeapon", "ak")
    expect(gun.uiState().weaponId).toBe("ak")
    expect(engine.spawnCalls).toBe(spawns)
    expect(#(engine.lua[car] or {})).toBe(0) -- no part change or respawn queued to the car
  end)

  it("picks police and test guns too, and refuses unknown ids", function()
    expect(gun.selectWeapon("rifle")).toBe("rifle")
    expect(gun.uiState().weaponId).toBe("rifle")
    expect(gun.selectWeapon("heavy")).toBe("heavy")
    local id, err = gun.selectWeapon("bazooka")
    expect(id).toBe(nil)
    expect(err).toContain("unknown weapon")
    expect(gun.uiState().weaponId).toBe("heavy")
  end)

  it("fires a police gun picked from the list with that gun's magazine", function()
    gun.selectWeapon("shotgun")
    gun.setOut(true)
    gun.fire()
    expect(gun.uiState().ammo).toBe(D.HANDLING.shotgun.magazine - 1)
  end)

  it("remembers the gun per car and brings it back when the player gets in again", function()
    gun.selectWeapon("smg")
    local saved = engine.files[gun.CARS_FILE]
    expect(saved.version).toBe(1)
    local key
    for k, v in pairs(saved.cars) do key = k; expect(v).toBe("smg") end
    expect(key).toContain("car|")

    local other = engine.addVehicle({ model = "pickup", pos = { x = 20, y = 0, z = 0 } })
    engine.playerId = other
    gun.checkCar()
    expect(gun.uiState().weaponId).toBe("smg") -- nothing remembered for this car: keep the current gun
    gun.selectWeapon("ar15")

    engine.playerId = car
    gun.checkCar()
    expect(gun.uiState().weaponId).toBe("smg")
    expect(engine.messages[#engine.messages]).toContain("this car's gun")
    engine.playerId = other
    frames(30) -- the HUD task checks the car by itself
    expect(gun.uiState().weaponId).toBe("ar15")
  end)

  it("reads the remembered guns from the file in a new session", function()
    gun.pogStop()
    local setup = require("modfile")("lua/ge/extensions/pog/adapter.lua").vehicleSetup(car)
    local key = setup.model .. "|" .. tostring(setup.configFile or "")
    engine.files[gun.CARS_FILE] = { version = 1, cars = { [key] = "draco" } }
    gun.pogStart(ctx)
    gun.checkCar()
    expect(gun.uiState().weaponId).toBe("draco")
  end)

  it("keeps one gun for every car when gun.perCar is off", function()
    core.config.set("gun.perCar", false)
    gun.selectWeapon("revolver")
    expect(engine.files[gun.CARS_FILE]).toBe(nil)
    local other = engine.addVehicle({ model = "pickup", pos = { x = 20, y = 0, z = 0 } })
    engine.playerId = other
    gun.checkCar()
    expect(gun.uiState().weaponId).toBe("revolver")
    expect(gun.uiState().perCar).toBe(false)
  end)

  it("shows the wanted level from the chase when it runs, nothing otherwise", function()
    expect(gun.uiState().wanted).toBe(nil)
    _G.pog_chase_main = { wanted = function() return { level = 3, armed = true, state = "pursuit", seen = true } end }
    local w = gun.uiState().wanted
    _G.pog_chase_main = nil
    expect(w.level).toBe(3)
    expect(w.armed).toBe(true)
    expect(w.state).toBe("pursuit")
  end)
end)

describe("player gun: aim (first person)", function()
  it("aims where the camera looks: the round leaves the hand out of the driver window and lands on the crosshair",
    function()
      wallAt(-20)
      local specs, restore = recordFire()
      gun.setOut(true)
      expect(gun.fire()).toBeTruthy()
      restore()
      local spec = specs[1]
      expect(near(spec.origin.x, -(1 - DA.GLASS_INSET + DA.HAND_OUT), 1e-6)).toBeTruthy() -- half width 1 m + arm
      expect(spec.hitOwnCar).toBe(false)
      expect(spec.interior).toBe(true)
      local p = landsAt(spec, -20)
      expect(near(p.y, 0.2, 1e-6) and near(p.z, 1.2, 1e-6)).toBeTruthy() -- the crosshair point on the wall
      expect(near(gun.aimState().dist, 19.6, 1e-6)).toBeTruthy()
    end)

  it("puts the gun hand half a foot outside the door glass the car reports, level with the head", function()
    gun.setOut(true)
    local asks = named(callsTo(car), "eyeInfo")
    gun.onEye({ id = asks[1].args[1], vehId = car, found = true, f = 0.1, r = -0.4, u = 1.1, side = -1,
      glassR = 0.72 })
    local specs, restore = recordFire()
    gun.fire()
    restore()
    local carPos = engine.vehicles[car].pos
    expect(near(specs[1].origin.x, carPos.x - 0.72 - DA.HAND_OUT, 1e-6)).toBeTruthy()
    expect(near(specs[1].origin.y, carPos.y + 0.1, 1e-6)).toBeTruthy()
  end)

  it("puts the gun hand ahead of and below the driver's eye the car reports", function()
    gun.setOut(true)
    local asks = named(callsTo(car), "eyeInfo")
    expect(#asks).toBe(1)
    gun.onEye({ id = asks[1].args[1], vehId = car, found = true, f = 0.1, r = -0.4, u = 1.1, side = -1 })
    local specs, restore = recordFire()
    gun.fire()
    restore()
    expect(near(specs[1].origin.y, 0.1 + DA.HAND_FWD, 1e-6)).toBeTruthy()
    expect(near(specs[1].origin.z, 1.1 - DA.HAND_DOWN, 1e-6)).toBeTruthy()
    frames(60 * 3)
    expect(#named(callsTo(car), "eyeInfo")).toBe(0) -- asked once per car
  end)

  it("logs once per car where the driver's head came from, or that it was guessed", function()
    gun.setOut(true)
    local asks = named(callsTo(car), "eyeInfo")
    gun.onEye({ id = asks[1].args[1], vehId = car, found = true, f = 0.1, r = -0.4, u = 1.1, side = -1,
      glassR = 0.72, source = "cameras.driver" })
    local found
    for _, l in ipairs(core.log.recent()) do
      if l.message:find("driver's head", 1, true) then found = l.message end
    end
    expect(found).toBeTruthy()
    expect(found:find("cameras.driver", 1, true) ~= nil).toBeTruthy()
    expect(found:find("glass 0.72", 1, true) ~= nil).toBeTruthy()
    gun.onEye({ id = asks[1].args[1], vehId = car, found = false })
    local guessed
    for _, l in ipairs(core.log.recent()) do
      if l.message:find("no driver camera", 1, true) then guessed = l.message end
    end
    expect(guessed).toBeTruthy()
  end)

  it("ignores an eye answer from another car", function()
    gun.setOut(true)
    gun.onEye({ id = 1, vehId = car + 50, found = true, f = 3, r = 0, u = 3, side = 1 })
    local specs, restore = recordFire()
    gun.fire()
    restore()
    local v = engine.vehicle(car)
    local guessZ = v.pos.z + v.height / 2 + DA.EYE_GUESS.u - DA.HAND_DOWN -- the eye guessed from the box
    expect(near(specs[1].origin.z, guessZ, 1e-6)).toBeTruthy()
  end)

  it("shows yellow over a closed window, breaks it on the first shot, then shows clear", function()
    gun.setOut(true)
    expect(aimNow().status).toBe("glass")
    callsTo(car)
    gun.fire()
    local breaks = named(callsTo(car), "breakWindow")
    expect(#breaks).toBe(1)
    expect(breaks[1].args[1]).toBe("driver")
    expect(aimNow().status).toBe("clear")
    frames(30)
    gun.fire()
    expect(#named(callsTo(car), "breakWindow")).toBe(0)
    expect(gun.pogStatus().stats.windowsBroken).toBe(1)
  end)

  it("shoots through an open window without breaking anything", function()
    gun.window("driver")
    local t = named(callsTo(car), "toggleWindow")[1]
    gun.onWindow({ id = t.args[2], vehId = car, which = "driver", found = true, pane = "w", open = true,
      meshes = { "car_w" } })
    gun.setOut(true)
    expect(aimNow().status).toBe("clear")
    gun.fire()
    expect(#named(callsTo(car), "breakWindow")).toBe(0)
  end)

  it("shoots across the cabin out of the passenger window when aiming to the right", function()
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = 1, y = 0, z = 0 })
    wallAt(20)
    local specs, restore = recordFire()
    gun.setOut(true)
    expect(aimNow().status).toBe("glass")
    gun.fire()
    restore()
    expect(math.abs(specs[1].origin.x) < 1).toBeTruthy() -- the hand inside the cabin
    local p = landsAt(specs[1], 20)
    expect(near(p.y, 0.2, 1e-6) and near(p.z, 1.2, 1e-6)).toBeTruthy()
    expect(named(callsTo(car), "breakWindow")[1].args[1]).toBe("passenger")
  end)

  it("shoots straight ahead with the arm out of the driver window; the old front cone only when set", function()
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = 0, y = 1, z = 0 })
    gun.setOut(true)
    expect(aimNow().status).toBe("glass") -- the closed driver window breaks first
    core.config.set("gun.frontBlockDeg", 25)
    expect(aimNow().status).toBe("blocked")
    local shot, why = gun.fire()
    expect(shot).toBe(nil)
    expect(why).toBe("blocked")
    expect(gun.pogStatus().stats.refused).toBe(1)
    expect(gun.uiState().ammo).toBe(D.HANDLING.glock.magazine) -- a refused shot costs nothing
    local yaw = math.rad(30) -- just outside that cone
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = -math.sin(yaw), y = math.cos(yaw), z = 0 })
    expect(aimNow().status).toBe("glass")
  end)

  it("will not shoot through its own hood at something just ahead on the passenger side", function()
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = 0.15, y = 1, z = -0.25 }) -- the road just ahead, right of centre
    gun.setOut(true)
    expect(aimNow().status).toBe("blocked")
  end)

  it("asks the car which windows it has; a side with no glass is clear from the start", function()
    gun.setOut(true)
    expect(aimNow().status).toBe("glass")
    local asks = named(callsTo(car), "windowInfo")
    expect(#asks).toBe(1)
    gun.onWindowInfo({ id = asks[1].args[1], vehId = car, driver = { found = false }, passenger = { found = true } })
    expect(aimNow().status).toBe("clear") -- convertible / no door glass on the driver side
    frames(60 * 3)
    expect(#named(callsTo(car), "windowInfo")).toBe(0) -- asked once per car
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = 1, y = 0, z = 0 })
    expect(aimNow().status).toBe("glass") -- the passenger side still has its glass
    gun.onVehicleReset(car)
    frames(2)
    expect(#named(callsTo(car), "windowInfo")).toBe(1) -- asked again after a reset
  end)

  it("shoots a car behind through the rear window and breaks it (run 8)", function()
    engine.addVehicle({ pos = { x = 1.5, y = -30, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = 0.065, y = -1, z = -0.01 }) -- behind, right of the centre line
    gun.setOut(true)
    local st = aimNow()
    expect(st.status).toBe("glass")
    callsTo(car)
    expect(gun.fire()).toBeTruthy()
    expect(named(callsTo(car), "breakWindow")[1].args[1]).toBe("rear")
  end)

  it("draws a short solid muzzle flash after a shot, nothing when off", function()
    gun.setOut(true)
    engine.draws = {}
    gun.fire()
    frames(1)
    expect(triCount() > 0).toBeTruthy()
    for _, d in ipairs(engine.draws) do if d[1] == "tri" then expect(d[6]).toBe(true) end end -- depth tested
    frames(10)
    engine.draws = {}
    frames(1)
    expect(triCount()).toBe(0)
    core.config.set("gun.muzzleFlash", false)
    frames(30)
    gun.fire()
    engine.draws = {}
    frames(1)
    expect(triCount()).toBe(0)
  end)

  it("opens the crosshair gap with recoil and closes it again", function()
    core.config.set("gun.weapon", "ak")
    gun.setOut(true)
    local calm = aimNow().spread
    expect(calm > 0).toBeTruthy()
    gun.triggerDown()
    frames(30)
    gun.triggerUp()
    local hot = aimNow().spread
    expect(hot > calm * 1.5).toBeTruthy()
    frames(60 * 3)
    expect(aimNow().spread < calm * 1.1).toBeTruthy()
  end)

  it("opens the crosshair gap at speed and passes the same factor to the shot", function()
    gun.setOut(true)
    local parked = aimNow()
    expect(parked.steadiness).toBe(1)
    engine.vehicle(car).vel = { x = 0, y = 30, z = 0 } -- about 67 mph
    frames(60)
    local moving = aimNow()
    expect(moving.steadiness).toBeNear(1 + 1.5 * 30 / 40, 0.01)
    expect(moving.spread).toBeNear(parked.spread * moving.steadiness, parked.spread * 0.01)
    local specs, restore = recordFire()
    gun.fire()
    restore()
    expect(specs[1].spreadScale).toBeNear(moving.steadiness, 0.01)
  end)

  it("throws the aim for a moment after a bump, then settles", function()
    gun.setOut(true)
    local veh = engine.vehicle(car)
    veh.vel = { x = 0, y = 20, z = 0 }
    frames(60)
    local steady = aimNow().steadiness
    veh.vel = { x = 0, y = 20, z = 0.6 } -- a kerb
    frames(3)
    veh.vel = { x = 0, y = 20, z = 0 }
    local bumped = aimNow().steadiness
    expect(bumped > steady + 0.8).toBeTruthy()
    frames(60 * 3)
    expect(aimNow().steadiness).toBeNear(steady, 0.02)
  end)

  it("can be switched off: a moving car then shoots like a parked one", function()
    core.config.set("gun.movingAccuracy", 0)
    gun.setOut(true)
    engine.vehicle(car).vel = { x = 0, y = 40, z = 0 }
    frames(60)
    expect(aimNow().steadiness).toBe(1)
    local specs, restore = recordFire()
    gun.fire()
    restore()
    expect(specs[1].spreadScale).toBe(1)
  end)

  it("does not take a car reset or a change of car for a bump", function()
    gun.setOut(true)
    local veh = engine.vehicle(car)
    veh.vel = { x = 0, y = 30, z = 0 }
    frames(60)
    veh.vel = { x = 0, y = 0, z = 0 } -- reset: stopped dead
    gun.onVehicleReset(car)
    expect(aimNow().steadiness).toBe(1)
    veh.vel = { x = 0, y = 30, z = 0 }
    frames(60)
    local other = engine.addVehicle({ pos = { x = 50, y = 0, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    engine.playerId = other
    expect(aimNow().steadiness).toBe(1)
  end)

  it("flashes a hit marker only for hits by the player's own rounds", function()
    gun.setOut(true)
    expect(gun.aimState().hits).toBe(0)
    core.events.emit("weapons.hit", { kind = "vehicle", shooterId = car, vehId = 99 })
    core.events.emit("weapons.hit", { kind = "vehicle", shooterId = car + 7, vehId = 99 })
    core.events.emit("weapons.hit", { kind = "world", shooterId = car })
    expect(gun.aimState().hits).toBe(1)
  end)

  it("tells the crosshair to hide when the gun is put away", function()
    gun.setOut(true)
    frames(3)
    gun.setOut(false)
    local last
    for _, e in ipairs(engine.uiEvents) do if e.name == gun.AIM_EVENT then last = e.data end end
    expect(last.out).toBe(false)
    expect(gun.aimState().out).toBe(false)
  end)
end)

describe("player gun: put away in third person (Greyson, first run 2026-12-09)", function()
  -- off by default since the third-person cursor aim (2026-12-10); the setting brings the rule back
  before_each(function() core.config.set("gun.firstPersonOnly", true) end)
  local ORBIT_POS, ORBIT_FWD = { x = 6, y = -1, z = 2 }, { x = -1, y = 0, z = 0 }
  local function orbit()
    look(ORBIT_POS, ORBIT_FWD, false)
    engine.camera.name = "orbit"
  end
  local function driver()
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = -1, y = 0, z = 0 })
    engine.camera.name = "driver"
  end
  local function lastAim()
    local out
    for _, e in ipairs(engine.uiEvents) do
      if e.name == gun.AIM_EVENT then out = e.data end
    end
    return out
  end
  local function said(text)
    for _, m in ipairs(engine.messages) do
      if tostring(m):find(text, 1, true) then return true end
    end
    return false
  end

  it("puts the gun away when the camera goes to the orbit view, and says why", function()
    driver()
    gun.setOut(true)
    frames(10)
    expect(gun.uiState().out).toBe(true)
    orbit()
    frames(10)
    expect(gun.uiState().out).toBe(false)
    expect(lastAim().out).toBe(false) -- the crosshair is told to hide
    expect(said("first person")).toBe(true)
    expect(gun.uiState().thirdPerson).toBe(true)
  end)

  it("brings the gun back out when the camera returns to first person", function()
    driver()
    gun.setOut(true)
    orbit()
    frames(10)
    driver()
    frames(10)
    expect(gun.uiState().out).toBe(true)
    expect(gun.uiState().thirdPerson).toBe(false)
  end)

  it("leaves a gun away that the player put away by hand", function()
    driver()
    gun.setOut(true)
    gun.setOut(false)
    orbit()
    frames(10)
    driver()
    frames(10)
    expect(gun.uiState().out).toBe(false)
  end)

  it("does not take the gun out or fire in the orbit view", function()
    orbit()
    frames(10)
    local specs, restore = recordFire()
    expect(gun.setOut(true)).toBe(false)
    expect(gun.toggleOut()).toBe(false)
    gun.triggerDown({ draw = true })
    gun.triggerUp()
    restore()
    expect(#specs).toBe(0)
    expect(gun.uiState().out).toBe(false)
    expect(said("first person")).toBe(true)
    -- asking for it there is not a standing wish: it stays away in first person until the key is pressed again
    driver()
    frames(10)
    expect(gun.uiState().out).toBe(false)
  end)

  it("goes by the camera's name when the game gives one: orbit is third person even close in", function()
    driver()
    gun.setOut(true)
    engine.camera.name = "orbit" -- zoomed in until the camera sits inside the car's box
    frames(10)
    expect(gun.uiState().out).toBe(false)
  end)

  it("keeps the gun out in the driver view when looking far to the side (Greyson 2026-12-10)", function()
    -- head turned out of the window: the game's inside test (box + 0.6 m from the eye) says "outside"
    driver()
    gun.setOut(true)
    frames(5)
    look({ x = -0.4, y = 0.9, z = 1.25 }, { x = 0, y = 1, z = 0 }, false)
    engine.camera.name = "driver"
    frames(10)
    expect(gun.uiState().out).toBe(true)
    expect(gun.uiState().thirdPerson).toBe(false)
  end)

  it("counts a passenger seat camera as first person and the hood camera as third person", function()
    driver()
    gun.setOut(true)
    look({ x = 0.4, y = 0.2, z = 1.2 }, { x = -1, y = 0, z = 0 }, false)
    engine.camera.name = "occupant.passenger"
    frames(10)
    expect(gun.uiState().out).toBe(true)
    engine.camera.name = "onboard.hood"
    frames(10)
    expect(gun.uiState().out).toBe(false)
  end)

  it("treats any camera outside the car as third person when the game gives no camera name", function()
    driver()
    engine.camera.name = nil
    gun.setOut(true)
    look(ORBIT_POS, ORBIT_FWD, false)
    frames(10)
    expect(gun.uiState().out).toBe(false)
  end)

  it("keeps the gun out on foot, where there is no car to sit in", function()
    _G.gameplay_walk = { isWalking = function() return true end }
    orbit()
    gun.setOut(true)
    frames(10)
    local out = gun.uiState().out
    _G.gameplay_walk = nil
    expect(out).toBe(true)
  end)

  it("can be switched off with gun.firstPersonOnly for testing", function()
    core.config.set("gun.firstPersonOnly", false)
    orbit()
    expect(gun.setOut(true)).toBe(true)
    frames(10)
    expect(gun.uiState().out).toBe(true)
  end)
end)

describe("player gun: aim (third person)", function()
  -- third-person shooting stays in the code for the separate system planned later; the rule that puts the
  -- gun away outside first person is switched off for these
  before_each(function() core.config.set("gun.firstPersonOnly", false) end)

  it("aims through the raised crosshair and fires out of the window on that side", function()
    look({ x = 6, y = -1, z = 2 }, { x = 1, y = 0, z = 0 }, false)
    wallAt(26)
    local specs, restore = recordFire()
    gun.setOut(true)
    local st = aimNow()
    expect(st.raise).toBe(DA.TP_RAISE)
    gun.fire()
    restore()
    local spec = specs[1]
    expect(spec.interior).toBe(false)
    expect(math.abs(spec.origin.x) < 1).toBeTruthy() -- across the cabin, out of the passenger window
    local p = landsAt(spec, 26)
    local lift = 20 * DA.TP_RAISE * math.tan(math.rad(65 / 2))
    expect(near(p.y, -1, 1e-6)).toBeTruthy()
    expect(near(p.z, 2 + lift, 1e-6)).toBeTruthy()
  end)

  it("shoots a car ahead from behind the car: forward over the hood is in the zone (run-7 bug)", function()
    core.config.set("gun.crosshairRaise", 0)
    local ahead = engine.addVehicle({ pos = { x = 0, y = 40, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    look({ x = 0, y = -8, z = 2.5 }, { x = 0, y = 48, z = -1.7 }, false) -- chase camera, cop car down the road
    local specs, restore = recordFire()
    gun.setOut(true)
    local st = aimNow()
    expect(st.status).toBe("glass") -- not red: the arm is out of the driver window
    gun.fire()
    restore()
    expect(near(specs[1].origin.x, -(1 - DA.GLASS_INSET + DA.HAND_OUT), 1e-6)).toBeTruthy()
    expect(aimNow().status).toBe("clear") -- the window broke on the first shot
    expect(ahead ~= car).toBeTruthy()
  end)

  it("ignores its own car under the crosshair and finds the car behind it", function()
    core.config.set("gun.crosshairRaise", 0)
    local other = engine.addVehicle({ pos = { x = 10, y = 0, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    look({ x = -8, y = 0, z = 1.0 }, { x = 1, y = 0, z = 0 }, false) -- looking through the player's car
    gun.setOut(true)
    local st = aimNow()
    expect(near(st.dist, 17, 1e-6)).toBeTruthy() -- the other car's near side at x = 9
    expect(st.status).toBe("glass")            -- passenger side
    expect(other ~= car).toBeTruthy()
  end)

  it("refuses when its own car is in the way (the ground right behind it)", function()
    look({ x = 0, y = -12, z = 3 }, { x = 0, y = 7, z = -3 }, false)
    core.config.set("gun.crosshairRaise", 0)
    gun.setOut(true)
    expect(aimNow().status).toBe("blocked")
    expect(select(2, gun.fire())).toBe("blocked")
  end)

  it("shows the flash about 60 ms, from both faces, then it is gone (Greyson 2026-12-11: none seen)", function()
    local MF = require("pog_lib/muzzle_flash")
    gun.setOut(true)
    gun.fire()
    engine.draws = {}
    frames(1)
    local n = triCount()
    expect(n >= 24 and n % 2 == 0).toBeTruthy() -- every triangle twice, once per face
    frames(math.ceil(MF.LIFE_S / DT) + 1)
    engine.draws = {}
    frames(1)
    expect(triCount()).toBe(0)
  end)

  it("draws the flash on at least three frames even when the game runs slowly", function()
    local MF = require("pog_lib/muzzle_flash")
    gun.setOut(true)
    gun.fire()
    local shown = 0
    for _ = 1, 6 do
      engine.draws = {}
      core.scheduler.update(0.1) -- 10 fps: each frame is longer than the whole flash
      if triCount() > 0 then shown = shown + 1 end
    end
    expect(shown).toBe(MF.MIN_FRAMES)
  end)

  it("keeps the first-person flash small on screen and facing the eye", function()
    local MF = require("pog_lib/muzzle_flash")
    local B = require("pog_lib/ballistics")
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = -1, y = 0, z = 0 })
    local specs, restore = recordFire()
    gun.setOut(true)
    engine.draws = {}
    gun.fire()
    restore()
    frames(1)
    local muzzle, cam = specs[1].origin, engine.camera.pos
    local dist = B.len(B.sub(muzzle, cam))
    local view = B.scale(B.sub(muzzle, cam), 1 / dist)
    expect(triCount() >= 12).toBeTruthy() -- a star burst, not one triangle
    for _, d in ipairs(engine.draws) do
      if d[1] == "tri" then
        for i = 2, 4 do
          local rel = B.sub(d[i], muzzle)
          local off = B.len(B.sub(rel, B.scale(view, B.dot(rel, view))))
          expect(off <= MF.MAX_TAN * dist + 1e-6).toBeTruthy()
        end
      end
    end
  end)

  it("carries the flash along with a moving car instead of leaving it behind", function()
    local B = require("pog_lib/ballistics")
    look({ x = 6, y = -1, z = 2 }, { x = 1, y = 0, z = 0 }, false)
    engine.vehicles[car].vel = { x = 0, y = 40, z = 0 } -- about 90 mph
    local specs, restore = recordFire()
    gun.setOut(true)
    engine.draws = {}
    gun.fire()
    restore()
    frames(1)
    local n, sum = 0, { x = 0, y = 0, z = 0 }
    for _, d in ipairs(engine.draws) do
      if d[1] == "tri" then
        for i = 2, 4 do
          n = n + 1
          sum = B.add(sum, d[i])
        end
      end
    end
    local centre = B.scale(sum, 1 / n)
    local moved = centre.y - specs[1].origin.y
    expect(moved > 40 * DT * 0.6 and moved < 40 * DT * 1.4).toBeTruthy()
  end)

  it("scales the flash with gun.muzzleFlashSize", function()
    local B = require("pog_lib/ballistics")
    local function reach(size)
      core.config.set("gun.muzzleFlashSize", size)
      look({ x = 6, y = -1, z = 2 }, { x = 1, y = 0, z = 0 }, false)
      gun.setOut(true)
      frames(30)
      local specs, restore = recordFire()
      engine.draws = {}
      gun.fire()
      restore()
      frames(1)
      local far = 0
      for _, d in ipairs(engine.draws) do
        if d[1] == "tri" then
          for i = 2, 4 do far = math.max(far, B.len(B.sub(d[i], specs[1].origin))) end
        end
      end
      return far
    end
    local big, small = 0, 0
    for _ = 1, 6 do -- the flash differs from shot to shot: compare the largest of a few
      big = math.max(big, reach(2))
      small = math.max(small, reach(0.5))
    end
    expect(small > 0).toBeTruthy()
    expect(big > small * 2).toBeTruthy()
  end)

  it("shows the muzzle flash in third person too (run 8)", function()
    look({ x = 6, y = -1, z = 2 }, { x = 1, y = 0, z = 0 }, false)
    gun.setOut(true)
    engine.draws = {}
    gun.fire()
    frames(1)
    expect(triCount() > 0).toBeTruthy()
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

describe("player gun: critical hits for the red hit marker", function()
  it("calls tires, engine, radiator, oil and fuel tank hits critical, plain body hits not", function()
    expect(gun.isCritical({ { type = "puncture" } })).toBe(true)
    expect(gun.isCritical({ { type = "engineDamage" } })).toBe(true)
    expect(gun.isCritical({ { type = "component", kind = "radiator" } })).toBe(true)
    expect(gun.isCritical({ { type = "component", kind = "fuelTank" } })).toBe(true)
    expect(gun.isCritical({ { type = "dent" } })).toBe(false)
    expect(gun.isCritical(nil)).toBe(false)
  end)
end)

describe("player gun: rounds go where the crosshair is on a car (run-8 windshield video)", function()
  it("aims inside the target car, so a round through its glass crosses the eye line in the cabin", function()
    local other = engine.addVehicle({ pos = { x = -8, y = 0.2, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    local specs, restore = recordFire()
    gun.setOut(true)
    aimNow()
    gun.fire()
    restore()
    local p = landsAt(specs[1], -8) -- the car's middle, 1 m past its near side
    expect(near(p.y, 0.2, 1e-6)).toBeTruthy()
    expect(near(p.z, 1.2, 1e-6)).toBeTruthy()
    expect(near(gun.aimState().dist, 6.6, 1e-6)).toBeTruthy() -- the HUD still shows the distance to the car
    expect(other ~= car).toBeTruthy()
  end)

  it("fires from the camera when walking, not out of a window of the walker", function()
    _G.gameplay_walk = { isWalking = function() return true end }
    wallAt(-20)
    local specs, restore = recordFire()
    gun.setOut(true)
    local st = aimNow()
    gun.fire()
    restore()
    _G.gameplay_walk = nil
    expect(st.status).toBe("clear")
    expect(near(specs[1].origin.x, -0.45, 1e-6)).toBeTruthy()
    local p = landsAt(specs[1], -20)
    expect(near(p.y, 0.2, 1e-6) and near(p.z, 1.2, 1e-6)).toBeTruthy()
  end)
end)

describe("player gun: third-person cursor aim (Greyson 2026-12-10, free-cursor drive-bys)", function()
  local CAM_POS = { x = 0, y = -10, z = 2 }
  local W, H = 1920, 1080
  local function orbitBehind()
    look(CAM_POS, { x = 0, y = 1, z = 0 }, false)
    engine.camera.name = "orbit"
  end
  -- screen pixel of a world point for the fake camera above (forward +y, right +x, up +z), the game's formula
  local function pixelOf(p)
    local t = math.tan(math.rad(65 / 2))
    local dx, dy, dz = p.x - CAM_POS.x, p.y - CAM_POS.y, p.z - CAM_POS.z
    local nx, ny = (dx / dy) / (t * W / H), (dz / dy) / t
    return { x = (nx + 1) / 2 * W, y = (1 - ny) / 2 * H }
  end
  -- shortest distance from point c to the round's line
  local function missBy(spec, c)
    local v = { x = c.x - spec.origin.x, y = c.y - spec.origin.y, z = c.z - spec.origin.z }
    local along = v.x * spec.dir.x + v.y * spec.dir.y + v.z * spec.dir.z
    return math.sqrt((v.x - spec.dir.x * along) ^ 2 + (v.y - spec.dir.y * along) ^ 2 + (v.z - spec.dir.z * along) ^ 2)
  end

  it("keeps the gun out in the orbit view by default", function()
    orbitBehind()
    expect(gun.setOut(true)).toBe(true)
    frames(10)
    expect(gun.uiState().out).toBe(true)
  end)

  it("puts the crosshair on the cursor and shoots the car under it from the driver window", function()
    local cop = engine.addVehicle({ pos = { x = -12, y = 15, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    local box = rawget(_G, "pog_adapter").objectBox(cop)
    orbitBehind()
    engine.cursor = pixelOf(box.center)
    local specs, restore = recordFire()
    gun.setOut(true)
    local st = aimNow()
    expect(st.raise).toBe(0)
    expect(near(st.cursor.x, engine.cursor.x / W, 1e-9) and near(st.cursor.y, engine.cursor.y / H, 1e-9))
      .toBeTruthy()
    expect(st.hidden).toBe(nil)
    expect(gun.uiState().aimMode).toBe("cursor")
    expect(st.status).toBe("glass") -- driver side, window still up
    gun.fire()
    restore()
    local spec = specs[1]
    expect(spec.origin.x < -0.85).toBeTruthy()       -- out of the driver window (left)
    expect(missBy(spec, box.center) < 1.2).toBeTruthy() -- converges inside the cop car's box
    expect(spec.interior).toBe(false)
  end)

  it("follows the cursor to the other side: across the cabin, out of the passenger window", function()
    local cop = engine.addVehicle({ pos = { x = 12, y = 1, z = 0 }, dir = { x = 0, y = 1, z = 0 } }) -- abeam
    local box = rawget(_G, "pog_adapter").objectBox(cop)
    orbitBehind()
    engine.cursor = pixelOf(box.center)
    local specs, restore = recordFire()
    gun.setOut(true)
    aimNow()
    gun.fire()
    restore()
    expect(math.abs(specs[1].origin.x) < 1).toBeTruthy()
    expect(missBy(specs[1], box.center) < 1.2).toBeTruthy()
  end)

  it("works in a window that does not start at the screen corner", function()
    local cop = engine.addVehicle({ pos = { x = -12, y = 15, z = 0 }, dir = { x = 0, y = 1, z = 0 } })
    local box = rawget(_G, "pog_adapter").objectBox(cop)
    orbitBehind()
    engine.window.ox, engine.window.oy = 200, 100
    local p = pixelOf(box.center)
    engine.cursor = { x = p.x + 200, y = p.y + 100 }
    gun.setOut(true)
    local st = aimNow()
    expect(near(st.cursor.x, p.x / W, 1e-9)).toBeTruthy()
    expect(st.dist ~= nil and st.dist < 30).toBeTruthy() -- on the cop car, not the open road
  end)

  it("hides the crosshair and holds fire while right mouse swings the camera", function()
    orbitBehind()
    engine.cursor = { x = 400, y = 500 }
    gun.setOut(true)
    expect(aimNow().hidden).toBe(nil)
    gun.onMouseLocked(true)
    local st = aimNow()
    expect(st.hidden).toBe(true)
    expect(gun.uiState().aimMode).toBe("orbit")
    local shot, why = gun.fire()
    expect(shot).toBe(nil)
    expect(why).toBe("turning camera")
    expect(gun.pogStatus().stats.orbitHeld).toBe(1)
    gun.onMouseLocked(false)
    expect(aimNow().hidden).toBe(nil)
    -- the mouse turned the camera a moment ago (no lock reported): still swinging
    engine.cameraTurn = { ms = 50, by = "relative" }
    expect(aimNow().hidden).toBe(true)
    engine.cameraTurn = { ms = 1000, by = "relative" }
    expect(aimNow().hidden).toBe(nil)
  end)

  it("falls back to the raised crosshair after a pad turn, and back to the cursor once the mouse moves", function()
    orbitBehind()
    engine.cursor = { x = 400, y = 500 }
    gun.setOut(true)
    expect(aimNow().cursor ~= nil).toBeTruthy()
    engine.cameraTurn = { ms = 0, by = "absolute" }
    local st = aimNow()
    expect(st.cursor).toBe(nil)
    expect(st.raise).toBe(DA.TP_RAISE)
    expect(st.hidden).toBe(nil) -- a pad turn never holds fire
    engine.cameraTurn = { ms = 3000, by = "absolute" }
    engine.cursor = { x = 900, y = 500 }
    expect(aimNow().cursor ~= nil).toBeTruthy()
  end)

  it("keeps the last cursor position when the game hides the cursor", function()
    orbitBehind()
    engine.cursor = { x = 480, y = 270 }
    gun.setOut(true)
    aimNow()
    engine.cursor = { x = -1, y = -1 }
    local st = aimNow()
    expect(near(st.cursor.x, 0.25, 1e-9) and near(st.cursor.y, 0.25, 1e-9)).toBeTruthy()
  end)

  it("uses the raised crosshair with gun.cursorAim off or without any cursor report", function()
    orbitBehind()
    gun.setOut(true)
    local st = aimNow()
    expect(st.cursor).toBe(nil)
    expect(st.raise).toBe(DA.TP_RAISE)
    engine.cursor = { x = 400, y = 500 }
    core.config.set("gun.cursorAim", false)
    st = aimNow()
    expect(st.cursor).toBe(nil)
    expect(st.raise).toBe(DA.TP_RAISE)
  end)

  it("ignores the cursor in first person and on foot", function()
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = -1, y = 0, z = 0 })
    engine.camera.name = "driver"
    engine.cursor = { x = 100, y = 100 }
    gun.setOut(true)
    local st = aimNow()
    expect(st.cursor).toBe(nil)
    expect(st.raise).toBe(0)
    gun.onMouseLocked(true) -- first person never hides the crosshair
    expect(aimNow().hidden).toBe(nil)
  end)
end)

describe("player gun: game-drawn cursor crosshair, HUD apps, on foot (Greyson's 2026-12-10 run)", function()
  local X = require("pog_lib/crosshair")
  local function orbitBehind()
    look({ x = 0, y = -10, z = 2 }, { x = 0, y = 1, z = 0 }, false)
    engine.camera.name = "orbit"
  end
  local function drawnThisFrame()
    engine.shapeDraws = {}
    frames(1)
    return engine.shapeDraws
  end

  it("draws the crosshair every frame at the pointer, with the centre dot, and tells the HUD not to", function()
    orbitBehind()
    engine.cursor = { x = 480, y = 270 }
    gun.setOut(true)
    aimNow()
    local shapes = drawnThisFrame()
    expect(#shapes > 0).toBeTruthy()
    local dots, cx, cy = 0, nil, nil
    for _, s in ipairs(shapes) do
      if s.kind == "dot" then dots, cx, cy = dots + 1, s.x, s.y end
    end
    expect(dots).toBe(2)
    expect(near(cx, 480, 1e-6) and near(cy, 270, 1e-6)).toBeTruthy()
    engine.cursor = { x = 900, y = 600 } -- the pointer moved: the very next frame follows, no 30 Hz wait
    shapes = drawnThisFrame()
    expect(near(shapes[#shapes].x, 900, 1e-6) and near(shapes[#shapes].y, 600, 1e-6)).toBeTruthy()
    local st = aimNow()
    expect(st.drawn).toBe(true)
    expect(st.dot).toBe(true)
  end)

  it("uses imgui's own mouse position when it has one", function()
    orbitBehind()
    engine.cursor = { x = 480, y = 270 }
    engine.imMouse = { x = 500, y = 300 }
    gun.setOut(true)
    aimNow()
    local shapes = drawnThisFrame()
    expect(shapes[#shapes].x).toBe(500)
    expect(shapes[#shapes].y).toBe(300)
  end)

  it("leaves the dot out with gun.centreDot off, and the HUD draws when gun.gameCrosshair is off", function()
    orbitBehind()
    engine.cursor = { x = 480, y = 270 }
    core.config.set("gun.centreDot", false)
    gun.setOut(true)
    aimNow()
    for _, s in ipairs(drawnThisFrame()) do expect(s.kind ~= "dot").toBeTruthy() end
    core.config.set("gun.gameCrosshair", false)
    expect(#drawnThisFrame()).toBe(0)
    expect(aimNow().drawn).toBe(nil)
  end)

  it("falls back to the HUD crosshair when the game cannot draw", function()
    orbitBehind()
    engine.cursor = { x = 480, y = 270 }
    _G.ui_imgui.GetBackgroundDrawList1 = function() error("no imgui") end
    gun.setOut(true)
    expect(aimNow().drawn).toBe(nil)
  end)

  it("draws nothing in first person or while right mouse swings the camera", function()
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = -1, y = 0, z = 0 })
    engine.camera.name = "driver"
    engine.cursor = { x = 480, y = 270 }
    gun.setOut(true)
    aimNow()
    expect(#drawnThisFrame()).toBe(0)
    orbitBehind()
    aimNow()
    expect(#drawnThisFrame() > 0).toBeTruthy()
    gun.onMouseLocked(true)
    expect(#drawnThisFrame()).toBe(0)
  end)

  it("gives the pointer back over a HUD app: no crosshair, no shot", function()
    orbitBehind()
    engine.cursor = { x = 480, y = 270 }
    gun.setOut(true)
    aimNow()
    engine.cefMouse = true
    expect(#drawnThisFrame()).toBe(0)
    local st = aimNow()
    expect(st.hidden).toBe(true)
    expect(st.overUi).toBe(true)
    local shot, why = gun.fire()
    expect(shot).toBe(nil)
    expect(why).toBe("over HUD")
    engine.cefMouse = false
    st = aimNow()
    expect(st.hidden).toBe(nil)
    expect(#drawnThisFrame() > 0).toBeTruthy()
    expect(gun.fire() ~= nil).toBeTruthy()
  end)

  it("shows a hit marker in the drawn crosshair for a moment after a hit", function()
    orbitBehind()
    engine.cursor = { x = 480, y = 270 }
    gun.setOut(true)
    aimNow()
    core.events.emit("weapons.hit", { kind = "vehicle", shooterId = car, vehId = 999, effects = {} })
    local lines = 0
    for _, s in ipairs(drawnThisFrame()) do if s.kind == "line" then lines = lines + 1 end end
    expect(lines).toBe(4)
    frames(math.ceil(X.HIT_S / DT) + 2)
    for _, s in ipairs(drawnThisFrame()) do expect(s.kind ~= "line").toBeTruthy() end
  end)

  it("calls the game's walking camera first person, and its orbit view third person", function()
    _G.gameplay_walk = { isWalking = function() return true end }
    look({ x = 5, y = 5, z = 1.7 }, { x = 0, y = 1, z = 0 }, false)
    engine.camera.name = "unicycle"
    gun.setOut(true)
    aimNow()
    local ui = gun.uiState()
    expect(ui.mode).toBe("fp")
    expect(ui.onFoot).toBe(true)
    engine.camera.name = "orbit"
    aimNow()
    ui = gun.uiState()
    expect(ui.mode).toBe("tp")
    expect(ui.onFoot).toBe(true)
    _G.gameplay_walk = nil
  end)
end)

describe("player gun: the game's pointer in third person (Greyson 2026-12-11: only over HUD apps)", function()
  local function orbitBehind()
    look({ x = 0, y = -10, z = 2 }, { x = 0, y = 1, z = 0 }, false)
    engine.camera.name = "orbit"
  end

  it("hides the pointer while the crosshair follows the mouse, shows it over a HUD app", function()
    orbitBehind()
    engine.cursor = { x = 480, y = 270 }
    gun.setOut(true)
    frames(1)
    expect(engine.cursorVisible).toBe(false)
    engine.cefMouse = true
    frames(1)
    expect(engine.cursorVisible).toBe(true)
    engine.cefMouse = false
    frames(1)
    expect(engine.cursorVisible).toBe(false)
  end)

  it("shows it again when the gun goes away, in first person and when the gun stops", function()
    orbitBehind()
    engine.cursor = { x = 480, y = 270 }
    gun.setOut(true)
    frames(1)
    gun.setOut(false)
    expect(engine.cursorVisible).toBe(true)
    gun.setOut(true)
    frames(1)
    expect(engine.cursorVisible).toBe(false)
    look({ x = -0.4, y = 0.2, z = 1.2 }, { x = -1, y = 0, z = 0 })
    engine.camera.name = "driver"
    frames(5)
    expect(engine.cursorVisible).toBe(true)
    orbitBehind()
    frames(5)
    expect(engine.cursorVisible).toBe(false)
    gun.pogStop()
    expect(engine.cursorVisible).toBe(true)
  end)

  it("leaves the pointer alone while right mouse swings the camera, and with gun.hidePointer off", function()
    orbitBehind()
    engine.cursor = { x = 480, y = 270 }
    gun.setOut(true)
    frames(1)
    local sets = engine.cursorSets
    gun.onMouseLocked(true)
    engine.cursorVisible = false -- the game hides it while it holds the mouse
    frames(3)
    expect(engine.cursorSets).toBe(sets)
    gun.onMouseLocked(false)
    core.config.set("gun.hidePointer", false)
    frames(1)
    expect(engine.cursorVisible).toBe(true)
  end)
end)

describe("player gun: right mouse swings the orbit camera with the gun out (Greyson 2026-12-11 night)", function()
  it("shows the game's pointer the moment right mouse goes down, so the game can take the mouse, and hides it "
    .. "again once it is up", function()
    look({ x = 0, y = -10, z = 2 }, { x = 0, y = 1, z = 0 }, false)
    engine.camera.name = "orbit"
    engine.cursor = { x = 480, y = 270 }
    gun.setOut(true)
    frames(1)
    expect(engine.cursorVisible).toBe(false)
    engine.imButtons = { [1] = true }
    frames(1)
    expect(engine.cursorVisible).toBe(true)
    gun.onMouseLocked(true) -- the game holds the mouse and turns the camera
    frames(3)
    gun.onMouseLocked(false)
    frames(1)
    expect(engine.cursorVisible).toBe(true) -- still held
    engine.imButtons = {}
    frames(1)
    expect(engine.cursorVisible).toBe(false)
  end)
end)

describe("player gun: seat-swap prompt in outside views (Greyson's 2026-12-10 run)", function()
  local AWAY = 500
  before_each(function() _G.gameplay_walk = nil end)
  local function addTriggers(id)
    local veh = engine.vehicles[id]
    veh.triggers = {
      [0] = { cid = 0, name = "door_FL" }, [7] = { cid = 7, name = "enterSeat_FL" },
      [8] = { cid = 8, name = "enterSeat_FR" }, [9] = { cid = 9, name = "enterSeat_RL" },
      [10] = { cid = 10, name = "enterSeat_RR" },
    }
    veh.triggerObjs = {}
    for cid in pairs(veh.triggers) do veh.triggerObjs[cid] = { translationOffset = vec3(0, 0, 0) } end
    return veh.triggerObjs
  end
  local function orbit()
    look({ x = 0, y = -10, z = 2 }, { x = 0, y = 1, z = 0 }, false)
    engine.camera.name = "orbit"
  end
  local function firstPerson()
    look({ x = 0, y = 0, z = 1 }, { x = 0, y = 1, z = 0 }, true)
    engine.camera.name = "driver"
  end

  it("moves only the seat triggers out of reach in orbit and puts them back in first person", function()
    local t = addTriggers(engine.playerId)
    orbit()
    gun.checkSeatPrompt()
    for _, cid in ipairs({ 7, 8, 9, 10 }) do expect(t[cid].translationOffset.z).toBe(-AWAY) end
    expect(t[0].translationOffset.z).toBe(0) -- the door handle stays
    gun.checkSeatPrompt() -- repeating does not push them further
    expect(t[7].translationOffset.z).toBe(-AWAY)
    firstPerson()
    gun.checkSeatPrompt()
    for _, cid in ipairs({ 7, 8, 9, 10 }) do expect(t[cid].translationOffset.z).toBe(0) end
  end)

  it("sets them again after a car reset gave the boxes back", function()
    local t = addTriggers(engine.playerId)
    orbit()
    gun.checkSeatPrompt()
    t[8].translationOffset = vec3(0, 0, 0) -- the game rebuilt the trigger
    gun.checkSeatPrompt()
    expect(t[8].translationOffset.z).toBe(-AWAY)
  end)

  it("leaves the prompt alone on foot and with the setting on, and restores when the mod stops", function()
    local t = addTriggers(engine.playerId)
    orbit()
    _G.gameplay_walk = { isWalking = function() return true end }
    gun.checkSeatPrompt()
    expect(t[7].translationOffset.z).toBe(0)
    _G.gameplay_walk = nil
    core.config.set("gun.orbitSeatPrompt", true)
    gun.checkSeatPrompt()
    expect(t[7].translationOffset.z).toBe(0)
    core.config.set("gun.orbitSeatPrompt", false)
    gun.checkSeatPrompt()
    expect(t[7].translationOffset.z).toBe(-AWAY)
    gun.pogLevelEnd()
    expect(t[7].translationOffset.z).toBe(0)
  end)

  it("takes the prompt off other cars nearby too, not far away ones (Greyson 2026-12-11 screenshot)", function()
    local nearCar = core_vehicles.spawnNewVehicle("sedan", { pos = { x = 6, y = 4, z = 0 }, rot = { x = 0, y = 1 } })
    local far = core_vehicles.spawnNewVehicle("sedan", { pos = { x = 300, y = 0, z = 0 }, rot = { x = 0, y = 1 } })
    local tNear, tFar = addTriggers(nearCar:getID()), addTriggers(far:getID())
    orbit()
    gun.checkSeatPrompt()
    expect(tNear[8].translationOffset.z).toBe(-AWAY)
    expect(tNear[0].translationOffset.z).toBe(0)
    expect(tFar[8].translationOffset.z).toBe(0)
    _G.gameplay_walk = { isWalking = function() return true end } -- on foot he walks up to cars to get in
    gun.checkSeatPrompt()
    _G.gameplay_walk = nil
    expect(tNear[8].translationOffset.z).toBe(0)
  end)

  it("does nothing on a car without trigger data", function()
    orbit()
    gun.checkSeatPrompt()
    expect(gun.isRunning()).toBeTruthy()
  end)
end)
