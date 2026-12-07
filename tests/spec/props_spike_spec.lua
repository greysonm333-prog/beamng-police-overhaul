-- End-to-end run of the props spike against a fake engine: checks the stage
-- flow, the GE <-> vehicle request plumbing, orientation retry, drive-over and
-- cleanup, without BeamNG.
local Session = require("modfile")("lua/ge/extensions/pog/spike/session.lua")
local spike = require("modfile")("lua/ge/extensions/pog/spike/props.lua")
spike.helpers = {
  geometry = require("modfile")("lua/ge/extensions/pog/spike/props/geometry.lua"),
  candidates = require("modfile")("lua/ge/extensions/pog/spike/props/candidates.lua"),
  state = require("modfile")("lua/ge/extensions/pog/spike/props/state.lua"),
}

local CAR_STEP_M = 3 -- the fake AI car moves this far each time its position is read

local world -- fake world state, rebuilt per test

local function right(d)
  return { x = d.y, y = -d.x }
end

-- Node cloud of a strip, 0.2 m wide and 4 m long when deployed. Flex strips lie
-- along their right axis; Edge strips along their forward axis, so they need
-- the spike's 90 degree retry to end up across the road.
local function stripShape(obj)
  local len = obj.deployed and 4 or (obj.config:find("flex") and 1 or 0.9)
  local axis = obj.config:find("edge") and obj.dir or right(obj.dir)
  local across = right(axis)
  local pts, mn, mx = {}, { x = 1e9, y = 1e9, z = 0 }, { x = -1e9, y = -1e9, z = 0.1 }
  for i = 0, 10 do
    for _, s in ipairs({ -0.1, 0.1 }) do
      local a = (i / 10 - 0.5) * len
      local p = { x = axis.x * a + across.x * s, y = axis.y * a + across.y * s }
      pts[#pts + 1] = p
      mn.x, mn.y = math.min(mn.x, p.x), math.min(mn.y, p.y)
      mx.x, mx.y = math.max(mx.x, p.x), math.max(mx.y, p.y)
    end
  end
  return { nodeCount = #pts, points = pts, extents = { min = mn, max = mx } }
end

local function respond(obj, method, code)
  if method == "ping" then
    return { nodes = 22 }
  elseif method == "snapshot" then
    world.clock = world.clock + 1
    local data = { errors = {}, electrics = { clock = world.clock, rpm = 0 } }
    if code:find("controllers=true", 1, true) then
      data.controllers = { { name = "spikeStrip", functions = { "deploy", "retract", "init" } } }
    end
    if code:find("shape=true", 1, true) then
      data.shape = stripShape(obj)
    end
    if code:find("tires=true", 1, true) then
      local flat = obj.pos.y > world.armedStripY
      data.tires = { source = "wheels.wheelRotators", wheels = {
        { name = "FL", fields = { isTireDeflated = flat, pressure = flat and 5 or 30 } },
        { name = "FR", fields = { isTireDeflated = false, pressure = 30 } },
      } }
    end
    return data
  elseif method == "apply" then
    local fn = code:match('fn="(%w+)"')
    obj.deployed = fn == "deploy"
    if obj.deployed then
      world.armedStripY = obj.pos.y
    end
    return { ok = true, how = "controller.getControllerSafe" }
  elseif method == "report" then
    obj.driving = true
    return { ok = true }
  end
end

local function fakeEngine()
  local objects = world.objects
  local nodes = {
    a = { pos = { x = 0, y = -50, z = 0 }, radius = 4, links = { b = {} } },
    b = { pos = { x = 0, y = 0, z = 0 }, radius = 4, links = { a = {}, c = {} } },
    c = { pos = { x = 0, y = 100, z = 0 }, radius = 4, links = { b = {}, d = {} } },
    d = { pos = { x = 0, y = 200, z = 0 }, radius = 4, links = { c = {} } },
  }
  return {
    now = function() return 0 end,
    describe = function(paths)
      local out = {}
      for i, p in ipairs(paths) do out[i] = { path = p, present = true, kind = "function" } end
      return out
    end,
    playerVehicle = function() return objects[1], "fake" end,
    objectId = function(obj) return obj.id end,
    getById = function(id) return objects[id] end,
    position = function(obj)
      if obj.driving then
        obj.pos = { x = obj.pos.x + obj.dir.x * CAR_STEP_M, y = obj.pos.y + obj.dir.y * CAR_STEP_M, z = obj.pos.z }
      end
      return obj.pos
    end,
    direction = function(obj) return obj.dir end,
    spawn = function(model, opts)
      world.nextId = world.nextId + 1
      local obj = {
        id = world.nextId, model = model, config = opts.config or "car", dir = opts.rot.dir,
        pos = { x = opts.pos.x, y = opts.pos.y, z = opts.pos.z - 0.3 },
      }
      objects[obj.id] = obj
      world.spawnCount = world.spawnCount + 1
      return obj
    end,
    delete = function(obj) objects[obj.id] = nil return true end,
    queueLua = function(obj, code)
      if code:find("extensions.load", 1, true) then
        obj.probe = true
        return true
      end
      local method, id, tag = code:match('pog_spike_propsProbe%.(%a+)%((%d+),"(t%d+)"')
      if method and obj.probe then
        local reply = respond(obj, method, code)
        world.replies[tag] = reply
        spike.onProbeReport(tonumber(id), tag, tag)
      end
      return true
    end,
    enterVehicle = function() return true end,
    closestRoad = function() return { a = "b", b = "c", distance = 0 } end,
    mapNodes = function() return nodes end,
    findFiles = function(path, pattern)
      if path == "/vehicles/" then return { "/vehicles/spikestrip" } end
      if pattern == "*.pc" then return { "/vehicles/spikestrip/flex_4m.pc", "/vehicles/spikestrip/edge_40.pc" } end
      return {}
    end,
    readJson = function() return nil end,
    decodeJson = function(token) return world.replies[token] end,
    modelList = function() return { models = { pickup = {}, spikestrip = { Name = "Spike Strip" } } } end,
    modelInfo = function() return { configs = {} } end,
    rotation = function(dir) return { dir = { x = dir.x, y = dir.y } }, "fake" end,
    vec3 = function(p) return { x = p.x, y = p.y, z = p.z } end,
  }
end

local function runSpike(params)
  local session = Session.new("props", spike, { params = params })
  session:start()
  for _ = 1, 20000 do
    if session.finished then break end
    session:step(0.1)
  end
  return session.result
end

local function failedChecks(result)
  local out = {}
  for _, c in ipairs(result.checks) do
    if not c.ok then out[#out + 1] = c.name .. ": " .. tostring(c.detail) end
  end
  return out
end

describe("props spike (fake engine)", function()
  before_each(function()
    world = { objects = {}, nextId = 1, spawnCount = 0, replies = {}, clock = 0, armedStripY = math.huge }
    world.objects[1] = { id = 1, pos = { x = 0, y = 0, z = 0 }, dir = { x = 0, y = 1, z = 0 }, config = "player" }
    spike.engine = fakeEngine()
  end)

  it("runs every stage with all checks passing and cleans up", function()
    local result = runSpike({ driveOver = true })
    expect(result.status).toBe("done")
    expect(failedChecks(result)).toEqual({})
    expect(result.records.placement.source).toBe("roadGraph")
    expect(result.records.placement.stripPos).toEqual({ x = 2, y = 40, z = 0 })
    expect(result.records.stripsToTest).toEqual({ "spikestrip/edge_40", "spikestrip/flex_4m" })
    -- Only the player is left.
    local left = 0
    for _ in pairs(world.objects) do left = left + 1 end
    expect(left).toBe(1)
  end)

  it("adopts and cleans up a strip that spawned although the call reported failure (M0 bug 2)", function()
    local realSpawn = spike.engine.spawn
    spike.engine.spawn = function(model, opts)
      local obj = realSpawn(model, opts)
      if model == "spikestrip" then
        return nil, "no controller"
      end
      return obj
    end
    spike.engine.vehicleIds = function()
      local ids = {}
      for id in pairs(world.objects) do ids[id] = true end
      return ids
    end
    local result = runSpike({ only = "flex" })
    expect(result.records.strips[1].spawnError).toBeNil()
    local left = 0
    for _ in pairs(world.objects) do left = left + 1 end
    expect(left).toBe(1)
  end)

  it("retries a strip rotated 90 degrees when it spawns lying along the road", function()
    local result = runSpike({ only = "edge" })
    local edge = result.records.strips[1]
    expect(#edge.orientation).toBe(2)
    expect(edge.yawOffsetDeg).toBe(90)
    expect(edge.orientation[1].measure.longAxisVsRoadDeg).toBeNear(0, 0.1)
    expect(edge.orientation[2].measure.longAxisVsRoadDeg).toBeNear(90, 0.1)
  end)

  it("finds the deploy and retract actions by watching the strip change", function()
    local result = runSpike({ only = "flex" })
    local flex = result.records.strips[1]
    expect(flex.deployChangesState).toBe(true)
    expect(flex.retractChangesState).toBe(true)
    expect(flex.noiseKeys).toEqual({ "clock" })
    expect(flex.attempts[1].deploy.spec).toBe("spikeStrip.deploy()")
    expect(flex.attempts[1].deploy.geometryChanged).toBe(true)
  end)

  it("records tire damage after the drive-over", function()
    local result = runSpike({ only = "flex", driveOver = true })
    local d = result.records.driveOver
    expect(d.crossed).toBe(true)
    expect(d.aiMode).toBe("driveUsingPath")
    expect(d.carStartBeforeStripM).toBe(25)
    expect(d.tireSummaryBefore.deflatedCount).toBe(0)
    expect(d.tireSummaryLater.deflatedCount).toBe(1)
    expect(#d.tireChanges).toBe(1)
  end)

  it("refuses a drive-over without room for a run-up", function()
    local result = runSpike({ only = "flex", driveOver = true, lookahead = 15 })
    expect(failedChecks(result)).toContain(
      "drive-over: room for a run-up: only 15.0 m between player and strip; use a lookahead of at least 22")
  end)

  it("degrades to failed checks when the engine APIs are missing", function()
    spike.engine = setmetatable({
      now = function() return 0 end,
    }, { __index = function() return function() return nil, "missing" end end })
    local result = runSpike({})
    expect(result.status).toBe("done")
    expect(#failedChecks(result) > 0).toBe(true)
  end)
end)
