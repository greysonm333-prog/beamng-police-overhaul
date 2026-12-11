-- pog_adapter: the single gateway between pog systems and the BeamNG engine.
--
-- Every engine call the mod makes goes through this file, so that:
--   * a BeamNG update that renames or changes a call is fixed in one place;
--   * every call is guarded: nothing here raises, failures come back as nil, err;
--   * systems work on plain Lua data ({x, y, z} tables, vehicle ids), never on
--     engine objects, which keeps them unit-testable outside the game.
--
-- Status of each call (from the Milestone 0 runs on BeamNG 0.40.6, see
-- docs/spikes/RESULTS.md) is noted beside it:
--   [verified]   measured working in M0
--   [unverified] not confirmed in game yet. The self-test's engine-call check (pog_selftest_calls, POG Control >
--                Tools > Check engine calls) runs every such function and writes which passed to
--                settings/pog/selftest/engine_calls.json; tests/spec/selftest_calls_spec.lua makes sure each one
--                has a probe there.
--
-- Conventions
--   positions/directions: { x, y, z } tables in world metres
--   headings: a direction vector; the adapter converts to the engine quaternion
--   ids: vehicle object ids (numbers)

local M = {}

M.dependencies = { "pog_core_probe", "pog_core_log" }

local function probe()
  return rawget(_G, "pog_core_probe")
end

local function warn(fmt, ...)
  local log = rawget(_G, "pog_core_log")
  if log then
    log.warn("adapter", fmt, ...)
  end
end

-- Call a method on an engine object under pcall. Returns ok, firstValue|error.
local function method(object, name, ...)
  if object == nil then
    return false, "no object"
  end
  local ok, fn = pcall(function() return object[name] end)
  if not ok or type(fn) ~= "function" then
    return false, "missing method " .. name
  end
  local results = { pcall(fn, object, ...) }
  if not results[1] then
    return false, tostring(results[2])
  end
  return true, results[2], results[3], results[4]
end

local function global(path)
  return probe().resolve(path)
end

local function callGlobal(path, ...)
  local fn = global(path)
  if type(fn) ~= "function" then
    return false, "missing " .. path
  end
  local results = { pcall(fn, ...) }
  if not results[1] then
    return false, tostring(results[2])
  end
  return true, results[2], results[3], results[4]
end

-- Engine vector or {x,y,z} -> {x,y,z}; nil if not readable.
local function xyz(v)
  if v == nil then
    return nil
  end
  local ok, out = pcall(function() return { x = v.x, y = v.y, z = v.z } end)
  if ok and type(out.x) == "number" and type(out.y) == "number" and type(out.z) == "number" then
    return out
  end
  return nil
end
M.xyz = xyz

-- {x,y,z} -> engine vec3 (needed by map.findClosestRoad, castRayStatic, spawning).
-- Engine constructors (vec3, ColorF, ColorI) may be functions, callable tables, or FFI
-- ctypes, so anything non-nil is tried with pcall instead of checking for a function.
local function vec3(p)
  local ctor = global("vec3")
  if ctor == nil or p == nil then
    return nil
  end
  local ok, v = pcall(ctor, p.x, p.y, p.z or 0)
  return ok and v or nil
end
M.toVec3 = vec3

local function flatUnit(d)
  local len = math.sqrt(d.x * d.x + d.y * d.y)
  if len < 1e-9 then
    return nil
  end
  return { x = d.x / len, y = d.y / len, z = 0 }
end

-- Engine quaternion facing horizontal direction `dir`. BeamNG vehicles point along
-- -y in object space, so the raw object rotation (setPosRot) is the heading turned
-- 180 degrees, while spawning takes the visual heading. [verified: heading agreement
-- 1.000 on every active teleport in M0 with raw = flipped]
local function headingQuat(dir, raw)
  local d = flatUnit(dir)
  if not d then
    return nil
  end
  if raw then
    d = { x = -d.x, y = -d.y, z = 0 }
  end
  local ok, q = callGlobal("quatFromDir", vec3(d), vec3({ x = 0, y = 0, z = 1 }))
  return ok and q or nil
end

-- Environment ------------------------------------------------------------------------------------

-- Current level identifier, e.g. "west_coast_usa"; nil in the main menu. [verified]
function M.levelName()
  local ok, name = callGlobal("getCurrentLevelIdentifier")
  if ok and type(name) == "string" and name ~= "" then
    return name
  end
  return nil
end

-- Game version string. [verified]
function M.gameVersion()
  for _, path in ipairs({ "beamng_versiond", "beamng_version" }) do
    local v = global(path)
    if type(v) == "string" then
      return v
    end
  end
  return nil
end

-- High-resolution clock in seconds, for measuring cost. [verified: os.clockhp in M0]
function M.clock()
  local hp = global("os.clockhp")
  if type(hp) == "function" then
    local ok, t = pcall(hp)
    if ok and type(t) == "number" then
      return t
    end
  end
  return os.clock()
end

-- Vehicles ---------------------------------------------------------------------------------------

-- Engine object for an id, or nil. [verified]
function M.getVehicle(id)
  if id == nil then
    return nil
  end
  local ok, veh = callGlobal("getObjectByID", id)
  return ok and veh or nil
end

function M.exists(id)
  return M.getVehicle(id) ~= nil
end

local function idOf(veh)
  local ok, id = method(veh, "getID")
  if not ok then
    ok, id = method(veh, "getId")
  end
  return ok and tonumber(id) or nil
end

-- Id of the vehicle the player is driving, or nil. [verified]
--- True while the player walks (vanilla walking mode; the player vehicle is then the walker).
-- [unverified] gameplay_walk.isWalking() as vanilla's flowgraph "Is Walking" node and race markers call it.
function M.isWalking()
  local walk = global("gameplay_walk")
  if type(walk) ~= "table" or type(walk.isWalking) ~= "function" then return false end
  local ok, walking = pcall(walk.isWalking)
  return ok and walking == true
end

function M.playerVehicleId()
  local be = global("be")
  local ok, veh = method(be, "getPlayerVehicle", 0)
  if not ok or veh == nil then
    ok, veh = callGlobal("getPlayerVehicle", 0)
  end
  return (ok and veh ~= nil) and idOf(veh) or nil
end

-- Ids of every vehicle in the level, and which call listed them ("getAllVehicles" or "be:getObject").
-- [unverified: getAllVehicles, be:getObjectCount]
function M.vehicleIds()
  local ids = {}
  local ok, list = callGlobal("getAllVehicles")
  if ok and type(list) == "table" then
    for _, veh in ipairs(list) do
      local id = idOf(veh)
      if id then
        ids[#ids + 1] = id
      end
    end
    return ids, "getAllVehicles"
  end
  local be = global("be")
  local okCount, count = method(be, "getObjectCount")
  if okCount and type(count) == "number" then
    for i = 0, count - 1 do
      local okObj, veh = method(be, "getObject", i)
      local id = okObj and idOf(veh) or nil
      if id then
        ids[#ids + 1] = id
      end
    end
    return ids, "be:getObject"
  end
  return ids, nil
end

-- World position of the vehicle's reference point. [verified]
function M.position(id)
  local ok, p = method(M.getVehicle(id), "getPosition")
  return ok and xyz(p) or nil
end

-- Unit forward direction. [verified]
function M.direction(id)
  local ok, d = method(M.getVehicle(id), "getDirectionVector")
  return ok and xyz(d) or nil
end

-- Velocity in m/s. [verified] The first reading after a teleport can be garbage
-- (M0 saw 98,633 m/s); callers that care use pose() and check `speed` sanity.
function M.velocity(id)
  local ok, v = method(M.getVehicle(id), "getVelocity")
  return ok and xyz(v) or nil
end

--- A car's base paint colour for the screen, { r, g, b } in 0..1, or nil. The vehicle object's `color`
-- field is linear (core/vehicle/manager.lua sets it with ColorF(...):asLinear4F(); core/vehicle/colors.lua
-- reads veh.color); debug drawing takes screen (sRGB) values, so each channel gets the usual 1/2.2 gamma.
-- [verified in game Lua 0.40.6: field and its colour space; unverified in game]
function M.vehicleColor(id)
  local veh = M.getVehicle(id)
  if veh == nil then return nil end
  local ok, c = pcall(function() return veh.color end)
  local p = ok and xyz(c) or nil
  if not p then return nil end
  local function screen(v) return math.max(0, math.min(1, v)) ^ (1 / 2.2) end
  return { screen(p.x), screen(p.y), screen(p.z) }
end

-- Speeds above this are treated as invalid readings (M0 bug 5).
M.MAX_PLAUSIBLE_SPEED = 150 -- m/s, 540 km/h

-- { pos, dir, vel, speed, valid } in one call. valid = false when the speed is implausible.
function M.pose(id)
  local veh = M.getVehicle(id)
  if not veh then
    return nil
  end
  local okP, p = method(veh, "getPosition")
  local okD, d = method(veh, "getDirectionVector")
  local okV, v = method(veh, "getVelocity")
  local pos, dir, vel = okP and xyz(p), okD and xyz(d), okV and xyz(v)
  if not pos or not dir then
    return nil
  end
  vel = vel or { x = 0, y = 0, z = 0 }
  local speed = math.sqrt(vel.x * vel.x + vel.y * vel.y + vel.z * vel.z)
  return { pos = pos, dir = dir, vel = vel, speed = speed, valid = speed <= M.MAX_PLAUSIBLE_SPEED }
end

-- Size of the vehicle from its spawn bounding box: { length, width, height,
-- front, rear } where front/rear are metres ahead of/behind the reference point
-- along `dir`. Read it while the box matches the car (right after spawning).
-- [verified: driver spike read 2.23 m wide police cars this way]
function M.dimensions(id)
  local veh = M.getVehicle(id)
  local okBox, box = method(veh, "getSpawnWorldOOBB")
  if not okBox or box == nil then
    return nil, "getSpawnWorldOOBB: " .. tostring(box)
  end
  local pos, dir = M.position(id), M.direction(id)
  if not pos or not dir then
    return nil, "no pose"
  end
  local f = flatUnit(dir)
  if not f then
    return nil, "vertical direction"
  end
  local l = { x = -f.y, y = f.x }
  local minF, maxF, minL, maxL, minZ, maxZ = math.huge, -math.huge, math.huge, -math.huge, math.huge, -math.huge
  for i = 0, 7 do
    local okPt, pt = method(box, "getPoint", i)
    pt = okPt and xyz(pt) or nil
    if not pt then
      return nil, "getPoint failed"
    end
    local dx, dy = pt.x - pos.x, pt.y - pos.y
    local along, side = dx * f.x + dy * f.y, dx * l.x + dy * l.y
    minF, maxF = math.min(minF, along), math.max(maxF, along)
    minL, maxL = math.min(minL, side), math.max(maxL, side)
    minZ, maxZ = math.min(minZ, pt.z), math.max(maxZ, pt.z)
  end
  -- The box is the SPAWN-time box (in game: still where the car spawned after it was moved),
  -- so it only describes the car while it has not moved since spawning. Refuse a box that
  -- does not contain the car's position (front and rear must both be positive).
  if maxF <= 0 or minF >= 0 or maxL <= 0 or minL >= 0 then
    return nil, "spawn box no longer matches the car (moved since spawning)"
  end
  return { length = maxF - minF, width = maxL - minL, height = maxZ - minZ, front = maxF, rear = -minF }
end

-- Spawn a vehicle. BLOCKS for 400-880 ms in M0, so only call it behind a
-- loading screen (the pool does). Returns id, or nil and error. [verified]
function M.spawnVehicle(model, config, pos, dir)
  local options = { config = config, pos = vec3(pos), rot = headingQuat(dir, false), autoEnterVehicle = false }
  if not options.pos or not options.rot then
    return nil, "cannot build spawn position/rotation"
  end
  local ok, veh = callGlobal("core_vehicles.spawnNewVehicle", model, options)
  if not ok then
    return nil, veh
  end
  local id = idOf(veh)
  if not id then
    return nil, "spawned object has no id"
  end
  return id
end

-- Delete a vehicle. Returns true if it is gone. [verified]
function M.deleteVehicle(id)
  local veh = M.getVehicle(id)
  if not veh then
    return true
  end
  local ok, err = method(veh, "delete")
  if not ok then
    return false, err
  end
  return true
end

-- Physics on/off. An inactive car is not simulated or drawn. [verified, < 2 ms]
-- NOTE: moving a car while inactive does not stick (M0: 58-126 m errors after
-- setActive(0) -> setPosRot -> setActive(1)). Activate first, then teleport.
function M.setActive(id, active)
  local ok, err = method(M.getVehicle(id), "setActive", active and 1 or 0)
  if not ok then
    return false, err
  end
  return true
end

-- [verified] Returns true/false, or nil if unknown.
function M.isActive(id)
  local ok, v = method(global("be"), "getObjectActive", id)
  if ok and v ~= nil then
    return v == true or v == 1
  end
  return nil
end

-- [verified, < 2 ms]
function M.setHidden(id, hidden)
  local ok, err = method(M.getVehicle(id), "setHidden", hidden and true or false)
  if not ok then
    return false, err
  end
  return true
end

-- [verified] Returns true/false, or nil if unknown.
function M.isHidden(id)
  local ok, v = method(M.getVehicle(id), "isHidden")
  if ok and v ~= nil then
    return v == true or v == 1
  end
  return nil
end

-- Move an ACTIVE vehicle to `pos` facing `dir`. Returns the method used, or nil and
-- error. [verified: setPosRot, < 2 ms, exact heading on active cars]
function M.teleport(id, pos, dir)
  local veh = M.getVehicle(id)
  if not veh then
    return nil, "no vehicle " .. tostring(id)
  end
  local raw = headingQuat(dir, true)
  local errors = {}
  if raw then
    for _, name in ipairs({ "setPosRot", "setPositionRotation" }) do
      local ok, err = method(veh, name, pos.x, pos.y, pos.z, raw.x, raw.y, raw.z, raw.w)
      if ok then
        return name
      end
      errors[#errors + 1] = name .. ": " .. tostring(err)
    end
  else
    errors[#errors + 1] = "quatFromDir unavailable"
  end
  -- Slower fallback that also avoids static geometry. [unverified]
  local ok, err = callGlobal("spawn.safeTeleport", veh, vec3(pos), headingQuat(dir, false), true, nil, false)
  if ok then
    return "spawn.safeTeleport"
  end
  errors[#errors + 1] = "spawn.safeTeleport: " .. tostring(err)
  return nil, table.concat(errors, "; ")
end

-- Set the whole car's velocity (m/s). scale 0 replaces the current velocity. [verified]
function M.setVelocity(id, vx, vy, vz)
  local veh = M.getVehicle(id)
  local okRef, ref = method(veh, "getRefNodeId")
  if not okRef then
    return false, "getRefNodeId: " .. tostring(ref)
  end
  local ok, err = method(veh, "applyClusterVelocityScaleAdd", ref, 0, vx, vy, vz or 0)
  if not ok then
    return false, err
  end
  return true
end

-- Queue a chunk of Lua in the vehicle's VM. Build chunks with M.literal(). [verified]
function M.queueLua(id, chunk)
  local ok, err = method(M.getVehicle(id), "queueLuaCommand", chunk)
  if not ok then
    return false, err
  end
  return true
end

--- Switch a car's light bar and siren off from outside, with no extension of ours loaded in it.
-- `reportTo` (optional, "pog_x.fn"): called in GE as fn(id, level) if the bar was on.
-- A deactivated car runs no Lua until it is active again: callers keep it active for a frame after this.
-- [unverified in game: electrics.values.lightbar is read by vanilla mapmgr.lua 0.40.6,
--  electrics.set_lightbar_signal verified M0, obj:queueGameEngineLua verified M0]
function M.lightbarOff(id, reportTo)
  local report = ""
  if reportTo then
    report = string.format(" obj:queueGameEngineLua(%q .. lb .. ')')", string.format("%s(%d,", reportTo, id))
  end
  return M.queueLua(id, "local lb = electrics.values.lightbar or 0 if lb ~= 0 then "
    .. "electrics.set_lightbar_signal(0)" .. report .. " end")
end

--- Ask a car for its driver's inputs: the game then calls `reportTo`(id, throttle, brake, steering, gear) in GE
-- (reportTo: "pog_x.fn"; skipped if pog_x is not loaded then). Values as the car uses them this frame: throttle
-- and brake 0..1, steering -1..1 (+ = left), gearIndex (< 0 reverse). The car must be active.
-- [unverified in game: input.throttle / input.brake / input.steering are the filtered inputs (atlas 0.40.5
--  vehicle/input.md), electrics.values.gearIndex (atlas vehicle/electrics.md: read there, written by the gearbox);
--  obj:queueGameEngineLua verified M0]
function M.requestDriverInputs(id, reportTo)
  local ext = reportTo:match("^([%w_]+)%.")
  local fmt = string.format("if %s then %s(%d,%%.3f,%%.3f,%%.3f,%%d) end", ext or reportTo, reportTo, id)
  return M.queueLua(id, "local i = input or {} local e = electrics and electrics.values or {} "
    .. "obj:queueGameEngineLua(string.format(" .. string.format("%q", fmt) .. ", tonumber(i.throttle) or 0, "
    .. "tonumber(i.brake) or 0, tonumber(i.steering) or 0, math.floor(tonumber(e.gearIndex) or 0)))")
end

-- Tell vanilla traffic to leave this vehicle alone. [verified]
function M.markIgnoredByTraffic(id)
  local ok, err = method(M.getVehicle(id), "setDynDataFieldbyName", "ignoreTraffic", 0, "true")
  if not ok then
    return false, err
  end
  return true
end

-- Raw vehicle config list (plain Lua data; parsed by pog_police_configs).
-- [verified: 1,873 configs in M0]
function M.configList()
  local ok, list = callGlobal("core_vehicles.getConfigList")
  if not ok or type(list) ~= "table" then
    return nil, "getConfigList: " .. tostring(list)
  end
  return list
end

-- The vehicle's build: { model, configFile, parts = {slot = part}, vars = {name = value} },
-- copied to plain tables. Used to tell car setups apart (Dragy bests per setup).
-- [unverified: core_vehicle_manager.getVehicleData(id).config, atlas 0.40.5]
function M.vehicleSetup(id)
  local ok, data = callGlobal("core_vehicle_manager.getVehicleData", id)
  if not ok or type(data) ~= "table" then
    return nil, "getVehicleData: " .. tostring(data)
  end
  local config = type(data.config) == "table" and data.config or {}
  local function copyFlat(t)
    local out = {}
    if type(t) == "table" then
      for k, v in pairs(t) do
        local tv = type(v)
        if tv == "string" or tv == "number" or tv == "boolean" then
          out[tostring(k)] = v
        end
      end
    end
    return out
  end
  local parts = copyFlat(config.parts)
  if next(parts) == nil then
    parts = M.flattenPartsTree(config.partsTree)
  end
  return {
    model = data.model or config.model or data.mainPartName,
    configFile = type(config.partConfigFilename) == "string" and config.partConfigFilename or nil,
    parts = parts, vars = copyFlat(config.vars),
  }
end

-- partsTree ({ children = { slotId = { id, chosenPartName, children } } }) -> slotId -> part name.
-- The 0.40.6 loader replaces config.parts with config.partsTree (jbeam/loader.lua sets
-- vehicleConfig.parts = nil), so loaded cars only carry the tree. Pure data, no engine call.
function M.flattenPartsTree(tree)
  local out = {}
  local function walk(node, depth)
    if type(node) ~= "table" or depth > 60 or type(node.children) ~= "table" then return end
    for slotId, child in pairs(node.children) do
      if type(child) == "table" then
        if type(child.chosenPartName) == "string" then out[tostring(child.id or slotId)] = child.chosenPartName end
        walk(child, depth + 1)
      end
    end
  end
  walk(tree, 0)
  return out
end

-- Chosen parts of a car: slotId -> part name ("" = empty slot), plus a spawn token (see below).
-- [unverified: core_vehicle_manager.getVehicleData(id).config.partsTree, vanilla 0.40.6 partmgmt.lua]
function M.vehicleParts(id)
  local ok, data = callGlobal("core_vehicle_manager.getVehicleData", id)
  if not ok or type(data) ~= "table" or type(data.config) ~= "table" then
    return nil, "getVehicleData: " .. tostring(data)
  end
  local parts = M.flattenPartsTree(data.config.partsTree)
  if next(parts) == nil and type(data.config.parts) == "table" then
    for k, v in pairs(data.config.parts) do
      if type(v) == "string" then parts[tostring(k)] = v end
    end
  end
  -- Second value: the loaded vehicle data table, which the loader builds anew on every spawn,
  -- respawn and Ctrl+R (vanilla 0.40.6 core/vehicle/manager.lua). Compare it by identity.
  return parts, nil, type(data.vdata) == "table" and data.vdata or nil
end

-- Put text and/or a design on a car's license plates.
-- [unverified in game: core_vehicles.setPlateText(txt, vehId, designPath, formats), vanilla 0.40.6
-- core/vehicles.lua; nil text keeps the car's text, nil design/formats keep the car's current ones; a
-- design path that does not load falls back to the level's default design]
function M.setPlateText(id, text, designPath)
  local ok, err = callGlobal("core_vehicles.setPlateText", text, id, designPath)
  if not ok then return false, err end
  return true
end

-- Design file a car's plates use now ("" or nil when it has none set yet).
-- [unverified in game: veh:getDynDataFieldbyName("licenseDesign", 0), as vanilla 0.40.6
-- core/vehicles.lua setPlateText reads and writes it]
function M.plateDesignPath(id)
  local ok, path = method(M.getVehicle(id), "getDynDataFieldbyName", "licenseDesign", 0)
  if ok and type(path) == "string" and path ~= "" then return path end
  return nil
end

-- Jbeam part hook: lets pog_parts_main add its slot to every car without overwriting files.
-- Wraps jbeam/io.getPart and jbeam/io.getAvailableParts, which jbeam/slotSystem, jbeam/loader
-- and core/vehicle/partmgmt call through the module table (vanilla 0.40.6 Lua: every caller
-- does `local jbeamIO = require('jbeam/io')` then `jbeamIO.getPart(...)`). The wrappers only
-- run the hooks while installed; uninstalling restores the originals if nobody wrapped them
-- after us, otherwise the wrappers stay but pass straight through.
-- hooks.part(part, ioCtx, getPart) edits a fresh decoded part copy in place;
-- hooks.available(result, mainPartName) returns the (copied) getAvailableParts result;
-- hooks.table(vehicle) (optional) edits the unified vehicle table, see below.
-- [unverified: require("jbeam/io") in GE and the wrap taking effect, read from vanilla 0.40.6 Lua]
local jbeamHook = { jio = nil, hooks = nil, origGetPart = nil, origAvailable = nil, wrapGetPart = nil,
  wrapAvailable = nil, errors = 0, lastError = nil }

local function hookError(err)
  jbeamHook.errors = jbeamHook.errors + 1
  if jbeamHook.lastError == nil or jbeamHook.errors % 100 == 1 then
    warn("jbeam part hook failed (%d): %s", jbeamHook.errors, tostring(err))
  end
  jbeamHook.lastError = tostring(err)
end

function M.installJbeamPartHook(hooks)
  if type(hooks) ~= "table" or type(hooks.part) ~= "function" then
    return false, "hooks.part must be a function"
  end
  if jbeamHook.hooks then
    jbeamHook.hooks = hooks
    return true
  end
  local ok, jio = pcall(require, "jbeam/io")
  if not ok or type(jio) ~= "table" or type(jio.getPart) ~= "function" then
    return false, "jbeam/io unavailable: " .. tostring(jio)
  end
  -- Reuse our own wrappers if they are still in place from an earlier install.
  if jio.getPart ~= jbeamHook.wrapGetPart then
    local orig = jio.getPart
    jbeamHook.origGetPart = orig
    jbeamHook.wrapGetPart = function(ioCtx, partName)
      local part, filename = orig(ioCtx, partName)
      local h = jbeamHook.hooks
      if h and type(part) == "table" then
        local hookOk, err = pcall(h.part, part, ioCtx, orig)
        if not hookOk then hookError(err) end
      end
      return part, filename
    end
    jio.getPart = jbeamHook.wrapGetPart
  end
  if type(jio.getAvailableParts) == "function" and jio.getAvailableParts ~= jbeamHook.wrapAvailable then
    local orig = jio.getAvailableParts
    jbeamHook.origAvailable = orig
    jbeamHook.wrapAvailable = function(ioCtx)
      local res = orig(ioCtx)
      local h = jbeamHook.hooks
      if h and type(h.available) == "function" and type(res) == "table" then
        local nameOk, mainName = pcall(jio.getMainPartName, ioCtx)
        local hookOk, out = pcall(h.available, res, nameOk and mainName or nil)
        if hookOk and type(out) == "table" then return out end
        if not hookOk then hookError(out) end
      end
      return res
    end
    jio.getAvailableParts = jbeamHook.wrapAvailable
  end
  -- Optional: hooks.table(vehicle) right after jbeam/tableSchema.process, which jbeam/loader calls
  -- through the module table once all parts are unified and variables resolved, before CIDs exist.
  -- [unverified: hook point read from vanilla 0.40.6 jbeam/loader.lua loadJbeam]
  if type(hooks.table) == "function" then
    local tsOk, ts = pcall(require, "jbeam/tableSchema")
    if tsOk and type(ts) == "table" and type(ts.process) == "function" and ts.process ~= jbeamHook.wrapTable then
      local orig = ts.process
      jbeamHook.origTable = orig
      jbeamHook.wrapTable = function(vehicle, ...)
        local res = orig(vehicle, ...)
        local h = jbeamHook.hooks
        if res and h and type(h.table) == "function" and type(vehicle) == "table" then
          local hookOk, err = pcall(h.table, vehicle)
          if not hookOk then hookError(err) end
        end
        return res
      end
      ts.process = jbeamHook.wrapTable
      jbeamHook.ts = ts
    elseif not tsOk then
      warn("jbeam/tableSchema unavailable: %s", tostring(ts))
    end
  end
  jbeamHook.jio = jio
  jbeamHook.hooks = hooks
  return true
end

function M.uninstallJbeamPartHook()
  jbeamHook.hooks = nil
  local ts = jbeamHook.ts
  if ts and ts.process == jbeamHook.wrapTable and jbeamHook.origTable then
    ts.process = jbeamHook.origTable
    jbeamHook.wrapTable, jbeamHook.origTable = nil, nil
  end
  jbeamHook.ts = nil
  local jio = jbeamHook.jio
  if not jio then return true end
  if jio.getPart == jbeamHook.wrapGetPart and jbeamHook.origGetPart then
    jio.getPart = jbeamHook.origGetPart
    jbeamHook.wrapGetPart, jbeamHook.origGetPart = nil, nil
  end
  if jio.getAvailableParts == jbeamHook.wrapAvailable and jbeamHook.origAvailable then
    jio.getAvailableParts = jbeamHook.origAvailable
    jbeamHook.wrapAvailable, jbeamHook.origAvailable = nil, nil
  end
  jbeamHook.jio = nil
  return true
end

function M.jbeamPartHookStatus()
  local jio = jbeamHook.jio
  return {
    installed = jbeamHook.hooks ~= nil,
    wrapped = jio ~= nil and jio.getPart == jbeamHook.wrapGetPart,
    tableWrapped = jbeamHook.ts ~= nil and jbeamHook.ts.process == jbeamHook.wrapTable,
    errors = jbeamHook.errors, lastError = jbeamHook.lastError,
  }
end

-- Empty the jbeam loader's in-memory bundle cache so the next spawn or reload of an
-- unchanged config is rebuilt with (or without) our slot. loader.onFileChanged ignores its
-- arguments and only clears the caches.
-- [unverified: require("jbeam/loader").onFileChanged, vanilla 0.40.6 jbeam/loader.lua]
function M.clearVehicleBundleCache()
  local ok, loader = pcall(require, "jbeam/loader")
  if not ok or type(loader) ~= "table" or type(loader.onFileChanged) ~= "function" then
    return false, "jbeam/loader unavailable: " .. tostring(loader)
  end
  local callOk, err = pcall(loader.onFileChanged, "", "")
  if not callOk then
    return false, tostring(err)
  end
  return true
end

-- Serialise a plain Lua value (numbers, strings, booleans, nil, nested tables
-- with string or number keys) as a Lua literal for queueLua chunks.
function M.literal(value, depth)
  depth = depth or 0
  local t = type(value)
  if t == "number" then
    if value ~= value then return "0/0" end
    if value == math.huge then return "math.huge" end
    if value == -math.huge then return "-math.huge" end
    return string.format("%.17g", value)
  elseif t == "string" then
    return string.format("%q", value)
  elseif t == "boolean" or t == "nil" then
    return tostring(value)
  elseif t == "table" then
    assert(depth < 8, "literal: table too deep")
    local keys = {}
    for k in pairs(value) do
      keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local parts = {}
    for _, k in ipairs(keys) do
      local key
      if type(k) == "string" and k:match("^[%a_][%w_]*$") then
        key = k
      else
        key = "[" .. M.literal(k, depth + 1) .. "]"
      end
      parts[#parts + 1] = key .. "=" .. M.literal(value[k], depth + 1)
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  error("literal: cannot serialise a " .. t)
end

-- Call `fnPath` (e.g. "pog_driver.command") inside the vehicle VM with literal args,
-- only if that extension is loaded there.
function M.callVehicleExtension(id, extension, fn, ...)
  local args = {}
  for i = 1, select("#", ...) do
    args[i] = M.literal((select(i, ...)))
  end
  local chunk = string.format("if %s then %s.%s(%s) end", extension, extension, fn, table.concat(args, ","))
  return M.queueLua(id, chunk)
end

-- World ------------------------------------------------------------------------------------------

-- The road graph: map.getMap() with .nodes. [verified, instant]
function M.roadGraph()
  local ok, graph = callGlobal("map.getMap")
  if ok and type(graph) == "table" then
    return graph
  end
  return nil, graph
end

-- Closest road to `pos`: node1, node2, distance. Takes a plain table and converts it
-- (M0 bug 1: the call needs a vec3). [verified, 0.01 ms]
function M.closestRoad(pos)
  local v = vec3(pos)
  if not v then
    return nil
  end
  local ok, n1, n2, dist = callGlobal("map.findClosestRoad", v)
  if not ok or n1 == nil then
    return nil
  end
  return n1, n2, dist
end

-- Static-geometry ray from `from` towards `to`. Returns the hit distance (nil if
-- clear) and the ray length. Vehicles are NOT reliably hit. [verified, 7 us/ray]
function M.castRay(from, to)
  local dx, dy, dz = to.x - from.x, to.y - from.y, to.z - from.z
  local len = math.sqrt(dx * dx + dy * dy + dz * dz)
  if len < 1e-6 then
    return nil, 0
  end
  local ok, hit = callGlobal("castRayStatic", vec3(from), vec3({ x = dx / len, y = dy / len, z = dz / len }), len)
  if ok and type(hit) == "number" and hit < len then
    return hit, len
  end
  return nil, len
end

-- Ground height under `pos`: casts down from `above` metres over it, `depth` metres.
-- Returns z, or nil if nothing was hit. [verified ray; ground use unverified]
function M.groundZ(pos, above, depth)
  above, depth = above or 5, depth or 50
  local from = { x = pos.x, y = pos.y, z = pos.z + above }
  local hit = M.castRay(from, { x = pos.x, y = pos.y, z = pos.z + above - depth })
  if hit then
    return from.z - hit
  end
  return nil
end

-- Is it night in the level? core_environment.getLightState().isNight, else the time of day
-- (0 = noon, 0.5 = midnight; night between about 0.23 and 0.79). Returns true/false and the call that
-- answered ("getLightState" or "getTimeOfDay"), or nil if unknown. [unverified: atlas 0.40.5 core/environment]
local NIGHT_FROM, NIGHT_TO = 0.23, 0.79
function M.isNight()
  local ok, ls = callGlobal("core_environment.getLightState")
  if ok and type(ls) == "table" and type(ls.isNight) == "boolean" then
    return ls.isNight, "getLightState"
  end
  local okT, tod = callGlobal("core_environment.getTimeOfDay")
  local t = okT and type(tod) == "table" and tonumber(tod.time)
  if t then
    t = t % 1
    return t > NIGHT_FROM and t < NIGHT_TO, "getTimeOfDay"
  end
  return nil
end

-- Camera pose { pos, fwd, fovDeg }. [verified]
function M.camera()
  local okP, p = callGlobal("core_camera.getPosition")
  local okF, f = callGlobal("core_camera.getForward")
  local okV, fov = callGlobal("core_camera.getFovDeg")
  local pos, fwd = okP and xyz(p), okF and xyz(f)
  if not pos or not fwd then
    return nil
  end
  return { pos = pos, fwd = fwd, fovDeg = okV and tonumber(fov) or 60 }
end

--- Camera right and up vectors (core_camera.getRight / getUp, in the 0.40.5 core/camera docs), and where they
-- came from ("camera", or "fallback": a level horizon basis built from forward). [unverified in game]
function M.cameraBasis(fwd)
  local okR, r = callGlobal("core_camera.getRight")
  local okU, u = callGlobal("core_camera.getUp")
  local right, up = okR and xyz(r), okU and xyz(u)
  if right and up then return right, up, "camera" end
  local f = fwd or { x = 0, y = 1, z = 0 }
  local rx, ry = f.y, -f.x
  local l = math.sqrt(rx * rx + ry * ry)
  if l < 1e-6 then rx, ry, l = 1, 0, 1 end
  right = { x = rx / l, y = ry / l, z = 0 }
  up = { x = right.y * f.z - right.z * f.y, y = right.z * f.x - right.x * f.z, z = right.x * f.y - right.y * f.x }
  return right, up, "fallback"
end

--- True if the camera position is inside the player's car (first person): core_camera.isCameraInside
-- (inside the oriented box and within 0.6 m of an inside camera's viewpoint).
-- The game answers 1 or 0, not a boolean [verified in game Lua 0.40.6: core/camera.lua isCameraInside,
-- "return isInsideBasedOnCameras(...) and 1 or 0"; unverified in game]. Reading that 0 as a Lua truth value
-- made this true in every view until 2026-12-10: the mod never knew the camera had left the car.
function M.cameraInside(pos)
  local ok, inside = callGlobal("core_camera.isCameraInside", 0, vec3(pos))
  return ok and (inside == 1 or inside == true) or false
end

--- True if the main view looks out of a seat of the player's car (first person). Decided by the active camera
-- mode when the game names one: "driver" and the seat cameras "occupant.*" are first person, every other mode
-- (orbit, onboard.hood, chase, relative, pog_gapcam ...) is not. Only without a name does the position decide
-- (cameraInside). Greyson 2026-12-10: with the head turned out of the window in the driver view, the game's
-- inside test (car box + 0.6 m from an inside camera's eye) said "outside" and the gun was put away.
-- [verified in game Lua 0.40.6 core/camera.lua: getActiveCamName returns the mode name, "driver" for
-- onboard.driver, "occupant.<x>" for seats; unverified in game]
local FIRST_PERSON_CAMERA = "driver"
local SEAT_CAMERA_PATTERN = "^occupant%."
function M.firstPersonView(pos)
  local name = M.activeCameraName()
  if name then return name == FIRST_PERSON_CAMERA or name:find(SEAT_CAMERA_PATTERN) ~= nil end
  return M.cameraInside(pos)
end

--- Fade one mesh of a car: obj:setMeshAlpha(alpha, meshName) ('' = whole car), the call vanilla
-- gameplay/traffic.lua and core/vehicleActivePooling.lua make. [verified in game Lua 0.40.6; per-mesh
-- names unverified in game]
function M.setMeshAlpha(id, alpha, mesh)
  local veh = M.getVehicle(id)
  if not veh then return false, "no vehicle " .. tostring(id) end
  local ok, err = pcall(function() veh:setMeshAlpha(alpha, mesh or "") end)
  return ok, ok and nil or tostring(err)
end

-- Vanilla police and traffic -------------------------------------------------------------------

-- [verified] gameplay_police.enabled; returns nil if the module is missing.
function M.vanillaPoliceEnabled()
  local police = global("gameplay_police")
  if type(police) ~= "table" then
    return nil
  end
  return police.enabled
end

function M.setVanillaPoliceEnabled(enabled)
  local police = global("gameplay_police")
  if type(police) ~= "table" then
    return false, "gameplay_police missing"
  end
  police.enabled = enabled
  return true
end

-- [verified] Copy of the pursuit variables, or nil.
function M.pursuitVars()
  local ok, vars = callGlobal("gameplay_police.getPursuitVars")
  if not ok then
    ok, vars = callGlobal("gameplay_police.getPoliceVars")
  end
  if not ok or type(vars) ~= "table" then
    return nil
  end
  local copy = {}
  for k, v in pairs(vars) do
    copy[k] = v
  end
  return copy
end

-- [verified] Merge `vars` into the pursuit variables.
function M.setPursuitVars(vars)
  local ok, err = callGlobal("gameplay_police.setPursuitVars", vars)
  if not ok then
    return false, err
  end
  return true
end

-- [verified] Traffic table by vehicle id (roleName, ignorePursuit, ...), or nil.
function M.trafficData()
  local ok, data = callGlobal("gameplay_traffic.getTrafficData")
  return (ok and type(data) == "table") and data or nil
end

-- Ids of vanilla traffic cars (AI and the player's, as gameplay_traffic lists them), or {}.
-- [verified: getTrafficData; the player's car is in it per atlas 0.40.5 gameplay/traffic.lua]
function M.trafficIds()
  local data = M.trafficData()
  local ids = {}
  for id in pairs(data or {}) do
    if type(id) == "number" then ids[#ids + 1] = id end
  end
  table.sort(ids)
  return ids
end

M.TRAFFIC_ACTIONS = { flee = "fleePostCrash", pullOver = "pullOver" }

-- Make a vanilla traffic car react the way vanilla traffic reacts to a crash: "flee" sets the role's target
-- and runs its "fleePostCrash" action, "pullOver" runs the base "pullOver" action; honkS > 0 honks.
-- The role ends the action by itself and goes back to traffic. Returns ok, error.
-- [unverified: traffic vehicle .role, role:setTarget(id), role:setAction(name), vehicle:honkHorn(s) from
-- atlas 0.40.5 gameplay/traffic/baseRole.lua, roles/standard.lua, traffic/vehicle.lua; the actions are
-- called without arguments, which the atlas does not confirm]
function M.trafficReact(id, action, targetId, honkS)
  local data = M.trafficData()
  local tv = data and data[id]
  if type(tv) ~= "table" then
    return false, "not a traffic car"
  end
  local name = M.TRAFFIC_ACTIONS[action]
  if name then
    local role = tv.role
    if type(role) ~= "table" then
      return false, "no traffic role"
    end
    if targetId then
      local ok, err = method(role, "setTarget", targetId)
      if not ok then return false, "setTarget: " .. tostring(err) end
    end
    local ok, err = method(role, "setAction", name)
    if not ok then return false, "setAction: " .. tostring(err) end
  end
  if honkS and honkS > 0 then
    local ok, err = method(tv, "honkHorn", honkS)
    if not ok then return false, "honkHorn: " .. tostring(err) end
  end
  return true
end

-- Remove a vehicle from vanilla traffic (shows it, stops its traffic AI). [unverified]
function M.removeFromTraffic(id)
  local ok, err = callGlobal("gameplay_traffic.removeTraffic", id, true)
  if not ok then
    return false, err
  end
  return true
end

-- Drop a vanilla traffic special-vehicle provider (e.g. "police"), so new traffic
-- spawns none of its vehicles. [unverified]
function M.unregisterTrafficProvider(name)
  local ok, err = callGlobal("gameplay_traffic.unregisterSpecialVehicleProvider", name)
  if not ok then
    return false, err
  end
  return true
end

-- Traffic state: "off", "spawning", "loading", "on", or nil. [unverified]
function M.trafficState()
  local ok, s = callGlobal("gameplay_traffic.getState")
  return ok and s or nil
end

-- UI ---------------------------------------------------------------------------------------------

-- Push an event to UI apps (bridge.events.on(name) in Vue). [verified]
function M.uiTrigger(name, data)
  local ok, err = callGlobal("guihooks.trigger", name, data)
  if not ok then
    return false, err
  end
  return true
end

-- Toast message at the top of the screen. [unverified]
function M.uiMessage(text, seconds, category)
  local ok = callGlobal("ui_message", text, seconds or 5, category or "pog")
  return ok
end

-- Files (paths are relative to the BeamNG user folder) -------------------------------------------

-- [verified]
function M.readJson(path)
  local ok, data = callGlobal("jsonReadFile", path)
  if not ok then
    return nil, data
  end
  return data
end

-- [verified] (pretty-printed). compact = true writes it on one line: the same call with pretty = false
-- [unverified in game: the third argument is `pretty`; atlas 0.40.5 common/utils.md:
--  jsonWriteFile(filename, obj, pretty, numberPrecision, atomicWrite)]
function M.writeJson(path, data, compact)
  local ok, err = callGlobal("jsonWriteFile", path, data, compact ~= true)
  if not ok then
    return false, err
  end
  return true
end

-- Debug drawing (debug overlay only) [unverified signatures] ---------------------------------------

local drawFailures = {}

local function color(c, ctorName)
  -- In game ColorF/ColorI are not plain functions: the type check made every colour nil, so
  -- each debugDrawer call failed with "expect userdata, got nil" (first in-game M1 run).
  if type(c) ~= "table" then
    c = { 1, 1, 1, 1 } -- a wrong argument (a boolean once) must not raise inside a draw task
  end
  local ctor = global(ctorName or "ColorF")
  if ctor == nil then
    return nil
  end
  local ok, v
  if ctorName == "ColorI" then
    ok, v = pcall(ctor, math.floor(c[1] * 255), math.floor(c[2] * 255), math.floor(c[3] * 255),
      math.floor((c[4] or 1) * 255))
  else
    ok, v = pcall(ctor, c[1], c[2], c[3], c[4] or 1)
  end
  return ok and v or nil
end

local function draw(name, ...)
  if drawFailures[name] then
    return false
  end
  local ok, err = method(global("debugDrawer"), name, ...)
  if not ok then
    drawFailures[name] = err
    warn("debugDrawer:%s failed, overlay will skip it: %s", name, tostring(err))
  end
  return ok
end

-- colours are { r, g, b, a } in 0..1
-- Solid triangle through the vanilla FFI wrapper utils/debugDraw (packed colour from the global color(),
-- depth tested). [verified run 8: car hole shapes show; signature drawTriSolid(posA, posB, posC, packedCol,
-- useZ) from atlas 0.40.5 common/utils/debugDraw.lua] Colours are cached per rgba table and the three
-- vec3 are reused (fields set in place) [unverified: in-place vec3 field writes], which cut the per-triangle
-- garbage that made many holes lag (run 8).
local debugDraw = nil
local triColours = setmetatable({}, { __mode = "k" }) -- rgba table -> packed colour (looks are constant tables)
local triScratch -- three vec3 reused for every triangle: the draw call copies them

local function fillScratch(a, b, c)
  local pa, pb, pc = triScratch[1], triScratch[2], triScratch[3]
  pa.x, pa.y, pa.z = a.x, a.y, a.z
  pb.x, pb.y, pb.z = b.x, b.y, b.z
  pc.x, pc.y, pc.z = c.x, c.y, c.z
end

local function drawTriNow(a, b, c, col)
  if triScratch and not pcall(fillScratch, a, b, c) then
    triScratch = false -- vec3 fields not writable here: a fresh vec3 per corner from now on
    warn("drawTriSolid: vec3 fields not writable, allocating per triangle")
  end
  if triScratch then
    debugDraw.drawTriSolid(triScratch[1], triScratch[2], triScratch[3], col, true)
  else
    debugDraw.drawTriSolid(vec3(a), vec3(b), vec3(c), col, true)
  end
end

function M.drawTriSolid(a, b, c, rgba)
  if drawFailures.triSolid then
    return false
  end
  if debugDraw == nil then
    local ok, mod = pcall(require, "utils/debugDraw")
    debugDraw = (ok and type(mod) == "table") and mod or false
  end
  local pack = global("color")
  if not debugDraw or type(debugDraw.drawTriSolid) ~= "function" or type(pack) ~= "function" then
    drawFailures.triSolid = "utils/debugDraw.drawTriSolid or color() missing"
    warn("drawTriSolid unavailable: %s", drawFailures.triSolid)
    return false
  end
  local col = triColours[rgba]
  if col == nil then
    local okC
    okC, col = pcall(pack, math.floor(rgba[1] * 255), math.floor(rgba[2] * 255), math.floor(rgba[3] * 255),
      math.floor((rgba[4] or 1) * 255))
    if not okC then
      drawFailures.triSolid = tostring(col)
      return false
    end
    triColours[rgba] = col
  end
  if triScratch == nil then
    local o = { x = 0, y = 0, z = 0 }
    triScratch = { vec3(o), vec3(o), vec3(o) }
  end
  local ok, err = pcall(drawTriNow, a, b, c, col)
  if not ok then
    drawFailures.triSolid = tostring(err)
    warn("drawTriSolid failed, car holes will not show: %s", tostring(err))
  end
  return ok
end

function M.drawSphere(pos, radius, rgba)
  return draw("drawSphere", vec3(pos), radius, color(rgba))
end

function M.drawLine(a, b, rgba)
  return draw("drawLine", vec3(a), vec3(b), color(rgba))
end

function M.drawText(pos, text, rgba, background)
  local str = global("String")
  local s = text
  if str ~= nil then
    local ok, v = pcall(str, text)
    s = ok and v or text
  end
  return draw("drawTextAdvanced", vec3(pos), s, color(rgba), true, false,
    color(background or { 0, 0, 0, 0.6 }, "ColorI"))
end

function M.drawFailures()
  return drawFailures
end

-- Live bounding box (added for the police driver) --------------------------------------------

-- The vehicle's current box: { center = {x,y,z}, length, width, height }. Unlike
-- dimensions() (spawn box), this follows the car as it moves, so it works for the player.
-- The half extents are box-local with an unknown axis order; length and width are taken
-- as the largest and middle extent (cars are longer than wide and wider than tall;
-- confirmed in game by the M1 run sheet). [unverified: be:getObjectOOBBCenterXYZ (present in M0),
-- be:getObjectOOBBHalfExtentsXYZ, atlas 0.40.5 cpp.md]
function M.liveBox(id)
  local be = global("be")
  local okC, cx, cy, cz = method(be, "getObjectOOBBCenterXYZ", id)
  if not okC or type(cx) ~= "number" or type(cy) ~= "number" or type(cz) ~= "number" then
    return nil, "getObjectOOBBCenterXYZ: " .. tostring(cx)
  end
  local okE, ex, ey, ez = method(be, "getObjectOOBBHalfExtentsXYZ", id)
  if not okE or type(ex) ~= "number" or type(ey) ~= "number" or type(ez) ~= "number" then
    return nil, "getObjectOOBBHalfExtentsXYZ: " .. tostring(ex)
  end
  local e = { math.abs(ex), math.abs(ey), math.abs(ez) }
  table.sort(e)
  return { center = { x = cx, y = cy, z = cz }, length = 2 * e[3], width = 2 * e[2], height = 2 * e[1] }
end

-- Weapons (bullet system) -----------------------------------------------------------------------

-- Like callGlobal, but engine bindings may be callable userdata/tables (the ColorF lesson
-- from the first in-game M1 run), so anything non-nil is tried with pcall.
local function callAny(path, ...)
  local fn = global(path)
  if fn == nil then
    return false, "missing " .. path
  end
  local results = { pcall(fn, ...) }
  if not results[1] then
    return false, tostring(results[2])
  end
  return true, results[2], results[3], results[4]
end

--- Oriented bounding box of an object: { center, axes = {unit x3}, half = {h1, h2, h3} }.
-- be:getObjectOOBBCenterXYZ(id) and be:getObjectOOBBHalfAxisXYZ(id, 0..2) (half-axis vectors).
-- [unverified in game; signature from freeroam/crashCamMode.lua (0.40.6)]
function M.objectBox(id)
  local be = global("be")
  local okC, cx, cy, cz = method(be, "getObjectOOBBCenterXYZ", id)
  if not okC or type(cx) ~= "number" or type(cy) ~= "number" or type(cz) ~= "number" then
    return nil, "getObjectOOBBCenterXYZ: " .. tostring(cx)
  end
  local box = { center = { x = cx, y = cy, z = cz }, axes = {}, half = {} }
  for i = 0, 2 do
    local ok, x, y, z = method(be, "getObjectOOBBHalfAxisXYZ", id, i)
    if not ok or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
      return nil, "getObjectOOBBHalfAxisXYZ: " .. tostring(x)
    end
    local l = math.sqrt(x * x + y * y + z * z)
    if l < 1e-6 then
      return nil, "degenerate box"
    end
    box.axes[i + 1] = { x = x / l, y = y / l, z = z / l }
    box.half[i + 1] = l
  end
  return box
end

--- Static world hit with its surface normal, between two points: global castRay(origin,
-- target, includeTerrain, renderGeometry) from ge_utils.lua -> { pt, norm }. Returns
-- { pos, normal, dist } or nil. Slower than castRayStatic: only used to refine a known hit.
-- [unverified in game; signature verified in ge_utils.lua (0.40.6)]
function M.castRaySurface(from, to, includeTerrain)
  local ok, res = callAny("castRay", vec3(from), vec3(to), includeTerrain ~= false, false)
  if not ok or type(res) ~= "table" or res.pt == nil then
    return nil
  end
  local pos, normal = xyz(res.pt), xyz(res.norm)
  if not pos then
    return nil
  end
  local dx, dy, dz = pos.x - from.x, pos.y - from.y, pos.z - from.z
  return { pos = pos, normal = normal, dist = math.sqrt(dx * dx + dy * dy + dz * dz) }
end

--- World positions of some nodes of a car, read from GE: veh:getNodeAbsPosition(cid).
-- Returns a list matching cids (nil entries for failures) or nil if the car is gone.
-- [unverified in game; method listed on BeamNGVehicle in the 0.40.5 atlas]
function M.nodePositions(id, cids)
  local veh = M.getVehicle(id)
  if not veh then
    return nil
  end
  local out = {}
  for i, cid in ipairs(cids) do
    local ok, p = method(veh, "getNodeAbsPosition", cid)
    out[i] = ok and xyz(p) or nil
  end
  return out
end

--- Simulation time scale and whether physics runs (be:getSimulationTimeScale,
-- be:getPhysicsRunning). Missing calls count as 1 and running. [unverified]
function M.simTime()
  local be = global("be")
  local okS, scale = method(be, "getSimulationTimeScale")
  local okR, running = method(be, "getPhysicsRunning")
  scale = (okS and type(scale) == "number") and scale or 1
  if okR and running == false then
    return scale, false
  end
  return scale, true
end

--- Draw one decal for this frame only: Engine.Render.DynamicDecalMgr.addDecal(data) with
-- { texture, position, normal, forwardVec, scale (vec3), color (ColorF), fadeStart, fadeEnd },
-- the call editor/vizHelper.lua makes every frame. d = { texture, pos, normal, forward,
-- size (m), rgba = {r,g,b,a}, fadeStart, fadeEnd }. [unverified in game; on cars: unknown]
function M.drawDecal(d)
  local fn = global("Engine.Render.DynamicDecalMgr.addDecal")
  if fn == nil then
    return false, "missing DynamicDecalMgr.addDecal"
  end
  local c = d.rgba or { 1, 1, 1, 1 }
  local col = color({ c[1] or c.r or 1, c[2] or c.g or 1, c[3] or c.b or 1, c[4] or c.a or 1 }, "ColorF")
  local data = {
    texture = d.texture, position = vec3(d.pos), normal = vec3(d.normal), forwardVec = vec3(d.forward),
    scale = vec3({ x = d.size, y = d.size, z = d.depth or d.size }), color = col,
    fadeStart = d.fadeStart or 60, fadeEnd = d.fadeEnd or 80,
  }
  local ok, err = pcall(fn, data)
  if not ok then
    drawFailures.decal = (drawFailures.decal or 0) + 1
    return false, tostring(err)
  end
  return true
end

-- Particle emitters live in the adapter so systems only see handles.
local emitters, nextEmitter = {}, 0

--- One-shot particle emitter at pos: createObject("ParticleEmitterNode") with field
-- emitter = name ("BNGP_<n>") and dataBlock, registered and added to MissionGroup (the
-- pattern of flowgraph/nodes/scene/particleEmitter.lua). Returns a handle or nil, err.
-- [unverified in game]
function M.spawnEmitter(emitterName, pos, dataBlock)
  local okC, object = callAny("createObject", "ParticleEmitterNode")
  if not okC or object == nil then
    return nil, "createObject: " .. tostring(object)
  end
  nextEmitter = nextEmitter + 1
  local ok, err = pcall(function()
    object:setPosition(vec3(pos))
    object:setField("rotation", 0, "1 0 0 0")
    object:setField("emitter", 0, emitterName)
    object:setField("dataBlock", 0, dataBlock or "lightExampleEmitterNodeData1")
    object.canSave = false
    object:registerObject("pog_fx_" .. nextEmitter)
    local tree = global("scenetree")
    local group = tree and tree.MissionGroup
    if group then
      group:addObject(object.obj or object)
    end
  end)
  if not ok then
    pcall(function() object:delete() end)
    return nil, tostring(err)
  end
  emitters[nextEmitter] = object
  return nextEmitter
end

--- Reuse an emitter: move it and show or hide it (obj:setPosition, obj.hidden as
-- flowgraph/nodes/scene/particleEmitter.lua does). Creating an emitter per hit cost 3-40 ms
-- spikes in the first in-game run; a pool of hidden emitters avoids that.
-- [spawnEmitter seen working in game (dust/sparks); move/hide unverified in game]
function M.moveEmitter(handle, pos)
  local object = emitters[handle]
  if object == nil then
    return false, "no emitter " .. tostring(handle)
  end
  local ok, err = pcall(function() object:setPosition(vec3(pos)) end)
  return ok, ok and nil or tostring(err)
end

--- Start or stop emission. The second in-game run showed that obj.hidden alone does NOT stop a
-- ParticleEmitterNode: hidden pool emitters kept puffing dust and sparks where they last fired.
-- ParticleEmitterNode:setActive is in the 0.40.5 method list (beamng-lua-atlas cpp.md); the
-- Torque field "active" is set as well in case setActive is a different (GameBase) toggle.
-- [unverified] Callers also park stopped emitters underground, so a no-op here stays invisible.
function M.setEmitterActive(handle, active)
  local object = emitters[handle]
  if object == nil then
    return false, "no emitter " .. tostring(handle)
  end
  local on = active and true or false
  local okA, errA = pcall(function() object:setActive(on) end)
  local okF = pcall(function() object:setField("active", 0, on and "1" or "0") end)
  if okA or okF then return true end
  return false, tostring(errA)
end

function M.setEmitterHidden(handle, hidden)
  local object = emitters[handle]
  if object == nil then
    return false, "no emitter " .. tostring(handle)
  end
  local ok, err = pcall(function() object.hidden = hidden and true or false end)
  return ok, ok and nil or tostring(err)
end

function M.deleteEmitter(handle)
  local object = emitters[handle]
  emitters[handle] = nil
  if object == nil then
    return false
  end
  return (pcall(function() object:delete() end))
end

function M.emitterCount()
  local n = 0
  for _ in pairs(emitters) do n = n + 1 end
  return n
end

--- What is under the mouse: global cameraMouseRayCast() -> { pos, normal, objectId, distance }
-- or nil. [unverified in game; fields verified in editor/vizHelper.lua]
function M.mouseHit()
  local ok, hit = callAny("cameraMouseRayCast")
  if not ok or type(hit) ~= "table" or hit.pos == nil then
    return nil
  end
  local objectId
  if hit.object then
    local okId, idv = method(hit.object, "getId")
    objectId = okId and idv or nil
  end
  return { pos = xyz(hit.pos), normal = xyz(hit.normal), objectId = objectId, distance = hit.distance }
end

--- The mouse cursor in the game window: { x, y, w, h } in client pixels (x, y from the top left corner, w, h the
-- client size), or nil when there is no usable cursor (no Canvas, hidden = the game reports -1, -1, or outside
-- the client area). The same calls the game's own cursor aim for car triggers makes: Canvas getCursorPosXY
-- (screen pixels), getWindowClientSizeXY and clientToScreenXY(Point2I(0, 0)) for the client origin.
-- [verified in game Lua 0.40.6: core/vehicleTriggers.lua getCursorClientXY; unverified in game]
local HIDDEN_CURSOR = -1
local IMGUI_NO_MOUSE_POS = -1e5 -- imgui reports -FLT_MAX while it has no mouse position
local cursorHiddenByMod = false -- M.cursorHidden: the mod hid the game's pointer

-- imgui's mouse position in client pixels (the game's editor reads it while it hides the pointer:
-- editor/ezObjectSelect/modalOperatorCommon.lua drawInteractionHint), or nil.
local function imguiMouse()
  local im = global("ui_imgui")
  if type(im) ~= "table" then return nil end
  local ok, mx, my = pcall(function()
    local m, vp = im.GetMousePos(), im.GetMainViewport()
    return m.x - (vp and vp.Pos and vp.Pos.x or 0), m.y - (vp and vp.Pos and vp.Pos.y or 0)
  end)
  if not ok or not mx or mx < IMGUI_NO_MOUSE_POS or my < IMGUI_NO_MOUSE_POS then return nil end
  return mx, my
end

function M.cursor()
  local okC, canvas = callGlobal("scenetree.findObject", "Canvas")
  if not okC or canvas == nil then return nil end
  local okP, x, y = method(canvas, "getCursorPosXY")
  local okS, w, h = method(canvas, "getWindowClientSizeXY")
  x, y, w, h = tonumber(x), tonumber(y), tonumber(w), tonumber(h)
  if not (okP and okS and x and y and w and h) or w <= 0 or h <= 0 then return nil end
  if x == HIDDEN_CURSOR and y == HIDDEN_CURSOR then
    -- the window may stop reporting a pointer the mod itself hid: imgui still tracks the mouse
    if not cursorHiddenByMod then return nil end
    local mx, my = imguiMouse()
    if not mx or mx < 0 or my < 0 or mx > w or my > h then return nil end
    return { x = mx, y = my, w = w, h = h }
  end
  -- Point2I is an engine class (a callable table or a function): call it under pcall whatever its type.
  -- Without it the client origin is taken as the screen's corner (right in borderless / fullscreen).
  local ox, oy = 0, 0
  local okPt, origin = pcall(function() return global("Point2I")(0, 0) end)
  if okPt and origin ~= nil then
    local okO, cx, cy = method(canvas, "clientToScreenXY", origin)
    if okO and tonumber(cx) and tonumber(cy) then ox, oy = tonumber(cx), tonumber(cy) end
  end
  local lx, ly = x - ox, y - oy
  if lx < 0 or ly < 0 or lx > w or ly > h then return nil end
  return { x = lx, y = ly, w = w, h = h }
end

--- Hide (true) or show (false) the game's own mouse pointer over the 3D view (Greyson 2026-12-11: with the gun
-- out in third person the crosshair is the pointer; the normal pointer only over HUD apps). Shows it again only
-- if the mod hid it; hides it again if the game showed it meanwhile (a menu closed). Safe to call every frame.
-- Returns true, or false and a reason. Canvas setCursorVisible / getCursorVisible.
-- [verified in game Lua 0.40.6: client/canvas.lua showCursor / hideCursor, editor/ezObjectSelect/
-- modalOperatorCommon.lua setInteractionCursorHidden; unverified in game]
function M.cursorHidden(hide)
  local okC, canvas = callGlobal("scenetree.findObject", "Canvas")
  if not okC or canvas == nil then return false, "no Canvas" end
  if hide then
    local okV, visible = method(canvas, "getCursorVisible")
    if cursorHiddenByMod and okV and visible == false then return true end
    if cursorHiddenByMod and not okV then return true end
    local ok, err = method(canvas, "setCursorVisible", false)
    if not ok then return false, tostring(err) end
    cursorHiddenByMod = true
    return true
  end
  if not cursorHiddenByMod then return true end
  cursorHiddenByMod = false
  local ok, err = method(canvas, "setCursorVisible", true)
  if not ok then return false, tostring(err) end
  return true
end

--- Is the right mouse button down? ui_imgui.IsMouseDown(1), as editor/vizHelper.lua:107 reads it. nil when imgui
-- cannot say. [verified in game Lua 0.40.6; unverified in game: whether imgui sees the button over the 3D view]
function M.rightMouseDown()
  local im = global("ui_imgui")
  if type(im) ~= "table" then return nil end
  local ok, down = pcall(function() return im.IsMouseDown(1) end)
  if not ok then return nil end
  return down == true
end

--- When and how the player last turned the camera: { agoS, by } with by = "relative" (mouse) or "absolute"
-- (pad, keys), or nil. core_camera.timeSinceLastRotation() (ms, wall clock) and getLastCameraMovementType().
-- [verified in game Lua 0.40.6: core/cameraInput.lua, re-exported by core/camera.lua; unverified in game]
function M.cameraTurn()
  local okT, ms = callGlobal("core_camera.timeSinceLastRotation", 0)
  if not okT or tonumber(ms) == nil then return nil end
  local okB, by = callGlobal("core_camera.getLastCameraMovementType")
  return { agoS = tonumber(ms) / 1000, by = okB and by or nil }
end

--- Repair a car the vanilla way: veh:requestReset(RESET_PHYSICS) then veh:resetBrokenFlexMesh(), the calls
-- the flowgraph "Reset Vehicle" node makes (atlas 0.40.5, flowgraph/nodes/vehicle/beamstate/reset). The car
-- returns to its initial state, so place it again afterwards. Returns true, or false and a reason.
-- [unverified in game]
function M.resetVehicle(id)
  local veh = M.getVehicle(id)
  if veh == nil then
    return false, "no vehicle"
  end
  local mode = global("RESET_PHYSICS")
  if mode == nil then
    return false, "missing RESET_PHYSICS"
  end
  local ok, err = method(veh, "requestReset", mode)
  if not ok then
    return false, err
  end
  method(veh, "resetBrokenFlexMesh")
  return true
end

--- Run a chunk in a car's VM, loading a vehicle extension first if it is not there yet.
function M.callVehicleExtensionEnsure(id, extension, fn, ...)
  local args = {}
  for i = 1, select("#", ...) do
    args[i] = M.literal((select(i, ...)))
  end
  local chunk = string.format("if not %s then extensions.load(%q) end if %s then %s.%s(%s) end",
    extension, extension, extension, extension, fn, table.concat(args, ","))
  return M.queueLua(id, chunk)
end

--- Non-positional one-shot sound in GE: Engine.Audio.playOnce('AudioGui', event, {volume, pitch}), the call
-- gameplay/drift/sounds.lua and flowgraph/nodes/audio/playOnce.lua make. Callers scale the volume by distance.
-- [unverified in game; call verified in game Lua 0.40.6]
function M.playSound2D(event, volume, pitch)
  local ok, err = callAny("Engine.Audio.playOnce", "AudioGui", event, { volume = volume or 1, pitch = pitch or 1 })
  if not ok then
    return false, err
  end
  return true
end

--- One-shot sound at a world position: Engine.Audio.playOnce('AudioGui', fileOrEvent, {position, volume, pitch}),
-- the call vanilla editor/audioEventsList.lua makes to preview a sound at the player car ({position = vec3});
-- files work like events (ui/ambientSound.lua plays .ogg paths through playOnce). For sounds with no car to come
-- from (firing squad shooters). [verified in game Lua 0.40.6: call and position field; unverified in game:
-- whether the AudioGui channel places the sound in 3D, so callers also scale the volume by distance]
-- channel (optional): the sound description to play it with, default "AudioGui". "AudioDefault3D" is the 3D
-- description vehicle sounds are made with (vehicle sounds.lua createSFXSource(file, "AudioDefault3D", ...));
-- whether GE's playOnce accepts it is [unverified] (weapons.worldSound "channel3d", the sound direction test).
function M.playSoundAt(fileOrEvent, pos, volume, pitch, channel)
  local ok, err = callAny("Engine.Audio.playOnce", channel or "AudioGui", fileOrEvent,
    { position = vec3(pos), volume = volume or 1, pitch = pitch or 1 })
  if not ok then
    return false, err
  end
  if err == nil then return false, "playOnce returned nil" end -- editor/audioEventsList.lua:155 checks this too
  return true
end

--- Set one of the game's global audio parameters: Engine.Audio.getGlobalParams():setParameterValue(name, value),
-- the calls core/sounds.lua:33-37 makes every frame (g_GameAudioBlur 0/1 muffles the game's sound under the
-- mission screens; g_CamOnboard, c_CabinFilterReverbStrength). core_sounds writes its values in onPreRender, so
-- a value of ours must be written after it each frame (scheduler.onRender). [verified in game Lua 0.40.6;
-- unverified in game: whether values between 0 and 1 blur partly]
function M.setAudioParam(name, value)
  local ok, params = callAny("Engine.Audio.getGlobalParams")
  if not ok then return false, params end
  if params == nil then return false, "no global audio parameters" end
  local okSet, err = method(params, "setParameterValue", name, value)
  if not okSet then return false, err end
  return true
end

-- Scene props: visual-only models, lights and sound sources (the police helicopter) -------------

-- Props live in the adapter so systems only see handles. { object, id, class }
local props, nextProp = {}, 0

local function keepProp(object, class)
  nextProp = nextProp + 1
  local okId, id = method(object, "getId")
  props[nextProp] = { object = object, id = okId and id or nil, class = class }
  return nextProp
end

-- The prop's engine object, or nil when it is gone (a level change destroys scene objects; ui/arrowGPS.lua
-- re-checks scenetree.findObjectById every frame for the same reason).
local function propObject(handle)
  local prop = props[handle]
  if not prop then return nil end
  if prop.id ~= nil then
    local ok, found = callGlobal("scenetree.findObjectById", prop.id)
    if ok and found == nil then
      props[handle] = nil
      return nil
    end
  end
  return prop.object
end

local function uniqueName(base)
  local ok, name = callGlobal("Sim.getUniqueName", base)
  if ok and type(name) == "string" and name ~= "" then return name end
  return string.format("%s_%d", base, nextProp + 1)
end

--- Load a materials file. A mod's /art materials are NOT loaded by the game itself: the startup scan of art/
-- (client/init.lua loadDirRec) runs before mods are mounted, and a level load only reads the level's folder.
-- loadJsonMaterialsFile(path) is what main.lua loadDirRec and core/vehicle/manager.lua:44 call.
-- [verified in game Lua 0.40.6; unverified in game]
function M.loadMaterials(path)
  local ok, err = callGlobal("loadJsonMaterialsFile", path)
  if not ok then return false, err end
  return true
end

--- A visual-only model: a TSStatic with no collision and no decals on it, hidden until it is first moved.
-- The pattern of ui/arrowGPS.lua:76-88 (createObject('TSStatic'), shapeName, useInstanceRenderData, dynamic,
-- collisionType/decalType "None", canSave false, registerObject(Sim.getUniqueName(..)), hidden).
-- Returns a handle or nil, err. [verified in game Lua 0.40.6; unverified in game]
function M.spawnModel(shapePath, name)
  local okC, object = callAny("createObject", "TSStatic")
  if not okC or object == nil then
    return nil, "createObject: " .. tostring(object)
  end
  local ok, err = pcall(function()
    object:setField("shapeName", 0, shapePath)
    object.useInstanceRenderData = true
    object.dynamic = true
    object:setField("collisionType", 0, "None")
    object:setField("decalType", 0, "None")
    object.canSave = false
    object:registerObject(uniqueName(name or "pog_model"))
    object.hidden = true
  end)
  if not ok then
    pcall(function() object:delete() end)
    return nil, tostring(err)
  end
  return keepProp(object, "TSStatic")
end

--- Hide a model (obj.hidden, as spawnModel leaves it); moveModel shows it again. Kept hidden rather than deleted,
-- a model's shape stays loaded: deleting the last one frees it and the next one imports the .dae again (about
-- 80 ms each time the helicopter came, his 2026-12-11 log). [verified in game Lua 0.40.6 (ui/arrowGPS.lua
-- obj.hidden); unverified in game]
function M.hideModel(handle)
  local object = propObject(handle)
  if object == nil then return false, "no model " .. tostring(handle) end
  local ok, err = pcall(function() object.hidden = true end)
  return ok, ok and nil or tostring(err)
end

--- Place a model: position, the direction its nose (+Y) points and its up vector. The rotation is the game's
-- own quatFromDir(dir, up) passed unchanged to setPosRot(x, y, z, qx, qy, qz, qw), as ui/arrowGPS.lua:173-175
-- and core/groundMarkerArrows.lua:190/285 do every frame. Shows the model. [verified in game Lua 0.40.6;
-- unverified in game]
function M.moveModel(handle, pos, fwd, up)
  local object = propObject(handle)
  if object == nil then return false, "no model " .. tostring(handle) end
  local okQ, q = callAny("quatFromDir", vec3(fwd), vec3(up or { x = 0, y = 0, z = 1 }))
  if not okQ or q == nil then return false, "quatFromDir: " .. tostring(q) end
  local ok, err = pcall(function()
    object:setPosRot(pos.x, pos.y, pos.z, q.x, q.y, q.z, q.w)
    object.hidden = false
  end)
  return ok, ok and nil or tostring(err)
end

local function setFields(object, fields)
  for key, value in pairs(fields) do
    object:setField(key, 0, type(value) == "boolean" and (value and "true" or "false") or tostring(value))
  end
end

--- A light. class = "SpotLight" | "PointLight"; fields are set as strings with setField, the way
-- util/photomodeFlash.lua:159-187 and editor/toolUtilities/siteLights.lua:110-123 do: range (m), innerAngle and
-- outerAngle (FULL cone, degrees; editor/inspector.lua:2042), color "r g b 1", intensity (candela for a
-- SpotLight, lumens for a PointLight), castShadows, isEnabled, flareType / flareScale (as shipped level lights
-- carry them). Returns a handle or nil, err. [verified in game Lua 0.40.6; unverified in game]
function M.spawnLight(class, fields, name)
  local okC, object = callAny("createObject", class)
  if not okC or object == nil then
    return nil, "createObject: " .. tostring(object)
  end
  local ok, err = pcall(function()
    object.canSave = false
    setFields(object, fields or {})
    object:registerObject(uniqueName(name or "pog_light"))
  end)
  if not ok then
    pcall(function() object:delete() end)
    return nil, tostring(err)
  end
  return keepProp(object, class)
end

--- Change fields of a light (or any prop) and apply them (obj:postApply(), as core/cameraModes/relative.lua
-- :59-61 does after changing isEnabled and intensity). [verified in game Lua 0.40.6; unverified in game]
function M.setPropFields(handle, fields)
  local object = propObject(handle)
  if object == nil then return false, "no prop " .. tostring(handle) end
  local ok, err = pcall(function()
    setFields(object, fields)
    if object.postApply then object:postApply() end
  end)
  return ok, ok and nil or tostring(err)
end

--- Move a light and aim it: its beam shines along its +Y (util/screenshotCreator/lightingSetup.lua:756).
-- setPosition plus the "rotation" field as axis and angle, quatFromDir(dir, up):toTorqueQuat(), exactly as
-- util/photomodeFlash.lua:96-100 and 214-218 do each frame. dir = nil only moves it (PointLight).
-- [verified in game Lua 0.40.6; unverified in game]
function M.aimLight(handle, pos, dir)
  local object = propObject(handle)
  if object == nil then return false, "no light " .. tostring(handle) end
  local ok, err = pcall(function()
    object:setPosition(vec3(pos))
    if dir then
      local up = math.abs(dir.z) > 0.98 and { x = 0, y = 1, z = 0 } or { x = 0, y = 0, z = 1 }
      local rot = global("quatFromDir")(vec3(dir), vec3(up)):toTorqueQuat()
      object:setField("rotation", 0, rot.x .. " " .. rot.y .. " " .. rot.z .. " " .. rot.w)
    end
  end)
  return ok, ok and nil or tostring(err)
end

--- Delete a prop (obj:delete(), ui/arrowGPS.lua:94-96). Safe on a handle that is already gone.
function M.deleteProp(handle)
  local object = propObject(handle)
  props[handle] = nil
  if object == nil then return false end
  return (pcall(function() object:delete() end))
end

--- Is the prop still in the scene?
function M.propAlive(handle)
  return propObject(handle) ~= nil
end

--- Play a sound file once, not positional, and return its source id and length (s) so the caller can change
-- its volume while it plays: Engine.Audio.playOnce('AudioGui', path, {volume, pitch}) returns
-- { sourceId, len } (ui/ambientSound.lua:52-53 plays .ogg paths this way; editor/audioEventsList.lua:151-153
-- reads sourceId). [verified in game Lua 0.40.6; unverified in game]
function M.playSoundFile(path, volume, pitch)
  local ok, res = callAny("Engine.Audio.playOnce", "AudioGui", path, { volume = volume or 1, pitch = pitch or 1 })
  if not ok then return nil, res end
  if type(res) ~= "table" then return nil, "playOnce returned " .. tostring(res) end
  return res.sourceId, res.len
end

--- Volume of a playing source: scenetree.findObjectById(id):setVolume(v), as freeroam/bigMapMode.lua:1064-1067
-- does on a source from createSource. [verified in game Lua 0.40.6 for createSource ids; unverified for
-- playOnce ids and in game]
function M.soundVolume(sourceId, volume)
  if sourceId == nil then return false end
  local ok, source = callGlobal("scenetree.findObjectById", sourceId)
  if not ok or source == nil then return false end
  return (method(source, "setVolume", volume))
end

--- Stop a playing source: stop(-1) then delete(), as editor/audioEventsList.lua:26-29 does.
-- [verified in game Lua 0.40.6; unverified in game]
function M.soundStop(sourceId)
  if sourceId == nil then return false end
  local ok, source = callGlobal("scenetree.findObjectById", sourceId)
  if not ok or source == nil then return false end
  method(source, "stop", -1)
  return (method(source, "delete"))
end

--- A looping 3D sound from a sound FILE that follows a moving object: an SFXEmitter. Vanilla moves 3D sounds
-- exactly this way: core/audioForest.lua:194-204 and core/audioRibbon.lua:93-105 do createObject("SFXEmitter"),
-- Sim.upcast, setTransform(MatrixF(true)), canSave = false, registerObject(unique name), play(), then
-- em:setPosition(vec3) every frame (audioForest.lua:373-378, audioRibbon.lua:471-480); the engine then pans and
-- attenuates it for the listener. Vanilla gives its emitters an FMOD event ("track"); ours use the emitter's file
-- mode (fileName, isLooping, is3D, referenceDistance, maxDistance, volume; the engine's field help: "with
-- fileName, is3D and isLooping apply; referenceDistance/maxDistance apply unless useTrackDescriptionOnly"), which
-- no shipped Lua uses. o.looping = false plays the file once (a gunshot from a firing squad shooter; the caller
-- deletes the emitter after the sound's length). Returns a handle or nil, err.
-- [verified in game Lua 0.40.6 for event emitters; UNVERIFIED for file emitters and in game]
function M.spawnSoundEmitter(path, o, name)
  local okC, object = callAny("createObject", "SFXEmitter")
  if not okC or object == nil then
    return nil, "createObject: " .. tostring(object)
  end
  o = o or {}
  local ok, err = pcall(function()
    local sim = rawget(_G, "Sim")
    local upcast = sim and sim.upcast
    if upcast then object = upcast(object) or object end
    local matrixF = rawget(_G, "MatrixF")
    if matrixF and object.setTransform then object:setTransform(matrixF(true)) end
    local looping = o.looping ~= false
    setFields(object, { fileName = path, isLooping = looping, is3D = true, playOnAdd = true,
      useTrackDescriptionOnly = false, referenceDistance = o.referenceDistance or 40,
      maxDistance = o.maxDistance or 1500, volume = o.volume or 1, pitch = o.pitch or 1,
      fadeInTime = looping and 0.5 or 0, fadeOutTime = looping and 0.5 or 0 })
    if o.sourceGroup then setFields(object, { sourceGroup = o.sourceGroup }) end
    object.canSave = false
    object:registerObject(uniqueName(name or "pog_sound"))
    if o.pos then object:setPosition(vec3(o.pos)) end
  end)
  if ok then
    -- started explicitly, as audioForest.lua:203 does (playOnAdd alone may wait for a level group)
    local okPlay, playErr = method(object, "play")
    if not okPlay then ok, err = false, "play: " .. tostring(playErr) end
  end
  if not ok then
    pcall(function() object:delete() end)
    return nil, tostring(err)
  end
  return keepProp(object, "SFXEmitter")
end

--- Move a sound emitter (em:setPosition(vec3), core/audioForest.lua:374 and core/audioRibbon.lua:477).
-- [verified in game Lua 0.40.6 for event emitters; unverified for file emitters and in game]
function M.moveSoundEmitter(handle, pos)
  local object = propObject(handle)
  if object == nil then return false, "no emitter " .. tostring(handle) end
  local ok, err = pcall(function() object:setPosition(vec3(pos)) end)
  return ok, ok and nil or tostring(err)
end

-- A transform at `pos` (no rotation): MatrixF(true) with its translation set. [unverified: the method name]
local function matrixAt(pos)
  local matrixF = rawget(_G, "MatrixF")
  if not matrixF then return nil, "missing MatrixF" end
  local m = matrixF(true)
  local okP = method(m, "setPosition", vec3(pos))
  if not okP then
    local okC, err = method(m, "setColumn", 3, vec3(pos))
    if not okC then return nil, "MatrixF: " .. tostring(err) end
  end
  return m
end

--- A looping 3D sound from a sound FILE, as an SFXSource: Engine.Audio.createSource(description, file) returns
-- a source id (ui/audio.lua:47, main.lua:619 make it with events and the descriptions 'AudioGui'/'AudioMusic');
-- scenetree.findObjectById(id) gives the source: setVolume, play(fadeS) (main.lua:619-627), isPlaying
-- (main.lua:613, ui/credits.lua:92). The description 'AudioDefaultLoop3D' is the one vehicle Lua plays raw .ogg
-- loops with (vehicle/sounds.lua:110, obj:createSFXSource2). Returns the source id or nil, err.
-- [unverified: a file path and a 3D description through GE createSource; no vanilla caller does this]
function M.createSoundSource(path, description, volume)
  local ok, id = callAny("Engine.Audio.createSource", description or "AudioDefaultLoop3D", path)
  if not ok then return nil, id end
  if type(id) ~= "number" or id == 0 then return nil, "createSource returned " .. tostring(id) end
  local okF, source = callGlobal("scenetree.findObjectById", id)
  if not okF or source == nil then return nil, "source " .. tostring(id) .. " not found" end
  method(source, "setVolume", volume or 1)
  local okPlay, err = method(source, "play", -1)
  if not okPlay then
    M.deleteSoundSource(id)
    return nil, "play: " .. tostring(err)
  end
  return id
end

--- Move a source to `pos`: setTransform(matrix) (the binding the engine lists for SFXSource).
-- [unverified: vanilla only moves SFXEmitters]
function M.moveSoundSource(id, pos)
  local okF, source = callGlobal("scenetree.findObjectById", id)
  if not okF or source == nil then return false, "no source " .. tostring(id) end
  local m, err = matrixAt(pos)
  if not m then return false, err end
  local ok, mErr = method(source, "setTransform", m)
  return ok, ok and nil or mErr
end

--- Is the source playing? true / false, or nil when the game cannot say (main.lua:613 source:isPlaying()).
-- [verified in game Lua 0.40.6 for music sources; unverified for file sources]
function M.soundPlaying(id)
  local okF, source = callGlobal("scenetree.findObjectById", id)
  if not okF or source == nil then return false end
  local ok, playing = method(source, "isPlaying")
  if not ok then return nil end
  return playing == true
end

--- Stop and free a source from createSource: stop, then Engine.Audio.deleteSource(id) (ui/audio.lua).
-- [verified in game Lua 0.40.6; unverified in game for file sources]
function M.deleteSoundSource(id)
  if id == nil then return false end
  local okF, source = callGlobal("scenetree.findObjectById", id)
  if okF and source ~= nil then method(source, "stop", -1) end
  local ok = callAny("Engine.Audio.deleteSource", id)
  if not ok and okF and source ~= nil then method(source, "delete") end
  return true
end

--- Change a sound emitter's volume (0..1+): setVolumePitchCT(volume, 1, 0, 0) as audioForest.lua:378 does every
-- frame, else its "volume" field. [verified in game Lua 0.40.6 for event emitters; unverified for file emitters]
function M.setSoundEmitterVolume(handle, volume)
  local object = propObject(handle)
  if object == nil then return false, "no emitter " .. tostring(handle) end
  if method(object, "setVolumePitchCT", volume, 1, 0, 0) then return true end
  local ok, err = pcall(function() object:setField("volume", 0, tostring(volume)) end)
  return ok, ok and nil or tostring(err)
end

-- Capability report ------------------------------------------------------------------------------

-- Name of the active camera of the main view, e.g. "orbit", "pog_gapcam".
-- [unverified: core_camera.getActiveCamName(0), atlas 0.40.5 core/camera]
function M.activeCameraName()
  local ok, name = callGlobal("core_camera.getActiveCamName", 0)
  if ok and type(name) == "string" then return name end
  return nil
end

-- The car's up vector, and true when the car answered (false: world up as the fallback).
-- [unverified: vehicle getDirectionVectorUp]
function M.vehicleUp(id)
  local veh = M.getVehicle(id)
  local ok, u = method(veh, "getDirectionVectorUp")
  local up = ok and xyz(u)
  if up then return up, true end
  return { x = 0, y = 0, z = 1 }, false
end

-- Crash damage of a car: the game's dissipated-energy score (vehicle beamstate.damage, reported to GE every
-- frame in map.objects[id].damage; it is cleared on a frame with no reports, so it is read fresh each time).
-- nil if not reported. [unverified: map.objects (map.getTrackedObjects), atlas 0.40.5 ge/map.md; the scale is
-- not measured in game]
function M.vehicleDamage(id)
  local objects = global("map.objects")
  local o = type(objects) == "table" and objects[id] or nil
  return type(o) == "table" and type(o.damage) == "number" and o.damage or nil
end

-- CID of a named node of a car (vdata.nodes rows carry name and cid), or nil.
-- [unverified: core_vehicle_manager.getVehicleData(id).vdata.nodes, vanilla 0.40.6 loader]
function M.vehicleNodeCid(id, name)
  local ok, data = callGlobal("core_vehicle_manager.getVehicleData", id)
  if not ok or type(data) ~= "table" or type(data.vdata) ~= "table" then return nil end
  for cid, node in pairs(type(data.vdata.nodes) == "table" and data.vdata.nodes or {}) do
    if type(node) == "table" and node.name == name then return node.cid or cid end
  end
  return nil
end

-- Second camera rendered to a named texture ("#<name>"), e.g. the rear dash cam.
-- o = { pos, dir, up, fovDeg, width, height }. Creates the view on first use.
-- [unverified: RenderViewManagerInstance getOrCreateView / fields as set by vanilla 0.40.6
-- render/renderViews.lua takeScreenshot, QuatF:getMatrix, Frustum.construct, Point2I, RectI]
local renderViews = {}

function M.renderViewUpdate(name, o)
  local mgr = global("RenderViewManagerInstance")
  if mgr == nil then return false, "no RenderViewManagerInstance" end
  local ok, err = pcall(function()
    local rv = renderViews[name]
    if not rv then
      rv = { view = mgr:getOrCreateView(name) }
      rv.view.luaOwned = true
      rv.view.renderCubemap = false
      rv.view.renderEditorIcons = false
      rv.view.namedTexTargetColor = name
      renderViews[name] = rv
    end
    local view = rv.view
    local w, h, fov = math.floor(o.width), math.floor(o.height), o.fovDeg or 75
    if rv.w ~= w or rv.h ~= h or rv.fov ~= fov then
      view.resolution = Point2I(w, h)
      view.viewPort = RectI(0, 0, w, h)
      view.frustum = Frustum.construct(false, math.rad(fov), w / h, 0.1, 2000)
      view.fov = fov
      rv.w, rv.h, rv.fov = w, h, fov
    end
    local q = global("quatFromDir")(vec3(o.dir), vec3(o.up))
    local mat = QuatF(q.x, q.y, q.z, q.w):getMatrix()
    mat:setPosition(vec3(o.pos))
    view.cameraMatrix = mat
  end)
  if not ok then return false, tostring(err) end
  return true
end

function M.renderViewDestroy(name)
  local rv = renderViews[name]
  renderViews[name] = nil
  if not rv then return true end
  local mgr = global("RenderViewManagerInstance")
  if mgr == nil then return false, "no RenderViewManagerInstance" end
  local ok, err = pcall(function() mgr:destroyView(rv.view) end)
  if not ok then return false, tostring(err) end
  return true
end

function M.renderViewActive(name)
  return renderViews[name] ~= nil
end

-- Screen size of the main viewport in pixels. [unverified: ui_imgui.GetMainViewport().Size]
function M.viewportSize()
  local im = global("ui_imgui")
  if type(im) ~= "table" then return nil end
  local ok, w, h = pcall(function()
    local vp = im.GetMainViewport()
    return vp.Size.x, vp.Size.y
  end)
  if ok and tonumber(w) and tonumber(h) then return tonumber(w), tonumber(h) end
  return nil
end

-- Draw a named texture over the game as image strips { x0, y0, x1, y1, u0, v0, u1, v1, alpha }
-- on imgui's background draw list (vanilla editor/renderViewBuffers.lua shows "#<name>"
-- textures through im.ImTextureHandler). [unverified: ui_imgui.GetBackgroundDrawList1,
-- ImDrawList_AddImage, GetColorU322 in gameplay, read from vanilla 0.40.6 imgui_luaintf.lua]
local texHandlers = {}

function M.drawImageStrips(texName, strips)
  local im = global("ui_imgui")
  if type(im) ~= "table" then return false, "no ui_imgui" end
  local ok, err = pcall(function()
    local handler = texHandlers[texName]
    if not handler then
      handler = im.ImTextureHandler("#" .. texName)
      texHandlers[texName] = handler
    end
    local id = handler:getID()
    local dl = im.GetBackgroundDrawList1()
    for _, s in ipairs(strips) do
      im.ImDrawList_AddImage(dl, id, im.ImVec2(s.x0, s.y0), im.ImVec2(s.x1, s.y1), im.ImVec2(s.u0, s.v0),
        im.ImVec2(s.u1, s.v1), im.GetColorU322(im.ImVec4(1, 1, 1, s.alpha)))
    end
  end)
  if not ok then return false, tostring(err) end
  return true
end

--- Draw flat shapes over the game this frame, on imgui's background draw list, so they are on screen in the
-- same frame as the mouse pointer (the HUD page is painted a few frames late). shapes: see pog_lib/crosshair
-- (rect / dot / line, px offsets from the anchor, col = { r, g, b, a } 0..1); count = how many of them.
-- anchor = { fx, fy }: fractions of the view; imgui's own mouse position is used instead when
-- anchor.mouse is set and imgui has one (it shares the draw list's coordinates exactly).
-- Returns true, or false and a reason. [verified in game Lua 0.40.6 common/extensions/ui/imgui_luaintf.lua:
-- GetBackgroundDrawList1, ImDrawList_AddRectFilled / AddCircleFilled / AddLine, GetColorU322, GetMousePos,
-- GetMainViewport; unverified in game]
local IMGUI_NO_MOUSE = -1e5 -- imgui reports -FLT_MAX while it has no mouse position
local shapeColours = {}     -- packed colour per colour table (the tables are constants of pog_lib/crosshair)
function M.drawScreenShapes(shapes, count, anchor)
  local im = global("ui_imgui")
  if type(im) ~= "table" then return false, "no ui_imgui" end
  local ok, err = pcall(function()
    local vp = im.GetMainViewport()
    local ax = (vp.Pos and vp.Pos.x or 0) + anchor.fx * vp.Size.x
    local ay = (vp.Pos and vp.Pos.y or 0) + anchor.fy * vp.Size.y
    if anchor.mouse then
      local m = im.GetMousePos()
      if m and m.x > IMGUI_NO_MOUSE and m.y > IMGUI_NO_MOUSE then ax, ay = m.x, m.y end
    end
    local dl = im.GetBackgroundDrawList1()
    for i = 1, count or #shapes do
      local s = shapes[i]
      local col = shapeColours[s.col]
      if not col then
        col = im.GetColorU322(im.ImVec4(s.col[1], s.col[2], s.col[3], s.col[4]))
        shapeColours[s.col] = col
      end
      if s.kind == "rect" then
        im.ImDrawList_AddRectFilled(dl, im.ImVec2(ax + s.x0, ay + s.y0), im.ImVec2(ax + s.x1, ay + s.y1), col)
      elseif s.kind == "dot" then
        im.ImDrawList_AddCircleFilled(dl, im.ImVec2(ax + s.x, ay + s.y), s.r, col)
      elseif s.kind == "line" then
        im.ImDrawList_AddLine(dl, im.ImVec2(ax + s.x0, ay + s.y0), im.ImVec2(ax + s.x1, ay + s.y1), col, s.thick or 1)
      end
    end
  end)
  if not ok then return false, tostring(err) end
  return true
end

--- Give the keyboard to the game's page while a text or number box of a HUD app has the focus (true), or back to
-- the game (false). Without it every key press drives the car and nothing reaches the box. Engine global
-- setCEFTyping(bool), the call the game's own inputs make on focus and blur (ui/lib/int/beamng-core.js
-- bngLinkInput, ui-vue BngTextInput); the game answers with the "CEFTypingLostFocus" UI event when it takes the
-- keyboard back. Returns true, or false and a reason.
-- [unverified in game: engine function, not in any Lua file; documented by several mods' notes for 0.39-0.40]
function M.setTyping(on)
  local ok, err = callGlobal("setCEFTyping", on == true)
  if not ok then return false, err end
  return true
end

--- True while the mouse is over a HUD app or another part of the game's page that takes the mouse: global
-- getCEFFocusMouse(), the test the game's own car-trigger aiming uses to stand down over the UI.
-- [verified in game Lua 0.40.6: core/vehicleTriggers.lua refreshPlayerContextState; unverified in game]
function M.mouseOverUi()
  local ok, over = callAny("getCEFFocusMouse")
  return ok and over == true
end

-- Seat-swap triggers of a car ("Sit here" hover, outline and click) -------------------------------------
-- The game finds the trigger under the pointer in C++ against each trigger's box, and its Lua has no switch
-- for one kind of trigger. Moving the four "enterSeat_<seat>" boxes far below the car takes them out of
-- reach and leaves doors, hood, trunk and cabin switches alone.
-- [verified in game 2026-12-11, console run on Greyson's PC: vdata.triggers rows named enterSeat_FL/FR/RL/RR,
-- veh:getTrigger(cid).translationOffset reads vec3(0,0,0), takes vec3(0,0,-500), and the prompt is gone]
M.SEAT_TRIGGER_AWAY_M = 500
local seatOffsets = {} -- [vehId][trigger cid] = the offset the game gave it

--- Put a car's seat-swap triggers out of reach (reachable = false) or back (true). Returns how many
-- triggers it set, or nil and the reason. Safe to repeat: the first offset seen is the one put back.
function M.seatTriggersReachable(id, reachable)
  local veh = M.getVehicle(id)
  if not veh then
    seatOffsets[id] = nil
    return nil, "no vehicle"
  end
  local ok, data = callGlobal("core_vehicle_manager.getVehicleData", id)
  if not ok or type(data) ~= "table" or type(data.vdata) ~= "table" or type(data.vdata.triggers) ~= "table" then
    return nil, "no trigger data"
  end
  local saved = seatOffsets[id] or {}
  seatOffsets[id] = saved
  local n = 0
  for key, row in pairs(data.vdata.triggers) do
    if type(row) == "table" and type(row.name) == "string" and row.name:match("^enterSeat_") then
      local cid = row.cid or key
      local done = pcall(function()
        local trig = veh:getTrigger(cid)
        if reachable then
          if saved[cid] then trig.translationOffset = vec3(saved[cid]) end
        else
          local cur = trig.translationOffset
          if not saved[cid] or cur.z > -M.SEAT_TRIGGER_AWAY_M / 2 then
            saved[cid] = saved[cid] or { x = cur.x, y = cur.y, z = cur.z }
            trig.translationOffset = vec3({ x = cur.x, y = cur.y, z = saved[cid].z - M.SEAT_TRIGGER_AWAY_M })
          end
        end
      end)
      if done then n = n + 1 end
    end
  end
  if reachable then seatOffsets[id] = nil end
  return n
end

-- Officers: figures in the seats and the walking figure -----------------------------------------------

M.OFFICER_COLOR = { r = 38, g = 50, b = 92 } -- uniform navy, 0..255 per channel

--- Front seats of a car in the game's seat system: { driver = seatId, passenger = seatId } (either may be
-- missing), or nil and a reason when the car has none. gameplay_seatOccupants.getSeats(vehId) returns
-- { seatId ("FL", "FR", "RL", ...), isDriver, occupied, ... } per seat.
-- [verified in game Lua 0.40.6: gameplay/seatOccupants.lua getSeats; unverified in game]
function M.frontSeats(id)
  local ok, seats = callGlobal("gameplay_seatOccupants.getSeats", id)
  if not ok then
    return nil, seats
  end
  local out = {}
  for _, s in ipairs(type(seats) == "table" and seats or {}) do
    if type(s) == "table" and type(s.seatId) == "string" then
      if s.isDriver then
        out.driver = s.seatId
      elseif s.seatId:sub(1, 1) == "F" and not out.passenger then
        out.passenger = s.seatId
      end
    end
  end
  if not out.driver and not out.passenger then
    return nil, "no seats in the seat system"
  end
  return out
end

--- Put a figure in a seat (on = true) or take it out. The game shows the seat's occupant meshes (the car's
-- seat_occupant_<seat> slot, part occupant_generic) and adds its weight: setDummyOccupant(vehId, seatId,
-- weight) / clearDummyOccupant(vehId, seatId). The figure shows only while the game option "seat
-- occupants" (enableSeatOccupants) is on. Returns true, or false and the game's reason
-- ("invalidSeat", "occupied", ...).
-- The game picks a random colour for each figure (three math.random(64, 240) calls in randomDummyColor)
-- and takes none as an argument, so for the length of this one call math.random answers those three
-- two-argument calls with the uniform colour. callGlobal runs under pcall, so it is always put back.
-- [verified in game Lua 0.40.6: gameplay/seatOccupants.lua; unverified in game]
function M.setSeatFigure(id, seatId, on)
  if not on then
    local ok, done, why = callGlobal("gameplay_seatOccupants.clearDummyOccupant", id, seatId)
    if not ok then
      return false, done
    end
    return done == true or why == "notDummy", why
  end
  local c = M.OFFICER_COLOR
  local channels, n = { c.r, c.g, c.b }, 0
  local real = math.random
  rawset(math, "random", function(...)
    if n < 3 and select("#", ...) == 2 then
      n = n + 1
      return channels[n]
    end
    return real(...)
  end)
  local ok, done, why = callGlobal("gameplay_seatOccupants.setDummyOccupant", id, seatId)
  rawset(math, "random", real)
  if not ok then
    return false, done
  end
  return done == true, why
end

--- Take every figure out of a car's seats (the car goes back to the pool).
-- [verified in game Lua 0.40.6: clearDummyOccupants(vehId); unverified in game]
function M.clearSeatFigures(id)
  local ok, err = callGlobal("gameplay_seatOccupants.clearDummyOccupants", id)
  return ok, (not ok) and err or nil
end

--- A game option (the game's own settings, not the mod's): settings.getValue(name, default), the call the
-- game makes itself (gameplay/seatOccupants.lua reads "enableSeatOccupants" this way). Returns the value,
-- or nil when it cannot be read. [verified in game Lua 0.40.6; unverified in game]
function M.gameSetting(name, default)
  local ok, value = callGlobal("settings.getValue", name, default)
  if not ok then
    return nil
  end
  return value
end

--- Spawn the game's walking figure: the vehicle "unicycle" with the character meshes, the way
-- gameplay/walk.lua spawns the player on foot (config { model, format = 2, parts = { unicycle_meshes =
-- "unicycle_character" } }; playerUsable = false keeps the player from switching into it). BLOCKS like
-- every spawn (a small vehicle, so shorter than a car). Returns its id, or nil and a reason.
-- [verified in game Lua 0.40.6: gameplay/walk.lua getUnicyleAtPosition; unverified in game]
function M.spawnWalker(pos, dir)
  local config = { model = "unicycle", format = 2, parts = { unicycle_meshes = "unicycle_character" } }
  local id, err = M.spawnVehicle("unicycle", config, pos, dir)
  if not id then
    return nil, err
  end
  local veh = M.getVehicle(id)
  pcall(function() veh.playerUsable = false end)
  -- uniform colour, the way walk.lua paints the figure (configureUnicycle): linear ColorF on color and both
  -- palettes. [verified in game Lua 0.40.6; unverified in game]
  pcall(function()
    local c = M.OFFICER_COLOR
    local ctor = global("ColorF")
    local linear = ctor(c.r / 255, c.g / 255, c.b / 255, 1):asLinear4F()
    veh.color, veh.colorPalette0, veh.colorPalette1 = linear, linear, linear
  end)
  return id
end

-- Which engine calls exist right now (for the run sheet and the debug overlay).
M.CAPABILITIES = {
  "getObjectByID", "getAllVehicles", "be.getObjectCount", "be.getObjectActive", "be.getPlayerVehicle",
  "core_vehicles.spawnNewVehicle", "core_vehicles.getConfigList", "quatFromDir", "vec3", "spawn.safeTeleport",
  "map.getMap", "map.findClosestRoad", "castRayStatic", "core_camera.getPosition", "core_camera.getForward",
  "gameplay_police.getPursuitVars", "gameplay_police.setPursuitVars", "gameplay_traffic.getTrafficData",
  "gameplay_traffic.removeTraffic", "gameplay_traffic.unregisterSpecialVehicleProvider", "gameplay_traffic.getState",
  "guihooks.trigger", "ui_message", "jsonReadFile", "jsonWriteFile", "debugDrawer", "ColorF", "ColorI", "String",
  "extensions.hookUpdate", "os.clockhp", "core_vehicle_manager.getVehicleData", "vehicle.getTrigger",
  "be.getObjectOOBBCenterXYZ", "be.getObjectOOBBHalfExtentsXYZ", "core_environment.getLightState",
  "core_environment.getTimeOfDay",
  -- bullet system
  "be.getObjectOOBBHalfAxisXYZ", "castRay", "Engine.Render.DynamicDecalMgr.addDecal", "Engine.Audio.playOnce",
  "core_camera.getRight", "core_camera.isCameraInside",
  "createObject", "cameraMouseRayCast", "be.getSimulationTimeScale", "be.getPhysicsRunning",
  -- officers in the seats
  "gameplay_seatOccupants.getSeats", "gameplay_seatOccupants.setDummyOccupant",
  "gameplay_seatOccupants.clearDummyOccupant", "gameplay_seatOccupants.clearDummyOccupants",
  "settings.getValue",
  -- third-person cursor aim
  "scenetree.findObject", "Point2I", "core_camera.timeSinceLastRotation", "core_camera.getLastCameraMovementType",
  "getCEFFocusMouse", "ui_imgui.GetBackgroundDrawList1", "ui_imgui.ImDrawList_AddRectFilled",
  "ui_imgui.ImDrawList_AddCircleFilled", "ui_imgui.ImDrawList_AddLine", "ui_imgui.GetMousePos",
  -- police helicopter
  "loadJsonMaterialsFile", "scenetree.findObjectById", "Sim.getUniqueName", "Sim.upcast", "MatrixF",
}

--- True if a dotted engine path (e.g. "gameplay_walk.isWalking") exists right now. Presence only: says nothing
-- about whether the call works (the self-test's engine-call check runs the calls for that).
function M.has(path)
  return probe().has(path)
end

function M.capabilities()
  local out = {}
  for _, path in ipairs(M.CAPABILITIES) do
    out[path] = probe().has(path)
  end
  return out
end

return M
