-- pog_spike_spawn: can we materialise police units out of the player's view,
-- already moving, without frame hitches, and keep vanilla traffic/police out?
--
-- Console (GE):  pog_spike_runner.run("spawn")
--                pog_spike_runner.run("spawn", {traffic = true})   -- second run, traffic on
-- Instructions and how to read the result: docs/spikes/spawn.md.
--
-- Steps, in order (each degrades to failed checks if an API is missing):
--   1. snapshot  : record vanilla traffic and police state, to restore and compare later
--   2. probe     : record which engine APIs exist and the function lists of the
--                  vanilla traffic/police/pursuit modules
--   3. configs   : discover police vehicle configs (core_vehicles.getConfigList)
--   4. vanilla   : try ways to stop vanilla police pursuing the player (ignorePursuit
--                  flag, strictness 0, gameplay_police.enabled = false); keep them
--                  applied for the rest of the run, restore in onFinish
--   5. points    : scan the road graph for spawn points 150-400 m away, outside the
--                  camera view cone and hidden by a static raycast
--   6. cold      : spawn N police cars there, measuring frame times before/after,
--                  giving each a different initial-motion method, then lights/siren
--   7. pool      : measure cheaper paths on one pre-spawned car: setActive(0) ->
--                  teleport + setActive(1); setHidden(true) -> teleport +
--                  setHidden(false); teleport an active car (setPosRot); then check
--                  that core_vehicleActivePooling tracks setActive
-- onFinish deletes every vehicle and restores every vanilla setting it changed.
--
-- Engine APIs are resolved through pog_core_probe or pcall. Calls whose v0.40
-- behaviour is unverified are marked "unverified" below; see the API table in
-- docs/spikes/spawn.md for sources and confidence.

local M = {}

-- Helper modules are GE extensions so the game loads them before this one.
M.dependencies = { "pog_core_probe", "pog_spike_spawn_geometry", "pog_spike_spawn_stats", "pog_spike_spawn_configs" }

-- Bound in runSpike from the extension globals.
local geometry, stats, configs

M.spikeInfo = {
  description = "Spawn police out of view, already moving, without hitches; switch off vanilla police",
  timeout = 300,
}

-- Tuning ------------------------------------------------------------------------------------------

local DEFAULTS = {
  spawns = 3,          -- cold spawns to measure
  frames = 60,         -- frames recorded before and after each measured action
  minDist = 150,       -- spawn distance window from the player, metres
  maxDist = 400,
  targetDist = 250,    -- preferred spawn distance
  roadSpeed = 20,      -- target initial speed, m/s (72 km/h)
  motionSeconds = 10,  -- how long to track each cold-spawned car's speed
  poolTrials = 3,      -- trials per cheaper-path variant
  loadPursuit = true,  -- load the v0.40 pursuit helper extension (if present) to list its API.
                       -- Loading it resets gameplay_police vars; the spike saves and restores them.
}

local VIEW_MARGIN_DEG = 10        -- extra angle outside the frustum cone
local ASSUMED_MAX_ASPECT = 2.4    -- screen aspect assumed for the cone (covers 21:9)
local DEFAULT_FOV_DEG = 75        -- used only if the camera FOV cannot be read
local NODES_PER_FRAME = 1500      -- road graph nodes examined per frame
local RAYCAST_CANDIDATES = 16     -- best candidates that get a visibility raycast
local RAYCAST_CANDIDATES_PER_FRAME = 4
local RAY_HEIGHTS = { 0.5, 1.6 }  -- metres above the road: bumper and roof height
local RAY_TOLERANCE = 0.5         -- metres short of the target that still counts as "reached"
local MIN_SEPARATION = 60         -- metres between chosen spawn points
local MIN_DRIVABILITY = 0.3       -- road graph link drivability below this is ignored
local KEEP_RIGHT = true           -- West Coast USA drives on the right
local LANE_MAX_OFFSET = 2.5       -- metres from the road centre into the lane
local SPAWN_LIFT = 0.3            -- metres above the road surface to spawn at
local MOTION_SAMPLE_S = 0.25      -- speed sampling interval
local ROAD_SPEED_FRACTION = 0.8   -- "reached road speed" threshold, fraction of roadSpeed
local EARLY_SPEED_S = 0.5         -- time after spawn at which the initial-speed check is read
local POOL_MOTION_S = 2           -- speed tracking after a pool activation
local REPORT_WAIT_S = 1.0         -- wait for vehicle-Lua reports
local SETTLE_S = 1.0              -- pause between measured actions
local HITCH_BUDGET_MS = 33        -- a spike above two 60 fps frames counts as a visible hitch
local FLIP_THRESHOLD = -0.5       -- heading agreement below this means "rotation reversed"
local ALIGNED_THRESHOLD = 0.7     -- heading agreement above this means "facing along the road"
local POOL_NAME = "pogSpikeSpawn"
local PURSUIT_POLL_S = 1.0
-- Initial-motion method per cold spawn (cycled): set velocity from GE, or let the AI accelerate.
local MOTION_VARIANTS = { "geVelocity", "aiOnly", "geVelocity" }
local VEHICLE_EXT = "pog_spike_spawnProbe"
local TELEPORT_METHODS = { "setPosRot", "setPositionRotation" }
-- Cheaper ways to bring a pre-spawned car in, measured on one spare car:
--   activate : parked with setActive(0) (no physics, not drawn) -> teleport, setActive(1)
--   unhide   : parked with setHidden(true) (physics still running) -> teleport, setHidden(false)
--   teleport : already active and visible, just moved
local CHEAP_PATHS = { "activate", "unhide", "teleport" }
local PURSUIT_FILES = {
  "lua/ge/extensions/gameplay/pursuit/pursuit.lua",
  "lua/ge/extensions/gameplay/pursuit.lua",
}
local PURSUIT_EXTENSIONS = { "gameplay_pursuit_pursuit", "gameplay_pursuit" }

-- APIs whose presence is recorded up front.
local API_PATHS = {
  "core_vehicles.spawnNewVehicle", "core_vehicles.getConfigList", "core_vehicles.getModelList",
  "core_vehicles.getModel", "core_vehicleActivePooling.createPool", "core_vehiclePoolingManager",
  "map.getMap", "map.findClosestRoad", "map.objects", "core_camera.getPosition", "core_camera.getForward",
  "core_camera.getFovDeg", "castRayStatic", "quatFromDir", "vec3", "getObjectByID", "be.getPlayerVehicle",
  "be.getObjectActive", "spawn.safeTeleport", "extensions.load", "extensions.unload",
  "gameplay_traffic.getState", "gameplay_traffic.getTrafficVars", "gameplay_traffic.getTrafficData",
  "gameplay_traffic.insertTraffic", "gameplay_traffic.removeTraffic", "gameplay_traffic.getNumOfTraffic",
  "gameplay_traffic_trafficUtils.createPoliceGroup", "gameplay_police.setPursuitMode",
  "gameplay_police.getPursuitData", "gameplay_police.getPoliceVars", "gameplay_police.setPursuitVars",
  "gameplay_police.getPoliceVehicles", "gameplay_police.getPolice", "gameplay_police.isVehicleInPursuit",
  "gameplay_police.enabled",
}

-- Run state. Module-level so vehicle-Lua reports (onVehicleReport) can reach it.
local S = nil

-- Small engine helpers --------------------------------------------------------------------------

local function probeLib()
  return rawget(_G, "pog_core_probe")
end

local function resolve(path)
  return probeLib().resolve(path)
end

local function round(v, places)
  if type(v) ~= "number" then
    return v
  end
  local f = 10 ^ (places or 2)
  return math.floor(v * f + 0.5) / f
end

local function xyz(v)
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

local function roundedXyz(p)
  return p and { x = round(p.x, 1), y = round(p.y, 1), z = round(p.z, 1) } or nil
end

-- Call obj:name(...) on engine userdata. Returns { ok, value, error } like probe.call.
local function objCall(o, name, ...)
  if o == nil then
    return { ok = false, error = "no object" }
  end
  local okLookup, method = pcall(function()
    return o[name]
  end)
  if not okLookup or method == nil then
    return { ok = false, error = "missing method: " .. tostring(name) }
  end
  return probeLib().call(method, o, ...)
end

local function makeVec3(p)
  local ctor = resolve("vec3")
  if type(ctor) ~= "function" or not p then
    return nil
  end
  local r = probeLib().call(ctor, p.x, p.y, p.z)
  return r.ok and r.value or nil
end

local function vehicleById(id)
  local r = probeLib().callPath("getObjectByID", id)
  return r.ok and r.value or nil
end

local function vehicleId(veh)
  local r = objCall(veh, "getID")
  if not r.ok then
    r = objCall(veh, "getId")
  end
  return r.ok and r.value or nil
end

local function playerVehicle()
  local r = probeLib().callMethod("be", "getPlayerVehicle", 0)
  if r.ok and r.value then
    return r.value
  end
  r = probeLib().callPath("getPlayerVehicle", 0)
  return r.ok and r.value or nil
end

local function vehiclePos(id)
  return xyz(objCall(vehicleById(id), "getPosition").value)
end

local function vehicleDir(id)
  return xyz(objCall(vehicleById(id), "getDirectionVector").value)
end

-- Speed in m/s; nil if unreadable. Tries veh:getVelocity() (unverified on spawned AI cars).
local function vehicleSpeed(id)
  local v = xyz(objCall(vehicleById(id), "getVelocity").value)
  if v then
    return geometry.length(v)
  end
  return nil
end

-- Queue a vehicle-Lua chunk. Strings are built only from numbers and constants.
local function queueVehicleLua(id, chunk)
  return objCall(vehicleById(id), "queueLuaCommand", chunk)
end

local function callVehicleExt(id, call)
  return queueVehicleLua(id, string.format("if %s then %s.%s end", VEHICLE_EXT, VEHICLE_EXT, call))
end

local function isActive(id)
  local r = probeLib().callMethod("be", "getObjectActive", id)
  if r.ok then
    return r.value
  end
  return nil
end

-- Quaternion for a heading. `flipped` reverses it, for when the engine's spawn or
-- teleport rotation convention turns out to be the opposite of quatFromDir(forward).
local function headingQuat(dir, flipped)
  local d = flipped and { x = -dir.x, y = -dir.y, z = 0 } or { x = dir.x, y = dir.y, z = 0 }
  local r = probeLib().callPath("quatFromDir", makeVec3(d), makeVec3({ x = 0, y = 0, z = 1 }))
  return r.ok and r.value or nil
end

local function trafficData()
  local r = probeLib().callPath("gameplay_traffic.getTrafficData")
  return r.ok and type(r.value) == "table" and r.value or nil
end

local function policeVehicles()
  for _, path in ipairs({ "gameplay_police.getPoliceVehicles", "gameplay_police.getPolice" }) do
    local r = probeLib().callPath(path)
    if r.ok and type(r.value) == "table" then
      return r.value, path
    end
  end
  return nil, nil
end

local function pursuitMode(id)
  local r = probeLib().callPath("gameplay_police.getPursuitData", id)
  if r.ok and type(r.value) == "table" and type(r.value.mode) == "number" then
    return r.value.mode
  end
  local data = trafficData()
  local entry = data and data[id]
  if type(entry) == "table" and type(entry.pursuit) == "table" then
    return entry.pursuit.mode
  end
  return nil
end

local function mapLightbar(id)
  local objects = resolve("map.objects")
  local ok, value = pcall(function()
    return objects[id].states.lightbar
  end)
  return ok and value or nil
end

-- Snapshot of the vanilla state this spike may touch, as JSON-safe data.
local function snapshotVanilla()
  local snap = {}
  local r = probeLib().callPath("gameplay_traffic.getState")
  snap.trafficState = r.ok and r.value or nil
  r = probeLib().callPath("gameplay_traffic.getNumOfTraffic")
  snap.trafficCount = r.ok and r.value or nil
  r = probeLib().callPath("gameplay_traffic.getTrafficVars")
  snap.trafficVars = r.ok and configs.copyScalars(r.value, 0) or nil
  r = probeLib().callPath("gameplay_police.getPoliceVars")
  snap.policeVars = r.ok and configs.copyScalars(r.value, 1) or nil
  local police = resolve("gameplay_police")
  if type(police) == "table" then
    local ok, enabled = pcall(function()
      return police.enabled
    end)
    if ok then
      snap.policeEnabled = enabled
    end
  end
  local policeList = policeVehicles()
  local n = 0
  for _ in pairs(policeList or {}) do
    n = n + 1
  end
  snap.policeCount = policeList and n or nil
  local pid = S and S.playerId
  local data = trafficData()
  local entry = pid and data and data[pid]
  snap.playerInTraffic = entry ~= nil
  snap.playerIgnorePursuit = type(entry) == "table" and entry.ignorePursuit or nil
  snap.playerPursuitMode = pid and pursuitMode(pid) or nil
  return snap
end

-- Frame measurement -------------------------------------------------------------------------------

-- Record `n` frame durations, then call done(samples).
local function collectFrames(ctx, n, done)
  local samples = {}
  ctx.onFrame(function(dt)
    samples[#samples + 1] = dt
    if #samples >= n then
      done(samples)
      return false
    end
  end)
end

-- Measure an action's frame impact: n frames before, the action, n frames after.
-- onFirstFrame(result) runs on the first frame after the action (for follow-up
-- commands that need the new vehicle to exist). done(comparison, result).
local function measureAction(ctx, action, onFirstFrame, done)
  collectFrames(ctx, S.frames, function(before)
    local t0 = os.clock()
    local result = action() or {}
    result.callMs = round((os.clock() - t0) * 1000, 2)
    local first = true
    local after = {}
    ctx.onFrame(function(dt)
      after[#after + 1] = dt
      if first then
        first = false
        if onFirstFrame then
          onFirstFrame(result)
        end
      end
      if #after >= S.frames then
        done(stats.compareWindows(before, after, result.callMs), result)
        return false
      end
    end)
  end)
end

-- Step 1: probe -----------------------------------------------------------------------------------

local function stepProbe(ctx, nextStep)
  local probe = probeLib()
  local apis = probe.describeAll(API_PATHS)
  ctx.record("apis", apis)
  local missing = {}
  for _, a in ipairs(apis) do
    if not a.present then
      missing[#missing + 1] = a.path
    end
  end
  ctx.record("apisMissing", missing)
  ctx.check("core_vehicles.spawnNewVehicle exists", probe.has("core_vehicles.spawnNewVehicle"))
  ctx.check("road graph API exists (map.getMap, map.findClosestRoad)",
    probe.has("map.getMap") and probe.has("map.findClosestRoad"))
  ctx.check("castRayStatic exists", probe.has("castRayStatic"))
  ctx.record("vehiclePoolingManagerPresent", probe.has("core_vehiclePoolingManager"))

  local surfaces = {}
  for _, name in ipairs({ "gameplay_traffic", "gameplay_police", "core_vehicleActivePooling",
    "gameplay_traffic_trafficUtils" }) do
    surfaces[name] = configs.functionNames(resolve(name))
  end

  -- v0.40 pursuit helpers: record which files exist and the module's functions.
  local files = {}
  for _, path in ipairs(PURSUIT_FILES) do
    local r = probe.callMethod("FS", "fileExists", path)
    files[path] = r.ok and r.value and true or false
  end
  ctx.record("pursuitFiles", files)
  local pursuitName
  for _, name in ipairs(PURSUIT_EXTENSIONS) do
    if rawget(_G, name) then
      pursuitName = name
      break
    end
  end
  if not pursuitName and S.loadPursuit and files[PURSUIT_FILES[1]] then
    -- The pursuit manager calls reset() when it loads, which resets gameplay_police
    -- vars to defaults (beamng-lua-atlas 0.40.5). Keep a copy to put back in onFinish.
    local vars = probe.callPath("gameplay_police.getPoliceVars")
    S.policeVarsBeforePursuitLoad = vars.ok and configs.deepCopy(vars.value) or nil
    local r = probe.callPath("extensions.load", PURSUIT_EXTENSIONS[1])
    if r.ok and rawget(_G, PURSUIT_EXTENSIONS[1]) then
      pursuitName = PURSUIT_EXTENSIONS[1]
      S.loadedPursuit = pursuitName
      ctx.log("loaded " .. pursuitName .. " to list its API; it is unloaded in onFinish")
      local after = probe.callPath("gameplay_police.getPoliceVars")
      ctx.record("policeVarsAroundPursuitLoad", {
        before = configs.copyScalars(S.policeVarsBeforePursuitLoad, 1),
        after = after.ok and configs.copyScalars(after.value, 1) or nil,
      })
      local manager = probe.callPath(pursuitName .. ".getManager")
      ctx.record("pursuitManagerState", manager.ok and type(manager.value) == "table"
        and tostring(manager.value.state) or tostring(manager.error))
    else
      ctx.warn("could not load " .. PURSUIT_EXTENSIONS[1] .. ": " .. tostring(r.error))
    end
  end
  ctx.record("pursuitExtension", pursuitName or "not loaded")
  if pursuitName then
    surfaces[pursuitName] = configs.functionNames(rawget(_G, pursuitName))
  end
  ctx.record("moduleFunctions", surfaces)
  nextStep()
end

-- Step 2: snapshot --------------------------------------------------------------------------------

local function stepSnapshot(ctx, nextStep)
  local veh = playerVehicle()
  S.playerId = vehicleId(veh)
  ctx.check("player vehicle found", S.playerId ~= nil, S.playerId and ("id " .. S.playerId) or "none")
  S.before = snapshotVanilla()
  ctx.record("vanillaBefore", S.before)
  local trafficOn = S.before.trafficState == "on"
  ctx.record("runLabel", trafficOn and "traffic-on" or "traffic-off")
  if S.params.traffic ~= nil then
    ctx.check("traffic state matches the run's 'traffic' param", trafficOn == (S.params.traffic and true or false),
      string.format("param traffic=%s, gameplay_traffic.getState()=%s", tostring(S.params.traffic),
        tostring(S.before.trafficState)))
  end
  nextStep()
end

-- Step 3: configs ---------------------------------------------------------------------------------

local function stepConfigs(ctx, nextStep)
  local probe = probeLib()
  local t0 = os.clock()
  local r = probe.callPath("core_vehicles.getConfigList")
  local ms = round((os.clock() - t0) * 1000, 1)
  ctx.record("getConfigListMs", ms)
  if not r.ok then
    ctx.check("core_vehicles.getConfigList() works", false, r.error)
  end
  local all = configs.normalizeConfigList(r.ok and r.value or nil)
  ctx.record("configCount", #all)
  local police = configs.findPoliceConfigs(all)
  ctx.record("policeConfigs", police)
  local byType = 0
  for _, e in ipairs(police) do
    if e.reason == "configType" then
      byType = byType + 1
    end
  end
  ctx.check("police configs discovered", #police > 0,
    string.format("%d of %d configs (%d tagged Config Type = Police) in %.1f ms", #police, #all, byType, ms))

  -- Vanilla's own police group builder, as a second source (unverified signature).
  local g = probe.callPath("gameplay_traffic_trafficUtils.createPoliceGroup", 5)
  if g.ok and type(g.value) == "table" then
    local group = {}
    for i, e in ipairs(g.value) do
      group[i] = type(e) == "table" and { model = e.model, config = e.config } or tostring(e)
    end
    ctx.record("vanillaPoliceGroup", group)
  else
    ctx.record("vanillaPoliceGroup", { error = g.error })
  end

  S.config = configs.chooseConfig(police, S.params.config)
  ctx.record("spawnConfig", S.config)
  ctx.log(string.format("spawning %s/%s (%s)", S.config.model, S.config.config, S.config.source))
  nextStep()
end

-- Step 4: vanilla police --------------------------------------------------------------------------

local function stepVanilla(ctx, nextStep)
  local probe = probeLib()
  local out = {}
  local pid = S.playerId
  local data = trafficData()
  local entry = pid and data and data[pid]
  out.trafficState = S.before.trafficState
  out.playerInTraffic = entry ~= nil
  local canPursue = type(entry) == "table" and probe.has("gameplay_police.setPursuitMode")

  -- A. Control: can a pursuit be forced at all? (Needs the player in traffic data, i.e. traffic on.)
  local control
  if canPursue and pursuitMode(pid) == 0 then
    probe.callPath("gameplay_police.setPursuitMode", 1, pid)
    S.mayHavePursuit = true
    control = pursuitMode(pid)
    probe.callPath("gameplay_police.setPursuitMode", 0, pid)
    out.controlForcedMode = control
    out.controlResetMode = pursuitMode(pid)
    S.mayHavePursuit = out.controlResetMode ~= 0
  elseif canPursue then
    out.controlSkipped = "player already in a pursuit (mode " .. tostring(pursuitMode(pid)) .. ")"
  else
    out.controlSkipped = "player not in gameplay_traffic data (traffic off?) or setPursuitMode missing"
  end

  -- B. ignorePursuit flag on the player's traffic entry: vanilla setPursuitMode returns
  -- early for it (seen in RLS's fork of v0.40 police.lua). Kept on for the run.
  if type(entry) == "table" then
    S.savedIgnorePursuit = { value = entry.ignorePursuit }
    entry.ignorePursuit = true
    if canPursue then
      probe.callPath("gameplay_police.setPursuitMode", 1, pid)
      local m = pursuitMode(pid)
      out.ignorePursuitForcedMode = m
      if m ~= 0 then
        entry.ignorePursuit = false
        probe.callPath("gameplay_police.setPursuitMode", 0, pid)
        entry.ignorePursuit = true
      end
      if control == 1 then
        ctx.check("ignorePursuit flag blocks a forced vanilla pursuit", m == 0,
          "forced mode without flag: 1, with flag: " .. tostring(m))
      end
    end
    out.ignorePursuitApplied = true
  end

  -- C. strictness = 0: vanilla checkOffenses returns early (as seen in RLS's fork). Kept for the run.
  local vars = probe.callPath("gameplay_police.getPoliceVars")
  if vars.ok and type(vars.value) == "table" and probe.has("gameplay_police.setPursuitVars") then
    S.savedStrictness = { value = vars.value.strictness }
    local set = probe.callPath("gameplay_police.setPursuitVars", { strictness = 0 })
    local now = probe.callPath("gameplay_police.getPoliceVars")
    out.strictnessBefore = S.savedStrictness.value
    out.strictnessAfterSet = now.ok and type(now.value) == "table" and now.value.strictness or nil
    ctx.check("police strictness can be set to 0", set.ok and out.strictnessAfterSet == 0,
      set.ok and ("read back " .. tostring(out.strictnessAfterSet)) or set.error)
  else
    out.strictnessSkipped = vars.error or "getPoliceVars/setPursuitVars missing"
  end

  -- D. gameplay_police.enabled = false: the module's onUpdate does nothing while it is
  -- false (beamng-lua-atlas 0.40.5, gameplay/police.md). Kept for the run.
  local police = resolve("gameplay_police")
  if type(police) == "table" then
    local okRead, enabled = pcall(function()
      return police.enabled
    end)
    if okRead then
      out.policeEnabledBefore = enabled
    end
    if okRead and enabled ~= nil then
      S.savedPoliceEnabled = { value = enabled }
      local okSet = pcall(function()
        police.enabled = false
      end)
      out.policeEnabledAfterSet = police.enabled
      ctx.check("gameplay_police.enabled can be switched off", okSet and police.enabled == false,
        "before " .. tostring(enabled) .. ", after " .. tostring(police.enabled))
    else
      ctx.check("gameplay_police.enabled can be switched off", false, "field missing (nil)")
    end
  else
    out.policeEnabledSkipped = "gameplay_police not loaded"
  end

  ctx.record("vanillaInterference", out)
  -- Watch for any pursuit of the player while our suppression is applied.
  S.maxPursuitModeSeen = pursuitMode(pid or -1) or 0
  ctx.every(PURSUIT_POLL_S, function()
    local m = pid and pursuitMode(pid)
    if type(m) == "number" and m > S.maxPursuitModeSeen then
      S.maxPursuitModeSeen = m
    end
  end)
  nextStep()
end

-- Step 5: spawn points ----------------------------------------------------------------------------

local function stepPoints(ctx, nextStep)
  local probe = probeLib()
  local info = {}
  S.playerPos = vehiclePos(S.playerId)
  local camPos = xyz(probe.callPath("core_camera.getPosition").value)
  local camFwd = xyz(probe.callPath("core_camera.getForward").value)
  local fov = probe.callPath("core_camera.getFovDeg").value
  info.cameraSource = (camPos and camFwd) and "core_camera" or "player vehicle (fallback)"
  camPos = camPos or S.playerPos
  camFwd = camFwd or vehicleDir(S.playerId)
  info.fovSource = type(fov) == "number" and "core_camera.getFovDeg" or "default"
  fov = type(fov) == "number" and fov or DEFAULT_FOV_DEG
  info.fovDeg = round(fov, 1)
  local halfAngle = geometry.frustumHalfAngleDeg(fov, ASSUMED_MAX_ASPECT)
  info.coneHalfAngleDeg = round(halfAngle, 1)
  info.camera = roundedXyz(camPos)

  local graph = probe.callPath("map.getMap")
  local nodes = graph.ok and type(graph.value) == "table" and graph.value.nodes or nil
  if not (S.playerPos and camPos and camFwd and type(nodes) == "table") then
    ctx.check("spawn point search inputs available", false, string.format(
      "player pos %s, camera %s, forward %s, road nodes %s", tostring(S.playerPos ~= nil), tostring(camPos ~= nil),
      tostring(camFwd ~= nil), tostring(type(nodes) == "table")))
    ctx.record("spawnPointSearch", info)
    S.points = {}
    nextStep()
    return
  end

  local opts = {
    minDist = S.minDist, maxDist = S.maxDist, targetDist = S.targetDist,
    halfAngleDeg = halfAngle, marginDeg = VIEW_MARGIN_DEG,
  }
  local counts = { scanned = 0, inRange = 0, inView = 0, noTwoWayLink = 0 }
  local candidates = {}
  -- Pass over every node (chunked): build the undirected two-way adjacency and keep the
  -- nodes that are in range and outside the view cone. Headings are resolved after the
  -- pass, because an edge may be stored on the other node only.
  local adjacency, pending = {}, {}
  local function consider(name, node)
    if type(node) ~= "table" then
      return
    end
    geometry.addTwoWayLinks(adjacency, name, node.links, MIN_DRIVABILITY)
    local pos = xyz(node.pos)
    if not pos then
      return
    end
    local d = geometry.horizontalDistance(pos, S.playerPos)
    if d < S.minDist or d > S.maxDist then
      return
    end
    counts.inRange = counts.inRange + 1
    local angle = geometry.angleToPointDeg(camPos, camFwd, { x = pos.x, y = pos.y, z = pos.z + 1 })
    if angle <= halfAngle + VIEW_MARGIN_DEG then
      counts.inView = counts.inView + 1
      return
    end
    pending[#pending + 1] = { name = name, pos = pos, radius = tonumber(node.radius) or 0, distance = d,
      angleDeg = angle }
  end

  local function resolveHeadings()
    for _, p in ipairs(pending) do
      local neighbors = {}
      for _, otherName in ipairs(geometry.neighborNames(adjacency, p.name)) do
        local other = nodes[otherName]
        local otherPos = type(other) == "table" and xyz(other.pos)
        if otherPos then
          neighbors[#neighbors + 1] = otherPos
        end
      end
      local dir = geometry.chooseHeading(p.pos, neighbors, S.playerPos)
      if dir then
        candidates[#candidates + 1] = {
          name = tostring(p.name), pos = p.pos, radius = p.radius, distance = p.distance, angleDeg = p.angleDeg,
          dir = dir,
        }
      else
        counts.noTwoWayLink = counts.noTwoWayLink + 1
      end
    end
  end

  local key = nil
  local scanCpu = 0
  local scanStart = ctx.elapsed()
  ctx.onFrame(function()
    local t0 = os.clock()
    local ok, finished = pcall(function()
      for _ = 1, NODES_PER_FRAME do
        local name, node = next(nodes, key)
        if name == nil then
          return true
        end
        key = name
        counts.scanned = counts.scanned + 1
        consider(name, node)
      end
      return false
    end)
    scanCpu = scanCpu + (os.clock() - t0)
    if not ok then
      ctx.check("road graph scan", false, tostring(finished))
      finished = true
    end
    if not finished then
      return
    end

    local tHeadings = os.clock()
    local okHeadings, headingErr = pcall(resolveHeadings)
    if not okHeadings then
      ctx.check("road graph headings", false, tostring(headingErr))
    end
    info.headingCpuMs = round((os.clock() - tHeadings) * 1000, 2)
    info.counts = counts
    info.candidates = #candidates
    info.scanCpuMs = round(scanCpu * 1000, 1)
    info.scanSeconds = round(ctx.elapsed() - scanStart, 2)
    local ranked = geometry.rankCandidates(candidates, opts)
    local toCast = {}
    for i = 1, math.min(RAYCAST_CANDIDATES, #ranked) do
      toCast[i] = ranked[i]
    end

    -- Raycast the best candidates a few per frame.
    local index, rayCpu, rays, sampleReturn = 0, 0, 0, nil
    local castRay = resolve("castRayStatic")
    ctx.onFrame(function()
      local t1 = os.clock()
      for _ = 1, RAYCAST_CANDIDATES_PER_FRAME do
        index = index + 1
        local c = toCast[index]
        if not c then
          break
        end
        local plan = geometry.rayPlan(camPos, c.pos, RAY_HEIGHTS)
        local hits = {}
        for i, ray in ipairs(plan) do
          local r = probe.call(castRay, makeVec3(camPos), makeVec3(ray.dir), ray.length)
          rays = rays + 1
          hits[i] = r.ok and r.value or nil
          sampleReturn = sampleReturn or (r.ok and type(r.value) or ("error: " .. tostring(r.error)))
        end
        c.occluded = geometry.isOccluded(plan, hits, RAY_TOLERANCE)
      end
      rayCpu = rayCpu + (os.clock() - t1)
      if index < #toCast then
        return
      end

      info.raycasts = rays
      info.raycastCpuMs = round(rayCpu * 1000, 2)
      info.raycastReturnType = sampleReturn
      local occludedCount = 0
      for _, c in ipairs(toCast) do
        if c.occluded then
          occludedCount = occludedCount + 1
        end
      end
      info.raycastOccluded = occludedCount
      local reranked = geometry.rankCandidates(candidates, opts)
      S.points = geometry.pickSpread(reranked, S.spawns + 1, MIN_SEPARATION)
      local hidden = 0
      local summary = {}
      for i, p in ipairs(S.points) do
        if p.occluded then
          hidden = hidden + 1
        end
        summary[i] = {
          node = p.name, pos = roundedXyz(p.pos), distance = round(p.distance, 1),
          angleDeg = round(p.angleDeg, 1), occluded = p.occluded, score = round(p.score, 3),
        }
      end
      info.chosen = summary
      ctx.record("spawnPointSearch", info)
      ctx.check("out-of-view spawn points found", #S.points >= S.spawns,
        string.format("%d of %d needed; %d nodes in range, %d in view", #S.points, S.spawns, counts.inRange,
          counts.inView))
      ctx.check("spawn points hidden by static raycast", hidden >= S.spawns,
        string.format("%d of %d chosen points confirmed occluded (rays returned %s)", hidden, #S.points,
          tostring(sampleReturn)))
      nextStep()
      return false
    end)
    return false
  end)
end

-- Spawning and motion -----------------------------------------------------------------------------

-- Lane position and heading for a chosen point.
local function placement(point)
  local lanePos = geometry.laneOffsetPoint(point.pos, point.dir, point.radius, KEEP_RIGHT, LANE_MAX_OFFSET)
  return { x = lanePos.x, y = lanePos.y, z = lanePos.z + SPAWN_LIFT }, point.dir
end

-- Spawn the chosen police config at a point. Returns { ok, id, error, pos }.
local function spawnAt(point)
  local pos, dir = placement(point)
  local rot = headingQuat(dir, S.spawnFlip)
  local options = {
    config = S.config.config,
    pos = makeVec3(pos),
    rot = rot,
    autoEnterVehicle = false,
  }
  local r = probeLib().callPath("core_vehicles.spawnNewVehicle", S.config.model, options)
  if not r.ok or not r.value then
    return { ok = false, error = r.error or "spawnNewVehicle returned nil" }
  end
  local id = vehicleId(r.value)
  if not id then
    return { ok = false, error = "spawned object has no id" }
  end
  table.insert(S.spawned, id)
  -- Ask vanilla traffic AI to ignore this vehicle. Unverified: the field name comes from
  -- mod code reading obj.ignoreTraffic; the spike records whether the call works, and the
  -- claim checks below show whether vanilla adopted the car anyway.
  local tag = objCall(r.value, "setDynDataFieldbyName", "ignoreTraffic", 0, "true")
  return { ok = true, id = id, pos = pos, dir = dir, ignoreTrafficTagged = tag.ok }
end

-- Teleport an existing vehicle to a point. Returns { ok, method, error, pos, dir }.
-- Tries, in order: veh:setPosRot and veh:setPositionRotation (raw object pose; BeamNG
-- vehicles point along -y, so the raw rotation is the heading turned 180 degrees, which
-- S.teleportFlip = true gives), then spawn.safeTeleport (takes the visual rotation and
-- turns it itself; statics only and no traffic removal, so it never moves other cars).
-- The first method that does not raise is used and recorded; the heading check after
-- the move flips S.teleportFlip if the convention turns out to be the other way.
local function teleportTo(id, point)
  local pos, dir = placement(point)
  local veh = vehicleById(id)
  local rawRot = headingQuat(dir, S.teleportFlip)
  local errors = {}
  if rawRot then
    for _, method in ipairs(TELEPORT_METHODS) do
      local r = objCall(veh, method, pos.x, pos.y, pos.z, rawRot.x, rawRot.y, rawRot.z, rawRot.w)
      if r.ok then
        return { ok = true, method = method, pos = pos, dir = dir }
      end
      errors[#errors + 1] = method .. ": " .. tostring(r.error)
    end
  else
    errors[#errors + 1] = "quatFromDir unavailable"
  end
  local visualRot = headingQuat(dir, false)
  local r = probeLib().callPath("spawn.safeTeleport", veh, makeVec3(pos), visualRot, true, nil, false)
  if r.ok then
    return { ok = true, method = "spawn.safeTeleport", pos = pos, dir = dir }
  end
  errors[#errors + 1] = "spawn.safeTeleport: " .. tostring(r.error)
  return { ok = false, error = table.concat(errors, "; ") }
end

-- Compare the intended heading with the vehicle's actual facing. Returns agreement
-- (or nil) and the direction to push the car in (along the road, matching its facing).
local function checkHeading(id, intended)
  local actual = vehicleDir(id)
  local agreement = actual and geometry.headingAgreement(intended, actual) or nil
  local pushDir = intended
  if agreement and math.abs(agreement) >= ALIGNED_THRESHOLD then
    pushDir = geometry.flatten(actual) or intended
  end
  return agreement, pushDir
end

-- Set velocity from GE: veh:applyClusterVelocityScaleAdd(refNode, 0, vx, vy, vz)
-- (BeamMP and RLS use this GE call; scale 0 replaces the velocity - inferred).
local function geSetVelocity(id, dir, speed)
  local veh = vehicleById(id)
  local ref = objCall(veh, "getRefNodeId")
  if not ref.ok then
    return { ok = false, error = "getRefNodeId: " .. tostring(ref.error) }
  end
  local r = objCall(veh, "applyClusterVelocityScaleAdd", ref.value, 0, dir.x * speed, dir.y * speed, 0)
  return { ok = r.ok, error = r.error }
end

-- Sample a vehicle's speed for `seconds`, then call done(result).
local function trackSpeed(ctx, id, seconds, done)
  local trace = {}
  local t0 = ctx.elapsed()
  local function sample()
    local t = ctx.elapsed() - t0
    local v = vehicleSpeed(id)
    if v then
      trace[#trace + 1] = { t = round(t, 2), v = round(v, 2) }
    end
    return t
  end
  sample()
  ctx.every(MOTION_SAMPLE_S, function()
    if sample() < seconds then
      return true
    end
    local maxV, early = 0, nil
    for _, s in ipairs(trace) do
      maxV = math.max(maxV, s.v)
      if early == nil and s.t >= EARLY_SPEED_S then
        early = s.v
      end
    end
    local result = {
      trace = trace,
      maxSpeed = maxV,
      speedAtHalfSecond = early,
      timeToRoadSpeed = stats.timeToReach(trace, S.roadSpeed * ROAD_SPEED_FRACTION),
      finalSpeed = trace[#trace] and trace[#trace].v or nil,
    }
    local pos = vehiclePos(id)
    local road = pos and probeLib().callPath("map.findClosestRoad", makeVec3(pos)) or nil
    if road and road.ok then
      -- findClosestRoad returns name1, name2, distance; probe.call keeps only the first,
      -- so read the distance with a direct pcall.
      local ok, _, _, dist = pcall(resolve("map.findClosestRoad"), makeVec3(pos))
      result.finalDistanceToRoad = ok and round(dist, 2) or nil
    end
    done(result)
    return false
  end)
end

-- Whether vanilla traffic or police has adopted one of our vehicles.
local function claimedState(id)
  local data = trafficData()
  local police = policeVehicles()
  return {
    inTrafficData = data ~= nil and data[id] ~= nil,
    inPoliceList = police ~= nil and police[id] ~= nil,
  }
end

-- Light bar test on one vehicle: mode 2 (lights + siren), read back, then mode 1.
local function lightsTest(ctx, id, done)
  local out = {}
  out.queued = callVehicleExt(id, "setLightbar(2)").ok
  ctx.after(REPORT_WAIT_S, function()
    callVehicleExt(id, "reportElectrics('electrics_mode2')")
    out.mapStatesLightbarMode2 = mapLightbar(id)
    callVehicleExt(id, "setLightbar(1)")
    ctx.after(REPORT_WAIT_S, function()
      callVehicleExt(id, "reportElectrics('electrics_mode1')")
      out.mapStatesLightbarMode1 = mapLightbar(id)
      callVehicleExt(id, "reportDamage()")
      ctx.after(REPORT_WAIT_S, function()
        local reports = S.reports[id] or {}
        out.hello = reports.hello
        out.lightbarSet = reports.lightbarSet
        out.electricsMode2 = reports.electrics_mode2
        out.electricsMode1 = reports.electrics_mode1
        out.damage = reports.damage
        callVehicleExt(id, "setLightbar(0)")
        done(out)
      end)
    end)
  end)
end

-- Step 6: cold spawns -----------------------------------------------------------------------------

local function stepCold(ctx, nextStep)
  S.coldTrials = {}
  local i = 0
  local function trial()
    i = i + 1
    if i > S.spawns or not S.points[i] then
      local agg = stats.aggregateSpikes(S.coldTrials)
      ctx.record("coldSpawnSummary", agg)
      ctx.check("cold spawn hitch within " .. HITCH_BUDGET_MS .. " ms",
        agg.worstSpikeMs ~= nil and agg.worstSpikeMs <= HITCH_BUDGET_MS,
        string.format("worst %s ms, mean %s ms over %d spawns", tostring(agg.worstSpikeMs),
          tostring(agg.meanSpikeMs), agg.trials))
      ctx.record("coldSpawns", S.coldTrials)
      nextStep()
      return
    end
    local point = S.points[i]
    local variant = MOTION_VARIANTS[(i - 1) % #MOTION_VARIANTS + 1]
    local record = { index = i, variant = variant, node = point.name, distance = round(point.distance, 1) }
    local motionDone = false

    measureAction(ctx, function()
      return spawnAt(point)
    end, function(res)
      if not res.ok then
        return
      end
      local agreement, pushDir = checkHeading(res.id, res.dir)
      record.headingAgreement = round(agreement, 3)
      if agreement and agreement < FLIP_THRESHOLD and not S.spawnFlipDecided then
        S.spawnFlip = not S.spawnFlip
        ctx.warn("spawn rotation came out reversed; flipping spawn rotation for later spawns")
      end
      if agreement and math.abs(agreement) >= ALIGNED_THRESHOLD then
        S.spawnFlipDecided = true
      end
      queueVehicleLua(res.id, string.format("extensions.load(%q); if %s then %s.hello() end",
        VEHICLE_EXT, VEHICLE_EXT, VEHICLE_EXT))
      if variant == "geVelocity" then
        record.velocity = geSetVelocity(res.id, pushDir, S.roadSpeed)
      end
      callVehicleExt(res.id, string.format("aiDrive(%.3f)", S.roadSpeed))
      trackSpeed(ctx, res.id, S.motionSeconds, function(m)
        record.motion = m
        motionDone = true
      end)
    end, function(cmp, res)
      record.ok = res.ok
      record.error = res.error
      record.callMs = res.callMs
      record.frames = cmp
      record.spikeMs = cmp.spikeMs
      record.spikeFrames = cmp.spikeFrames
      record.ignoreTrafficTagged = res.ignoreTrafficTagged
      table.insert(S.coldTrials, record)
      ctx.check(string.format("cold spawn %d (%s) succeeded", i, S.config.model .. "/" .. S.config.config),
        res.ok, res.ok and string.format("spawn call %.1f ms, frame spike %s ms", res.callMs,
          tostring(cmp.spikeMs)) or res.error)
      if not res.ok then
        ctx.after(SETTLE_S, trial)
        return
      end
      record.claimedAfterSpawn = claimedState(res.id)
      ctx.every(0.1, function()
        if not motionDone then
          return true
        end
        local m = record.motion or {}
        record.claimedAfterMotion = claimedState(res.id)
        ctx.check(string.format("cold spawn %d not claimed by vanilla traffic/police", i),
          not record.claimedAfterMotion.inTrafficData and not record.claimedAfterMotion.inPoliceList,
          string.format("inTrafficData=%s inPoliceList=%s", tostring(record.claimedAfterMotion.inTrafficData),
            tostring(record.claimedAfterMotion.inPoliceList)))
        if variant ~= "aiOnly" then
          ctx.check(string.format("initial velocity applied (%s)", variant),
            (m.speedAtHalfSecond or 0) >= S.roadSpeed * 0.5,
            string.format("speed %.1f m/s at %.1f s (target %.1f)", m.speedAtHalfSecond or -1, EARLY_SPEED_S,
              S.roadSpeed))
        end
        ctx.check(string.format("cold spawn %d reaches %.0f%% of road speed (%s)", i, ROAD_SPEED_FRACTION * 100,
          variant), m.timeToRoadSpeed ~= nil,
          string.format("after %s s; max %.1f m/s", tostring(m.timeToRoadSpeed), m.maxSpeed or -1))
        local reports = S.reports[res.id] or {}
        record.vehicleReports = { hello = reports.hello, aiDrive = reports.aiDrive }
        lightsTest(ctx, res.id, function(lights)
          record.lights = lights
          local e2 = lights.electricsMode2 or {}
          ctx.check(string.format("light bar and siren on (unit %d)", i),
            e2.e_lightbar == 2 or lights.mapStatesLightbarMode2 == 2,
            string.format("electrics.values.lightbar=%s, map.objects states.lightbar=%s",
              tostring(e2.e_lightbar), tostring(lights.mapStatesLightbarMode2)))
          ctx.after(SETTLE_S, trial)
        end)
        return false
      end)
    end)
  end
  trial()
end

-- Step 7: cheaper paths ---------------------------------------------------------------------------

-- Delete one vehicle, measuring the frame impact.
local function measuredDelete(ctx, id, done)
  measureAction(ctx, function()
    local r = objCall(vehicleById(id), "delete")
    return { ok = r.ok, error = r.error }
  end, nil, function(cmp, res)
    for k, v in ipairs(S.spawned) do
      if v == id then
        table.remove(S.spawned, k)
        break
      end
    end
    done(cmp, res)
  end)
end

-- Method names of a VehPool instance: its own fields plus its class (metatable __index).
local function poolMethodNames(pool)
  local names, seen = {}, {}
  local function add(list)
    for _, n in ipairs(list) do
      if not seen[n] then
        seen[n] = true
        names[#names + 1] = n
      end
    end
  end
  add(configs.functionNames(pool))
  local okMeta, meta = pcall(getmetatable, pool)
  if okMeta and type(meta) == "table" and type(meta.__index) == "table" then
    add(configs.functionNames(meta.__index))
  end
  table.sort(names)
  return names
end

-- core_vehicleActivePooling: does a pool track a car we deactivate and reactivate with
-- veh:setActive? (The pool's own lists update through the onVehicleActiveChanged hook;
-- VehPool:_setVeh is internal and is not called.) done() runs when finished.
local function poolApiCheck(ctx, id, done)
  local probe = probeLib()
  local out = {}
  if not probe.has("core_vehicleActivePooling") then
    local r = probe.callPath("extensions.load", "core_vehicleActivePooling")
    S.loadedPooling = r.ok and probe.has("core_vehicleActivePooling")
    out.loadedBySpike = S.loadedPooling
  end
  local created = probe.callPath("core_vehicleActivePooling.createPool", { name = POOL_NAME, maxActiveAmount = 1 })
  if not (created.ok and type(created.value) == "table") then
    out.createPool = created.error or "returned no pool"
    ctx.record("vehicleActivePooling", out)
    ctx.check("core_vehicleActivePooling tracks setActive", false, "createPool: " .. tostring(out.createPool))
    done()
    return
  end
  local pool = created.value
  S.pool = pool
  out.createPool = true
  out.methods = poolMethodNames(pool)
  local function poolState()
    local okRead, state = pcall(function()
      return pool.allVehs[id]
    end)
    return okRead and state or nil
  end
  local insert = objCall(pool, "insertVeh", id)
  out.insertVeh = insert.ok or insert.error
  out.poolStateAfterInsert = poolState()
  objCall(vehicleById(id), "setActive", 0)
  ctx.after(SETTLE_S, function()
    out.activeAfterSetActive0 = isActive(id)
    out.poolStateAfterSetActive0 = poolState()
    objCall(vehicleById(id), "setActive", 1)
    ctx.after(SETTLE_S, function()
      out.activeAfterSetActive1 = isActive(id)
      out.poolStateAfterSetActive1 = poolState()
      ctx.record("vehicleActivePooling", out)
      ctx.check("core_vehicleActivePooling tracks setActive",
        out.poolStateAfterSetActive0 == 0 and out.poolStateAfterSetActive1 == 1,
        string.format("pool allVehs[id]: after insert %s, setActive(0) %s, setActive(1) %s",
          tostring(out.poolStateAfterInsert), tostring(out.poolStateAfterSetActive0),
          tostring(out.poolStateAfterSetActive1)))
      done()
    end)
  end)
end

local function stepPool(ctx, nextStep)
  if S.params.skipPool then
    ctx.log("pool step skipped by param")
    nextStep()
    return
  end
  -- Free the road and the frame budget: delete the cold-spawned cars, measuring the first.
  local coldIds = {}
  for _, id in ipairs(S.spawned) do
    coldIds[#coldIds + 1] = id
  end
  local function deleteRest()
    for k = 2, #coldIds do
      objCall(vehicleById(coldIds[k]), "delete")
      for j, v in ipairs(S.spawned) do
        if v == coldIds[k] then
          table.remove(S.spawned, j)
          break
        end
      end
    end
  end
  local function afterDelete()
    deleteRest()
    local sparePoint = S.points[S.spawns + 1] or S.points[#S.points]
    if not sparePoint then
      ctx.check("cheaper spawn paths measured", false, "no spawn point available")
      nextStep()
      return
    end
    -- The spare car: spawned cold (one more cold sample), then reused.
    measureAction(ctx, function()
      return spawnAt(sparePoint)
    end, function(res)
      if res.ok then
        queueVehicleLua(res.id, string.format("extensions.load(%q)", VEHICLE_EXT))
      end
    end, function(cmp, res)
      ctx.record("spareSpawn", { ok = res.ok, error = res.error, callMs = res.callMs, frames = cmp })
      if not res.ok then
        ctx.check("cheaper spawn paths measured", false, "spare spawn failed: " .. tostring(res.error))
        nextStep()
        return
      end
      local id = res.id
      local results = {}
      local variants = {}
      for _, kind in ipairs(CHEAP_PATHS) do
        results[kind] = {}
        for t = 1, S.poolTrials do
          variants[#variants + 1] = { kind = kind, n = t }
        end
      end
      local v = 0
      local function nextVariant()
        v = v + 1
        local item = variants[v]
        if not item then
          local cold = stats.aggregateSpikes(S.coldTrials)
          local summary = {}
          for _, kind in ipairs(CHEAP_PATHS) do
            local agg = stats.aggregateSpikes(results[kind])
            summary[kind] = agg
            ctx.check(string.format("cheaper path '%s' hitch within %d ms", kind, HITCH_BUDGET_MS),
              agg.worstSpikeMs ~= nil and agg.worstSpikeMs <= HITCH_BUDGET_MS,
              string.format("worst %s ms, mean %s ms over %d trials", tostring(agg.worstSpikeMs),
                tostring(agg.meanSpikeMs), agg.trials))
            ctx.check(string.format("cheaper path '%s' no worse than a cold spawn", kind),
              agg.worstSpikeMs ~= nil and cold.worstSpikeMs ~= nil and agg.worstSpikeMs <= cold.worstSpikeMs,
              string.format("worst spike: %s %s ms vs cold %s ms", kind, tostring(agg.worstSpikeMs),
                tostring(cold.worstSpikeMs)))
          end
          ctx.record("cheaperPaths", results)
          ctx.record("cheaperPathSummary", summary)
          poolApiCheck(ctx, id, nextStep)
          return
        end
        local point = S.points[(item.n - 1) % #S.points + 1]
        local rec = { trial = item.n, node = point.name }
        local function run()
          rec.activeBefore = isActive(id)
          measureAction(ctx, function()
            local tp = teleportTo(id, point)
            if item.kind == "activate" then
              tp.reveal = objCall(vehicleById(id), "setActive", 1)
            elseif item.kind == "unhide" then
              tp.reveal = objCall(vehicleById(id), "setHidden", false)
            end
            return tp
          end, function(res2)
            if not res2.ok then
              return
            end
            local agreement, pushDir = checkHeading(id, res2.dir)
            rec.headingAgreement = round(agreement, 3)
            if agreement and agreement < FLIP_THRESHOLD and not S.teleportFlipDecided then
              S.teleportFlip = not S.teleportFlip
              ctx.warn("teleport rotation came out reversed; flipping teleport rotation for later trials")
            end
            if agreement and math.abs(agreement) >= ALIGNED_THRESHOLD then
              S.teleportFlipDecided = true
            end
            rec.velocity = geSetVelocity(id, pushDir, S.roadSpeed)
            callVehicleExt(id, string.format("aiDrive(%.3f)", S.roadSpeed))
          end, function(cmp2, res2)
            rec.ok = res2.ok
            rec.method = res2.method
            rec.error = res2.error
            rec.revealOk = res2.reveal and res2.reveal.ok
            rec.revealError = res2.reveal and res2.reveal.error
            rec.callMs = res2.callMs
            rec.frames = cmp2
            rec.spikeMs = cmp2.spikeMs
            rec.spikeFrames = cmp2.spikeFrames
            rec.activeAfter = isActive(id)
            local hidden = objCall(vehicleById(id), "isHidden")
            rec.hiddenAfter = hidden.ok and hidden.value or nil
            local pos = vehiclePos(id)
            rec.teleportErrorM = (pos and res2.pos) and round(geometry.horizontalDistance(pos, res2.pos), 2) or nil
            trackSpeed(ctx, id, POOL_MOTION_S, function(m)
              rec.motion = m
              table.insert(results[item.kind], rec)
              ctx.after(SETTLE_S, nextVariant)
            end)
          end)
        end
        -- Put the car in the "parked" state for this path, wait, then measure the reveal.
        local veh = vehicleById(id)
        if item.kind == "activate" then
          rec.prepare = objCall(veh, "setActive", 0).ok
        elseif item.kind == "unhide" then
          objCall(veh, "setActive", 1)
          rec.prepare = objCall(veh, "setHidden", true).ok
        else
          objCall(veh, "setHidden", false)
          rec.prepare = objCall(veh, "setActive", 1).ok
        end
        ctx.after(SETTLE_S, run)
      end
      ctx.after(SETTLE_S, nextVariant)
    end)
  end
  if coldIds[1] then
    measuredDelete(ctx, coldIds[1], function(cmp, res)
      ctx.record("deleteVehicle", { ok = res.ok, error = res.error, callMs = res.callMs, frames = cmp })
      afterDelete()
    end)
  else
    afterDelete()
  end
end

-- Cleanup -----------------------------------------------------------------------------------------

local function cleanup(ctx)
  if not S then
    return
  end
  local probe = probeLib()
  local pid = S.playerId
  local police = resolve("gameplay_police")
  if S.savedPoliceEnabled and type(police) == "table" then
    pcall(function()
      police.enabled = S.savedPoliceEnabled.value
    end)
  end
  local data = trafficData()
  local entry = pid and data and data[pid]
  if S.savedIgnorePursuit and type(entry) == "table" then
    entry.ignorePursuit = S.savedIgnorePursuit.value
  end
  if S.savedStrictness then
    probe.callPath("gameplay_police.setPursuitVars", { strictness = S.savedStrictness.value })
  end
  if S.mayHavePursuit and pid then
    probe.callPath("gameplay_police.setPursuitMode", 0, pid)
  end
  if S.pool then
    -- VehPool:deletePool(keepVehicles) emits onVehiclePoolRemoved; the module-level
    -- deletePool(id) removes the pool from the registry. Our vehicles are deleted below.
    local fn = S.pool.deletePool
    if type(fn) == "function" then
      probe.call(fn, S.pool, true)
    end
    if S.pool.id ~= nil then
      probe.callPath("core_vehicleActivePooling.deletePool", S.pool.id)
    end
    S.pool = nil
  end
  if S.loadedPooling then
    probe.callPath("extensions.unload", "core_vehicleActivePooling")
  end
  local leftovers = 0
  for _, id in ipairs(S.spawned) do
    local veh = vehicleById(id)
    if veh then
      objCall(veh, "delete")
    end
    if vehicleById(id) then
      leftovers = leftovers + 1
    end
  end
  if S.loadedPursuit then
    probe.callPath("extensions.unload", S.loadedPursuit)
  end
  -- Put back the police vars the pursuit manager reset when it loaded. This runs after
  -- the strictness restore, so it wins; both restore the user's original values.
  if S.policeVarsBeforePursuitLoad then
    probe.callPath("gameplay_police.setPursuitVars", S.policeVarsBeforePursuitLoad)
  end

  local after = snapshotVanilla()
  ctx.record("vanillaAfter", after)
  ctx.record("maxPlayerPursuitModeDuringRun", S.maxPursuitModeSeen)
  local before = S.before or {}
  local beforeStrict = before.policeVars and before.policeVars.strictness
  local afterStrict = after.policeVars and after.policeVars.strictness
  local restored = after.trafficState == before.trafficState
    and afterStrict == beforeStrict
    and after.playerIgnorePursuit == before.playerIgnorePursuit
    and after.policeEnabled == before.policeEnabled
  ctx.check("vanilla traffic/police settings restored", restored, string.format(
    "traffic %s->%s, strictness %s->%s, player ignorePursuit %s->%s, police enabled %s->%s, pursuit mode %s->%s",
    tostring(before.trafficState), tostring(after.trafficState), tostring(beforeStrict), tostring(afterStrict),
    tostring(before.playerIgnorePursuit), tostring(after.playerIgnorePursuit),
    tostring(before.policeEnabled), tostring(after.policeEnabled),
    tostring(before.playerPursuitMode), tostring(after.playerPursuitMode)))
  ctx.check("all spawned vehicles deleted", leftovers == 0, leftovers .. " still present")
  S = nil
end

-- Entry points ------------------------------------------------------------------------------------

--- Vehicle-Lua reports arrive here (see lua/vehicle/extensions/pog/spike/spawnProbe.lua).
--   id      : vehicle id
--   tag     : report name
--   payload : flat table of scalars
function M.onVehicleReport(id, tag, payload)
  if not S or type(id) ~= "number" or type(tag) ~= "string" then
    return
  end
  S.reports[id] = S.reports[id] or {}
  S.reports[id][tag] = type(payload) == "table" and payload or { value = tostring(payload) }
end

--- Spike entry point. Params (all optional): traffic (bool, expected traffic state),
-- spawns, frames, minDist, maxDist, targetDist, roadSpeed, motionSeconds, poolTrials,
-- config ("model/config" override), skipPool (bool), loadPursuit (bool).
function M.runSpike(ctx)
  geometry = rawget(_G, "pog_spike_spawn_geometry")
  stats = rawget(_G, "pog_spike_spawn_stats")
  configs = rawget(_G, "pog_spike_spawn_configs")
  if not ctx.check("helper modules loaded", probeLib() and geometry and stats and configs and true or false,
    string.format("pog_core_probe=%s geometry=%s stats=%s configs=%s", tostring(probeLib() ~= nil),
      tostring(geometry ~= nil), tostring(stats ~= nil), tostring(configs ~= nil))) then
    ctx.finish("error")
    return
  end
  local params = ctx.params or {}
  S = { params = params, spawned = {}, reports = {}, points = {}, spawnFlip = false,
    -- Raw setPosRot rotation starts flipped: vehicles point along -y (spawn.lua notes).
    teleportFlip = true }
  for k, v in pairs(DEFAULTS) do
    if params[k] ~= nil and type(params[k]) == type(v) then
      S[k] = params[k]
    else
      S[k] = v
    end
  end
  ctx.onFinish(function()
    cleanup(ctx)
  end)

  local steps = {
    -- Snapshot first: loading the pursuit helper in the probe step resets police vars.
    { "snapshot", stepSnapshot }, { "probe", stepProbe }, { "configs", stepConfigs },
    { "vanilla", stepVanilla }, { "points", stepPoints }, { "cold", stepCold }, { "pool", stepPool },
  }
  local index = 0
  local function nextStep()
    index = index + 1
    local step = steps[index]
    if not step then
      ctx.finish("done")
      return
    end
    ctx.log("step: " .. step[1])
    step[2](ctx, nextStep)
  end
  -- The cold and pool steps need spawn points and a config; skip them gracefully otherwise.
  steps[6][2] = (function(original)
    return function(c, n)
      if #S.points == 0 or not probeLib().has("core_vehicles.spawnNewVehicle") then
        ctx.check("cold spawns measured", false, "no spawn points or no spawnNewVehicle")
        n()
        return
      end
      original(c, n)
    end
  end)(steps[6][2])
  steps[7][2] = (function(original)
    return function(c, n)
      if #S.points == 0 or not probeLib().has("core_vehicles.spawnNewVehicle") then
        ctx.check("cheaper spawn paths measured", false, "no spawn points or no spawnNewVehicle")
        n()
        return
      end
      original(c, n)
    end
  end)(steps[7][2])
  nextStep()
end

return M
