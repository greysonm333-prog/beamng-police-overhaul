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
    deformed = {}, deflated = {}, deformGroups = {}, materials = {},
    damage = 0, sounds = 0, particles = 0, engineDamage = {} }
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
  local tg = quad(-0.85, 6.0, 6.3, 0.8, 1.0)
  beam(tg[1], tg[3], { deformGroup = "tailgatelight_L_break" })
  _G.vec3 = v3
  _G.v = { data = { nodes = nodes, beams = beams, triangles = tris, wheels = { [0] = { pressureGroup = "tireFL",
    name = "FL" } }, pressureGroups = { tireFL = 7 } } }
  _G.obj = {
    getID = function() return 42 end,
    getPosition = function() return v3(100, 0, 0) end,
    getNodePosition = function(_, cid) return rel[cid] end,
    queueGameEngineLua = function(_, chunk) vm.toGE[#vm.toGE + 1] = chunk end,
    breakBeam = function(_, cid) vm.broken[#vm.broken + 1] = cid end,
    applyForceVectorTime = function(_, cid, f, dt) vm.forces[#vm.forces + 1] = { cid = cid, f = f, dt = dt } end,
    getGroupPressure = function(_, pg) return vm.pressures[pg] end,
    setGroupPressure = function(_, pg, p) vm.pressures[pg] = p end,
    addParticleByNodesRelative = function() vm.particles = vm.particles + 1 end,
    switchMaterial = function(_, msc, mat) vm.materials[msc] = mat end,
    resetMaterials = function(_, msc) vm.materials[msc] = nil end,
  }
  _G.beamstate = {
    breakBreakGroup = function(g) vm.groups[#vm.groups + 1] = g end,
    triggerDeformGroup = function(g) vm.deformGroups[#vm.deformGroups + 1] = g end,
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
  _G.pog_weapons_main = {
    onVehicleResult = function(r) captured = r end, onVehicleInfo = function(i) captured = i end,
    onVehicleReset = function(id) captured = { reset = id } end,
  }
  assert(loadstring(vm.toGE[#vm.toGE]))()
  _G.pog_weapons_main = savedMain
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

  it("splinters side glass with a pistol round, then shatters it through beamstate", function()
    ext.hit(req(v3(100, -2, 1.3)))
    expect(#vm.groups).toBe(0)
    expect(vm.lastSound).toContain("impact_glass")
    local first = lastReply()
    expect(first.crossings[1].glassDamage > 0.3).toBeTruthy()
    ext.hit(req(v3(100.1, -2, 1.3)))
    local second = lastReply()
    uninstall()
    expect(vm.groups[1]).toBe("door_glass")
    expect(vm.lastSound).toContain("glassbreaksound")
    expect(second.crossings[1].shattered).toBe(true)
  end)

  it("spiderwebs a beam-built window with the windshield material, then breaks it the vanilla way", function()
    ext.hit(req(v3(103.5, -2, 1.3)))
    expect(vm.materials[7]).toBe("car_windshield_dmg")
    expect(#vm.deformGroups).toBe(0)
    expect(#vm.groups).toBe(0)
    ext.hit(req(v3(103.6, -2, 1.3)))
    ext.hit(req(v3(103.7, -2, 1.3))) -- a third round flies through the open frame
    uninstall()
    expect(vm.deformGroups[1]).toBe("doorglass_RL_break") -- shard material
    expect(#vm.groups).toBe(1)
    expect(vm.groups[1]).toBe("doorglass_RL") -- glass-only breakGroup: vanilla particles + sound
    expect(#vm.broken).toBe(0)
  end)

  it("puts the window's own material back on a reset", function()
    ext.hit(req(v3(103.5, -2, 1.3)))
    ext.onReset()
    uninstall()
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
    expect(info.tris).toBe(12)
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
