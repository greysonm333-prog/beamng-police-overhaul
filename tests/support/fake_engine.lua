-- A small fake BeamNG engine for unit tests of GE systems.
--
--   local Fake = require("fake_engine")
--   local engine = Fake.install()      -- sets the engine globals in _G
--   local id = engine.addVehicle({ pos = {x=0,y=0,z=0} })
--   ...
--   Fake.uninstall()
--
-- It models only what the pog systems rely on, plus the behaviours M0 measured:
--   * spawnNewVehicle takes a visual heading quaternion; setPosRot takes the raw
--     object rotation (heading turned 180 degrees);
--   * moving an INACTIVE car with setPosRot does not stick (engine.inactiveTeleportSticks);
--   * the first velocity read after a teleport can be garbage (engine.garbageVelocityOnce).
-- It checks plumbing only and says nothing about how the real engine behaves.

local M = {}

local GLOBALS = {
  "vec3", "quatFromDir", "getObjectByID", "be", "getPlayerVehicle", "getAllVehicles", "core_vehicles",
  "map", "castRayStatic", "core_camera", "gameplay_police", "gameplay_traffic", "guihooks", "ui_message",
  "jsonReadFile", "jsonWriteFile", "getCurrentLevelIdentifier", "extensions", "setExtensionUnloadMode",
  "debugDrawer", "ColorF", "ColorI", "String", "spawn", "beamng_versiond", "log", "core_vehicle_manager",
  "core_environment", "gameplay_seatOccupants", "settings",
  "castRay", "Engine", "createObject", "cameraMouseRayCast", "scenetree", "RESET_PHYSICS", "color",
  "RenderViewManagerInstance", "QuatF", "Point2I", "RectI", "Frustum", "ui_imgui", "getCEFFocusMouse", "setCEFTyping",
  "Sim", "loadJsonMaterialsFile", "MatrixF",
}

local saved
local savedPackages

local function v3(x, y, z)
  return { x = x or 0, y = y or 0, z = z or 0 }
end

function M.install(opts)
  opts = opts or {}
  saved = {}
  for _, name in ipairs(GLOBALS) do
    saved[name] = rawget(_G, name)
  end

  local engine = {
    vehicles = {}, nextId = 1000, playerId = nil, level = opts.level or "west_coast_usa",
    groundZ = opts.groundZ or 0, files = {}, uiEvents = {}, messages = {}, spawnCalls = 0,
    inactiveTeleportSticks = false, garbageVelocityOnce = false, failSpawn = false,
    policeVars = { strictness = 0.5, arrestTime = 5 }, policeEnabled = true,
    traffic = {}, trafficProviders = { police = { name = "police" } }, trafficState = "off",
    configs = opts.configs or {
      { model_key = "fullsize", key = "police", ["Config Type"] = "Police", Name = "Police" },
      { model_key = "sunburst2", key = "police", aggregates = { ["Config Type"] = { Police = true } } },
      { model_key = "pickup", key = "base", ["Config Type"] = "Factory" },
    },
    roadNodes = opts.roadNodes or {
      a = { pos = v3(0, 0, 0), radius = 4, links = { b = {} } },
      b = { pos = v3(100, 0, 0), radius = 4, links = { a = {} } },
    },
    lua = {},  -- id -> list of queued chunks
    draws = {},
    camera = { pos = v3(0, -10, 2), fwd = v3(0, 1, 0), fov = 65 },
  }

  local function makeVehicle(id, model, config, pos, dir)
    local veh = {
      id = id, model = model, config = config, pos = v3(pos.x, pos.y, pos.z), dir = v3(dir.x, dir.y, 0),
      vel = v3(), active = true, hidden = false, dyn = {}, deleted = false, length = 5.0, width = 2.0,
      height = 1.5, front = 2.5,
    }
    -- In game getSpawnWorldOOBB stays where the car spawned (first M1 run), so remember that pose.
    veh.spawnPos, veh.spawnDir = v3(pos.x, pos.y, pos.z), v3(dir.x, dir.y, 0)
    local obj = {}
    function obj.getID() return veh.id end
    -- seat-swap and other triggers: veh.triggers[cid] = { name, translationOffset } (tests fill it in)
    function obj.getTrigger(_, cid) return veh.triggerObjs and veh.triggerObjs[cid] or nil end
    function obj.getId() return veh.id end
    function obj.getPosition() return v3(veh.pos.x, veh.pos.y, veh.pos.z) end
    function obj.getDirectionVector() return v3(veh.dir.x, veh.dir.y, veh.dir.z) end
    function obj.getVelocity()
      if veh.garbageNext then
        veh.garbageNext = false
        return v3(98633, 0, 0)
      end
      return v3(veh.vel.x, veh.vel.y, veh.vel.z)
    end
    function obj.setActive(_, a) veh.active = (a == 1 or a == true) end
    function obj.getActive() return veh.active end
    function obj.setHidden(_, h) veh.hidden = h end
    function obj.isHidden() return veh.hidden end
    function obj.setPosRot(_, x, y, z, qx, qy)
      if not veh.active and not engine.inactiveTeleportSticks then
        return -- M0: a move made while inactive does not stick
      end
      veh.pos = v3(x, y, z)
      local len = math.sqrt(qx * qx + qy * qy)
      if len > 1e-9 then
        veh.dir = v3(-qx / len, -qy / len, 0) -- raw rotation is the heading turned 180 degrees
      end
      veh.vel = v3()
      veh.garbageNext = engine.garbageVelocityOnce
    end
    function obj.getRefNodeId() return 0 end
    function obj.applyClusterVelocityScaleAdd(_, _, scale, vx, vy, vz)
      veh.vel = v3(veh.vel.x * scale + vx, veh.vel.y * scale + vy, veh.vel.z * scale + vz)
    end
    -- Bullet system: node positions come from veh.nodes[cid] (tests fill it).
    veh.nodes = {}
    veh.meshAlpha = {}
    function obj.setMeshAlpha(_, alpha, mesh) veh.meshAlpha[mesh or ""] = alpha end
    function obj.getNodeAbsPosition(_, cid)
      local p = veh.nodes[cid]
      return p and v3(p.x, p.y, p.z) or nil
    end
    function obj.queueLuaCommand(_, chunk)
      engine.lua[veh.id] = engine.lua[veh.id] or {}
      table.insert(engine.lua[veh.id], chunk)
    end
    -- Vanilla repair (flowgraph "Reset Vehicle" node): counted, and the car returns to where it spawned.
    veh.resets, veh.flexResets = 0, 0
    function obj.requestReset(_, mode)
      assert(mode == _G.RESET_PHYSICS, "requestReset expects RESET_PHYSICS")
      veh.resets = veh.resets + 1
      veh.pos = v3(veh.spawnPos.x, veh.spawnPos.y, veh.spawnPos.z)
    end
    function obj.resetBrokenFlexMesh() veh.flexResets = veh.flexResets + 1 end
    function obj.setDynDataFieldbyName(_, name, _, value) veh.dyn[name] = value end
    function obj.getDynDataFieldbyName(_, name) return veh.dyn[name] end
    function obj.delete()
      veh.deleted = true
      engine.vehicles[veh.id] = nil
    end
    function obj.getSpawnWorldOOBB()
      local f, sp = veh.spawnDir, veh.spawnPos
      local l = { x = -f.y, y = f.x }
      local box = { points = {} }
      local i = 0
      for _, a in ipairs({ veh.front, veh.front - veh.length }) do
        for _, s in ipairs({ -veh.width / 2, veh.width / 2 }) do
          for _, z in ipairs({ 0, veh.height }) do
            box.points[i] = v3(sp.x + f.x * a + l.x * s, sp.y + f.y * a + l.y * s, sp.z + z)
            i = i + 1
          end
        end
      end
      function box.getPoint(_, k) return box.points[k] end
      return box
    end
    veh.obj = obj
    engine.vehicles[id] = veh
    return veh
  end

  function engine.addVehicle(spec)
    spec = spec or {}
    engine.nextId = engine.nextId + 1
    local veh = makeVehicle(engine.nextId, spec.model or "car", spec.config, spec.pos or v3(), spec.dir or v3(0, 1, 0))
    return veh.id, veh
  end

  function engine.vehicle(id)
    return engine.vehicles[id]
  end

  function engine.count()
    local n = 0
    for _ in pairs(engine.vehicles) do n = n + 1 end
    return n
  end

  _G.vec3 = v3
  _G.RESET_PHYSICS = 2 -- opaque engine constant; only its identity matters here
  _G.quatFromDir = function(d, up)
    -- not a real rotation: it carries the direction (and up) so tests can read what was asked for
    local q = { x = d.x, y = d.y, z = d.z, w = 0, dir = d, up = up }
    function q.toTorqueQuat() return { x = d.x, y = d.y, z = d.z, w = 90 } end
    return q
  end
  _G.getObjectByID = function(id)
    local veh = engine.vehicles[id]
    return veh and veh.obj or nil
  end
  _G.be = {
    getPlayerVehicle = function() local v = engine.vehicles[engine.playerId]; return v and v.obj end,
    getObjectActive = function(_, id) local v = engine.vehicles[id]; return v and v.active end,
    getObjectCount = function() return engine.count() end,
    -- Box centre: the reference point moved back by (length/2 - front) along the heading.
    getObjectOOBBCenterXYZ = function(_, id)
      local v = engine.vehicles[id]
      if not v then return nil end
      local back = v.front - v.length / 2
      return v.pos.x + v.dir.x * back, v.pos.y + v.dir.y * back, v.pos.z + v.height / 2
    end,
    getObjectOOBBHalfExtentsXYZ = function(_, id)
      local v = engine.vehicles[id]
      if not v then return nil end
      return v.width / 2, v.length / 2, v.height / 2
    end,
    -- half-axis vectors: 0 = right * width/2, 1 = forward * length/2, 2 = up * height/2
    getObjectOOBBHalfAxisXYZ = function(_, id, i)
      local v = engine.vehicles[id]
      if not v then return nil end
      if i == 0 then return v.dir.y * v.width / 2, -v.dir.x * v.width / 2, 0 end
      if i == 1 then return v.dir.x * v.length / 2, v.dir.y * v.length / 2, 0 end
      return 0, 0, v.height / 2
    end,
    getSimulationTimeScale = function() return engine.timeScale or 1 end,
    getPhysicsRunning = function() return engine.physicsRunning ~= false end,
  }
  _G.getPlayerVehicle = function() local v = engine.vehicles[engine.playerId]; return v and v.obj end
  _G.getAllVehicles = function()
    local list = {}
    for _, veh in pairs(engine.vehicles) do list[#list + 1] = veh.obj end
    table.sort(list, function(a, b) return a.getID() < b.getID() end)
    return list
  end
  engine.plateTexts = {}
  _G.core_vehicles = {
    setPlateText = function(txt, vehId, designPath)
      engine.plateTexts[#engine.plateTexts + 1] = { text = txt, vehId = vehId, design = designPath }
      local veh = engine.vehicles[vehId]
      if veh and designPath then veh.dyn.licenseDesign = designPath end
    end,
    spawnNewVehicle = function(model, options)
      engine.spawnCalls = engine.spawnCalls + 1
      if engine.failSpawn then
        error("spawn failed (fake)")
      end
      engine.nextId = engine.nextId + 1
      local dir = v3(options.rot.x, options.rot.y, 0)
      return makeVehicle(engine.nextId, model, options.config, options.pos, dir).obj
    end,
    getConfigList = function() return { configs = engine.configs } end,
  }
  _G.core_vehicle_manager = {
    getVehicleData = function(id)
      local veh = engine.vehicles[id]
      if not veh then return nil end
      -- One vehicle data table per spawn: tests respawn a car by giving it a new vdataNodes table.
      if veh.vdataNodes and (not veh.vdata or veh.vdata.nodes ~= veh.vdataNodes) then
        veh.vdata = { nodes = veh.vdataNodes }
      end
      if veh.triggers then
        veh.vdata = veh.vdata or {}
        veh.vdata.triggers = veh.triggers
      end
      return { model = veh.model, config = {
        partConfigFilename = "vehicles/" .. veh.model .. "/" .. tostring(veh.config) .. ".pc",
        parts = (not veh.partsTree) and (veh.parts or { engine = "stock_engine" }) or nil,
        partsTree = veh.partsTree, vars = veh.vars or { ["$boost"] = 1 },
      }, vdata = veh.vdata }
    end,
  }
  _G.map = {
    -- Like map.objects in the game: what each car reported this frame (here only its crash damage, set a
    -- test's `veh.damage`).
    objects = setmetatable({}, { __index = function(_, id)
      local v = engine.vehicles[id]
      return v and { id = id, damage = v.damage or 0 } or nil
    end }),
    getMap = function() return { nodes = engine.roadNodes } end,
    -- Like the game: the two nodes of the closest road edge and the distance to it. Ties (a point on a
    -- node belongs to every edge of it) go to the edge whose names sort first, so runs are repeatable.
    findClosestRoad = function(pos)
      assert(type(pos) == "table" and pos.x, "findClosestRoad needs a vec3")
      local bestA, bestB, bestD = nil, nil, math.huge
      for name, n in pairs(engine.roadNodes) do
        local linked = false
        for other in pairs(n.links or {}) do
          local o = engine.roadNodes[other]
          if o then
            linked = true
            local ex, ey = o.pos.x - n.pos.x, o.pos.y - n.pos.y
            local len2 = ex * ex + ey * ey
            local t = len2 > 0 and ((pos.x - n.pos.x) * ex + (pos.y - n.pos.y) * ey) / len2 or 0
            t = math.max(0, math.min(1, t))
            local d = math.sqrt((n.pos.x + ex * t - pos.x) ^ 2 + (n.pos.y + ey * t - pos.y) ^ 2)
            local a, b = name, other
            if b < a then a, b = b, a end
            if d < bestD - 1e-9 or (math.abs(d - bestD) <= 1e-9 and (a < bestA or (a == bestA and b < bestB))) then
              bestA, bestB, bestD = a, b, d
            end
          end
        end
        if not linked then
          local d = math.sqrt((n.pos.x - pos.x) ^ 2 + (n.pos.y - pos.y) ^ 2)
          if d < bestD - 1e-9 then bestA, bestB, bestD = name, nil, d end
        end
      end
      return bestA, bestB, bestD
    end,
  }
  -- Flat ground at engine.groundZ, or engine.groundAt(x, y) -> height (nil: no ground) for rays straight down;
  -- optional walls of two kinds:
  --   engine.planes = { { p = {x,y,z}, n = {x,y,z} } }   infinite planes (bullet tests)
  --   engine.walls  = { {x1,y1,x2,y2} }                  2D segments of unlimited height (chase sight tests)
  local function staticHit(origin, dir, maxDist)
    local best, normal = maxDist, nil
    if engine.groundAt and dir.z < -0.999 then
      local z = engine.groundAt(origin.x, origin.y)
      local t = z and (origin.z - z) / -dir.z
      if t and t >= 0 and t <= best then best, normal = t, v3(0, 0, 1) end
    elseif dir.z < -1e-6 then
      local t = (origin.z - engine.groundZ) / -dir.z
      if t >= 0 and t <= best then best, normal = t, v3(0, 0, 1) end
    end
    for _, pl in ipairs(engine.planes or {}) do
      local denom = dir.x * pl.n.x + dir.y * pl.n.y + dir.z * pl.n.z
      if math.abs(denom) > 1e-9 then
        local t = ((pl.p.x - origin.x) * pl.n.x + (pl.p.y - origin.y) * pl.n.y + (pl.p.z - origin.z) * pl.n.z) / denom
        if t >= 0 and t < best then best, normal = t, v3(pl.n.x, pl.n.y, pl.n.z) end
      end
    end
    for _, w in ipairs(engine.walls or {}) do
      local ex, ey = w[3] - w[1], w[4] - w[2]
      local den = dir.x * ey - dir.y * ex
      if math.abs(den) > 1e-9 then
        local ox, oy = w[1] - origin.x, w[2] - origin.y
        local t = (ox * ey - oy * ex) / den
        local u = (ox * dir.y - oy * dir.x) / den
        if t >= 0 and t < best and u >= 0 and u <= 1 then
          local l = math.sqrt(ex * ex + ey * ey)
          local nx, ny = -ey / l, ex / l
          if nx * dir.x + ny * dir.y > 0 then nx, ny = -nx, -ny end
          best, normal = t, v3(nx, ny, 0)
        end
      end
    end
    return best, normal
  end
  _G.castRayStatic = function(origin, dir, maxDist)
    return (staticHit(origin, dir, maxDist))
  end
  _G.castRay = function(origin, target)
    local dx, dy, dz = target.x - origin.x, target.y - origin.y, target.z - origin.z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 1e-9 then return nil end
    local dir = v3(dx / len, dy / len, dz / len)
    local t, n = staticHit(origin, dir, len)
    if not n then return nil end
    return { pt = v3(origin.x + dir.x * t, origin.y + dir.y * t, origin.z + dir.z * t), norm = n }
  end
  engine.decals, engine.objects = {}, {}
  engine.sounds, engine.audioSources = {}, {}
  _G.Engine = { Render = { DynamicDecalMgr = { addDecal = function(d) table.insert(engine.decals, d) end } },
    Audio = { playOnce = function(channel, event, data)
      -- like the game: returns { sourceId, len }; the source is a scene object (setVolume, stop, delete)
      engine.nextObjectId = engine.nextObjectId + 1
      local sound = { channel = channel, event = event, volume = data.volume, pitch = data.pitch,
        position = data.position, id = engine.nextObjectId, stopped = false }
      function sound.setVolume(_, v) sound.volume = v end
      function sound.stop() sound.stopped = true end
      function sound.delete() sound.deleted = true; engine.byId[sound.id] = nil end
      table.insert(engine.sounds, sound)
      if engine.failPlayOnce then return nil end
      engine.byId[sound.id] = sound
      return { sourceId = sound.id, len = 1 }
    end,
    -- Engine.Audio.createSource(description, file): a source id (0 on failure, like the game's checks in
    -- ui/audio.lua); the source is a scene object. engine.sourceSilent: the game makes it but never plays it.
    createSource = function(description, file)
      if engine.failCreateSource then return 0 end
      engine.nextObjectId = engine.nextObjectId + 1
      local src = { class = "SFXSource", description = description, file = file, volume = 1, playing = false,
        id = engine.nextObjectId, moves = 0, deleted = false }
      function src.setVolume(_, v) src.volume = v end
      function src.play() src.playing = not engine.sourceSilent end
      function src.stop() src.playing = false end
      function src.isPlaying() return src.playing end
      function src.setTransform(_, m) src.pos, src.moves = m.pos, src.moves + 1 end
      function src.delete() src.deleted = true; engine.byId[src.id] = nil end
      engine.byId[src.id] = src
      table.insert(engine.audioSources, src)
      return src.id
    end,
    deleteSource = function(id)
      local src = engine.byId[id]
      if src then src.delete() end
    end,
    -- core/sounds.lua: Engine.Audio.getGlobalParams():setParameterValue(name, value)
    getGlobalParams = function()
      return { setParameterValue = function(_, name, value)
        engine.audioParams = engine.audioParams or {}
        engine.audioParams[name] = value
        engine.audioParamWrites = (engine.audioParamWrites or 0) + 1
      end }
    end } }
  engine.nextObjectId, engine.byId = 9000, {}
  engine.materialFiles = {}
  _G.loadJsonMaterialsFile = function(path) table.insert(engine.materialFiles, path) end
  _G.Sim = { getUniqueName = function(base)
    engine.uniqueNames = (engine.uniqueNames or 0) + 1
    return base .. engine.uniqueNames
  end,
    -- the C++ class behind a scene object (core/audioForest.lua:195); the fake objects already are that
    upcast = function(o) o.upcasts = (o.upcasts or 0) + 1; return o end }
  _G.MatrixF = function(identity)
    local m = { identity = identity == true }
    function m.setPosition(_, p) m.pos = { x = p.x, y = p.y, z = p.z } end
    return m
  end
  _G.createObject = function(class)
    engine.nextObjectId = engine.nextObjectId + 1
    local o = { class = class, fields = {}, deleted = false, id = engine.nextObjectId, moves = 0 }
    function o.getId() return o.id end
    function o.setPosition(_, p) o.pos = p; o.positions = (o.positions or 0) + 1 end
    function o.setTransform(_, m) o.transform = m end
    function o.setPosRot(_, x, y, z, qx, qy, qz, qw)
      o.pos, o.rot, o.moves = { x = x, y = y, z = z }, { x = qx, y = qy, z = qz, w = qw }, o.moves + 1
    end
    function o.setField(_, k, _, val) o.fields[k] = val end
    function o.registerObject(_, name) o.name = name; engine.byId[o.id] = o end
    function o.postApply() o.applied = (o.applied or 0) + 1 end
    function o.play() o.playing = true end
    function o.delete() o.deleted = true; engine.byId[o.id] = nil end
    function o.setActive(_, a) o.active = a end
    table.insert(engine.objects, o)
    if engine.failCreateObject then return nil end
    if engine.failCreateClass and engine.failCreateClass[class] then return nil end
    return o
  end
  -- The game window (Canvas): engine.cursor = { x, y } in screen pixels (nil = no cursor; { -1, -1 } = hidden,
  -- as the game reports it), engine.window = client size and its origin on the screen.
  engine.cursor, engine.window = nil, { w = 1920, h = 1080, ox = 0, oy = 0 }
  local canvas = {
    getCursorPosXY = function()
      if not engine.cursor then error("no cursor") end
      return engine.cursor.x, engine.cursor.y
    end,
    getWindowClientSizeXY = function() return engine.window.w, engine.window.h end,
    clientToScreenXY = function(_, p) return p.x + engine.window.ox, p.y + engine.window.oy end,
    -- the game's own mouse pointer: shown or hidden (engine.cursorVisible), each change counted
    setCursorVisible = function(_, on)
      engine.cursorVisible = on == true
      engine.cursorSets = engine.cursorSets + 1
    end,
    getCursorVisible = function() return engine.cursorVisible end,
  }
  engine.cursorVisible, engine.cursorSets = true, 0
  _G.scenetree = { MissionGroup = { addObject = function() end },
    findObject = function(name) return name == "Canvas" and canvas or nil end,
    findObjectById = function(id) return engine.byId[id] end }
  _G.cameraMouseRayCast = function() return engine.mouseHit end
  _G.core_camera = {
    getPosition = function() return engine.camera.pos end,
    getForward = function() return engine.camera.fwd end,
    getFovDeg = function() return engine.camera.fov end,
    -- 1 / 0 like the game (core/camera.lua 0.40.6 isCameraInside: "return ... and 1 or 0"), never a boolean:
    -- a 0 that is read as "true" hid third person from the whole mod until the first run of 2026-12-09
    isCameraInside = function() return engine.camera.inside == true and 1 or 0 end,
    getActiveCamName = function() return engine.camera.name end,
    -- last camera turn by the player: ms ago (wall clock) and "relative" (mouse) / "absolute" (pad, keys)
    timeSinceLastRotation = function() return engine.cameraTurn.ms end,
    getLastCameraMovementType = function() return engine.cameraTurn.by end,
  }
  engine.cameraTurn = { ms = 1e9, by = "none" }
  -- Second render views and the imgui overlay (dash cam split screen). Records what was set/drawn.
  engine.renderViews, engine.imageDraws, engine.destroyedViews = {}, {}, 0
  _G.RenderViewManagerInstance = {
    getOrCreateView = function(_, name)
      local v = engine.renderViews[name] or { name = name }
      engine.renderViews[name] = v
      return v
    end,
    destroyView = function(_, v)
      engine.renderViews[v.name] = nil
      engine.destroyedViews = engine.destroyedViews + 1
    end,
  }
  _G.QuatF = function(x, y, z, w)
    return { getMatrix = function()
      local m = { q = { x = x, y = y, z = z, w = w } }
      function m.setPosition(self, p) self.pos = p end
      return m
    end }
  end
  _G.Point2I = function(x, y) return { x = x, y = y } end
  _G.RectI = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end
  _G.Frustum = { construct = function(ortho, fovRad, aspect, near, far)
    return { ortho = ortho, fovRad = fovRad, aspect = aspect, near = near, far = far }
  end }
  _G.ui_imgui = {
    ImVec2 = function(x, y) return { x = x, y = y } end,
    ImVec4 = function(x, y, z, w) return { x = x, y = y, z = z, w = w } end,
    GetColorU322 = function(c) return c end,
    GetMainViewport = function() return { Size = { x = engine.screen.w, y = engine.screen.h } } end,
    ImTextureHandler = function(path) return { getID = function() return path end } end,
    GetBackgroundDrawList1 = function() return "bg" end,
    -- shapes drawn this run (engine.shapeDraws), and imgui's mouse (engine.imMouse; nil = none, as -FLT_MAX)
    GetMousePos = function() return engine.imMouse or { x = -3.4e38, y = -3.4e38 } end,
    -- imgui's mouse buttons (engine.imButtons[0 left, 1 right]), as editor/vizHelper.lua reads im.IsMouseDown(1)
    IsMouseDown = function(b) return (engine.imButtons or {})[b] == true end,
    ImDrawList_AddRectFilled = function(_, a, b, col)
      engine.shapeDraws[#engine.shapeDraws + 1] = { kind = "rect", x0 = a.x, y0 = a.y, x1 = b.x, y1 = b.y, col = col }
    end,
    ImDrawList_AddCircleFilled = function(_, c, r, col)
      engine.shapeDraws[#engine.shapeDraws + 1] = { kind = "dot", x = c.x, y = c.y, r = r, col = col }
    end,
    ImDrawList_AddLine = function(_, a, b, col, thick)
      engine.shapeDraws[#engine.shapeDraws + 1] = { kind = "line", x0 = a.x, y0 = a.y, x1 = b.x, y1 = b.y, col = col,
        thick = thick }
    end,
    ImDrawList_AddImage = function(dl, id, pmin, pmax, uvmin, uvmax, col)
      engine.imageDraws[#engine.imageDraws + 1] = { dl = dl, tex = id, pmin = pmin, pmax = pmax, uvmin = uvmin,
        uvmax = uvmax, alpha = col.w }
    end,
  }
  engine.screen = { w = 1920, h = 1080 }
  engine.shapeDraws, engine.imMouse, engine.cefMouse = {}, nil, false
  _G.getCEFFocusMouse = function() return engine.cefMouse end
  _G.setCEFTyping = function(on) engine.cefTyping = on end
  _G.gameplay_police = {
    enabled = true,
    getPursuitVars = function() return engine.policeVars end,
    setPursuitVars = function(vars)
      for k, v in pairs(vars) do engine.policeVars[k] = v end
    end,
  }
  engine.police = _G.gameplay_police
  _G.gameplay_traffic = {
    getTrafficData = function() return engine.traffic end,
    removeTraffic = function(id) engine.traffic[id] = nil end,
    unregisterSpecialVehicleProvider = function(name) engine.trafficProviders[name] = nil end,
    registerSpecialVehicleProvider = function(p) engine.trafficProviders[p.name] = p end,
    getState = function() return engine.trafficState end,
  }
  -- The game's seat system: engine.seats[vehId][seatId] = { dummy = true, color = {r, g, b} }. Every car has
  -- a driver seat "FL" and a passenger seat "FR" unless engine.noSeats[vehId] is set. Like the game, a new
  -- figure gets a colour from three math.random(64, 240) calls.
  engine.seats, engine.noSeats = {}, {}
  _G.gameplay_seatOccupants = {
    getSeats = function(id)
      if not engine.vehicles[id] or engine.noSeats[id] then return {} end
      local occ = engine.seats[id] or {}
      return {
        { seatId = "FL", isDriver = true, occupied = occ.FL ~= nil },
        { seatId = "FR", isDriver = false, occupied = occ.FR ~= nil },
        { seatId = "RL", isDriver = false, occupied = occ.RL ~= nil },
      }
    end,
    setDummyOccupant = function(id, seatId)
      if not engine.vehicles[id] then return false, "invalidVehicle" end
      if engine.noSeats[id] or not ({ FL = true, FR = true, RL = true })[seatId] then return false, "invalidSeat" end
      engine.seats[id] = engine.seats[id] or {}
      local old = engine.seats[id][seatId]
      local color = old and old.color
        or { r = math.random(64, 240), g = math.random(64, 240), b = math.random(64, 240) }
      engine.seats[id][seatId] = { dummy = true, color = color }
      return true
    end,
    clearDummyOccupant = function(id, seatId)
      local occ = engine.seats[id]
      if not occ or not occ[seatId] then return false, "notDummy" end
      occ[seatId] = nil
      return true
    end,
    clearDummyOccupants = function(id)
      engine.seats[id] = nil
    end,
  }
  -- The game's own options: engine.gameSettings[name] (nil: the caller's default).
  engine.gameSettings = {}
  _G.settings = { getValue = function(name, default)
    local v = engine.gameSettings[name]
    if v == nil then return default end
    return v
  end }
  -- engine.night: true/false for core_environment.getLightState().isNight (nil: no environment info).
  _G.core_environment = { getLightState = function() return { isNight = engine.night } end }
  _G.guihooks = { trigger = function(name, data) table.insert(engine.uiEvents, { name = name, data = data }) end }
  _G.ui_message = function(text) table.insert(engine.messages, text) end
  _G.jsonReadFile = function(path) return engine.files[path] end
  _G.jsonWriteFile = function(path, data) engine.files[path] = data; return true end
  _G.getCurrentLevelIdentifier = function() return engine.level end
  _G.extensions = { load = function() end, hookUpdate = function() end }
  _G.setExtensionUnloadMode = function() end
  _G.beamng_versiond = "0.40.6.0"
  _G.log = function() end
  -- Like the game: every argument must be a real value ("expect userdata, got nil").
  local function need(...)
    for i = 1, select("#", ...) do
      if select(i, ...) == nil then error("expect userdata, got nil", 2) end
    end
  end
  _G.debugDrawer = {
    drawSphere = function(_, pos, r, c) need(pos, r, c); table.insert(engine.draws, { "sphere", pos, r }) end,
    drawLine = function(_, a, b, c) need(a, b, c); table.insert(engine.draws, { "line", a, b }) end,
    drawTextAdvanced = function(_, pos, text, c, _, _, bg)
      need(pos, text, c, bg); table.insert(engine.draws, { "text", pos, text })
    end,
  }
  -- In game the colour and string constructors are callable objects, not plain functions.
  local function callable(fn) return setmetatable({}, { __call = function(_, ...) return fn(...) end }) end
  _G.ColorF = callable(function(r, g, b, a) return { r, g, b, a } end)
  _G.ColorI = callable(function(r, g, b, a) return { r, g, b, a } end)
  _G.String = callable(function(s) return s end)
  -- vanilla utils.lua color(r, g, b, a) packs 0..255 channels into one integer; utils/debugDraw draws with it
  _G.color = function(r, g, b, a) return ((r * 256 + g) * 256 + b) * 256 + a end
  package.loaded["utils/debugDraw"] = {
    drawTriSolid = function(a, b, c, col, useZ)
      need(a, b, c, col); table.insert(engine.draws, { "tri", a, b, c, col, useZ })
    end,
  }

  -- jbeam/io and jbeam/loader as require()d modules (vanilla 0.40.6 shapes): getPart hands out a
  -- fresh copy of a part each call; getAvailableParts returns the cached descriptions by reference.
  local function deep(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do out[k] = deep(v) end
    return out
  end
  engine.jbeam = {
    parts = opts.jbeamParts or {
      pickup = { slotType = "main", slots2 = { { name = "pickup_engine", allowTypes = { "pickup_engine" },
        denyTypes = {}, default = "pickup_engine_v8", description = "Engine" } } },
      pickup_engine_v8 = { slotType = "pickup_engine" },
    },
    descs = {}, mainName = opts.jbeamMain or "pickup", cacheClears = 0, getPartCalls = 0,
  }
  for name in pairs(engine.jbeam.parts) do
    engine.jbeam.descs[name] = { description = name, slotInfoUi = { pickup_engine = { name = "pickup_engine" } } }
  end
  engine.jbeamIO = {
    getPart = function(_, name)
      engine.jbeam.getPartCalls = engine.jbeam.getPartCalls + 1
      local p = engine.jbeam.parts[name]
      if not p then return nil end
      local copy = deep(p)
      copy.partName = name
      return copy, "/vehicles/fake/" .. name .. ".jbeam"
    end,
    getAvailableParts = function() return engine.jbeam.descs end,
    getMainPartName = function() return engine.jbeam.mainName end,
  }
  engine.jbeamLoader = { onFileChanged = function() engine.jbeam.cacheClears = engine.jbeam.cacheClears + 1 end }
  engine.jbeamTableSchema = { process = function(vehicle) return type(vehicle) == "table" end }
  savedPackages = { io = package.loaded["jbeam/io"], loader = package.loaded["jbeam/loader"],
    tableSchema = package.loaded["jbeam/tableSchema"] }
  if not opts.noJbeam then
    package.loaded["jbeam/io"] = engine.jbeamIO
    package.loaded["jbeam/loader"] = engine.jbeamLoader
    package.loaded["jbeam/tableSchema"] = engine.jbeamTableSchema
  end

  M.engine = engine
  return engine
end

function M.uninstall()
  if savedPackages then
    package.loaded["jbeam/io"], package.loaded["jbeam/loader"] = savedPackages.io, savedPackages.loader
    package.loaded["jbeam/tableSchema"] = savedPackages.tableSchema
    savedPackages = nil
  end
  if not saved then return end
  package.loaded["utils/debugDraw"] = nil
  for _, name in ipairs(GLOBALS) do
    _G[name] = saved[name]
  end
  saved = nil
end

-- Load the core pog modules (and the adapter) into _G the way the game would.
function M.loadCore()
  local load = require("modfile")
  _G.pog_core_probe = load("lua/ge/extensions/pog/core/probe.lua")
  _G.pog_core_log = load("lua/ge/extensions/pog/core/log.lua")
  _G.pog_core_log.setSink(function() end)
  _G.pog_core_log.clear()
  _G.pog_core_events = load("lua/ge/extensions/pog/core/events.lua")
  _G.pog_core_config = load("lua/ge/extensions/pog/core/config.lua")
  _G.pog_core_scheduler = load("lua/ge/extensions/pog/core/scheduler.lua")
  _G.pog_core_rng = load("lua/ge/extensions/pog/core/rng.lua")
  _G.pog_adapter = load("lua/ge/extensions/pog/adapter.lua")
  return {
    log = _G.pog_core_log, events = _G.pog_core_events, config = _G.pog_core_config,
    scheduler = _G.pog_core_scheduler, rng = _G.pog_core_rng, adapter = _G.pog_adapter,
  }
end

-- A context like the one pog_core_main passes to subsystems.
function M.context(core, seed)
  return {
    log = core.log, events = core.events, config = core.config, scheduler = core.scheduler,
    adapter = core.adapter, rng = core.rng.new(seed or 1), seed = seed or 1, levelName = "west_coast_usa",
  }
end

return M
