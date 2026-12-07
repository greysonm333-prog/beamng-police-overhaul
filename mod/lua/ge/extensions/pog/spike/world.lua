-- pog_spike_world: can we read the road graph and afford line-of-sight checks at 10 Hz?
--
-- Read-only probe for West Coast USA (works on any level with roads). It spawns
-- nothing and changes no settings. Phases run one after another, each split
-- over frames so no single frame does more than a bounded amount of work
-- (the exception is one map.getPath() call per frame, whose single-call cost
-- is itself a measurement).
--
--   1. environment   API presence, player vehicle, timer source
--   2. camera        camera position / forward / FOV and a view-cone sanity check
--   3. road read     map.getMap() and the node id list
--   4. road walk     node/edge counts, fields, total length (chunked)
--   5. closest road  map.findClosestRoad at the player, then timed at random spots
--   6. route         map.getPath between far-apart nodes, map.getPointToPointPath
--   7. ray probe     which raycast APIs exist; do they hit terrain and vehicles?
--   8. ray origins   200 "police eye" points around the player, snapped to ground
--   9. baseline      frame times with no extra work
--  10. ray bench     batches of 10 / 50 / 200 castRayStatic rays toward the player
--  11. engine bench  Engine.castRay for comparison (if present)
--  12. simulation    6 units, then 6 units + helicopter, checking LOS at 10 Hz
--  13. verdict       frame budget maths and pass/fail checks
--
-- Console: pog_spike_runner.run("world")
-- Optional params: { simSeconds = 5, reps = 20 }.
--
-- API notes (details and sources in docs/spikes/world.md):
--   castRayStatic(origin, unitDir, maxDist) returns the hit distance, >= maxDist
--   when nothing is hit (vanilla gameplay/traffic/vehicle.lua checkRayCast).
--   Engine.castRay(from, to, includeTerrain, renderGeometry) returns a table with
--   pt/norm or nil (vanilla ge_utils.lua castRay, commented "SLOW").
--   be:castRay(...) appears in the 0.40.5 C++ scan, signature unknown: probe only.

local M = {}

M.dependencies = { "pog_core_probe", "pog_spike_world_metrics" }

M.spikeInfo = {
  description = "Road graph read/route cost, and line-of-sight raycast cost at 10 Hz",
  timeout = 60, -- seconds; a normal run takes about 15 s
}

-- Road graph
local NODES_PER_FRAME = 2000          -- nodes walked per frame
local CLOSEST_ROAD_SAMPLES = 100      -- timed findClosestRoad calls
local CLOSEST_ROAD_PER_FRAME = 25
local CLOSEST_ROAD_SPREAD = 300       -- m, sample square half-size around the player
local CLOSEST_ROAD_SEED = 4242
local ROUTE_MAX_ATTEMPTS = 3          -- node pairs tried with map.getPath

-- Ray probe geometry
local DROP_HEIGHT = 50                -- m above the player for the downward ray
local DROP_LENGTH = 100               -- m, downward ray length
local GROUND_TOLERANCE = 3            -- m, |ground hit - player z| that counts as "hit the ground"
local CROSS_HALF_LENGTH = 10          -- m each side of the car for the vehicle-hit ray
local CAR_MAX_HALF_EXTENT = 3         -- m, a hit this close in front of the car centre is the car
local CAR_CENTRE_LIFT = 0.8           -- m above getPosition() when the bounding box is unavailable
local ROOF_CLEARANCE = 3              -- m above the car centre for the control ray

-- Ray benchmark
local RING_POINT_COUNT = 200
local RING_MIN_RADIUS = 30            -- m
local RING_MAX_RADIUS = 250           -- m
local RING_SEED = 1337
local SNAP_START_HEIGHT = 150         -- m above the player where ground-snap rays start
local SNAP_LENGTH = 400               -- m
local SNAP_PER_FRAME = 50
local EYE_HEIGHT = 1.4                -- m, police driver eye height above ground
local TARGET_LIFT = 1.0               -- m above player getPosition(), aims at the body
local TARGET_CLEARANCE = 3            -- m, hits this close to the target are the target car itself
local TARGET_HALF_LENGTH = 2          -- m, front/rear aim points along the car
local BATCH_SIZES = { 10, 50, 200 }
local DEFAULT_REPS = 20               -- frames per batch size
local BASELINE_FRAMES = 60
local BASELINE_SKIP = 2               -- first frames still carry earlier work
local ENGINE_RAY_BATCH = 20
local ENGINE_RAY_REPS = 10

-- Simulation of the real workload
local DEFAULT_SIM_SECONDS = 5         -- per scenario
local SIM_HZ = 10                     -- checks per second per unit
local SIM_UNITS = 6
local RAYS_PER_CHECK = 3              -- car centre, front, rear
local HELI_OFFSET = { x = 80, y = 0, z = 150 } -- m from the player

-- Verdict
local BUDGET_FPS = { 60, 30 }
local LOS_FRAME_BUDGET_MS = 1.0       -- tentative: all LOS work in one frame should stay under this
local US_PER_MS = 1000

local probe, metrics -- resolved in runSpike

---------------------------------------------------------------------------
-- Small engine helpers (all guarded)
---------------------------------------------------------------------------

local function plain(v)
  if v == nil then
    return nil
  end
  local ok, out = pcall(function()
    return { x = v.x, y = v.y, z = v.z }
  end)
  if ok and type(out.x) == "number" and type(out.y) == "number" and type(out.z) == "number" then
    return out
  end
  return nil
end

local function roundVec(v)
  if not v then
    return nil
  end
  return { x = metrics.round(v.x, 2), y = metrics.round(v.y, 2), z = metrics.round(v.z, 2) }
end

local function add(a, b, scale)
  scale = scale or 1
  return { x = a.x + b.x * scale, y = a.y + b.y * scale, z = a.z + b.z * scale }
end

-- Detail text for a check: `message` only when the condition failed.
local function failDetail(ok, message)
  if ok then
    return nil
  end
  return message
end

-- Keys and Lua types of a table, for recording unknown result shapes.
local function shapeOf(value)
  if type(value) ~= "table" then
    return type(value)
  end
  local shape = {}
  for k, v in pairs(value) do
    shape[tostring(k)] = type(v)
  end
  return shape
end

---------------------------------------------------------------------------
-- The spike
---------------------------------------------------------------------------

function M.runSpike(ctx)
  probe = rawget(_G, "pog_core_probe")
  metrics = rawget(_G, "pog_spike_world_metrics")
  if not ctx.check("helper modules loaded", probe ~= nil and metrics ~= nil,
    "pog_core_probe=" .. tostring(probe ~= nil) .. " pog_spike_world_metrics=" .. tostring(metrics ~= nil)) then
    ctx.finish()
    return
  end

  local params = ctx.params or {}
  local simSeconds = tonumber(params.simSeconds) or DEFAULT_SIM_SECONDS
  local reps = math.max(1, math.floor(tonumber(params.reps) or DEFAULT_REPS))

  local S = {}           -- state shared by phases
  local vec3 = probe.resolve("vec3")
  local clock, clockName = probe.resolve("os.clockhp"), "os.clockhp"
  if type(clock) ~= "function" then
    clock, clockName = os.clock, "os.clock"
  end

  local function ms(t0)
    return (clock() - t0) * 1000
  end

  local function toVec(p)
    return vec3(p.x, p.y, p.z)
  end

  -- castRayStatic from a to b. Returns hitDist, rayLen (hitDist >= rayLen: clear),
  -- or nil, err.
  local function staticRay(from, to)
    local dir, len = metrics.direction(from, to)
    if not dir then
      return nil, "zero-length ray"
    end
    local ok, d = pcall(S.castRayStatic, toVec(from), toVec(dir), len)
    if not ok then
      return nil, tostring(d)
    end
    if type(d) ~= "number" then
      return nil, "returned " .. type(d)
    end
    return d, len
  end

  -- Engine.castRay from a to b (terrain on, collision geometry). Returns
  -- hitDist or len+1 when clear, rayLen, raw result; or nil, err.
  local function engineRay(from, to)
    local _, len = metrics.direction(from, to)
    local ok, res = pcall(S.engineCastRay, toVec(from), toVec(to), true, false)
    if not ok then
      return nil, tostring(res)
    end
    if res == nil or res == false then
      return len + 1, len, res
    end
    local pt = type(res) == "table" and plain(res.pt) or nil
    if not pt then
      return nil, "unexpected result shape"
    end
    return metrics.distance(from, pt), len, res
  end

  -- Player car centre (bounding box centre when available) and forward direction.
  local function playerPose()
    local veh = S.vehicle
    if not veh then
      return nil
    end
    local okPos, rawPos = pcall(function()
      return veh:getPosition()
    end)
    local pos = okPos and plain(rawPos) or nil
    if not pos then
      return nil
    end
    local centre
    if S.vehicleId and S.oobbCenter then
      local ok, x, y, z = pcall(S.oobbCenter, S.be, S.vehicleId)
      if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        centre = { x = x, y = y, z = z }
      end
    end
    centre = centre or add(pos, { x = 0, y = 0, z = CAR_CENTRE_LIFT })
    local okDir, rawDir = pcall(function()
      return veh:getDirectionVector()
    end)
    local fwd = okDir and plain(rawDir) and metrics.normalize(plain(rawDir)) or nil
    return { pos = pos, centre = centre, fwd = fwd or { x = 1, y = 0, z = 0 }, fwdKnown = fwd ~= nil }
  end

  -- Aim points on the player car for one LOS check.
  local function targetPoints(pose)
    local c = add(pose.pos, { x = 0, y = 0, z = TARGET_LIFT })
    return { c, add(c, pose.fwd, TARGET_HALF_LENGTH), add(c, pose.fwd, -TARGET_HALF_LENGTH) }
  end

  -------------------------------------------------------------------------
  -- Phases. Each returns true when finished; called once per frame.
  -------------------------------------------------------------------------

  local phases = {}

  phases[#phases + 1] = { name = "environment", fn = function()
    ctx.record("timerSource", clockName)
    ctx.record("apis", probe.describeAll({
      "map.getMap", "map.getGraphpath", "map.findClosestRoad", "map.findBestRoad", "map.getPath",
      "map.getPathLen", "map.getPointToPointPath", "map.getNodeLinkCount",
      "castRayStatic", "Engine.castRay", "castRay", "be.castRay", "Engine.sceneGetCameraFrustum",
      "core_camera.getPosition", "core_camera.getForward", "core_camera.getFovDeg", "core_camera.getQuat",
      "core_camera.getActiveCamName", "getCameraPosition", "getCameraForward",
      "getPlayerVehicle", "be.getPlayerVehicle", "be.getObjectOOBBCenterXYZ", "vec3", "os.clockhp",
    }))
    -- pcall, not probe.call: vec3 may be a callable table or ctype rather than a function.
    local okV, v = pcall(function()
      return plain(vec3(1, 2, 3))
    end)
    local vecOk = okV and v ~= nil and v.x == 1 and v.z == 3
    ctx.check("vec3(x, y, z) works", vecOk, "vec3 is " .. type(vec3) .. "; every raycast needs it")
    if not vecOk then
      vec3 = nil
    end

    S.be = probe.resolve("be")
    local castStatic = probe.resolve("castRayStatic")
    S.castRayStatic = type(castStatic) == "function" and castStatic or nil
    local engineCast = probe.resolve("Engine.castRay")
    S.engineCastRay = type(engineCast) == "function" and engineCast or nil
    if vec3 == nil then
      S.castRayStatic, S.engineCastRay = nil, nil
    end

    local veh
    local r = probe.callPath("getPlayerVehicle", 0)
    if r.ok and r.value then
      veh = r.value
      ctx.record("playerVehicleSource", "getPlayerVehicle(0)")
    else
      r = probe.callMethod("be", "getPlayerVehicle", 0)
      if r.ok and r.value then
        veh = r.value
        ctx.record("playerVehicleSource", "be:getPlayerVehicle(0)")
      end
    end
    S.vehicle = veh
    if veh then
      local okId, id = pcall(function()
        return veh:getID()
      end)
      S.vehicleId = okId and id or nil
      local okFn, fn = pcall(function()
        return S.be.getObjectOOBBCenterXYZ
      end)
      S.oobbCenter = okFn and type(fn) == "function" and fn or nil
    end
    S.pose = playerPose()
    if ctx.check("player vehicle found", S.pose ~= nil,
      failDetail(S.pose ~= nil,
        "no player vehicle or getPosition() failed; ray and closest-road phases will be skipped")) then
      ctx.record("player", {
        pos = roundVec(S.pose.pos),
        centre = roundVec(S.pose.centre),
        centreSource = S.oobbCenter and "be:getObjectOOBBCenterXYZ" or "getPosition + lift",
        forward = roundVec(S.pose.fwd),
        forwardKnown = S.pose.fwdKnown,
      })
    end
    return true
  end }

  phases[#phases + 1] = { name = "camera", fn = function()
    local cam = { }
    local r = probe.callPath("core_camera.getPosition")
    cam.positionSource = "core_camera.getPosition()"
    if not (r.ok and plain(r.value)) then
      r = probe.callPath("getCameraPosition")
      cam.positionSource = "getCameraPosition()"
    end
    local pos = r.ok and plain(r.value) or nil
    if not pos then
      cam.positionSource = nil
    end
    r = probe.callPath("core_camera.getForward")
    cam.forwardSource = "core_camera.getForward()"
    if not (r.ok and plain(r.value)) then
      r = probe.callPath("getCameraForward")
      cam.forwardSource = "getCameraForward()"
    end
    local fwd = r.ok and plain(r.value) or nil
    if not fwd then
      cam.forwardSource = nil
    end
    r = probe.callPath("core_camera.getFovDeg")
    local fov = r.ok and type(r.value) == "number" and r.value or nil
    r = probe.callPath("core_camera.getActiveCamName", 0)
    cam.activeCamera = r.ok and r.value ~= nil and tostring(r.value) or nil
    r = probe.callPath("core_camera.getQuat")
    cam.quatShape = r.ok and r.value ~= nil and type(r.value) or nil

    cam.position = roundVec(pos)
    cam.forward = roundVec(fwd)
    cam.fovDeg = metrics.round(fov, 2)
    ctx.check("camera position readable", pos ~= nil, pos and cam.positionSource or "both getters failed")
    ctx.check("camera forward readable", fwd ~= nil, fwd and cam.forwardSource or "both getters failed")
    if fwd then
      local _, len = metrics.normalize(fwd)
      cam.forwardLength = metrics.round(len, 4)
      ctx.check("camera forward is a unit vector", math.abs(len - 1) < 0.01, "length " .. tostring(cam.forwardLength))
    end
    ctx.check("camera FOV readable", fov ~= nil, fov and "core_camera.getFovDeg()" or "missing or not a number")
    if pos and fwd and S.pose then
      local inside, angle = metrics.inViewCone(pos, fwd, fov or 60, S.pose.centre)
      cam.distanceToPlayer = metrics.round(metrics.distance(pos, S.pose.centre), 2)
      cam.angleToPlayerDeg = metrics.round(angle, 2)
      cam.playerInViewCone = inside
    end
    ctx.record("camera", cam)
    return true
  end }

  phases[#phases + 1] = { name = "road read", fn = function()
    local getMap = probe.resolve("map.getMap")
    local t0 = clock()
    local r = probe.call(getMap)
    local getMapMs = ms(t0)
    local mapData = r.ok and r.value or nil
    if not ctx.check("map.getMap() returns a table", type(mapData) == "table", r.error or type(mapData)) then
      return true
    end
    local okNodes, nodes = pcall(function()
      return mapData.nodes
    end)
    if not ctx.check("map.getMap().nodes is a table", okNodes and type(nodes) == "table", type(nodes)) then
      return true
    end
    ctx.record("mapTableShape", shapeOf(mapData))
    t0 = clock()
    local ids = {}
    for id in pairs(nodes) do
      ids[#ids + 1] = id
    end
    S.nodes, S.ids, S.walkIndex = nodes, ids, 1
    S.acc = metrics.newRoadAccumulator()
    S.walkChunksMs = {}
    ctx.record("roadRead", {
      getMapMs = metrics.round(getMapMs, 4),
      collectIdsMs = metrics.round(ms(t0), 3),
      nodeIds = #ids,
    })
    return true
  end }

  phases[#phases + 1] = { name = "road walk", fn = function()
    if not S.ids then
      return true
    end
    local t0 = clock()
    local last = math.min(#S.ids, S.walkIndex + NODES_PER_FRAME - 1)
    for i = S.walkIndex, last do
      local id = S.ids[i]
      S.acc:addNode(id, S.nodes[id], S.nodes)
    end
    S.walkIndex = last + 1
    table.insert(S.walkChunksMs, ms(t0))
    if S.walkIndex <= #S.ids then
      return false
    end
    local res = S.acc:result()
    S.road = res
    local chunk = metrics.summarize(S.walkChunksMs)
    ctx.record("roadWalk", {
      nodesPerFrame = NODES_PER_FRAME,
      frames = chunk.count,
      totalMs = metrics.round(chunk.sum, 3),
      maxChunkMs = metrics.round(chunk.max, 3),
    })
    ctx.record("roadGraph", {
      nodeCount = res.nodeCount,
      edgeCount = res.edgeCount,
      duplicateEdges = res.duplicateEdges,
      danglingEdges = res.danglingEdges,
      nodesWithoutPos = res.nodesWithoutPos,
      totalLengthKm = metrics.round(res.totalLengthMeters / 1000, 3),
      oneWayEdges = res.oneWayEdges,
      nodeFields = res.nodeFields,
      edgeFields = res.edgeFields,
      radiusM = metrics.roundSummary(res.radius),
      drivability = metrics.roundSummary(res.drivability),
      speedLimitMps = metrics.roundSummary(res.speedLimitMps),
      edgeLengthM = metrics.roundSummary(res.edgeLengthMeters),
      laneCounts = res.laneCounts,
      edgeTypes = res.edgeTypes,
    })
    ctx.check("road graph has nodes", res.nodeCount > 0, tostring(res.nodeCount) .. " nodes")
    ctx.check("road graph has links", res.edgeCount > 0, tostring(res.edgeCount) .. " unique edges")
    ctx.check("every link points to a known node", res.danglingEdges == 0,
      tostring(res.danglingEdges) .. " dangling links")
    S.acc, S.ids = nil, nil -- free memory early
    return true
  end }

  phases[#phases + 1] = { name = "closest road", fn = function()
    local find = probe.resolve("map.findClosestRoad")
    if not S.closest then
      if not ctx.check("map.findClosestRoad available", type(find) == "function", type(find)) or not S.pose then
        return true
      end
      local pos = S.pose.pos
      local t0 = clock()
      local ok, n1, n2, dist = pcall(find, toVec(pos))
      local callMs = ms(t0)
      local found = ok and n1 ~= nil and n2 ~= nil
      ctx.check("findClosestRoad at player returns a road", found,
        failDetail(found, ok and "returned nil (off-road by more than the search radius, or graph not built)"
          or tostring(n1)))
      S.playerNode = found and n1 or nil
      local rec = { node1 = found and tostring(n1) or nil, node2 = found and tostring(n2) or nil,
        distanceM = metrics.round(dist, 2), firstCallMs = metrics.round(callMs, 4) }
      local best = probe.resolve("map.findBestRoad")
      if type(best) == "function" then
        local okB, b1, b2, bd = pcall(best, toVec(pos), toVec(S.pose.fwd))
        rec.findBestRoad = okB and { node1 = b1 and tostring(b1), node2 = b2 and tostring(b2),
          distanceM = metrics.round(bd, 2) } or { error = tostring(b1) }
      end
      ctx.record("closestRoadAtPlayer", rec)
      S.closest = { rand = metrics.newLcg(CLOSEST_ROAD_SEED), times = {}, found = 0, done = 0 }
      return false
    end
    local c = S.closest
    local stop = math.min(CLOSEST_ROAD_SAMPLES, c.done + CLOSEST_ROAD_PER_FRAME)
    local base = S.pose.pos
    for _ = c.done + 1, stop do
      local p = { x = base.x + (c.rand() * 2 - 1) * CLOSEST_ROAD_SPREAD,
        y = base.y + (c.rand() * 2 - 1) * CLOSEST_ROAD_SPREAD, z = base.z }
      local t0 = clock()
      local ok, n1 = pcall(find, toVec(p))
      table.insert(c.times, ms(t0))
      if ok and n1 ~= nil then
        c.found = c.found + 1
      end
    end
    c.done = stop
    if c.done < CLOSEST_ROAD_SAMPLES then
      return false
    end
    local s = metrics.summarize(c.times)
    ctx.record("closestRoadBenchmark", {
      samples = c.done, spreadM = CLOSEST_ROAD_SPREAD, found = c.found,
      callMs = metrics.roundSummary(s, 4),
    })
    return true
  end }

  phases[#phases + 1] = { name = "route", fn = function()
    local getPath = probe.resolve("map.getPath")
    if not S.route then
      if not ctx.check("map.getPath available", type(getPath) == "function", type(getPath)) or not S.road then
        return true
      end
      local ex = S.road.extremes
      local pairsToTry = {}
      if ex.minSum and ex.maxSum then
        pairsToTry[#pairsToTry + 1] = { ex.minSum.id, ex.maxSum.id, "SW-NE corners" }
      end
      if ex.minDiff and ex.maxDiff then
        pairsToTry[#pairsToTry + 1] = { ex.minDiff.id, ex.maxDiff.id, "NW-SE corners" }
      end
      if S.playerNode and S.nodes[S.playerNode] then
        local from, far, farDist = S.nodes[S.playerNode].pos, nil, -1
        for _, e in pairs(ex) do
          local n = S.nodes[e.id]
          local d = n and n.pos and metrics.distance(from, n.pos) or -1
          if d > farDist then
            far, farDist = e.id, d
          end
        end
        if far then
          pairsToTry[#pairsToTry + 1] = { S.playerNode, far, "player to farthest corner" }
        end
      end
      S.route = { pairs = pairsToTry, i = 0, attempts = {}, found = false }
      return false
    end
    local R = S.route
    R.i = R.i + 1
    local pair = R.pairs[R.i]
    if pair and R.i <= ROUTE_MAX_ATTEMPTS then
      local a, b = pair[1], pair[2]
      local t0 = clock()
      local r = probe.call(getPath, a, b)
      local callMs = ms(t0)
      local path = r.ok and type(r.value) == "table" and r.value or {}
      local len, missing = metrics.pathLengthFromIds(path, S.nodes)
      local attempt = {
        label = pair[3], from = tostring(a), to = tostring(b), ms = metrics.round(callMs, 3),
        straightM = metrics.round(metrics.distance(S.nodes[a].pos, S.nodes[b].pos), 1),
        pathNodes = #path, pathLengthM = metrics.round(len, 1), missingNodes = missing,
        error = r.error,
      }
      local lenFn = probe.resolve("map.getPathLen")
      if #path > 1 and type(lenFn) == "function" then
        local lr = probe.call(lenFn, path)
        attempt.mapGetPathLenM = lr.ok and metrics.round(lr.value, 1) or lr.error
      end
      table.insert(R.attempts, attempt)
      if #path > 1 then
        R.found = true
        R.farPos = S.nodes[b].pos
      end
      return false
    end
    if not R.p2pDone then
      R.p2pDone = true
      local p2p = probe.resolve("map.getPointToPointPath")
      if type(p2p) == "function" and S.pose and R.farPos then
        local t0 = clock()
        local r = probe.call(p2p, toVec(S.pose.pos), toVec(R.farPos))
        local callMs = ms(t0)
        local path = r.ok and type(r.value) == "table" and r.value or {}
        local len = metrics.pathLengthFromIds(path, S.nodes)
        ctx.record("pointToPointPath", { ms = metrics.round(callMs, 3), pathNodes = #path,
          pathLengthM = metrics.round(len, 1), error = r.error })
        return false
      end
    end
    ctx.record("routeAttempts", R.attempts)
    ctx.check("route found between far-apart nodes", R.found,
      failDetail(R.found, #R.pairs == 0 and "no node pairs to try" or "every attempt returned an empty path"))
    return true
  end }

  phases[#phases + 1] = { name = "ray probe", fn = function()
    ctx.check("castRayStatic available", S.castRayStatic ~= nil, failDetail(S.castRayStatic ~= nil,
      "missing (or vec3 missing)"))
    if not S.pose then
      return true
    end
    local pos, centre = S.pose.pos, S.pose.centre
    local top = add(pos, { x = 0, y = 0, z = DROP_HEIGHT })
    local bottom = add(top, { x = 0, y = 0, z = -DROP_LENGTH })
    local result = {}

    if S.castRayStatic then
      local d, len = staticRay(top, bottom)
      local hitGround = d ~= nil and d < len and math.abs((top.z - d) - pos.z) < GROUND_TOLERANCE
      result.staticDown = { hitDist = metrics.round(d, 3), groundZ = d and metrics.round(top.z - d, 3),
        playerZ = metrics.round(pos.z, 3), error = d == nil and len or nil }
      ctx.check("castRayStatic hits the ground under the player", hitGround,
        d and string.format("hit %.2f m down a %.0f m ray", d, len) or tostring(len))
    end

    if S.engineCastRay then
      local okR, res = pcall(S.engineCastRay, toVec(top), toVec(bottom), true, false)
      result.engineDownShape = okR and shapeOf(res) or ("error: " .. tostring(res))
      local pt = okR and type(res) == "table" and plain(res.pt) or nil
      result.engineDownGroundZ = pt and metrics.round(pt.z, 3) or nil
      ctx.check("Engine.castRay hits the ground under the player",
        pt ~= nil and math.abs(pt.z - pos.z) < GROUND_TOLERANCE, failDetail(pt ~= nil,
        "no hit or unexpected result"))
      local okNT, resNT = pcall(S.engineCastRay, toVec(top), toVec(bottom), false, false)
      result.engineDownNoTerrainShape = okNT and shapeOf(resNT) or ("error: " .. tostring(resNT))
    end

    -- Legacy be:castRay: signature unknown in 0.40, so only record what happens.
    local okM, beCast = pcall(function()
      return S.be and S.be.castRay
    end)
    if okM and type(beCast) == "function" then
      local ok, value = pcall(beCast, S.be, toVec(top), toVec(bottom))
      result.beCastRay = ok and { returnType = type(value), value = type(value) == "number" and value or nil,
        shape = type(value) == "table" and shapeOf(value) or nil } or { error = tostring(value) }
    end

    -- Does a ray see the player's own car? Cross it side to side at body height.
    local side = metrics.normalize({ x = -S.pose.fwd.y, y = S.pose.fwd.x, z = 0 }) or { x = 0, y = 1, z = 0 }
    local function crossTest(rayFn, lift)
      local c = add(centre, { x = 0, y = 0, z = lift })
      local from, to = add(c, side, CROSS_HALF_LENGTH), add(c, side, -CROSS_HALF_LENGTH)
      local d, len = rayFn(from, to)
      if d == nil then
        return { error = len }
      end
      return { hitDist = metrics.round(d, 3), rayLen = len,
        class = metrics.classifyCrossRay(d, len, CAR_MAX_HALF_EXTENT) }
    end
    local function verdict(body, roof)
      if body.class == "vehicle" and roof.class == "clear" then
        return true
      elseif body.class == "clear" then
        return false
      end
      return "inconclusive"
    end
    if S.castRayStatic then
      local body, roof = crossTest(staticRay, 0), crossTest(staticRay, ROOF_CLEARANCE)
      result.staticCrossBody, result.staticCrossRoof = body, roof
      result.staticSeesVehicles = verdict(body, roof)
      ctx.check("castRayStatic vehicle test conclusive", result.staticSeesVehicles ~= "inconclusive",
        "body=" .. tostring(body.class) .. " roof=" .. tostring(roof.class))
    end
    if S.engineCastRay then
      local body, roof = crossTest(engineRay, 0), crossTest(engineRay, ROOF_CLEARANCE)
      result.engineCrossBody, result.engineCrossRoof = body, roof
      result.engineSeesVehicles = verdict(body, roof)
    end
    ctx.record("rayProbe", result)
    return true
  end }

  phases[#phases + 1] = { name = "ray origins", fn = function()
    if not (S.castRayStatic and S.pose) then
      return true
    end
    if not S.ring then
      S.ring = { points = metrics.ringPoints(S.pose.pos, RING_POINT_COUNT, RING_MIN_RADIUS, RING_MAX_RADIUS,
        RING_SEED), i = 0, snapped = 0, snapMs = {} }
    end
    local ring = S.ring
    local t0 = clock()
    local stop = math.min(#ring.points, ring.i + SNAP_PER_FRAME)
    for i = ring.i + 1, stop do
      local p = ring.points[i]
      local top = { x = p.x, y = p.y, z = S.pose.pos.z + SNAP_START_HEIGHT }
      local d, len = staticRay(top, { x = p.x, y = p.y, z = top.z - SNAP_LENGTH })
      if d and d < len then
        p.z = top.z - d + EYE_HEIGHT
        ring.snapped = ring.snapped + 1
      else
        p.z = S.pose.pos.z + EYE_HEIGHT
      end
    end
    table.insert(ring.snapMs, ms(t0))
    ring.i = stop
    if ring.i < #ring.points then
      return false
    end
    ctx.record("rayOrigins", { count = #ring.points, snappedToGround = ring.snapped,
      minRadiusM = RING_MIN_RADIUS, maxRadiusM = RING_MAX_RADIUS, eyeHeightM = EYE_HEIGHT })
    return true
  end }

  phases[#phases + 1] = { name = "baseline", fn = function(dt)
    S.baseline = S.baseline or { frames = 0, dts = {} }
    local b = S.baseline
    b.frames = b.frames + 1
    if b.frames > BASELINE_SKIP then
      table.insert(b.dts, dt * 1000)
    end
    if b.frames < BASELINE_FRAMES then
      return false
    end
    local s = metrics.summarize(b.dts)
    S.baselineDt = s
    ctx.record("baselineFrameMs", metrics.roundSummary(s, 3))
    return true
  end }

  phases[#phases + 1] = { name = "ray bench", fn = function(dt)
    if not (S.ring and S.ring.i == #S.ring.points) then
      return true
    end
    if not S.bench then
      S.bench = { sizeIndex = 1, rep = 0, results = {}, last = nil }
      for _, n in ipairs(BATCH_SIZES) do
        S.bench.results[n] = { batchMs = {}, perRayUs = {}, rays = 0, blocked = 0, blockedAt = {}, dts = {} }
      end
    end
    local B = S.bench
    if B.last then
      table.insert(B.results[B.last].dts, dt * 1000)
      B.last = nil
    end
    local n = BATCH_SIZES[B.sizeIndex]
    if not n then
      local out = {}
      for _, size in ipairs(BATCH_SIZES) do
        local r = B.results[size]
        out[#out + 1] = {
          raysPerBatch = size, batches = #r.batchMs,
          batchMs = metrics.roundSummary(metrics.summarize(r.batchMs), 4),
          perRayUs = metrics.roundSummary(metrics.summarize(r.perRayUs), 3),
          frameMsAfterBatch = metrics.roundSummary(metrics.summarize(r.dts), 3),
          blockedRate = metrics.round(r.rays > 0 and r.blocked / r.rays or 0, 3),
          blockedAtFraction = metrics.roundSummary(metrics.summarize(r.blockedAt), 3),
        }
      end
      ctx.record("rayBenchmark", out)
      local big = B.results[BATCH_SIZES[#BATCH_SIZES]]
      S.perRayUs = metrics.summarize(big.perRayUs)
      return true
    end
    local pose = playerPose() or S.pose
    local target = add(pose.pos, { x = 0, y = 0, z = TARGET_LIFT })
    local points = S.ring.points
    local start = (B.rep * n) % #points
    local res = B.results[n]
    local t0 = clock()
    local hits = {}
    for k = 1, n do
      local origin = points[((start + k - 1) % #points) + 1]
      local d, len = staticRay(origin, target)
      hits[k] = d and metrics.isBlocked(d, len, TARGET_CLEARANCE) and d / len or false
    end
    local batchMs = ms(t0)
    table.insert(res.batchMs, batchMs)
    table.insert(res.perRayUs, batchMs * US_PER_MS / n)
    for k = 1, n do
      res.rays = res.rays + 1
      if hits[k] then
        res.blocked = res.blocked + 1
        table.insert(res.blockedAt, hits[k])
      end
    end
    B.last = n
    B.rep = B.rep + 1
    if B.rep >= reps then
      B.rep, B.sizeIndex = 0, B.sizeIndex + 1
    end
    return false
  end }

  phases[#phases + 1] = { name = "engine bench", fn = function()
    if not (S.engineCastRay and S.ring and S.ring.i == #S.ring.points) then
      return true
    end
    S.ebench = S.ebench or { rep = 0, perRayUs = {}, rays = 0, blocked = 0, errors = 0 }
    local E = S.ebench
    if E.rep >= ENGINE_RAY_REPS then
      ctx.record("engineRayBenchmark", { raysPerBatch = ENGINE_RAY_BATCH, batches = E.rep,
        perRayUs = metrics.roundSummary(metrics.summarize(E.perRayUs), 3),
        blockedRate = metrics.round(E.rays > 0 and E.blocked / E.rays or 0, 3), errors = E.errors })
      return true
    end
    local pose = playerPose() or S.pose
    local target = add(pose.pos, { x = 0, y = 0, z = TARGET_LIFT })
    local points = S.ring.points
    local t0 = clock()
    local outcomes = {}
    for k = 1, ENGINE_RAY_BATCH do
      local origin = points[((E.rep * ENGINE_RAY_BATCH + k - 1) % #points) + 1]
      local d, len = engineRay(origin, target)
      outcomes[k] = d == nil and "error" or metrics.isBlocked(d, len, TARGET_CLEARANCE)
    end
    table.insert(E.perRayUs, ms(t0) * US_PER_MS / ENGINE_RAY_BATCH)
    for _, o in ipairs(outcomes) do
      E.rays = E.rays + 1
      if o == "error" then
        E.errors = E.errors + 1
      elseif o then
        E.blocked = E.blocked + 1
      end
    end
    E.rep = E.rep + 1
    return false
  end }

  -- Real workload: observers check LOS to the player at SIM_HZ, staggered.
  local function simulationPhase(name, withHeli)
    return { name = name, fn = function(dt)
      if not (S.ring and S.ring.i == #S.ring.points) then
        return true
      end
      if not S.sim then
        local observers = {}
        for i = 1, SIM_UNITS do
          observers[i] = S.ring.points[math.floor((i - 1) * #S.ring.points / SIM_UNITS) + 1]
        end
        if withHeli then
          observers[#observers + 1] = add(S.pose.pos, HELI_OFFSET)
        end
        S.sim = { t = 0, observers = observers, frameMs = {}, dts = {}, checks = 0, rays = 0, visible = {},
          scheduler = metrics.newStaggeredScheduler(#observers, 1 / SIM_HZ, 0), first = true }
      end
      local sim = S.sim
      if not sim.first then
        table.insert(sim.dts, dt * 1000)
        sim.t = sim.t + dt
      end
      sim.first = false
      if sim.t >= simSeconds then
        local visibleFraction = {}
        for i = 1, #sim.observers do
          local v = sim.visible[i] or { seen = 0, checks = 0 }
          visibleFraction[i] = metrics.round(v.checks > 0 and v.seen / v.checks or 0, 3)
        end
        local frame = metrics.summarize(sim.frameMs)
        local rec = { observers = #sim.observers, helicopter = withHeli, hz = SIM_HZ, raysPerCheck = RAYS_PER_CHECK,
          seconds = metrics.round(sim.t, 3), checks = sim.checks, rays = sim.rays,
          losWorkMsPerFrame = metrics.roundSummary(frame, 4),
          frameMs = metrics.roundSummary(metrics.summarize(sim.dts), 3),
          visibleFraction = visibleFraction }
        ctx.record("simulation_" .. (withHeli and "6units_heli" or "6units"), rec)
        S.simResults = S.simResults or {}
        S.simResults[withHeli and "heli" or "units"] = frame
        S.sim = nil
        return true
      end
      local t0 = clock()
      local due = sim.scheduler:due(sim.t)
      if #due > 0 then
        local pose = playerPose() or S.pose
        local targets = targetPoints(pose)
        for _, i in ipairs(due) do
          local seen = false
          for _, target in ipairs(targets) do
            local d, len = staticRay(sim.observers[i], target)
            sim.rays = sim.rays + 1
            if d and not metrics.isBlocked(d, len, TARGET_CLEARANCE) then
              seen = true
            end
          end
          local v = sim.visible[i] or { seen = 0, checks = 0 }
          v.checks = v.checks + 1
          v.seen = v.seen + (seen and 1 or 0)
          sim.visible[i] = v
          sim.checks = sim.checks + 1
        end
      end
      table.insert(sim.frameMs, ms(t0))
      return false
    end }
  end
  phases[#phases + 1] = simulationPhase("simulation 6 units", false)
  phases[#phases + 1] = simulationPhase("simulation 6 units + helicopter", true)

  phases[#phases + 1] = { name = "verdict", fn = function()
    if S.perRayUs and S.perRayUs.count > 0 then
      local budgets = {}
      for _, scenario in ipairs({ { "6units", SIM_UNITS }, { "6units_heli", SIM_UNITS + 1 } }) do
        for _, fps in ipairs(BUDGET_FPS) do
          for _, stat in ipairs({ "mean", "p95" }) do
            local b = metrics.losBudget({ units = scenario[2], raysPerCheck = RAYS_PER_CHECK, hz = SIM_HZ, fps = fps,
              msPerRay = S.perRayUs[stat] / US_PER_MS })
            budgets[#budgets + 1] = { scenario = scenario[1], fps = fps, rayCost = stat,
              raysPerSecond = b.raysPerSecond, raysPerFrame = metrics.round(b.raysPerFrame, 3),
              msPerFrameAvg = metrics.round(b.msPerFrameAvg, 4), msWorstFrame = metrics.round(b.msWorstFrame, 4),
              msPerSecond = metrics.round(b.msPerSecond, 3) }
          end
        end
      end
      ctx.record("losBudgetModel", budgets)
    end
    local sims = S.simResults or {}
    for _, item in ipairs({ { "units", "6 units x 10 Hz" }, { "heli", "6 units + helicopter x 10 Hz" } }) do
      local s = sims[item[1]]
      local ok = s ~= nil and s.count > 0 and s.max <= LOS_FRAME_BUDGET_MS
      ctx.check(item[2] .. " LOS fits " .. LOS_FRAME_BUDGET_MS .. " ms per frame", ok,
        s and s.count > 0 and string.format("worst frame %.3f ms, p95 %.3f ms", s.max, s.p95) or "not measured")
    end
    return true
  end }

  -------------------------------------------------------------------------
  -- Phase driver
  -------------------------------------------------------------------------

  local index = 1
  local phaseStarted = 0
  local phaseTimes = {}
  ctx.onFinish(function()
    -- Read-only spike: nothing spawned or changed. Drop large references.
    S = {}
  end)
  ctx.onFrame(function(dt)
    local phase = phases[index]
    if not phase then
      ctx.record("phaseSeconds", phaseTimes)
      ctx.finish()
      return false
    end
    local ok, done = pcall(phase.fn, dt)
    if not ok then
      ctx.check("phase '" .. phase.name .. "' ran without error", false, tostring(done))
      done = true
    end
    if done then
      phaseTimes[#phaseTimes + 1] = { phase = phase.name, seconds = metrics.round(ctx.elapsed() - phaseStarted, 3) }
      phaseStarted = ctx.elapsed()
      index = index + 1
    end
  end)
end

return M
