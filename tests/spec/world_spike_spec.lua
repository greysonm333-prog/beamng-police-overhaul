-- Smoke tests for the `world` spike: drive it with the real Session, once with
-- a small fake engine and once with no engine at all. They prove the phase
-- logic runs end to end and that missing APIs become failed checks, never Lua
-- errors. They say nothing about real engine behaviour; that is what the
-- in-game run is for.

local load = require("modfile")
local Session = load("lua/ge/extensions/pog/spike/session.lua")

local ENGINE_GLOBALS = {
  "map", "castRayStatic", "Engine", "be", "core_camera", "getPlayerVehicle", "vec3",
  "getCameraPosition", "getCameraForward", "pog_core_probe", "pog_spike_world_metrics",
}

local function clearGlobals()
  for _, name in ipairs(ENGINE_GLOBALS) do
    _G[name] = nil
  end
end

local function loadHelpers()
  _G.pog_core_probe = load("lua/ge/extensions/pog/core/probe.lua")
  _G.pog_spike_world_metrics = load("lua/ge/extensions/pog/spike/world/metrics.lua")
end

local function v3(x, y, z)
  return { x = x, y = y, z = z }
end

-- A 6 x 6 grid of nodes 100 m apart, flat ground at z = 0, a wall of static
-- collision along x = 150 that blocks rays crossing it, and a player car at
-- (20, 20) facing +y. Edges are stored single-sided like BeamNG.
local function installFakeEngine()
  local nodes = {}
  local function id(i, j) return "n" .. i .. "_" .. j end
  for i = 0, 5 do
    for j = 0, 5 do
      nodes[id(i, j)] = { pos = v3(i * 100, j * 100, 0), radius = 4, links = {} }
    end
  end
  for i = 0, 5 do
    for j = 0, 5 do
      if i < 5 then nodes[id(i, j)].links[id(i + 1, j)] = { drivability = 1, oneWay = false, lanes = "-+" } end
      if j < 5 then nodes[id(i, j)].links[id(i, j + 1)] = { drivability = 1, oneWay = false, lanes = "-+" } end
    end
  end

  local function closest(pos)
    local best, bestD
    for k, n in pairs(nodes) do
      local d = (n.pos.x - pos.x) ^ 2 + (n.pos.y - pos.y) ^ 2
      if not bestD or d < bestD then best, bestD = k, d end
    end
    local i, j = best:match("n(%d)_(%d)")
    local other = tonumber(i) < 5 and id(tonumber(i) + 1, tonumber(j)) or id(tonumber(i) - 1, tonumber(j))
    return best, other, math.sqrt(bestD)
  end

  _G.vec3 = v3
  _G.map = {
    getMap = function() return { nodes = nodes, buildSerial = 1 } end,
    findClosestRoad = closest,
    findBestRoad = function(pos) return closest(pos) end,
    getPath = function(a, b) -- Manhattan path along the grid
      local ai, aj = a:match("n(%d)_(%d)")
      local bi, bj = b:match("n(%d)_(%d)")
      ai, aj, bi, bj = tonumber(ai), tonumber(aj), tonumber(bi), tonumber(bj)
      local path = { id(ai, aj) }
      while ai ~= bi do ai = ai + (bi > ai and 1 or -1); path[#path + 1] = id(ai, aj) end
      while aj ~= bj do aj = aj + (bj > aj and 1 or -1); path[#path + 1] = id(ai, aj) end
      return path
    end,
    getPathLen = function(path) return (#path - 1) * 100 end,
    getPointToPointPath = function() return { id(0, 0), id(1, 0) } end,
  }
  -- Static ray: hits the ground (z = 0) or the wall plane x = 150 (height < 20 m).
  _G.castRayStatic = function(o, d, len)
    local best = len + 1
    if d.z < 0 then best = math.min(best, o.z / -d.z) end
    if (o.x - 150) * (o.x + d.x * len - 150) < 0 and d.x ~= 0 then
      local t = (150 - o.x) / d.x
      if o.z + d.z * t < 20 then best = math.min(best, t) end
    end
    return best
  end
  _G.Engine = {
    castRay = function(from, to, includeTerrain)
      if includeTerrain and to.z < 0 and from.z > 0 then
        local t = from.z / (from.z - to.z)
        return { pt = v3(from.x + (to.x - from.x) * t, from.y + (to.y - from.y) * t, 0), norm = v3(0, 0, 1) }
      end
      return nil
    end,
  }
  local car = {
    getPosition = function() return v3(20, 20, 0.3) end,
    getID = function() return 1001 end,
    getDirectionVector = function() return v3(0, 1, 0) end,
  }
  _G.be = { getObjectOOBBCenterXYZ = function(_, vid) if vid == 1001 then return 20, 20, 0.9 end end }
  _G.getPlayerVehicle = function() return car end
  _G.core_camera = {
    getPosition = function() return v3(20, 12, 2.5) end,
    getForward = function() return v3(0, 1, 0) end,
    getFovDeg = function() return 65 end,
    getActiveCamName = function() return "orbit" end,
  }
end

local function runSpike(params)
  local spike = load("lua/ge/extensions/pog/spike/world.lua")
  local session = Session.new("world", spike, { params = params })
  session:start()
  local steps = 0
  while not session.finished and steps < 20000 do
    session:step(1 / 60)
    steps = steps + 1
  end
  return session
end

local function findCheck(session, name)
  for _, c in ipairs(session.result.checks) do
    if c.name == name then return c end
  end
  return nil
end

local function failedChecks(session)
  local out = {}
  for _, c in ipairs(session.result.checks) do
    if not c.ok then out[#out + 1] = c.name .. ": " .. tostring(c.detail) end
  end
  return out
end

describe("world spike with a fake engine", function()
  local session

  before_each(function()
    clearGlobals()
    loadHelpers()
    installFakeEngine()
    session = runSpike({ simSeconds = 0.5, reps = 3 })
    clearGlobals()
  end)

  it("finishes cleanly before its timeout", function()
    expect(session.result.status).toBe("done")
    expect(session.result.durationSeconds < 60).toBe(true)
  end)

  it("passes every check", function()
    -- The fake static ray does not see the car, so the vehicle test is conclusive (false).
    expect(failedChecks(session)).toEqual({})
  end)

  it("records the road graph", function()
    local g = session.result.records.roadGraph
    expect(g.nodeCount).toBe(36)
    expect(g.edgeCount).toBe(60)
    expect(g.totalLengthKm).toBeNear(6, 1e-9)
    expect(g.edgeFields.lanes.count).toBe(60)
  end)

  it("finds a route between far corners and measures it", function()
    local attempts = session.result.records.routeAttempts
    expect(#attempts >= 1).toBe(true)
    expect(attempts[1].pathNodes).toBe(11)
    expect(attempts[1].pathLengthM).toBeNear(1000, 1e-6)
    expect(attempts[1].mapGetPathLenM).toBeNear(1000, 1e-6)
  end)

  it("probes rays: ground hit, vehicles not seen", function()
    local r = session.result.records.rayProbe
    expect(r.staticDown.groundZ).toBeNear(0, 1e-6)
    expect(r.staticSeesVehicles).toBe(false)
    expect(r.engineDownGroundZ).toBeNear(0, 1e-6)
  end)

  it("benchmarks every batch size and records blocked rays", function()
    local bench = session.result.records.rayBenchmark
    expect(#bench).toBe(3)
    expect(bench[3].raysPerBatch).toBe(200)
    expect(bench[3].batches).toBe(3)
    -- Some ring origins lie beyond the x = 150 wall, so some rays are blocked.
    expect(bench[3].blockedRate > 0 and bench[3].blockedRate < 1).toBe(true)
  end)

  it("simulates both workloads at 10 Hz", function()
    local a = session.result.records.simulation_6units
    local b = session.result.records.simulation_6units_heli
    expect(a.observers).toBe(6)
    expect(b.observers).toBe(7)
    expect(a.checks >= 6 * 4).toBe(true) -- about 5 checks each in 0.5 s
    expect(b.rays).toBe(b.checks * 3)
  end)

  it("records camera data with the player in view", function()
    local cam = session.result.records.camera
    expect(cam.positionSource).toBe("core_camera.getPosition()")
    expect(cam.playerInViewCone).toBe(true)
    expect(cam.fovDeg).toBe(65)
  end)

  it("models the frame budget", function()
    expect(#session.result.records.losBudgetModel).toBe(8)
  end)
end)

describe("world spike with no engine", function()
  it("finishes with failed checks instead of errors", function()
    clearGlobals()
    loadHelpers()
    local session = runSpike({ simSeconds = 0.2, reps = 1 })
    clearGlobals()
    expect(session.result.status).toBe("done")
    expect(findCheck(session, "uncaught error")).toBeNil()
    for _, c in ipairs(session.result.checks) do
      expect(c.name:find("ran without error", 1, true)).toBeNil()
    end
    expect(findCheck(session, "map.getMap() returns a table").ok).toBe(false)
    expect(findCheck(session, "player vehicle found").ok).toBe(false)
    expect(findCheck(session, "camera position readable").ok).toBe(false)
  end)

  it("stops at once when its helper modules are missing", function()
    clearGlobals()
    local session = runSpike({})
    expect(session.result.status).toBe("done")
    expect(findCheck(session, "helper modules loaded").ok).toBe(false)
  end)
end)
