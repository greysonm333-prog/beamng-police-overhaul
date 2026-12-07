-- Drives the whole spawn spike through a session against (a) no engine at all and
-- (b) a small fake engine, to prove it never raises a Lua error, cleans up after
-- itself and restores what it changed. The fake engine checks plumbing only; it
-- says nothing about how the real engine behaves.

local load = require("modfile")
local Session = load("lua/ge/extensions/pog/spike/session.lua")

local ENGINE_GLOBALS = {
  "core_vehicles", "core_camera", "map", "castRayStatic", "quatFromDir", "vec3", "getObjectByID", "be",
  "gameplay_traffic", "gameplay_police", "core_vehicleActivePooling", "FS", "extensions", "spawn",
}

local function clearEngine()
  for _, name in ipairs(ENGINE_GLOBALS) do
    _G[name] = nil
  end
  _G.pog_spike_spawn = nil
end

local function loadSpike()
  _G.pog_core_probe = load("lua/ge/extensions/pog/core/probe.lua")
  _G.pog_spike_spawn_geometry = load("lua/ge/extensions/pog/spike/spawn/geometry.lua")
  _G.pog_spike_spawn_stats = load("lua/ge/extensions/pog/spike/spawn/stats.lua")
  _G.pog_spike_spawn_configs = load("lua/ge/extensions/pog/spike/spawn/configs.lua")
  local spike = load("lua/ge/extensions/pog/spike/spawn.lua")
  _G.pog_spike_spawn = spike
  return spike
end

local function run(spike, params, maxSeconds)
  local s = Session.new("spawn", spike, { params = params or {} })
  s:start()
  local t = 0
  while not s.finished and t < (maxSeconds or 400) do
    s:step(1 / 60)
    t = t + 1 / 60
  end
  return s
end

local function findCheck(s, name)
  for _, c in ipairs(s.result.checks) do
    if c.name == name then
      return c
    end
  end
  return nil
end

local function hasUncaught(s)
  return findCheck(s, "uncaught error") ~= nil or findCheck(s, "cleanup") ~= nil
end

-- Fake engine ----------------------------------------------------------------------------------

local function makeVec(x, y, z)
  return { x = x, y = y, z = z }
end

local function buildFakeEngine()
  local world = { vehicles = {}, nextId = 100, deleted = {} }

  local function newVehicle(pos)
    local id = world.nextId
    world.nextId = id + 1
    local veh = { id = id, pos = pos, dir = makeVec(0, 1, 0), vel = makeVec(0, 0, 0), active = 1, hidden = false }
    function veh.getID(self) return self.id end
    function veh.getPosition(self) return self.pos end
    function veh.getDirectionVector(self) return self.dir end
    function veh.getVelocity(self) return self.vel end
    function veh.queueLuaCommand(_, _) end
    function veh.setDynDataFieldbyName(_, _, _, _) end
    function veh.getRefNodeId(_) return 0 end
    function veh.applyClusterVelocityScaleAdd(self, _, _, vx, vy, vz) self.vel = makeVec(vx, vy, vz) end
    function veh.setPosRot(self, x, y, z) self.pos = makeVec(x, y, z) end
    function veh.setActive(self, a) self.active = a end
    function veh.setHidden(self, h) self.hidden = h end
    function veh.isHidden(self) return self.hidden end
    function veh.delete(self)
      world.vehicles[self.id] = nil
      world.deleted[#world.deleted + 1] = self.id
    end
    world.vehicles[id] = veh
    return veh
  end
  local player = newVehicle(makeVec(0, 0, 0))

  -- A straight two-way road along x from -500 to 500 m, a node every 20 m, edges on one node only.
  local nodes = {}
  for i = -25, 25 do
    local links = {}
    if i < 25 then
      links["n" .. (i + 1)] = { drivability = 1, oneWay = false }
    end
    nodes["n" .. i] = { pos = makeVec(i * 20, 0, 0), radius = 4, links = links }
  end

  _G.vec3 = function(x, y, z) return makeVec(x, y, z) end
  _G.quatFromDir = function(d) return { x = d.x, y = d.y, z = 0, w = 1 } end
  _G.getObjectByID = function(id) return world.vehicles[id] end
  _G.be = {
    getPlayerVehicle = function(_, _) return player end,
    getObjectActive = function(_, id) local v = world.vehicles[id] return v and v.active == 1 end,
  }
  _G.core_camera = {
    getPosition = function() return makeVec(0, 0, 1.6) end,
    getForward = function() return makeVec(0, 1, 0) end, -- looking across the road
    getFovDeg = function() return 60 end,
  }
  _G.map = {
    getMap = function() return { nodes = nodes } end,
    findClosestRoad = function() return "n0", "n1", 1.5 end,
    objects = {},
  }
  _G.castRayStatic = function(_, _, len) return len * 0.5 end -- everything is occluded
  local trafficState = "off"
  _G.gameplay_traffic = { getState = function() return trafficState end, getTrafficData = function() return {} end }
  local vars = { strictness = 0.5, scoreLevels = { 100, 500, 2000 } }
  _G.gameplay_police = {
    enabled = true,
    getPoliceVars = function() return vars end,
    setPursuitVars = function(data) for k, v in pairs(data) do vars[k] = v end end,
    setPursuitMode = function() end,
    getPoliceVehicles = function() return {} end,
  }
  _G.core_vehicles = {
    getConfigList = function()
      return { configs = { { model_key = "fullsize", key = "police", ["Config Type"] = "Police" } } }
    end,
    spawnNewVehicle = function(_, opt) return newVehicle(opt.pos) end,
  }
  local pools = {}
  _G.core_vehicleActivePooling = {
    createPool = function(data)
      local pool = { id = 1, name = data.name, allVehs = {} }
      function pool.insertVeh(self, id) self.allVehs[id] = world.vehicles[id].active end
      function pool.deletePool(_) end
      pools[1] = pool
      return pool
    end,
    deletePool = function(id) pools[id] = nil end,
  }
  -- Keep the pool's list in step with setActive, as the real onVehicleActiveChanged hook does.
  local baseNew = newVehicle
  newVehicle = function(pos)
    local veh = baseNew(pos)
    local setActive = veh.setActive
    function veh.setActive(self, a)
      setActive(self, a)
      for _, pool in pairs(pools) do
        if pool.allVehs[self.id] ~= nil then
          pool.allVehs[self.id] = a
        end
      end
    end
    return veh
  end
  _G.FS = { fileExists = function() return false end }
  return world, vars, pools
end

-- Specs ------------------------------------------------------------------------------------------

describe("spawn spike without an engine", function()
  it("fails checks cleanly and never raises", function()
    clearEngine()
    local s = run(loadSpike())
    expect(s.finished).toBe(true)
    expect(hasUncaught(s)).toBe(false)
    expect(s.result.status).toBe("done")
    expect(findCheck(s, "core_vehicles.spawnNewVehicle exists").ok).toBe(false)
    expect(findCheck(s, "cold spawns measured").ok).toBe(false)
  end)

  it("stops at once when a helper module is missing", function()
    clearEngine()
    local spike = loadSpike()
    _G.pog_spike_spawn_stats = nil
    local s = run(spike)
    expect(s.result.status).toBe("error")
    expect(findCheck(s, "helper modules loaded").ok).toBe(false)
  end)
end)

describe("spawn spike against a fake engine", function()
  local world, vars, pools, s

  before_each(function()
    clearEngine()
    local spike = loadSpike()
    world, vars, pools = buildFakeEngine()
    s = run(spike, { motionSeconds = 1, poolTrials = 1 })
  end)

  it("runs every step without a Lua error", function()
    expect(hasUncaught(s)).toBe(false)
    expect(s.result.status).toBe("done")
  end)

  it("finds hidden, spread-out spawn points on the road", function()
    expect(findCheck(s, "out-of-view spawn points found").ok).toBe(true)
    expect(findCheck(s, "spawn points hidden by static raycast").ok).toBe(true)
    local search = s.result.records.spawnPointSearch
    expect(search.counts.noTwoWayLink).toBe(0) -- edges stored on one node are still found
    for _, p in ipairs(search.chosen) do
      expect(p.distance >= 150 and p.distance <= 400).toBe(true)
    end
  end)

  it("spawns, measures and teleports through every cheaper path", function()
    expect(#s.result.records.coldSpawns).toBe(3)
    expect(s.result.records.spawnConfig.source).toBe("stockPreferred")
    local paths = s.result.records.cheaperPaths
    expect(#paths.activate).toBe(1)
    expect(#paths.unhide).toBe(1)
    expect(#paths.teleport).toBe(1)
    expect(paths.teleport[1].method).toBe("setPosRot")
    expect(findCheck(s, "core_vehicleActivePooling tracks setActive").ok).toBe(true)
  end)

  it("deletes every vehicle it spawned and restores police state", function()
    local remaining = 0
    for id in pairs(world.vehicles) do
      if id ~= 100 then
        remaining = remaining + 1
      end
    end
    expect(remaining).toBe(0)
    expect(world.vehicles[100]).toBeTruthy() -- the player car is untouched
    expect(findCheck(s, "all spawned vehicles deleted").ok).toBe(true)
    expect(_G.gameplay_police.enabled).toBe(true)
    expect(vars.strictness).toBe(0.5)
    expect(next(pools)).toBeNil()
    expect(findCheck(s, "vanilla traffic/police settings restored").ok).toBe(true)
  end)
end)
