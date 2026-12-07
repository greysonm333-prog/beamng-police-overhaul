-- pog_spike_props: can GE Lua spawn, place, arm, retract and delete the
-- vanilla spike strips (BeamNG v0.37+)?
--
-- Run from the GE console:
--   pog_spike_runner.run("props")
--   pog_spike_runner.run("props", { driveOver = true })        -- also test tire damage
--   pog_spike_runner.run("props", { only = "flex", maxStrips = 2, maxCandidates = 4 })
--
-- Parameters (all optional):
--   only            : config name filter (substring, case-insensitive)
--   maxStrips       : test at most this many strip configs (default 12)
--   maxCandidates   : deploy/retract guesses tried per strip (default 4)
--   lookahead       : metres ahead of the player to place strips (default 40)
--   laneFraction    : sideways offset as a fraction of road half-width; 0.5 = middle of
--                     the right lane of a two-lane road, -0.5 = left lane (default 0.5)
--   driveOver       : true to spawn an AI car that drives over an armed strip
--   driveOverConfig : config name filter for the drive-over strip
--   carModel        : model for the drive-over car (default "pickup")
--
-- Stages: API census -> discovery (catalogue, files, input actions) ->
-- road placement -> per-strip spawn/orientation/deploy/retract/delete ->
-- optional drive-over -> cleanup. Every engine call is guarded; a missing API
-- becomes a failed check, never a Lua error. Everything spawned is deleted in
-- ctx.onFinish. API names are unverified for v0.40: see docs/spikes/props.md.

local M = {}

M.dependencies = {
  "pog_core_probe", "pog_spike_props_geometry", "pog_spike_props_candidates", "pog_spike_props_state",
}

M.spikeInfo = {
  description = "Spawn, place, deploy, retract and delete vanilla spike strips",
  timeout = 600,
}

-- Tuning --------------------------------------------------------------------
local LOOKAHEAD_M = 40            -- placement distance ahead of the player
local LANE_FRACTION = 0.5         -- right-lane centre on a two-lane road
local DEFAULT_ROAD_RADIUS_M = 4   -- road half-width when the graph gives none
local SPAWN_Z_OFFSET_M = 0.3      -- spawn slightly above the road so the prop drops onto it
local SETTLE_S = 2.5              -- wait after spawning before measuring
local PROBE_TIMEOUT_S = 4         -- wait for a vehicle-Lua reply
local ACTION_SETTLE_S = 3         -- wait after a deploy/retract action before measuring
local DELETE_CHECK_S = 0.5        -- wait before checking a deleted object is gone
local POSITION_TOLERANCE_M = 1.5  -- placement error that still counts as "on target"
local PERPENDICULAR_MIN_DEG = 75  -- strip long axis vs road tangent to count as "across"
local ELONGATION_MIN = 2          -- length/width ratio for the long-axis test to be meaningful
local DEFAULT_MAX_STRIPS = 12     -- v0.37 lists about ten strip variants
local DEFAULT_MAX_CANDIDATES = 4
local DEFAULT_TEST_CAR = "pickup"
local AI_START_BEFORE_M = 25      -- drive-over car starts this far before the strip...
local AI_START_MIN_M = 12         -- ...but never closer than this (too little run-up)
local PLAYER_CLEARANCE_M = 10     -- and never within this distance ahead of the player
local AI_SPEED_MS = 13            -- about 47 km/h
local AI_POLL_S = 0.2
local AI_RUN_TIMEOUT_S = 35
local AI_STALL_S = 8              -- no progress for this long -> try the fallback AI mode
local AI_STALL_PROGRESS_M = 1
local STRIP_CLEAR_M = 4           -- car is past the strip when this far beyond it
local DRIVE_PAST_M = 80           -- path length beyond the strip for the AI route
local TIRE_AFTER_S = 2            -- first tire reading after crossing
local LEAK_WAIT_S = 12            -- second tire reading, to see slow leaks
local MAX_LIST = 60               -- cap on lists copied into the result file
local MAX_CODE_CHARS = 240        -- cap on action code strings copied into the result
local PROBE_EXT = "pog_spike_propsProbe"

-- Census of engine names this spike may use (recorded, not assumed).
local API_PATHS = {
  "core_vehicles.spawnNewVehicle", "core_vehicles.getModelList", "core_vehicles.getModel",
  "map.getMap", "map.findClosestRoad", "FS.findFiles", "jsonReadFile", "jsonDecode",
  "getObjectByID", "getPlayerVehicle", "be.getPlayerVehicle", "be.getObjectByID", "be.enterVehicle",
  "quatFromDir", "quat", "vec3",
}

-- Engine adapter ----------------------------------------------------------
-- Every function returns value or nil, errorString and never raises.
-- Tests replace M.engine wholesale.

local function probe()
  return rawget(_G, "pog_core_probe")
end

local function pcallValue(fn, ...)
  if type(fn) ~= "function" then
    return nil, "not a function"
  end
  local ok, value = pcall(fn, ...)
  if not ok then
    return nil, tostring(value)
  end
  return value
end

local function method(object, name, ...)
  if object == nil then
    return nil, "object is nil"
  end
  local okLookup, fn = pcall(function()
    return object[name]
  end)
  if not okLookup or type(fn) ~= "function" then
    return nil, "missing method " .. tostring(name)
  end
  return pcallValue(fn, object, ...)
end

local function global(name)
  return rawget(_G, name)
end

M.engine = {
  now = function()
    return os.clock()
  end,
  describe = function(paths)
    local p = probe()
    if not p then
      return nil, "pog_core_probe missing"
    end
    return p.describeAll(paths)
  end,
  playerVehicle = function()
    local v = pcallValue(global("getPlayerVehicle"), 0)
    if v ~= nil then
      return v, "getPlayerVehicle"
    end
    local be = global("be")
    v = method(be, "getPlayerVehicle", 0)
    if v ~= nil then
      return v, "be:getPlayerVehicle"
    end
    return nil, "no player vehicle API answered"
  end,
  objectId = function(obj)
    local id = method(obj, "getID")
    if id == nil then
      id = method(obj, "getId")
    end
    if type(id) ~= "number" then
      return nil, "getID/getId failed"
    end
    return id
  end,
  getById = function(id)
    local obj = pcallValue(global("getObjectByID"), id)
    if obj == nil then
      obj = method(global("be"), "getObjectByID", id)
    end
    return obj
  end,
  position = function(obj)
    local p, err = method(obj, "getPosition")
    if p == nil then
      return nil, err
    end
    return { x = p.x, y = p.y, z = p.z }
  end,
  direction = function(obj)
    local d, err = method(obj, "getDirectionVector")
    if d == nil then
      return nil, err
    end
    return { x = d.x, y = d.y, z = d.z }
  end,
  spawn = function(model, options)
    local cv = global("core_vehicles")
    if type(cv) ~= "table" then
      return nil, "core_vehicles missing"
    end
    return pcallValue(cv.spawnNewVehicle, model, options)
  end,
  -- Ids of every vehicle in the level (to find a vehicle that spawned even though
  -- spawnNewVehicle reported failure; M0 bug: controller-less strip configs).
  vehicleIds = function()
    local ids = {}
    local all = global("getAllVehicles")
    if type(all) ~= "function" then
      return ids
    end
    local ok, list = pcall(all)
    if ok and type(list) == "table" then
      for _, veh in ipairs(list) do
        local okId, id = pcall(function() return veh:getID() end)
        if okId and id then
          ids[id] = true
        end
      end
    end
    return ids
  end,
  delete = function(obj)
    local _, err = method(obj, "delete")
    if err then
      return nil, err
    end
    return true
  end,
  queueLua = function(obj, code)
    local _, err = method(obj, "queueLuaCommand", code)
    if err then
      return nil, err
    end
    return true
  end,
  enterVehicle = function(obj)
    local _, err = method(global("be"), "enterVehicle", 0, obj)
    if err then
      return nil, err
    end
    return true
  end,
  closestRoad = function(pos)
    local m = global("map")
    if type(m) ~= "table" or type(m.findClosestRoad) ~= "function" then
      return nil, "map.findClosestRoad missing"
    end
    -- M0 bug fix: findClosestRoad needs an engine vec3, not a plain table.
    local v3 = global("vec3")
    local arg = pos
    if type(v3) == "function" and type(pos) == "table" then
      local okVec, made = pcall(v3, pos.x, pos.y, pos.z or 0)
      if okVec and made ~= nil then
        arg = made
      end
    end
    local ok, a, b, dist = pcall(m.findClosestRoad, arg)
    if not ok then
      return nil, tostring(a)
    end
    if a == nil or b == nil then
      return nil, "no road returned"
    end
    return { a = a, b = b, distance = dist }
  end,
  mapNodes = function()
    local m = global("map")
    if type(m) ~= "table" then
      return nil, "map missing"
    end
    local data, err = pcallValue(m.getMap)
    if type(data) ~= "table" or type(data.nodes) ~= "table" then
      return nil, err or "map.getMap().nodes missing"
    end
    return data.nodes
  end,
  findFiles = function(path, pattern, depth, a, b)
    local fs = global("FS")
    local list, err = method(fs, "findFiles", path, pattern, depth, a, b)
    if list == nil then
      return nil, err
    end
    local out = {}
    if type(list) == "table" then
      for _, p in ipairs(list) do
        out[#out + 1] = tostring(p)
      end
    else
      return nil, "findFiles returned " .. type(list)
    end
    return out
  end,
  readJson = function(path)
    return pcallValue(global("jsonReadFile"), path)
  end,
  decodeJson = function(text)
    return pcallValue(global("jsonDecode"), text)
  end,
  modelList = function()
    local cv = global("core_vehicles")
    if type(cv) ~= "table" then
      return nil, "core_vehicles missing"
    end
    return pcallValue(cv.getModelList)
  end,
  modelInfo = function(model)
    local cv = global("core_vehicles")
    if type(cv) ~= "table" then
      return nil, "core_vehicles missing"
    end
    return pcallValue(cv.getModel, model)
  end,
  -- Spawn rotation facing `dir`. Prefers the engine's quatFromDir.
  rotation = function(dir, fallbackQuat)
    local v3, qfd, q = global("vec3"), global("quatFromDir"), global("quat")
    if type(v3) == "function" and type(qfd) == "function" then
      local r = pcallValue(function()
        return qfd(v3(dir.x, dir.y, 0), v3(0, 0, 1))
      end)
      if r ~= nil then
        return r, "quatFromDir"
      end
    end
    if type(q) == "function" then
      local r = pcallValue(q, fallbackQuat.x, fallbackQuat.y, fallbackQuat.z, fallbackQuat.w)
      if r ~= nil then
        return r, "quat(yaw fallback)"
      end
    end
    return nil, "no quaternion constructor"
  end,
  vec3 = function(p)
    local v3 = global("vec3")
    if type(v3) ~= "function" then
      return nil, "vec3 missing"
    end
    return pcallValue(v3, p.x, p.y, p.z)
  end,
}

-- Helpers -----------------------------------------------------------------

-- Injected by tests; in game these are the dependency extensions.
M.helpers = nil

local function loadHelpers()
  if M.helpers then
    return M.helpers
  end
  local function get(name)
    local h = rawget(_G, name)
    if h == nil then
      local ext = rawget(_G, "extensions")
      if type(ext) == "table" and type(ext.load) == "function" then
        pcall(ext.load, name)
        h = rawget(_G, name)
      end
    end
    return h
  end
  local h = {
    geometry = get("pog_spike_props_geometry"),
    candidates = get("pog_spike_props_candidates"),
    state = get("pog_spike_props_state"),
  }
  if not (h.geometry and h.candidates and h.state) then
    return nil
  end
  return h
end

local function round(x, digits)
  if type(x) ~= "number" then
    return x
  end
  local m = 10 ^ (digits or 3)
  return math.floor(x * m + 0.5) / m
end

local function head(list, n)
  local out = {}
  for i = 1, math.min(#list, n or MAX_LIST) do
    out[i] = list[i]
  end
  return out
end

local function sortedKeys(t)
  local keys = {}
  for k in pairs(t or {}) do
    keys[#keys + 1] = k
  end
  table.sort(keys, function(a, b)
    return tostring(a) < tostring(b)
  end)
  return keys
end

local function vecRecord(v)
  if not v then
    return nil
  end
  return { x = round(v.x, 3), y = round(v.y, 3), z = round(v.z or 0, 3) }
end

-- Run state -----------------------------------------------------------------
-- `run` is the active run, or nil. onProbeReport uses it to route replies.
local run = nil

-- Called from vehicle Lua (via obj:queueGameEngineLua) with a JSON report.
-- Public because the vehicle VM calls it by name; ignores replies outside a run.
function M.onProbeReport(vehicleId, tag, jsonText)
  local r = run
  if not r or type(tag) ~= "string" then
    return
  end
  local waiter = r.pending[tag]
  if not waiter then
    return
  end
  r.pending[tag] = nil
  local data, err = M.engine.decodeJson(jsonText)
  -- Defer into the session so any error is caught and reported by it.
  r.ctx.after(0, function()
    waiter(data, data == nil and ("bad JSON: " .. tostring(err)) or nil, vehicleId)
  end)
end

local function newTag(r)
  r.tagCounter = r.tagCounter + 1
  return "t" .. r.tagCounter
end

-- Ask the vehicle probe to run `methodName(gid, tag, <argsLua>)` and call
-- cb(data, err) with its reply, or cb(nil, "timeout").
local function request(r, entry, methodName, argsLua, cb)
  local tag = newTag(r)
  r.pending[tag] = cb
  local code = string.format("if %s then %s.%s(%d,%q%s) end",
    PROBE_EXT, PROBE_EXT, methodName, entry.id, tag, argsLua and ("," .. argsLua) or "")
  local ok, err = M.engine.queueLua(entry.obj, code)
  if not ok then
    r.pending[tag] = nil
    r.ctx.after(0, function()
      cb(nil, "queueLuaCommand failed: " .. tostring(err))
    end)
    return
  end
  r.ctx.after(PROBE_TIMEOUT_S, function()
    if r.pending[tag] then
      r.pending[tag] = nil
      cb(nil, "timeout")
    end
  end)
end

local function snapshotArgs(opts)
  return string.format("{controllers=%s,shape=%s,tires=%s,electrics=%s}",
    tostring(opts.controllers == true), tostring(opts.shape == true),
    tostring(opts.tires == true), tostring(opts.electrics ~= false))
end

-- Run steps in order; each step is fn(nextStep).
local function sequence(steps, onDone)
  local i = 0
  local function nextStep()
    i = i + 1
    local s = steps[i]
    if s then
      s(nextStep)
    elseif onDone then
      onDone()
    end
  end
  nextStep()
end

-- Run fn(item, nextItem) for each item in order, then onDone().
local function forEach(items, fn, onDone)
  local i = 0
  local function nextItem()
    i = i + 1
    if items[i] ~= nil then
      fn(items[i], nextItem, i)
    else
      onDone()
    end
  end
  nextItem()
end

-- Spawning and deleting -----------------------------------------------------

-- Spawn a vehicle/prop. Returns entry { obj, id, spawnMs } or nil, err.
local function spawnTracked(r, model, configPath, pos, dir, label)
  local H = r.H
  local heading = H.geometry.headingDeg(dir)
  local rot, rotHow = M.engine.rotation(dir, H.geometry.yawQuatForHeading(heading, "-y"))
  local pos3 = M.engine.vec3(pos)
  if pos3 == nil then
    return nil, "vec3 unavailable"
  end
  local options = { pos = pos3, rot = rot, autoEnterVehicle = false }
  if configPath then
    options.config = configPath
  end
  local before = M.engine.vehicleIds and M.engine.vehicleIds() or {}
  local t0 = M.engine.now()
  local obj, err = M.engine.spawn(model, options)
  local spawnMs = (M.engine.now() - t0) * 1000
  if obj == nil and M.engine.vehicleIds then
    -- M0 bug fix: the call can report failure while the vehicle did spawn. Adopt any new
    -- vehicle so it is measured and, above all, cleaned up.
    for newId in pairs(M.engine.vehicleIds()) do
      if not before[newId] then
        obj = M.engine.getById(newId)
        if obj ~= nil then
          err = nil
          break
        end
      end
    end
  end
  if obj == nil then
    return nil, "spawnNewVehicle failed: " .. tostring(err)
  end
  local id = M.engine.objectId(obj)
  if id == nil then
    -- Still try to clean it up.
    M.engine.delete(obj)
    return nil, "spawned object has no id"
  end
  local entry = { obj = obj, id = id, spawnMs = spawnMs, rotation = rotHow, label = label }
  r.spawned[id] = entry
  -- Did spawning steal the player's seat?
  local player = M.engine.playerVehicle()
  local playerId = player and M.engine.objectId(player)
  if r.playerId and playerId and playerId ~= r.playerId then
    r.playerSwitched = true
  end
  return entry
end

local function deleteTracked(r, entry, cb)
  local ok, err = M.engine.delete(entry.obj)
  r.spawned[entry.id] = nil
  r.ctx.after(DELETE_CHECK_S, function()
    local still = M.engine.getById(entry.id)
    cb(ok and still == nil, ok and (still ~= nil and "object still exists" or nil) or err)
  end)
end

-- Load the vehicle probe into a spawned object and wait for a ping reply.
local function attachProbe(r, entry, cb)
  local ok, err = M.engine.queueLua(entry.obj, string.format("extensions.load(%q)", PROBE_EXT))
  if not ok then
    cb(false, "queueLuaCommand failed: " .. tostring(err))
    return
  end
  local t0 = r.ctx.elapsed()
  request(r, entry, "ping", nil, function(data, perr)
    entry.probeLatencyS = round(r.ctx.elapsed() - t0, 3)
    cb(data ~= nil, perr)
  end)
end

-- Stages -------------------------------------------------------------------

local function stageCensus(r, nextStep)
  local census, err = M.engine.describe(API_PATHS)
  if census then
    local present = {}
    for _, d in ipairs(census) do
      present[d.path] = d.kind
    end
    r.ctx.record("apiCensus", present)
  else
    r.ctx.warn("API census failed: " .. tostring(err))
  end
  local player, how = M.engine.playerVehicle()
  r.player = player
  r.playerId = player and M.engine.objectId(player)
  r.ctx.check("player vehicle found", player ~= nil, player and how or tostring(how))
  nextStep()
end

-- Find spike-strip models, configs and input actions.
local function stageDiscovery(r, nextStep)
  local ctx, S = r.ctx, r.H.state
  local discovery = { timingsMs = {} }
  local function timed(label, fn)
    local t0 = M.engine.now()
    local a, b = fn()
    discovery.timingsMs[label] = round((M.engine.now() - t0) * 1000, 2)
    return a, b
  end

  -- 1. Vehicle catalogue.
  local raw, err = timed("getModelList", M.engine.modelList)
  local models = S.normalizeModelList(raw)
  ctx.check("vehicle catalogue readable", #models > 0,
    #models > 0 and (#models .. " models") or ("core_vehicles.getModelList: " .. tostring(err)))
  local found, foundSet = {}, {}
  for _, m in ipairs(S.spikeModels(models)) do
    found[#found + 1] = m.name
    foundSet[m.name] = true
    discovery.catalogueInfo = discovery.catalogueInfo or {}
    local info = m.info or {}
    discovery.catalogueInfo[m.name] = { Name = info.Name, Type = info.Type, Brand = info.Brand }
  end
  discovery.catalogueMatches = head(found)

  -- 2. File system: folders under /vehicles/ whose name matches, and spike-related Lua.
  -- FS:findFiles(path, pattern, depth, ...) argument meaning is unverified; we try
  -- two argument sets and record what each returns.
  discovery.fsAttempts = {}
  for _, attempt in ipairs({
    { "/vehicles/", "*spike*", 1, true, true },
    { "/vehicles/", "*spike*", 0, true, true },
  }) do
    local list, ferr = timed("findFiles(vehicles," .. attempt[3] .. ")", function()
      return M.engine.findFiles(attempt[1], attempt[2], attempt[3], attempt[4], attempt[5])
    end)
    discovery.fsAttempts[#discovery.fsAttempts + 1] = {
      args = attempt, count = list and #list or nil, error = list == nil and tostring(ferr) or nil,
      sample = list and head(list, 20) or nil,
    }
    for _, path in ipairs(list or {}) do
      local m = S.modelFromPath(path)
      if m and S.isSpikeName(m) and not foundSet[m] then
        foundSet[m] = true
        found[#found + 1] = m
      end
    end
  end
  local luaList, lerr = timed("findFiles(lua)", function()
    return M.engine.findFiles("/lua/", "*spike*", -1, true, false)
  end)
  discovery.spikeLuaFiles = luaList and head(luaList) or ("error: " .. tostring(lerr))
  table.sort(found)
  discovery.models = found
  ctx.check("spike strip models found", #found > 0,
    #found > 0 and table.concat(found, ", ") or "no model name or folder matches 'spike'/'stinger'")

  -- 3. Configs and input actions per model.
  local strips, inputActions = {}, {}
  discovery.perModel = {}
  for _, model in ipairs(found) do
    local folder = "/vehicles/" .. model .. "/"
    local pcFiles = M.engine.findFiles(folder, "*.pc", -1, true, false) or {}
    local jsonFiles = M.engine.findFiles(folder, "*.json", -1, true, false) or {}
    local infoModel = M.engine.modelInfo(model)
    local configs = S.mergeConfigs(S.configsFromPaths(pcFiles, model), S.configsFromModelInfo(infoModel, model))
    local actions, actionFiles = {}, {}
    for _, path in ipairs(jsonFiles) do
      if path:lower():find("input", 1, true) then
        local data = M.engine.readJson(path)
        if type(data) == "table" then
          actionFiles[#actionFiles + 1] = path
          for name, def in pairs(data) do
            if type(name) == "string" and type(def) == "table" then
              actions[name] = def
            end
          end
        end
      end
    end
    inputActions[model] = actions
    local actionRecord = {}
    for _, name in ipairs(sortedKeys(actions)) do
      local def = actions[name]
      local code = def.onDown or def.onChange or def.onUp
      actionRecord[name] = {
        title = def.title,
        code = type(code) == "string" and code:sub(1, MAX_CODE_CHARS) or nil,
      }
    end
    local configNames = {}
    for _, c in ipairs(configs) do
      configNames[#configNames + 1] = c.name
      strips[#strips + 1] = { model = model, config = c.name, path = c.path }
    end
    if #configs == 0 then
      -- No configs found: test the model's default configuration.
      strips[#strips + 1] = { model = model, config = "(default)", path = nil }
    end
    discovery.perModel[model] = {
      pcFiles = head(pcFiles), jsonFiles = head(jsonFiles), configs = configNames,
      inputActionFiles = actionFiles, inputActions = actionRecord,
      getModelReturned = type(infoModel),
    }
  end
  ctx.record("discovery", discovery)

  if type(ctx.params.only) == "string" and ctx.params.only ~= "" then
    local filtered = {}
    for _, s in ipairs(strips) do
      if (s.config:lower()):find(ctx.params.only:lower(), 1, true) then
        filtered[#filtered + 1] = s
      end
    end
    strips = filtered
  end
  local maxStrips = tonumber(ctx.params.maxStrips) or DEFAULT_MAX_STRIPS
  r.strips = head(strips, maxStrips)
  r.inputActions = inputActions
  ctx.record("stripsToTest", (function()
    local names = {}
    for i, s in ipairs(r.strips) do
      names[i] = s.model .. "/" .. s.config
    end
    return names
  end)())
  nextStep()
end

-- Map node accessor for geometry.walkRoad.
local function nodeAccessor(nodes)
  return function(name)
    local n = nodes[name]
    if type(n) ~= "table" or n.pos == nil then
      return nil
    end
    local links = {}
    if type(n.links) == "table" then
      for k in pairs(n.links) do
        links[#links + 1] = k
      end
      table.sort(links, function(a, b)
        return tostring(a) < tostring(b)
      end)
    end
    return { pos = n.pos, radius = n.radius, links = links }
  end
end

-- Choose the strip point on the road ahead of the player.
local function stagePlacement(r, nextStep)
  local ctx, G = r.ctx, r.H.geometry
  local lookahead = tonumber(ctx.params.lookahead) or LOOKAHEAD_M
  local laneFraction = tonumber(ctx.params.laneFraction) or LANE_FRACTION
  local placement = { lookahead = lookahead, laneFraction = laneFraction }
  local ppos = r.player and M.engine.position(r.player)
  local pdir = r.player and M.engine.direction(r.player)
  local forward = pdir and G.normalize2(pdir)
  if not ppos or not forward then
    ctx.check("placement point found", false, "player position/direction unavailable")
    r.placement = nil
    nextStep()
    return
  end
  placement.playerPos = vecRecord(ppos)

  local t0 = M.engine.now()
  local road, rerr = M.engine.closestRoad(ppos)
  local nodes, nerr = M.engine.mapNodes()
  local walk, werr
  if road and nodes then
    r.getNode = nodeAccessor(nodes)
    r.road = road
    walk, werr = G.walkRoad(r.getNode, road.a, road.b, ppos, forward, lookahead)
  end
  placement.roadQueryMs = round((M.engine.now() - t0) * 1000, 2)

  if walk and walk.complete then
    placement.source = "roadGraph"
    placement.roadPos = walk.pos
    placement.tangent = walk.tangent
    placement.radius = walk.radius or DEFAULT_ROAD_RADIUS_M
    placement.radiusFromGraph = walk.radius ~= nil
    placement.path = head(walk.path, 20)
    placement.closestRoad = { a = tostring(road.a), b = tostring(road.b), distance = round(road.distance, 2) }
  else
    placement.source = "playerForward"
    placement.fallbackReason = tostring(rerr or nerr or werr or (walk and "road ended before lookahead"))
    placement.roadPos = G.add(G.copy(ppos), G.scale(forward, lookahead))
    placement.tangent = forward
    placement.radius = DEFAULT_ROAD_RADIUS_M
  end
  placement.stripPos = G.lanePoint(placement.roadPos, placement.tangent, placement.radius, laneFraction)
  ctx.check("road point found on road graph", placement.source == "roadGraph",
    placement.source == "roadGraph" and string.format("%.1f m ahead, half-width %.1f m", lookahead, placement.radius)
      or placement.fallbackReason)
  r.placement = placement
  ctx.record("placement", {
    source = placement.source, fallbackReason = placement.fallbackReason, playerPos = placement.playerPos,
    roadPos = vecRecord(placement.roadPos), stripPos = vecRecord(placement.stripPos),
    tangent = vecRecord(placement.tangent), headingDeg = round(G.headingDeg(placement.tangent), 1),
    radius = round(placement.radius, 2), radiusFromGraph = placement.radiusFromGraph,
    roadQueryMs = placement.roadQueryMs, path = placement.path, closestRoad = placement.closestRoad,
  })
  nextStep()
end

-- Measure where a strip ended up and how it is oriented.
local function measurePlacement(r, entry, target, desiredDir, shape)
  local G = r.H.geometry
  local m = {}
  local pos = M.engine.position(entry.obj)
  if pos then
    local e = G.positionError(target, pos, r.placement.tangent)
    m.position = vecRecord(pos)
    m.errorHorizontal = round(e.horizontal, 3)
    m.errorVertical = round(e.vertical, 3)
    m.errorAlong = round(e.along, 3)
    m.errorAcross = round(e.across, 3)
  end
  local dir = M.engine.direction(entry.obj)
  if dir and G.normalize2(dir) then
    m.headingDeg = round(G.headingDeg(dir), 1)
    m.headingErrorDeg = round(G.signedAngleDeg(desiredDir, dir), 1)
  end
  local axis = shape and shape.points and G.principalAxis2(shape.points)
  if axis then
    m.longAxisLength = round(axis.length, 3)
    m.width = round(axis.width, 3)
    m.elongated = axis.width < 1e-6 or axis.length / axis.width >= ELONGATION_MIN
    m.longAxisVsRoadDeg = round(G.axisAngleDeg(axis.axis, r.placement.tangent), 1)
  end
  return m
end

-- Spawn a strip at the placement point with a yaw offset, attach the probe,
-- take an info snapshot, and measure placement. cb(entry|nil, info, measure, err).
local function spawnStrip(r, strip, yawOffset, cb)
  local G = r.H.geometry
  local p = r.placement
  local target = G.add(p.stripPos, G.vec(0, 0, SPAWN_Z_OFFSET_M))
  local desiredDir = G.rotate2(p.tangent, yawOffset)
  local entry, err = spawnTracked(r, strip.model, strip.path, target, desiredDir, strip.config)
  if not entry then
    cb(nil, nil, nil, err)
    return
  end
  r.ctx.after(SETTLE_S, function()
    attachProbe(r, entry, function(ok, perr)
      if not ok then
        cb(entry, nil, measurePlacement(r, entry, p.stripPos, desiredDir, nil), "vehicle probe: " .. tostring(perr))
        return
      end
      request(r, entry, "snapshot", snapshotArgs({ controllers = true, shape = true }), function(info, serr)
        local measure = measurePlacement(r, entry, p.stripPos, desiredDir, info and info.shape)
        cb(entry, info, measure, serr)
      end)
    end)
  end)
end

local function applySpec(r, entry, spec, cb)
  local C = r.H.candidates
  local lua, err = C.specToLua(spec)
  if not lua then
    cb(nil, "invalid spec: " .. tostring(err))
    return
  end
  request(r, entry, "apply", lua, cb)
end

-- Apply one action, wait, snapshot, and classify the change against `before`.
-- cb(result, afterSnapshot)
local function tryAction(r, entry, spec, before, noise, cb)
  local S, C = r.H.state, r.H.candidates
  if not spec then
    cb({ skipped = true }, before)
    return
  end
  local res = { spec = C.specKey(spec) }
  applySpec(r, entry, spec, function(reply, err)
    res.applied = reply and reply.ok or false
    res.applyError = reply and reply.error or err
    res.via = reply and reply.how
    r.ctx.after(ACTION_SETTLE_S, function()
      request(r, entry, "snapshot", snapshotArgs({ shape = true }), function(after, serr)
        if not after then
          res.snapshotError = serr
          cb(res, before)
          return
        end
        local diff = S.subtractNoise(S.diffValues(before.electrics, after.electrics), noise)
        local delta = S.extentChange(before.shape and before.shape.extents, after.shape and after.shape.extents)
        local effect = S.classifyEffect(diff, delta)
        res.changed = effect.changed
        res.geometryChanged = effect.geometryChanged
        res.extentChangeM = round(delta, 3)
        res.electricsChanged = head(effect.keys, 20)
        res.sizeAfter = S.extentSize(after.shape and after.shape.extents)
        cb(res, after)
      end)
    end)
  end)
end

-- Test one strip config end to end.
local function testStrip(r, strip, nextStrip)
  local ctx, S, C = r.ctx, r.H.state, r.H.candidates
  local label = strip.model .. "/" .. strip.config
  local rec = { model = strip.model, config = strip.config, configPath = strip.path }
  r.stripResults[#r.stripResults + 1] = rec

  local function finishStrip(entry)
    if not entry then
      nextStrip()
      return
    end
    deleteTracked(r, entry, function(ok, derr)
      rec.deleted = ok
      ctx.check(label .. ": deleted", ok, derr)
      nextStrip()
    end)
  end

  local function runCandidates(entry, info)
    local electricsKeys = sortedKeys(info.electrics)
    local plan, skipped = C.buildPlan(r.inputActions[strip.model], info.controllers, electricsKeys,
      tonumber(ctx.params.maxCandidates) or DEFAULT_MAX_CANDIDATES)
    rec.candidatesSkipped = skipped
    rec.attempts = {}
    -- Noise baseline: what changes with no action at all.
    ctx.after(ACTION_SETTLE_S, function()
      request(r, entry, "snapshot", snapshotArgs({ shape = true }), function(baseline)
        local current = baseline or info
        local noise = S.diffValues(info.electrics, current.electrics)
        rec.noiseKeys = {}
        for _, d in ipairs(noise) do
          rec.noiseKeys[#rec.noiseKeys + 1] = d.key
        end
        rec.noiseKeys = head(rec.noiseKeys, 20)
        rec.idleExtentChangeM = round(S.extentChange(info.shape and info.shape.extents,
          current.shape and current.shape.extents), 3)
        forEach(plan, function(candidate, nextCandidate)
          local attempt = { label = candidate.label, source = candidate.source }
          rec.attempts[#rec.attempts + 1] = attempt
          local start = current
          tryAction(r, entry, candidate.deploy, current, noise, function(dres, afterDeploy)
            attempt.deploy = dres
            tryAction(r, entry, candidate.retract, afterDeploy, noise, function(rres, afterRetract)
              attempt.retract = rres
              local back = S.extentChange(start.shape and start.shape.extents,
                afterRetract.shape and afterRetract.shape.extents)
              attempt.extentVsStartAfterRetractM = round(back, 3)
              current = afterRetract
              if dres.changed and not r.workingDeploy[strip.model .. "/" .. strip.config] then
                r.workingDeploy[strip.model .. "/" .. strip.config] = candidate.deploy
              end
              nextCandidate()
            end)
          end)
        end, function()
          local deployOk, retractOk = false, false
          for _, a in ipairs(rec.attempts) do
            deployOk = deployOk or (a.deploy and a.deploy.changed) or false
            retractOk = retractOk or (a.retract and a.retract.changed) or false
          end
          rec.deployChangesState, rec.retractChangesState = deployOk, retractOk
          ctx.check(label .. ": a deploy action changes state", deployOk,
            #plan == 0 and "no deploy/retract candidates discovered" or (#plan .. " candidates tried"))
          ctx.check(label .. ": a retract action changes state", retractOk, nil)
          finishStrip(entry)
        end)
      end)
    end)
  end

  local function afterSpawn(yawOffset, entry, info, measure, err)
    rec.orientation = rec.orientation or {}
    rec.orientation[#rec.orientation + 1] = { yawOffsetDeg = yawOffset, measure = measure, error = err }
    if not entry then
      rec.spawned = false
      rec.spawnError = err
      ctx.check(label .. ": spawned", false, err)
      nextStrip()
      return
    end
    rec.spawned = true
    rec.spawnMs = round(entry.spawnMs, 1)
    rec.rotationVia = entry.rotation
    rec.probeLatencyS = entry.probeLatencyS
    if yawOffset == 0 then
      ctx.check(label .. ": spawned", true, string.format("%.0f ms", entry.spawnMs))
    end
    if not info then
      rec.probeError = err
      ctx.check(label .. ": vehicle probe answered", false, err)
      finishStrip(entry)
      return
    end
    rec.nodeCount = info.shape and info.shape.nodeCount
    rec.probeErrors = info.errors
    rec.controllers = info.controllers
    rec.electricsKeys = head(sortedKeys(info.electrics))

    -- Orientation: if the strip is clearly long but lies along the road, try once rotated 90 degrees.
    if yawOffset == 0 and measure and measure.elongated and measure.longAxisVsRoadDeg
      and measure.longAxisVsRoadDeg < PERPENDICULAR_MIN_DEG then
      deleteTracked(r, entry, function()
        spawnStrip(r, strip, 90, function(e2, i2, m2, err2)
          afterSpawn(90, e2, i2, m2, err2)
        end)
      end)
      return
    end
    rec.yawOffsetDeg = yawOffset
    r.stripYaw[strip.model .. "/" .. strip.config] = yawOffset
    if measure and measure.errorHorizontal then
      ctx.check(label .. ": placed on target", measure.errorHorizontal <= POSITION_TOLERANCE_M,
        string.format("%.2f m off (along %.2f, across %.2f)", measure.errorHorizontal,
          measure.errorAlong or 0, measure.errorAcross or 0))
    else
      ctx.check(label .. ": placed on target", false, "position unavailable")
    end
    if measure and measure.longAxisVsRoadDeg then
      local across = measure.longAxisVsRoadDeg >= PERPENDICULAR_MIN_DEG
      ctx.check(label .. ": lies across the lane", across or not measure.elongated,
        string.format("long axis %.0f deg to road (yaw offset %d)%s", measure.longAxisVsRoadDeg, yawOffset,
          measure.elongated and "" or ", shape not elongated so test is inconclusive"))
    end
    runCandidates(entry, info)
  end

  spawnStrip(r, strip, 0, function(entry, info, measure, err)
    afterSpawn(0, entry, info, measure, err)
  end)
end

local function stageStrips(r, nextStep)
  if not r.placement or #r.strips == 0 then
    r.ctx.warn("skipping strip tests: " .. (not r.placement and "no placement" or "no strips"))
    nextStep()
    return
  end
  forEach(r.strips, function(strip, nextStrip)
    testStrip(r, strip, nextStrip)
  end, function()
    r.ctx.record("strips", r.stripResults)
    nextStep()
  end)
end

-- Drive-over --------------------------------------------------------------

local function pickDriveOverStrip(r)
  local filter = r.ctx.params.driveOverConfig
  local fallback
  for _, s in ipairs(r.strips) do
    local key = s.model .. "/" .. s.config
    if type(filter) == "string" and filter ~= "" then
      if s.config:lower():find(filter:lower(), 1, true) then
        return s
      end
    elseif r.workingDeploy[key] then
      return s
    end
    fallback = fallback or s
  end
  return fallback
end

-- Route node names beyond the strip, for ai.driveUsingPath.
local function routeBeyondStrip(r)
  local G, p = r.H.geometry, r.placement
  if p.source ~= "roadGraph" or not r.getNode then
    return {}
  end
  local walk = G.walkRoad(r.getNode, r.road.a, r.road.b, p.playerPos, p.tangent, p.lookahead + DRIVE_PAST_M)
  local names = {}
  for _, name in ipairs(walk and walk.path or {}) do
    local node = r.getNode(name)
    if node and G.alongDistance(node.pos, p.stripPos, p.tangent) > STRIP_CLEAR_M and type(name) == "string" then
      names[#names + 1] = name
    end
  end
  return names
end

local function aiPathCommand(names, gid, tag)
  local quoted = {}
  for i, n in ipairs(names) do
    quoted[i] = string.format("%q", n)
  end
  -- Argument names follow the driveUsingPath docstring quoted on the BeamNG forum
  -- (medium confidence for v0.40, see docs). driveUsingPath sets the speed from
  -- routeSpeed/routeSpeedMode itself, so a separate ai.setSpeed would be overridden.
  return string.format(
    "local ok, e = pcall(function() ai.driveUsingPath({wpTargetList={%s}, driveInLane='on', avoidCars='off', "
      .. "routeSpeed=%.17g, routeSpeedMode='set', aggression=0.3}) end) "
      .. "if %s then %s.report(%d,%q,{ok=ok,error=e and tostring(e) or nil}) end",
    table.concat(quoted, ","), AI_SPEED_MS, PROBE_EXT, PROBE_EXT, gid, tag)
end

local function aiTrafficCommand(gid, tag)
  return string.format(
    "local ok, e = pcall(function() ai.setMode('traffic') ai.setSpeedMode('set') ai.setSpeed(%.17g) "
      .. "if ai.setAvoidCars then ai.setAvoidCars('off') end end) "
      .. "if %s then %s.report(%d,%q,{ok=ok,error=e and tostring(e) or nil}) end",
    AI_SPEED_MS, PROBE_EXT, PROBE_EXT, gid, tag)
end

-- Send a raw AI command (built only from numbers, %q strings and fixed text) and await its report.
local function aiCommand(r, entry, build, cb)
  local tag = newTag(r)
  r.pending[tag] = cb
  local ok, err = M.engine.queueLua(entry.obj, build(entry.id, tag))
  if not ok then
    r.pending[tag] = nil
    cb(nil, err)
    return
  end
  r.ctx.after(PROBE_TIMEOUT_S, function()
    if r.pending[tag] then
      r.pending[tag] = nil
      cb(nil, "timeout")
    end
  end)
end

local function stageDriveOver(r, nextStep)
  local ctx, G, S = r.ctx, r.H.geometry, r.H.state
  if not ctx.params.driveOver then
    nextStep()
    return
  end
  local out = {}
  ctx.record("driveOver", out)
  local strip = r.placement and pickDriveOverStrip(r)
  if not strip then
    ctx.check("drive-over: setup", false, "no strip or placement available")
    nextStep()
    return
  end
  local key = strip.model .. "/" .. strip.config
  out.strip = key
  local yaw = r.stripYaw[key] or 0
  local deploySpec = r.workingDeploy[key]
  out.deploySpec = deploySpec and r.H.candidates.specKey(deploySpec) or "none (strip used as spawned)"
  local p = r.placement

  spawnStrip(r, strip, yaw, function(stripEntry, _, _, serr)
    if not stripEntry then
      ctx.check("drive-over: strip spawned", false, serr)
      nextStep()
      return
    end
    local function afterDeploy()
      -- The strip sits about `lookahead` metres ahead of the player; keep the car's
      -- start point clear of the player's own car.
      local stripAhead = G.alongDistance(p.stripPos, p.playerPos, p.tangent) or p.lookahead
      local startBefore = math.min(AI_START_BEFORE_M, stripAhead - PLAYER_CLEARANCE_M)
      out.carStartBeforeStripM = round(startBefore, 1)
      if startBefore < AI_START_MIN_M then
        ctx.check("drive-over: room for a run-up", false, string.format(
          "only %.1f m between player and strip; use a lookahead of at least %d", stripAhead,
          AI_START_MIN_M + PLAYER_CLEARANCE_M))
        nextStep()
        return
      end
      local carStart = G.add(p.stripPos, G.scale(p.tangent, -startBefore))
      carStart = G.add(carStart, G.vec(0, 0, SPAWN_Z_OFFSET_M))
      local model = type(ctx.params.carModel) == "string" and ctx.params.carModel or DEFAULT_TEST_CAR
      local car, cerr = spawnTracked(r, model, nil, carStart, p.tangent, "testCar")
      out.carModel = model
      if not car then
        ctx.check("drive-over: car spawned", false, cerr)
        nextStep()
        return
      end
      out.carSpawnMs = round(car.spawnMs, 1)
      local carDir = M.engine.direction(car.obj)
      if carDir and G.normalize2(carDir) then
        -- A large error means the spawn rotation convention is reversed for vehicles.
        out.carHeadingErrorDeg = round(G.signedAngleDeg(p.tangent, carDir), 1)
      end
      ctx.after(SETTLE_S, function()
        attachProbe(r, car, function(ok, perr)
          if not ok then
            ctx.check("drive-over: car probe answered", false, perr)
            nextStep()
            return
          end
          request(r, car, "snapshot", snapshotArgs({ tires = true, electrics = false }), function(before, berr)
            out.tiresBefore = before and before.tires
            out.tireSummaryBefore = before and before.tires and S.tireSummary(before.tires.wheels)
            ctx.check("drive-over: tire state readable", before ~= nil and before.tires ~= nil,
              before and before.tires and before.tires.source or tostring(berr or (before and before.errors[1])))
            local names = routeBeyondStrip(r)
            out.routeNodes = head(names, 10)
            local mode = #names >= 1 and "driveUsingPath" or "traffic"
            local build = mode == "driveUsingPath" and function(gid, tag)
              return aiPathCommand(names, gid, tag)
            end or aiTrafficCommand
            aiCommand(r, car, build, function(reply, aerr)
              out.aiMode = mode
              out.aiCommandOk = reply and reply.ok
              out.aiCommandError = reply and reply.error or aerr
              local startAlong = nil
              local lastProgressAlong, lastProgressT = nil, ctx.elapsed()
              local fallbackTried = mode == "traffic"
              local minAbsAlong = math.huge
              local t0 = ctx.elapsed()
              local function afterCrossing(crossed)
                out.crossed = crossed
                out.minDistanceToStripM = round(minAbsAlong, 2)
                ctx.check("drive-over: car crossed the strip", crossed,
                  crossed and string.format("in %.1f s via %s", ctx.elapsed() - t0, out.aiMode)
                    or "car did not get past the strip")
                -- Stop the car; mode name is unverified, errors are ignored.
                M.engine.queueLua(car.obj, "pcall(function() ai.setMode('stop') end)")
                ctx.after(TIRE_AFTER_S, function()
                  request(r, car, "snapshot", snapshotArgs({ tires = true, electrics = false }), function(after)
                    out.tiresAfter = after and after.tires
                    out.tireSummaryAfter = after and after.tires and S.tireSummary(after.tires.wheels)
                    ctx.after(LEAK_WAIT_S, function()
                      request(r, car, "snapshot", snapshotArgs({ tires = true, electrics = false }), function(later)
                        out.tireSummaryLater = later and later.tires and S.tireSummary(later.tires.wheels)
                        local b = before and before.tires and before.tires.wheels
                        local l = later and later.tires and later.tires.wheels
                        out.tireChanges = S.compareTires(b, l)
                        ctx.check("drive-over: tire state changed", #out.tireChanges > 0,
                          #out.tireChanges .. " wheels changed (before vs +" .. (TIRE_AFTER_S + LEAK_WAIT_S) .. " s)")
                        nextStep()
                      end)
                    end)
                  end)
                end)
              end
              ctx.every(AI_POLL_S, function()
                local pos = M.engine.position(car.obj)
                local along = pos and G.alongDistance(pos, p.stripPos, p.tangent)
                if along == nil then
                  afterCrossing(false)
                  return false
                end
                if startAlong == nil then
                  startAlong = along
                  out.startDistanceToStripM = round(-along, 2)
                end
                minAbsAlong = math.min(minAbsAlong, math.abs(along))
                if along > STRIP_CLEAR_M then
                  afterCrossing(true)
                  return false
                end
                if lastProgressAlong == nil or along - lastProgressAlong > AI_STALL_PROGRESS_M then
                  lastProgressAlong, lastProgressT = along, ctx.elapsed()
                elseif not fallbackTried and ctx.elapsed() - lastProgressT > AI_STALL_S then
                  fallbackTried = true
                  out.aiFallback = "traffic"
                  out.aiMode = "traffic (fallback)"
                  lastProgressT = ctx.elapsed()
                  aiCommand(r, car, aiTrafficCommand, function(reply2, e2)
                    out.aiFallbackOk = reply2 and reply2.ok
                    out.aiFallbackError = reply2 and reply2.error or e2
                  end)
                end
                if ctx.elapsed() - t0 > AI_RUN_TIMEOUT_S then
                  afterCrossing(false)
                  return false
                end
                return true
              end)
            end)
          end)
        end)
      end)
    end
    if deploySpec then
      applySpec(r, stripEntry, deploySpec, function(reply, aerr)
        out.deployApplied = reply and reply.ok
        out.deployError = reply and reply.error or aerr
        ctx.after(ACTION_SETTLE_S, afterDeploy)
      end)
    else
      afterDeploy()
    end
  end)
end

-- Cleanup -------------------------------------------------------------------

local function cleanup(r)
  local failures = {}
  for id, entry in pairs(r.spawned) do
    local ok, err = M.engine.delete(entry.obj)
    if not ok then
      failures[#failures + 1] = tostring(id) .. ": " .. tostring(err)
    end
  end
  r.spawned = {}
  if r.playerSwitched and r.player then
    local ok, err = M.engine.enterVehicle(r.player)
    r.ctx.record("playerSeatRestored", ok and true or tostring(err))
  end
  r.ctx.record("playerSeatChangedBySpawn", r.playerSwitched == true)
  if #failures > 0 then
    r.ctx.check("cleanup deleted everything", false, table.concat(failures, "; "))
  end
  if run == r then
    run = nil
  end
end

-- Entry point ---------------------------------------------------------------

function M.runSpike(ctx)
  local H = loadHelpers()
  if not ctx.check("helper modules loaded", H ~= nil, "pog_spike_props_{geometry,candidates,state}") then
    ctx.finish()
    return
  end
  local r = {
    ctx = ctx, H = H, pending = {}, tagCounter = 0, spawned = {}, strips = {},
    stripResults = {}, workingDeploy = {}, stripYaw = {}, inputActions = {},
  }
  run = r
  ctx.onFinish(function()
    cleanup(r)
  end)
  sequence({
    function(nextStep) stageCensus(r, nextStep) end,
    function(nextStep) stageDiscovery(r, nextStep) end,
    function(nextStep) stagePlacement(r, nextStep) end,
    function(nextStep) stageStrips(r, nextStep) end,
    function(nextStep) stageDriveOver(r, nextStep) end,
  }, function()
    ctx.finish()
  end)
end

return M
