-- pog_ballistics (vehicle VM glue) against a fake vehicle VM: obj, v.data, beamstate, ...
local load = require("modfile")

local NAMES = { "obj", "v", "beamstate", "powertrain", "energyStorage", "sounds", "wheels", "vec3",
  "onBeamDeformed" }
local saved = {}

local function v3(x, y, z) return { x = x, y = y, z = z } end

local vm, ext

-- A car at world (100, 0, 0): door skin quad at local y = -0.9, tire quad at y = -0.95.
local function install()
  for _, n in ipairs(NAMES) do saved[n] = rawget(_G, n) end
  vm = { toGE = {}, broken = {}, forces = {}, pressures = { [7] = 101325 + 30 * 6894.757 }, groups = {},
    deformed = {}, deflated = {}, deformGroups = {}, materials = {}, beamBroken = {},
    damage = 0, sounds = 0, particles = 0, particleEffects = {}, engineDamage = {} }
  local nodes, tris, rel = {}, {}, {}
  local function node(p)
    local key = #nodes + 1
    nodes[key] = { cid = key - 1, nodeMaterial = 2 }
    rel[key - 1] = p
    return key
  end
  local function quad(y, x0, x1, z0, z1, extra)
    local a, b, c, d = node(v3(x0, y, z0)), node(v3(x1, y, z0)), node(v3(x1, y, z1)), node(v3(x0, y, z1))
    for _, t in ipairs({ { a, b, c }, { a, c, d } }) do
      local tri = { cid = #tris, id1 = t[1], id2 = t[2], id3 = t[3] }
      for k, val in pairs(extra or {}) do tri[k] = val end
      tris[#tris + 1] = tri
    end
    return { a, b, c, d }
  end
  local beams = {}
  local function beam(k1, k2, extra)
    local b = { cid = #beams, id1 = k1, id2 = k2 }
    for k, val in pairs(extra or {}) do b[k] = val end
    beams[#beams + 1] = b
  end
  quad(-0.9, -0.5, 0.5, 0, 1)
  quad(-0.95, 1.0, 1.6, 0, 0.6, { pressureGroup = "tireFL" })
  quad(-0.85, -0.5, 0.5, 1.05, 1.5, { breakGroup = "door_glass" })
  -- vanilla-style rear window (brittle beams, no own triangles) and a tailgate light (deformGroup only)
  local rw = quad(-0.85, 3.0, 4.0, 1.05, 1.5)
  beam(rw[1], rw[3], { breakGroup = "doorglass_RL", deformGroup = "doorglass_RL_break",
    deformSwitches = { [7] = { mesh = "car_doorglass_RL", deformGroup = "doorglass_RL_break",
      dmgMat = "car_glass_dmg" } } })
  beam(rw[2], rw[4], { breakGroup = "doorglass_RL", deformGroup = "doorglass_RL_break" })
  -- a windshield far away (x 8..9) only to give the car its cracked material
  local ws = quad(-0.85, 8.0, 9.0, 1.05, 1.5)
  local wsc = node(v3(8.5, -0.85, 1.27))
  nodes[wsc].nodeMaterial = 5
  beam(wsc, ws[1], { deformGroup = "windshield_break",
    deformSwitches = { [3] = { mesh = "car_windshield", deformGroup = "windshield_break",
      dmgMat = "car_windshield_dmg" } } })
  -- the other side (y = +0.85): a front window for the passenger key
  local fw = quad(0.85, 0.0, 1.0, 1.05, 1.5)
  beam(fw[1], fw[3], { breakGroup = "doorglass_FL", deformGroup = "doorglass_FL_break",
    deformSwitches = { [9] = { mesh = "car_doorglass_FL", deformGroup = "doorglass_FL_break", dmgMat = "g" } } })
  -- the driver's eye: internal camera node, on the y < 0 side (the car faces +x, so that is its right)
  local eyeKey = node(v3(0.3, -0.4, 1.2))
  local tg = quad(-0.85, 6.0, 6.3, 0.8, 1.0)
  beam(tg[1], tg[3], { deformGroup = "tailgatelight_L_break" })
  vm.node, vm.beam = node, beam
  _G.vec3 = v3
  _G.v = { data = { nodes = nodes, beams = beams, triangles = tris,
    -- the 0.40.6 layout (jbeam/sections/camera.lua): no camerasInternal; a hood camera first in onboard
    cameras = { onboard = { { name = "hood", camNodeID = nodes[1].cid } },
      driver = { seatId = "driver", camNodeID = nodes[eyeKey].cid, seatSide = "right" } },
    wheels = { [0] = { pressureGroup = "tireFL", name = "FL" } }, pressureGroups = { tireFL = 7 } } }
  _G.obj = {
    getID = function() return 42 end,
    getPosition = function() return v3(100, 0, 0) end,
    getDirectionVector = function() return v3(1, 0, 0) end,
    getDirectionVectorUp = function() return v3(0, 0, 1) end,
    getNodePosition = function(_, cid) return rel[cid] end,
    queueGameEngineLua = function(_, chunk) vm.toGE[#vm.toGE + 1] = chunk end,
    breakBeam = function(_, cid) vm.broken[#vm.broken + 1] = cid end,
    applyForceVectorTime = function(_, cid, f, dt) vm.forces[#vm.forces + 1] = { cid = cid, f = f, dt = dt } end,
    getGroupPressure = function(_, pg) return vm.pressures[pg] end,
    beamIsBroken = function(_, cid) return vm.beamBroken[cid] == true end,
    setGroupPressure = function(_, pg, p) vm.pressures[pg] = p end,
    addParticleByNodesRelative = function(_, _, _, _, effect)
      vm.particles = vm.particles + 1
      vm.particleEffects[#vm.particleEffects + 1] = effect
    end,
    switchMaterial = function(_, msc, mat) vm.materials[msc] = mat end,
    resetMaterials = function(_, msc) vm.materials[msc] = nil end,
  }
  _G.beamstate = {
    breakBreakGroup = function(g) vm.groups[#vm.groups + 1] = g end,
    triggerDeformGroup = function(g) vm.deformGroups[#vm.deformGroups + 1] = g end,
    brokenBreakGroups = {},
    deflateTire = function(w) vm.deflated[#vm.deflated + 1] = w end,
    isTriangleBroken = function() return false end,
    addDamage = function(d) vm.damage = vm.damage + d end,
  }
  _G.onBeamDeformed = function(cid, ratio) vm.deformed[#vm.deformed + 1] = { cid, ratio } end
  _G.powertrain = { getDevicesByType = function() return {} end, getDevice = function() return nil end }
  _G.energyStorage = { getStorages = function() return {} end }
  _G.sounds = { playSoundOnceAtNode = function(event)
    vm.sounds = vm.sounds + 1
    vm.lastSound = event
  end }
  _G.wheels = { wheels = { [0] = {} } }
  ext = load("lua/vehicle/extensions/pog/ballistics.lua")
  ext.onExtensionLoaded()
end

local function uninstall()
  for _, n in ipairs(NAMES) do _G[n] = saved[n] end
end

-- Decode the last reply sent to GE.
local function lastReply()
  local captured
  local savedMain = rawget(_G, "pog_weapons_main")
  local savedGun = rawget(_G, "pog_weapons_gun")
  local savedTest = rawget(_G, "pog_selftest_main")
  _G.pog_selftest_main = { onPlan = function(r) captured = r end, onState = function(r) captured = r end }
  _G.pog_weapons_main = {
    onVehicleResult = function(r) captured = r end, onVehicleInfo = function(i) captured = i end,
    onVehicleReset = function(id) captured = { reset = id } end,
  }
  _G.pog_weapons_gun = { onEye = function(r) captured = r end, onWindow = function(r) captured = r end,
    onWindowInfo = function(r) captured = r end }
  assert(loadstring(vm.toGE[#vm.toGE]))()
  _G.pog_weapons_main, _G.pog_weapons_gun, _G.pog_selftest_main = savedMain, savedGun, savedTest
  return captured
end

local function req(origin, extra)
  local r = { id = 9, origin = origin, dir = v3(0, 1, 0), length = 2, mass = 0.008, diameter = 0.009, speed = 360,
    vehPos = v3(100, 0, 0), seed = 3, settings = { dentScale = 1, thicknessScale = 1, tireLeak = "slow",
      windshieldBreakJ = 2000 } }
  for k, val in pairs(extra or {}) do r[k] = val end
  return r
end

describe("pog_ballistics (vehicle glue)", function()
  before_each(install)

  it("traces a door hit, dents the panel, and replies with the hole", function()
    ext.hit(req(v3(100.1, -2, 0.3)))
    local r = lastReply()
    uninstall()
    expect(r.ok).toBe(true)
    expect(r.id).toBe(9)
    expect(r.vehId).toBe(42)
    expect(#r.crossings).toBe(1)
    expect(r.crossings[1].kind).toBe("steel")
    expect(#r.holes).toBe(1)
    expect(#r.holes[1].nodes).toBe(3)
    expect(r.exit.speed < 360).toBeTruthy()
    expect(#vm.forces).toBe(3)
    expect(vm.forces[1].f.y > 0).toBeTruthy()
    expect(vm.damage > 0).toBeTruthy()
    expect(vm.sounds).toBe(1)
  end)

  it("makes no spark particle where a round hits metal, and still throws glass bits off a window", function()
    -- Greyson 2026-12-10: "does it also make a little spark? remove that" (the game's BNGP_1 particle)
    ext.hit(req(v3(100.1, -2, 0.3)))
    local door = lastReply()
    local afterDoor = vm.particles
    ext.hit(req(v3(100.1, -2, 1.2)))
    local window = lastReply()
    uninstall()
    expect(door.crossings[1].kind).toBe("steel")
    expect(afterDoor).toBe(0)
    expect(window.crossings[1].kind).toBe("glass")
    expect(vm.particles).toBe(1)
    expect(vm.particleEffects[1]).toBe(68)
  end)

  it("shifts the ray by how far the car moved since GE tested it", function()
    ext.hit(req(v3(98, -2, 0.5), { vehPos = v3(98, 0, 0) }))
    local r = lastReply()
    uninstall()
    expect(r.shift.x).toBeNear(2, 1e-9)
    expect(#r.crossings).toBe(1)
  end)

  it("leaks a punctured tyre down over time, then marks it flat", function()
    ext.hit(req(v3(101.3, -2, 0.3)))
    local r = lastReply()
    expect(r.effects[1].type).toBe("puncture")
    local start = vm.pressures[7] - 101325
    ext.updateGFX(5)
    local after5 = vm.pressures[7] - 101325
    expect(after5 < start and after5 > start * 0.5).toBeTruthy()
    for _ = 1, 40 do ext.updateGFX(5) end
    local flat = vm.pressures[7] - 101325
    local deflated = _G.wheels.wheels[0].isTireDeflated
    uninstall()
    expect(flat).toBeNear(0.1 * 6894.757, 1)
    expect(deflated).toBe(true)
  end)

  it("deflates at once in instant mode", function()
    ext.hit(req(v3(101.3, -2, 0.3), { settings = { tireLeak = "instant" } }))
    uninstall()
    expect(vm.deflated[1]).toBe(0)
  end)

  it("lets a side window stand two pistol rounds and shatters it through beamstate with the third", function()
    for i = 1, 2 do ext.hit(req(v3(99.7 + i * 0.1, -2, 1.3))) end
    expect(#vm.groups).toBe(0)
    expect(vm.lastSound).toContain("impact_glass")
    local second = lastReply()
    expect(second.crossings[1].glassDamage > 0.6).toBeTruthy()
    expect(second.crossings[1].shattered).toBe(nil)
    ext.hit(req(v3(100.3, -2, 1.3)))
    local third = lastReply()
    uninstall()
    expect(vm.groups[1]).toBe("door_glass")
    expect(vm.lastSound).toContain("glassbreaksound")
    expect(third.crossings[1].shattered).toBe(true)
  end)

  it("takes the rounds a side window stands from the sideGlassMinHits setting", function()
    ext.hit(req(v3(100, -2, 1.3), { settings = { sideGlassMinHits = 1, sideGlassShatterJ = 400 } }))
    uninstall()
    expect(vm.groups[1]).toBe("door_glass")
  end)

  it("spiderwebs a beam-built window with the windshield material, then breaks it the vanilla way", function()
    ext.hit(req(v3(103.5, -2, 1.3)))
    expect(vm.materials[7]).toBe(nil) -- the first round only leaves its hole
    ext.hit(req(v3(103.6, -2, 1.3)))
    expect(vm.materials[7]).toBe("car_windshield_dmg")
    expect(#vm.deformGroups).toBe(0)
    expect(#vm.groups).toBe(0)
    ext.hit(req(v3(103.5, -2, 1.3)))
    ext.hit(req(v3(103.7, -2, 1.3))) -- a fourth round flies through the open frame
    uninstall()
    expect(vm.deformGroups[1]).toBe("doorglass_RL_break") -- shard material
    expect(#vm.groups).toBe(1)
    expect(vm.groups[1]).toBe("doorglass_RL") -- glass-only breakGroup: vanilla particles + sound
    expect(#vm.broken).toBe(0)
  end)

  it("puts the window's own material back on a reset", function()
    for i = 1, 3 do ext.hit(req(v3(103.4 + i * 0.05, -2, 1.3))) end
    local webbed = vm.materials[7]
    ext.onReset()
    uninstall()
    expect(webbed).toBe("car_windshield_dmg")
    expect(vm.materials[7]).toBe(nil)
  end)

  it("breaks a tailgate light through its deform group", function()
    ext.hit(req(v3(106.15, -2, 0.9)))
    uninstall()
    expect(vm.deformGroups[1]).toBe("tailgatelight_L_break")
  end)

  it("forgets glass damage after a repair", function()
    ext.hit(req(v3(100, -2, 1.3)))
    ext.repair()
    ext.hit(req(v3(100.1, -2, 1.3)))
    uninstall()
    expect(#vm.groups).toBe(0)
  end)

  -- Parts behind the car's skin, far from the test panels (x 12..17): a fuel tank, a radiator and an engine.
  local function addMechanicals()
    local t1, t2 = vm.node(v3(12, 0, 0.3)), vm.node(v3(12.3, 0, 0.3))
    vm.beam(t1, t2, { name = "tankbeam" })
    vm.tankBeam = #_G.v.data.beams - 1
    vm.tank = { type = "fuelTank", breakTriggerBeam = "tankbeam", capacity = 60, remainingVolume = 50,
      currentLeakRate = 0, brokenLeakRate = 1 }
    _G.energyStorage = { getStorages = function() return { mainTank = vm.tank } end }
    local r1, r2 = vm.node(v3(14, 0, 0.3)), vm.node(v3(14.3, 0, 0.3))
    vm.beam(r1, r2, { deformGroup = "radiator_damage" })
    vm.radiatorBeam = #_G.v.data.beams - 1
    local e1, e2 = vm.node(v3(16, 0, 0.3)), vm.node(v3(16.3, 0, 0.3))
    local engine = { name = "mainEngine", engineBlockNodes = { _G.v.data.nodes[e1].cid, _G.v.data.nodes[e2].cid },
      applyDeformGroupDamage = function(_, amount, kind)
        vm.engineDamage[kind] = (vm.engineDamage[kind] or 0) + amount
      end }
    _G.powertrain = { getDevicesByType = function() return { engine } end,
      getDevice = function() return engine end }
  end
  local TANK, RADIATOR, ENGINE = v3(112.15, -2, 0.3), v3(114.15, -2, 0.3), v3(116.15, -2, 0.3)
  local function settings(extra)
    local out = { dentScale = 1, thicknessScale = 1, tireLeak = "slow", windshieldBreakJ = 2000 }
    for k, val in pairs(extra or {}) do out[k] = val end
    return { length = 4, settings = out }
  end

  it("dumps the fuel of any other car the vanilla way when its tank is hit", function()
    addMechanicals()
    ext.hit(req(TANK, settings()))
    local r = lastReply()
    uninstall()
    expect(r.effects[1].type).toBe("breakBeam")
    expect(vm.broken[1]).toBe(vm.tankBeam)
    expect(vm.tank.currentLeakRate).toBe(0)       -- vanilla's onBeamBroke sets it; we did not
  end)

  it("gives the player's car a slow fuel leak instead, faster with a second hole", function()
    addMechanicals()
    ext.hit(req(TANK, settings({ profile = "normal" })))
    local r = lastReply()
    local one = vm.tank.currentLeakRate
    ext.hit(req(TANK, settings({ profile = "normal" })))
    local two = vm.tank.currentLeakRate
    uninstall()
    expect(r.effects[1].type).toBe("fuelLeak")
    expect(r.effects[1].kind).toBe("fuelTank")
    expect(#vm.broken).toBe(0)
    expect(one).toBeNear(60 / 420, 1e-9)
    expect(two).toBeNear(60 / 210, 1e-9)
  end)

  it("never slows a leak the tank already has", function()
    addMechanicals()
    vm.tank.currentLeakRate = 1                    -- a crash broke the tank: all fuel gone in 60 s
    ext.hit(req(TANK, settings({ profile = "normal" })))
    uninstall()
    expect(vm.tank.currentLeakRate).toBe(1)
  end)

  it("lets the player's radiator take one hit before it leaks", function()
    addMechanicals()
    ext.hit(req(RADIATOR, settings({ profile = "normal" })))
    local first = lastReply()
    local deformedAfterFirst = #vm.deformed
    ext.hit(req(RADIATOR, settings({ profile = "normal" })))
    local second = lastReply()
    uninstall()
    expect(first.effects[1].type).toBe("spared")
    expect(first.effects[1].kind).toBe("radiator")
    expect(deformedAfterFirst).toBe(0)
    expect(second.effects[1].type).toBe("deformBeam")
    expect(vm.deformed[1][1]).toBe(vm.radiatorBeam)
  end)

  it("counts hits on the player's car afresh after a repair", function()
    addMechanicals()
    ext.hit(req(RADIATOR, settings({ profile = "normal" })))
    ext.repair()
    ext.hit(req(RADIATOR, settings({ profile = "normal" })))
    local r = lastReply()
    uninstall()
    expect(r.effects[1].type).toBe("spared")
  end)

  it("does a share of the engine damage on the player's car", function()
    addMechanicals()
    ext.hit(req(ENGINE, settings()))
    local full = vm.engineDamage.main
    vm.engineDamage = {}
    ext.hit(req(ENGINE, settings({ profile = "normal" })))
    local soft = vm.engineDamage.main
    uninstall()
    expect(full > 0).toBeTruthy()
    expect(soft).toBeNear(full * 0.3, 1e-9)
  end)

  it("leaks the player's tyre slowly even in instant mode, and slower than other cars", function()
    ext.hit(req(v3(101.3, -2, 0.3), { settings = { tireLeak = "instant", profile = "normal" } }))
    local start = 30 * 6894.757
    ext.updateGFX(5)
    local soft = vm.pressures[7] - 101325
    uninstall()
    expect(#vm.deflated).toBe(0)
    install()
    ext.hit(req(v3(101.3, -2, 0.3)))
    ext.updateGFX(5)
    local normal = vm.pressures[7] - 101325
    uninstall()
    expect(soft < start).toBeTruthy()
    expect(start - soft < (start - normal) * 0.5).toBeTruthy()
  end)

  it("small dents scale the push with node mass", function()
    ext.hit(req(v3(100, -2, 0.5), { settings = { smallDents = true } }))
    uninstall()
    expect(#vm.forces > 0).toBeTruthy()
    local f = vm.forces[1]
    -- 1.5 kg default node mass, kick ~14 m/s split by weight, over 2 ms: thousands of newtons
    expect(math.abs(f.f.y) > 1000).toBeTruthy()
  end)

  it("reports the trace but applies nothing when damage is off", function()
    ext.hit(req(v3(100, -2, 1.3), { settings = { applyDamage = false } }))
    local r = lastReply()
    uninstall()
    expect(#r.crossings).toBe(1)
    expect(#vm.groups).toBe(0)
    expect(vm.damage).toBe(0)
  end)

  it("describes its hit model and tells GE about a reset", function()
    ext.describe()
    local info = lastReply()
    expect(info.tris).toBe(14)
    expect(info.counts.tire).toBe(2)
    ext.onReset()
    local reset = lastReply()
    uninstall()
    expect(reset.reset).toBe(42)
  end)

  it("works when the extension's own module path is taken, as the game's extension loader does", function()
    -- in game package.loaded["pog/ballistics"] is this extension; the shared modules must not live there
    local savedLoaded = package.loaded["pog/ballistics"]
    package.loaded["pog/ballistics"] = ext
    ext = load("lua/vehicle/extensions/pog/ballistics.lua")
    ext.onExtensionLoaded()
    ext.hit(req(v3(100.1, -2, 0.3)))
    local r = lastReply()
    package.loaded["pog/ballistics"] = savedLoaded
    uninstall()
    expect(r.ok).toBe(true)
    expect(#r.crossings).toBe(1)
  end)

  it("answers a hit that raises with a failed reply instead of going silent", function()
    ext.hit(req(nil)) -- no origin: the trace raises
    local r = lastReply()
    uninstall()
    expect(r.ok).toBe(false)
    expect(r.id).toBe(9)
    expect(r.vehId).toBe(42)
    expect(type(r.error)).toBe("string")
  end)

  it("plays the gunshot sound at the reference node", function()
    local played
    _G.sounds.playSoundOnceAtNode = function(event, node, vol, pitch) played = { event, node, vol, pitch } end
    _G.v.data.refNodes = { [0] = { ref = 5 } }
    ext.shot("event:>Test", 0.8, 1.5)
    uninstall()
    expect(played[1]).toBe("event:>Test")
    expect(played[2]).toBe(5)
    expect(played[3]).toBe(0.8)
    expect(played[4]).toBe(1.5)
  end)

  it("plays the weapon's own gunshot file on a pooled source", function()
    local created, played = {}, {}
    _G.v.data.refNodes = { [0] = { ref = 5 } }
    _G.obj.createSFXSource = function(_, file, desc, profile, node)
      created[#created + 1] = { file = file, desc = desc, profile = profile, node = node }
      return 100 + #created
    end
    _G.obj.setVolumePitch = function(_, snd, vol, pitch)
      played[#played + 1] = { snd = snd, vol = vol, pitch = pitch }
    end
    _G.obj.cutSFX = function() end
    _G.obj.playSFX = function() end
    ext.shot("event:>Test", 0.7, 1.5, "rifle", false, true)
    ext.shot("event:>Test", 0.7, 1.5, "rifle", false, true) -- the first is still ringing: a second voice
    ext.shot("event:>Test", 0.7, 1.5, "rifle", true, true)  -- camera inside: cabin version at the eye
    local eyeNode = _G.v.data.cameras.driver.camNodeID
    uninstall()
    expect(vm.sounds).toBe(0)
    expect(#created).toBe(3)
    expect(created[1].file:match("^/art/sound/pog/gun_ar15_ext_%d%.ogg$")).toBeTruthy()
    expect(created[1].desc).toBe("AudioDefault3D")
    expect(created[1].node).toBe(5)
    expect(created[2].profile ~= created[1].profile).toBeTruthy()
    -- every window up: the window-up cabin version (the blast trapped inside)
    expect(created[3].file:match("^/art/sound/pog/gun_ar15_cab_%d%.ogg$")).toBeTruthy()
    expect(created[3].node).toBe(eyeNode)
    expect(#played).toBe(3)
    expect(played[1].vol).toBe(0.7)
    expect(math.abs(played[1].pitch - 1) <= 0.03).toBeTruthy() -- not the placeholder's 1.5
  end)

  it("plays the outside gunshot at the car's corner nearest the muzzle", function()
    local created = {}
    _G.v.data.refNodes = { [0] = { ref = 5 } }
    _G.obj.createSFXSource = function(_, file, _, _, node)
      created[#created + 1] = { file = file, node = node }
      return 100 + #created
    end
    _G.obj.setVolumePitch = function() end
    _G.obj.cutSFX = function() end
    _G.obj.playSFX = function() end
    local front = v3(100 + 9.5, -1, 1.6) -- just past the windshield end of the car (x 8..9)
    local back = v3(100 - 1, -1, 0)
    ext.shot("event:>Test", 0.7, 1, "rifle", false, true, nil, front)
    ext.shot("event:>Test", 0.7, 1, "rifle", false, true, nil, back)
    local pf = _G.obj:getNodePosition(created[1].node)
    local pb = _G.obj:getNodePosition(created[2].node)
    uninstall()
    expect(created[1].node ~= created[2].node).toBeTruthy()
    expect(pf.x > 7).toBeTruthy()
    expect(pb.x < 0).toBeTruthy()
  end)

  -- Sound sources the fake hands out: every createSFXSource and every play is recorded.
  local function recordSources(failing)
    local created, played = {}, {}
    _G.v.data.refNodes = { [0] = { ref = 5 } }
    _G.obj.createSFXSource = function(_, file, desc, profile, node)
      created[#created + 1] = { file = file, desc = desc, profile = profile, node = node }
      if failing then return nil end
      return 100 + #created
    end
    _G.obj.setVolumePitch = function(_, snd, vol, pitch)
      played[#played + 1] = { snd = snd, vol = vol, pitch = pitch }
    end
    _G.obj.cutSFX = function() end
    _G.obj.playSFX = function() end
    return created, played
  end
  local DOOR = v3(100.1, -2, 0.3)
  local function withFiles(extra)
    local out = { dentScale = 1, thicknessScale = 1, tireLeak = "slow", windshieldBreakJ = 2000, impactFiles = true }
    for k, val in pairs(extra or {}) do out[k] = val end
    return { settings = out }
  end

  it("plays the mod's sheet-metal hit on a pooled source at the car instead of the crash clunk", function()
    local created, played = recordSources()
    ext.hit(req(DOOR, withFiles()))
    uninstall()
    expect(vm.sounds).toBe(0)
    expect(#created).toBe(1)
    expect(created[1].file:match("^/art/sound/pog/hit_panel_ext_%d%.ogg$")).toBeTruthy()
    expect(created[1].desc).toBe("AudioDefault3D")
    -- at the car's corner nearest the hit, not its reference node (Greyson 2026-12-10)
    expect(created[1].node ~= 5).toBeTruthy()
    expect(#played).toBe(1)
    expect(played[1].vol).toBeNear(0.9, 1e-9)
    expect(math.abs(played[1].pitch - 1) <= 0.061).toBeTruthy()
  end)

  it("plays the cabin version at the driver's head when the listener sits in the car that is hit", function()
    local created, played = recordSources()
    ext.hit(req(DOOR, withFiles({ listenerInside = true })))
    local eyeNode = _G.v.data.cameras.driver.camNodeID
    uninstall()
    expect(created[1].file:match("^/art/sound/pog/hit_panel_int_%d%.ogg$")).toBeTruthy()
    expect(created[1].node).toBe(eyeNode)
    expect(played[1].vol).toBeNear(1.25, 1e-9)
    expect(#created).toBe(1) -- the round ending in the cabin comes a few ms later (updateGFX)
  end)

  it("follows a round through the skin of the car you sit in into the cabin, a moment later", function()
    local created, played = recordSources()
    ext.hit(req(DOOR, withFiles({ listenerInside = true })))
    local before = #created
    local t0 = os.clock()
    while os.clock() - t0 < 0.02 do end -- the follow-up waits a few ms of wall clock
    ext.updateGFX(0.02)
    uninstall()
    expect(before).toBe(1)
    expect(#created).toBe(2)
    expect(created[2].file:match("^/art/sound/pog/hit_cabin_int_%d%.ogg$")).toBeTruthy()
    expect(played[2].vol).toBeNear(1.1 * 0.85, 1e-9)
  end)

  it("plays a far hit late, by the time sound takes to reach the listener (settings.soundDelay)", function()
    local created = recordSources()
    ext.hit(req(DOOR, withFiles({ soundDelay = 0.03 })))
    local before = #created
    ext.updateGFX(0.01)
    local early = #created
    local t0 = os.clock()
    while os.clock() - t0 < 0.04 do end
    ext.updateGFX(0.02)
    uninstall()
    expect(before).toBe(0)
    expect(early).toBe(0)
    expect(#created).toBe(1)
    expect(created[1].file:match("^/art/sound/pog/hit_panel_ext_%d%.ogg$")).toBeTruthy()
  end)

  it("does not play the same hit variant twice in a row", function()
    local created = recordSources()
    for _ = 1, 6 do ext.hit(req(DOOR, withFiles())) end
    uninstall()
    local seen = {}
    for _, c in ipairs(created) do seen[c.file] = true end
    local distinct = 0
    for _ in pairs(seen) do distinct = distinct + 1 end
    expect(distinct >= 2).toBeTruthy()
  end)

  it("keeps the game's own event for hits without the files setting and for glass", function()
    local created = recordSources()
    ext.hit(req(DOOR))                                       -- settings without impactFiles
    local afterDoor = vm.sounds
    ext.hit(req(v3(100.1, -2, 1.2), withFiles()))            -- the side window
    uninstall()
    expect(afterDoor).toBe(1)
    expect(vm.sounds).toBe(2)
    expect(vm.lastSound).toContain("Glass")
    expect(#created).toBe(0)
  end)

  it("falls back to the game's event when an impact file cannot be loaded, and stops retrying it", function()
    local created = recordSources(true)
    for _ = 1, 12 do ext.hit(req(DOOR, withFiles())) end
    uninstall()
    expect(vm.sounds).toBe(12)
    expect(#created <= 4).toBeTruthy()                       -- at most once per variant
  end)

  it("reports how many impact files played and failed in its self-test state", function()
    recordSources()
    ext.hit(req(DOOR, withFiles()))
    ext.selfTestState(1, {})
    local r = lastReply()
    uninstall()
    expect(r.ok).toBe(true)
    expect(r.impactSounds).toBe(1)
    expect(r.soundFailures).toBe(0)
  end)

  it("plays a named impact sound for the game engine side: a near-miss snap, a world hit", function()
    local created, played = recordSources()
    ext.impactSound("snap", 0.5, 1, false)
    ext.impactSound("world", 0.8, 1, true)
    ext.impactSound("no such sound", 1, 1, false)
    local eyeNode = _G.v.data.cameras.driver.camNodeID
    uninstall()
    expect(#created).toBe(2)
    expect(created[1].file:match("^/art/sound/pog/hit_snap_%d%.ogg$")).toBeTruthy()
    expect(created[1].node).toBe(5)
    expect(created[2].file:match("^/art/sound/pog/hit_world_%d%.ogg$")).toBeTruthy()
    expect(created[2].node).toBe(eyeNode)
    expect(played[1].vol).toBeNear(0.5 * 1.3, 1e-9)          -- the caller's volume times the sound's own
    expect(played[2].vol).toBeNear(0.8 * 0.8, 1e-9)
  end)

  it("cross-fades the inside and outside gunshot as the head leans out of the window", function()
    local created, played = {}, {}
    _G.v.data.refNodes = { [0] = { ref = 5 } }
    _G.obj.createSFXSource = function(_, file)
      created[#created + 1] = file
      return 200 + #created
    end
    _G.obj.setVolumePitch = function(_, _, vol) played[#played + 1] = vol end
    _G.obj.cutSFX = function() end
    _G.obj.playSFX = function() end
    ext.shot("event:>Test", 1, 1, "pistol", true, true, 0.5) -- halfway out
    ext.shot("event:>Test", 1, 1, "pistol", true, true, 0)   -- in the seat: inside version only
    uninstall()
    expect(#played).toBe(3)
    expect(created[1]:find("_cab_", 1, true) ~= nil).toBeTruthy()
    expect(created[2]:find("_ext_", 1, true) ~= nil).toBeTruthy()
    expect(played[1]).toBeNear(math.sqrt(0.5), 1e-9) -- equal power
    expect(played[2]).toBeNear(math.sqrt(0.5), 1e-9)
    expect(played[3]).toBeNear(1, 1e-9)
  end)

  it("plays the window-down cabin shot once a window is open, at the cabin loudness", function()
    local created, played = {}, {}
    _G.v.data.refNodes = { [0] = { ref = 5 } }
    _G.obj.createSFXSource = function(_, file)
      created[#created + 1] = file
      return 300 + #created
    end
    _G.obj.setVolumePitch = function(_, _, vol) played[#played + 1] = vol end
    _G.obj.cutSFX = function() end
    _G.obj.playSFX = function() end
    ext.shot("event:>Test", 1, 1, "pistol", true, true, 0, nil, 2.5) -- sealed: window-up version, cabin volume
    ext.setWindow("driver", true, 7)
    ext.shot("event:>Test", 1, 1, "pistol", true, true, 0, nil, 2.5) -- window down
    uninstall()
    expect(created[1]:find("_cab_", 1, true) ~= nil).toBeTruthy()
    expect(created[2]:find("_int_", 1, true) ~= nil).toBeTruthy()
    expect(played[1]).toBeNear(2.5, 1e-9)
    expect(played[2]).toBeNear(2.5, 1e-9)
  end)

  it("plays a far gunshot late, with the window state from the moment it was fired", function()
    local created = {}
    _G.v.data.refNodes = { [0] = { ref = 5 } }
    _G.obj.createSFXSource = function(_, file)
      created[#created + 1] = file
      return 300 + #created
    end
    _G.obj.setVolumePitch = function() end
    _G.obj.cutSFX = function() end
    _G.obj.playSFX = function() end
    ext.shot("event:>Test", 1, 1, "pistol", true, true, 0, nil, 1, 0.03) -- sealed when fired
    ext.setWindow("driver", true, 7)
    ext.updateGFX(0.01)
    local early = #created
    local t0 = os.clock()
    while os.clock() - t0 < 0.04 do end
    ext.updateGFX(0.02)
    uninstall()
    expect(early).toBe(0)
    expect(#created).toBe(1)
    expect(created[1]:find("_cab_", 1, true) ~= nil).toBeTruthy()
  end)

  it("falls back to the placeholder event when a sound file cannot be loaded, and stops retrying", function()
    local tries = 0
    _G.v.data.refNodes = { [0] = { ref = 5 } }
    _G.obj.createSFXSource = function() tries = tries + 1 return nil end
    ext.shot("event:>Test", 0.7, 1.5, "pistol", false, true)
    ext.shot("event:>Test", 0.7, 1.5, "pistol", false, true)
    uninstall()
    expect(tries).toBe(1)
    expect(vm.sounds).toBe(2)
    expect(vm.lastSound).toBe("event:>Test")
  end)

  it("uses the placeholder when files are switched off or the weapon has none", function()
    local tries = 0
    _G.obj.createSFXSource = function() tries = tries + 1 return 1 end
    ext.shot("event:>Test", 0.7, 1.5, "rifle", false, false)
    ext.shot("event:>Test", 0.7, 1.5, "nailgun", false, true)
    uninstall()
    expect(tries).toBe(0)
    expect(vm.sounds).toBe(2)
  end)

  it("survives a broken engine call and reports it", function()
    _G.obj.applyForceVectorTime = function() error("nope") end
    ext.hit(req(v3(100, -2, 0.5)))
    local r = lastReply()
    uninstall()
    expect(r.ok).toBe(true)
    expect(r.errors >= 1).toBeTruthy()
    expect(r.lastError).toContain("applyForceVectorTime")
  end)
end)

describe("pog_ballistics: player gun support", function()
  before_each(install)

  it("toggles the driver window: the pane on the eye's side nearest along the car", function()
    ext.toggleWindow("driver", 5)
    local r = lastReply()
    expect(r.id).toBe(5)
    expect(r.found).toBe(true)
    expect(r.pane).toBe("doorglass_RL_break")
    expect(r.open).toBe(true)
    expect(r.meshes[1]).toBe("car_doorglass_RL")
    -- open: a round flies through without touching it
    ext.hit(req(v3(103.5, -2, 1.3)))
    expect(#lastReply().crossings).toBe(0)
    ext.toggleWindow("driver", 6)
    local closed = lastReply()
    uninstall()
    expect(closed.open).toBe(false)
  end)

  it("a police officer sets his window down and up, and the police gunfight hears about it", function()
    local heard = {}
    local savedGf = rawget(_G, "pog_chase_gunfight")
    _G.pog_chase_gunfight = { onWindow = function(r) heard[#heard + 1] = r end }
    ext.setWindow("driver", true, 3, "police")
    assert(loadstring(vm.toGE[#vm.toGE]))()
    ext.setWindow("driver", true, 4, "police") -- already down: stays down (no toggle)
    assert(loadstring(vm.toGE[#vm.toGE]))()
    ext.hit(req(v3(103.5, -2, 1.3)))
    local through = #lastReply().crossings
    ext.setWindow("driver", false, 0, "police")
    assert(loadstring(vm.toGE[#vm.toGE]))()
    _G.pog_chase_gunfight = savedGf
    uninstall()
    expect(heard[1].id).toBe(3)
    expect(heard[1].open).toBe(true)
    expect(heard[1].meshes[1]).toBe("car_doorglass_RL")
    expect(heard[2].open).toBe(true)
    expect(through).toBe(0)
    expect(heard[3].open).toBe(false)
  end)

  it("picks the passenger window on the other side", function()
    ext.toggleWindow("passenger", 7)
    local r = lastReply()
    uninstall()
    expect(r.pane).toBe("doorglass_FL_break")
  end)

  it("will not open a broken window, whether we or a crash broke it", function()
    vm.toGE = {}
    _G.beamstate.brokenBreakGroups.doorglass_FL = true -- vanilla crash damage
    ext.toggleWindow("passenger", 8)
    local r = lastReply()
    uninstall()
    expect(r.broken).toBe(true)
    expect(r.open).toBe(nil)
  end)

  it("lets rounds through a window a crash already broke", function()
    _G.beamstate.brokenBreakGroups.doorglass_RL = true
    ext.hit(req(v3(103.5, -2, 1.3)))
    local r = lastReply()
    uninstall()
    expect(#r.crossings).toBe(0)
  end)

  it("tells the gun which side windows the car has and whether they are broken", function()
    ext.windowInfo(21)
    local r = lastReply()
    expect(r.id).toBe(21)
    expect(r.driver.found).toBe(true)
    expect(r.driver.broken).toBe(false)
    expect(r.passenger.found).toBe(true)
    _G.beamstate.brokenBreakGroups.doorglass_FL = true -- the passenger pane, broken in a crash
    ext.windowInfo(22)
    local after = lastReply()
    uninstall()
    expect(after.passenger.broken).toBe(true)
    expect(after.driver.broken).toBe(false)
  end)

  it("tells the gun where the driver's eye is, in the car's frame", function()
    ext.eyeInfo(9)
    local r = lastReply()
    expect(r.id).toBe(9)
    expect(r.found).toBe(true)
    expect(r.f).toBeNear(0.3, 1e-6)
    expect(math.abs(r.r)).toBeNear(0.4, 1e-6)
    expect(r.r * r.side > 0).toBeTruthy() -- side is the eye's side of the centre line
    -- the driver's door glass across the car, for the gun hand just outside it (Greyson 2026-12-11)
    expect(type(r.glassR)).toBe("number")
    expect(r.glassR > math.abs(r.r)).toBeTruthy()
    expect(r.source).toBe("cameras.driver") -- the driver dummy's head, not the hood camera
    _G.v.data.cameras = nil
    ext.eyeInfo(10)
    local none = lastReply()
    uninstall()
    expect(none.found).toBe(false)
  end)

  it("breaks the window the gun fires through, once, and will not open it afterwards", function()
    ext.breakWindow("passenger", 11)
    local r = lastReply()
    expect(r.action).toBe("breakWindow")
    expect(r.pane).toBe("doorglass_FL_break")
    expect(r.broken).toBe(true)
    expect(r.broke).toBe(true)
    ext.breakWindow("passenger", 12)
    local again = lastReply()
    ext.toggleWindow("passenger", 13)
    local toggle = lastReply()
    uninstall()
    expect(again.broken).toBe(true)
    expect(again.broke).toBe(nil)
    expect(toggle.broken).toBe(true)
    expect(toggle.open).toBe(nil)
  end)

  it("closes an open window before breaking it, so the broken glass shows", function()
    ext.toggleWindow("driver", 14)
    expect(lastReply().open).toBe(true)
    ext.breakWindow("driver", 15)
    local r = lastReply()
    ext.hit(req(v3(103.5, -2, 1.3))) -- through the (now broken) window: nothing left to cross
    local through = lastReply()
    uninstall()
    expect(r.broke).toBe(true)
    expect(#through.crossings).toBe(0)
  end)
end)

describe("pog_ballistics: self-test", function()
  before_each(install)

  it("plans confirmed rays on the car's own hit model, in world coordinates, without damaging it", function()
    ext.selfTestPlan(5)
    local r = lastReply()
    uninstall()
    expect(r.ok).toBe(true)
    expect(r.reqId).toBe(5)
    expect(r.vehId).toBe(42)
    expect(r.carPos.x).toBe(100)
    local by = {}
    for _, t in ipairs(r.targets) do by[t.id] = t end
    expect(by.tire.found).toBe(true)
    expect(by.tire.wheelId).toBe(0)
    expect(by.tire.to.x > 100.9 and by.tire.to.x < 101.7).toBeTruthy() -- the tyre quad, at the car's position
    expect(by.sideGlass.found).toBe(true)
    expect(by.engine.found).toBe(false)
    expect(by.engine.reason).toContain("no engine")
    expect(#vm.forces).toBe(0)
    expect(#vm.groups).toBe(0)
    expect(#vm.deformGroups).toBe(0)
    expect(vm.sounds).toBe(0)
  end)

  it("reads tyre pressure and broken glass beams from the game, with its own records", function()
    ext.selfTestState(6, { "doorglass_RL" })
    local before = lastReply()
    expect(before.ok).toBe(true)
    expect(before.reqId).toBe(6)
    expect(#before.wheels).toBe(1)
    expect(before.wheels[1].wheelId).toBe(0)
    expect(before.wheels[1].name).toBe("FL")
    expect(before.wheels[1].gaugePa).toBeNear(30 * 6894.757, 1)
    expect(before.wheels[1].leaking).toBe(false)
    expect(before.groups).toEqual({ { name = "doorglass_RL", beams = 2, broken = 0, vanilla = false } })
    expect(before.errors).toBe(0)
    -- a tyre hit starts a leak; the game breaks one glass beam and flags the group
    ext.hit(req(v3(101.3, -2, 0.3)))
    ext.updateGFX(5)
    vm.beamBroken[0] = true
    _G.beamstate.brokenBreakGroups.doorglass_RL = true
    ext.selfTestState(7, { "doorglass_RL" })
    local after = lastReply()
    uninstall()
    expect(after.wheels[1].leaking).toBe(true)
    expect(after.wheels[1].gaugePa < before.wheels[1].gaugePa).toBeTruthy()
    expect(after.groups[1].broken).toBe(1)
    expect(after.groups[1].vanilla).toBe(true)
    local puncture
    for _, e in ipairs(after.effects) do
      if e.type == "puncture" then puncture = e.n end
    end
    expect(puncture).toBe(1)
  end)

  it("lists deform groups it triggered (a cracked windshield, a trunk light)", function()
    ext.hit(req(v3(106.15, -2, 0.9))) -- the tailgate light
    ext.selfTestState(8, {})
    local r = lastReply()
    uninstall()
    expect(r.triggered).toEqual({ "tailgatelight_L_break" })
    expect(r.groups).toEqual({})
  end)

  it("answers with ok = false when the car has no axes, instead of raising", function()
    _G.obj.getDirectionVector = function() error("gone") end
    ext.selfTestPlan(9)
    local r = lastReply()
    uninstall()
    expect(r.ok).toBe(false)
    expect(r.reqId).toBe(9)
    expect(r.error).toContain("no car axes")
  end)
end)

describe("pog_ballistics: choosePane", function()
  local ax = { fwd = { x = 1, y = 0, z = 0 }, up = { x = 0, y = 0, z = 1 }, right = { x = 0, y = -1, z = 0 } }
  local panes = {
    doorglass_FR_break = { kind = "glass", c = { x = 0.4, y = -0.85, z = 1.2 } },
    doorglass_RR_break = { kind = "glass", c = { x = -0.6, y = -0.85, z = 1.2 } },
    doorglass_FL_break = { kind = "glass", c = { x = 0.4, y = 0.85, z = 1.2 } },
    quarterglass_L_break = { kind = "glass", c = { x = -1.6, y = 0.85, z = 1.2 } },
    windshield_break = { kind = "windshield", c = { x = 1.0, y = 0, z = 1.2 } },
    bad_break = { kind = "glass", used = false, c = { x = 0.1, y = 0.85, z = 1.2 } },
  }
  local function centre(p) return p.c end
  local ext2

  before_each(function()
    install()
    ext2 = ext
    uninstall()
  end)

  it("takes the front door glass beside the driver, and the one across for the passenger", function()
    -- eye slightly behind the front door glass centre, on the right (-y) side: right-hand drive here
    local eye = { x = 0.0, y = -0.4, z = 1.2 }
    expect(ext2.choosePane(panes, centre, eye, 1, ax, "driver")).toBe("doorglass_FR_break")
    expect(ext2.choosePane(panes, centre, eye, 1, ax, "passenger")).toBe("doorglass_FL_break")
  end)

  it("prefers a front door window over a rear one at the same distance", function()
    local eye = { x = -0.1, y = -0.4, z = 1.2 } -- exactly between front (0.4) and rear (-0.6)
    expect(ext2.choosePane(panes, centre, eye, 1, ax, "driver")).toBe("doorglass_FR_break")
  end)

  it("skips windshields and panes the model does not trust", function()
    local eye = { x = 0.1, y = 0.4, z = 1.2 }
    expect(ext2.choosePane(panes, centre, eye, -1, ax, "driver")).toBe("doorglass_FL_break")
  end)

  it("returns nil when that side has no side glass", function()
    expect(ext2.choosePane({ windshield_break = panes.windshield_break }, centre, { x = 0, y = 0, z = 1 }, 1, ax,
      "driver")).toBe(nil)
  end)
end)
