-- pog_spike_paint: can bullet holes be baked into a car's own paint with the game's livery engine?
--
-- THROWAWAY developer spike (weapons damage overhaul, 2026-12-09). Nothing here ships in the mod.
--
-- Console (GE), in a level, sitting in a vanilla car, orbit camera beside the driver's door looking at it:
--   pog_spike_runner.run("paint")
--   params: { holdS = 90, clusterA = 120, clusterB = 150, copCluster = 80, cop = true,
--             resolution = { 4096, 2048 }, copResolution = { 2048, 1024 }, stampScale = 0.04 }
--   pog_spike_paint.finish()      -- end the look-around early
-- Run sheet and how to read the result: docs/spikes/paint.md.
--
-- What it tries, in order (every engine call is guarded, a failed one is recorded and the run goes on):
--   1. remember where the camera looks, in the car's own space (stamps land where a camera's centre ray
--      meets the body, exactly how the vanilla livery tool places a decal)
--   2. switch the player's car to the vanilla "Dynamic Textures" paint design (respawns the car)
--   3. make OUR OWN DecalProjection for that car (not the editor's shared one), bind its textures to the
--      car and bake a fill layer in the car's colour
--   4. timing probe: does a stamp need the live preview pass and a few frames before it can be baked?
--   5. a size row (which decalScale is how many cm), a row of look variants (metal / roughness / two-part)
--   6. cluster A: holes stamped one by one through shifted cameras, each bake timed
--   7. cluster B: copies of one stamp moved with setDecalWorldTransform, baked in one call (no camera)
--   8. frame time with and without the per-frame texture upkeep
--   9. a second car (Roamer sheriff): same again with a second projection at lower resolution, the
--      police livery laid back in as a texture layer under the holes
--  10. hold for a look around, then clear the player's car and put everything back
--
-- Engine calls, all [unverified] outside the vanilla livery tool unless noted (sources: 0.40.6
-- lua/ge/extensions/editor/api/dynamicDecals.lua, ui/liveries.lua, core/vehicle/partmgmt.lua):
--   DecalProjection("", Point2I(w, h), 1, materialIdx) and its methods getTextureSet, setShape,
--   setWorldTransform, setTransform, getShapeMaterialNames, setMaterialIdx/clearMaterialIdx/addMaterialIdx,
--   setEnabled, getDecalData(camM, projM), bakeLayers(layers, jbeam), combineTextures(set),
--   projectDynamicDecals(camM, projM), flushDynamicTextures, clearBakedTextures, setDecalTexturePath,
--   getDecalWorldTransform, setDecalWorldTransform, getSettings, toggleSetting; properties decalColor,
--   decalScale, decalRotation, cursorPosition, useSurfaceNormal, fillLayerColor, fillLayerColorPaletteMapId.
--   Vehicle: setTextureSet("@DynamicTexture", set), getDecalProjectionShape, getRefNodeMatrix, .color, .JBeam.
--   MatrixF(true), :copy, :mul, :fullInverse, :inverse, :setPosition, :mulP3F; getCameraTransform,
--   getCameraProjMatrix; core_vehicle_partmgmt.setSkin; core_vehicles.replaceVehicle(model, {config}, veh);
--   core_vehicle_manager.getVehicleData / getPlayerVehicleData; hptimer(); ui_message.
--   [verified in earlier runs]: core_vehicles.spawnNewVehicle, getObjectByID, veh:getPosition,
--   veh:getDirectionVector, core_camera.getPosition / getForward, veh:delete.

local M = {}

M.dependencies = { "pog_spike_paint_plan" }

M.spikeInfo = {
  description = "Painted-in bullet holes: bake stamps into car paint with the livery engine (player + cop car)",
  timeout = 600,
}

local DEFAULTS = {
  holdS = 90,                      -- look-around time at the end
  clusterA = 120,                  -- holes stamped through cameras
  clusterB = 150,                  -- holes made as moved copies, baked in one call
  copCluster = 80,
  cop = true,
  resolution = { 4096, 2048 },     -- vanilla livery resolution
  copResolution = { 2048, 1024 },
  stampScale = 0.04,               -- decalScale guess for a 4 cm stamp (the size row settles it)
  swapWaitS = 4,                   -- wait after a car is respawned with another paint design
}

local STAMP_DIR = "/art/pog_dev/paint/"
local DYNAMIC_SKIN = "dynamicTextures"
local TEXTURE_SET_TAG = "@DynamicTexture"
local COP_MODEL, COP_CONFIG = "roamer", "vehicles/roamer/sheriff.pc"
local COP_AHEAD_M = 9                -- the second car spawns this far in front of the player's
local COP_LIVERY_PATHS = {           -- tried in order (the skin material names the .png, the file is a .DDS)
  "/vehicles/roamer/roamer_skin_sheriff.color.png",
  "/vehicles/roamer/roamer_skin_sheriff.color.dds",
  "/vehicles/roamer/roamer_skin_sheriff.color.DDS",
}
local SCALE_ROW = { 0.01, 0.02, 0.04, 0.08 }
local SCALE_ROW_SPACING_M, SCALE_ROW_Z = 0.30, -0.15
local VARIANT_ROW_SPACING_M, VARIANT_ROW_Z = 0.20, -0.30
local CLUSTER_A = { cx = 0.95, cz = -0.12, halfW = 0.32, halfH = 0.20 }
local CLUSTER_B = { cx = -0.95, cz = -0.12, halfW = 0.32, halfH = 0.20 }
local MEASURE_S = 3
local STAMPS_PER_FRAME_FAST = 6
local SAME_POS_M = 0.005             -- two probe results this close count as the same point
local NEAR_CAR_M = 8                 -- a decal position this close to the car is in world space

local function g(name) return rawget(_G, name) end
local function plan() return g("pog_spike_paint_plan") end

local finishRequested = false

--- End the look-around now (the run then clears the player's car and cleans up).
function M.finish()
  finishRequested = true
end

local function xyz(v)
  if v == nil then return nil end
  local ok, out = pcall(function() return { x = v.x, y = v.y, z = v.z } end)
  if ok and type(out.x) == "number" and type(out.y) == "number" and type(out.z) == "number" then return out end
  return nil
end

local function sub(a, b) return { x = a.x - b.x, y = a.y - b.y, z = a.z - b.z } end
local function dist(a, b)
  local d = sub(a, b)
  return math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
end

-- Matrix as four column tables, for the result file.
local function matrixTable(m)
  local ok, out = pcall(function()
    local t = {}
    for i = 0, 3 do t[i + 1] = m:getColumn4F(i):toTable() end
    return t
  end)
  return ok and out or ("<" .. tostring(out) .. ">")
end

-- A decal layer as plain data (matrices and engine vectors converted), for the result file.
local function plainLayer(layer)
  if type(layer) ~= "table" then return tostring(layer) end
  local out = {}
  for k, v in pairs(layer) do
    local kind = type(v)
    if kind == "number" or kind == "string" or kind == "boolean" then
      out[k] = v
    elseif k == "viewToScreen" or k == "worldToViewToScreen" then
      out[k] = matrixTable(v)
    elseif kind == "table" then
      out[k] = next(v) == nil and {} or "<table>"
    else
      local ok, t = pcall(function() return v:toTable() end)
      out[k] = (ok and t) or xyz(v) or ("<" .. tostring(v) .. ">")
    end
  end
  return out
end

function M.runSpike(ctx)
  finishRequested = false
  local P = plan()
  local params = {}
  for k, v in pairs(DEFAULTS) do
    params[k] = v
    if ctx.params and ctx.params[k] ~= nil then params[k] = ctx.params[k] end   -- keeps an explicit false
  end
  ctx.record("params", params)

  local calls = {}          -- label -> { ok = n, failed = n, error = first message }
  ctx.record("calls", calls)
  local uidCount = 0
  local function uid(prefix)
    uidCount = uidCount + 1
    return P.uid(prefix, uidCount)
  end

  -- Run an engine call under pcall; a failure is counted, its first message kept, and nil returned.
  local function try(label, fn, ...)
    local c = calls[label]
    if not c then
      c = { ok = 0, failed = 0 }
      calls[label] = c
    end
    local ok, a, b = pcall(fn, ...)
    if ok then
      c.ok = c.ok + 1
      return a, b
    end
    c.failed = c.failed + 1
    if not c.error then
      c.error = tostring(a)
      ctx.warn(label .. " failed: " .. tostring(a))
    end
    return nil
  end

  local function say(message, seconds)
    ctx.log(message)
    local ui = g("ui_message")
    if type(ui) == "function" then pcall(ui, "POG paint test: " .. message, seconds or 8, "pog_paint") end
  end

  -- Milliseconds a function takes (hptimer, else os.clock).
  local function timed(fn)
    local make = g("hptimer")
    local timer = type(make) == "function" and make() or nil
    if timer then pcall(function() timer:stopAndReset() end) end
    local t0 = os.clock()
    local a, b = fn()
    local ms
    if timer then
      local ok, v = pcall(function() return timer:stopAndReset() end)
      ms = ok and tonumber(v) or nil
    end
    return ms or (os.clock() - t0) * 1000, a, b
  end

  local function measureFrames(key, seconds, done)
    local frames = {}
    local t0 = ctx.elapsed()
    ctx.onFrame(function(dt)
      frames[#frames + 1] = dt * 1000
      if ctx.elapsed() - t0 >= seconds then
        local s = P.stats(frames)
        ctx.record(key, s)
        ctx.log(string.format("%s: mean %.2f ms, p95 %.2f ms over %d frames", key, s.mean, s.p95, s.count))
        done()
        return false
      end
    end)
  end

  -- After `frames` frames, call fn.
  local function afterFrames(frames, fn)
    local n = 0
    ctx.onFrame(function()
      n = n + 1
      if n >= frames then
        fn()
        return false
      end
    end)
  end

  ---------------------------------------------------------------------------------------------
  -- Preconditions
  ---------------------------------------------------------------------------------------------
  local needed = { "DecalProjection", "MatrixF", "Point2I", "Point2F", "Point3F", "Point4F", "vec3",
    "getCameraTransform", "getCameraProjMatrix", "getPlayerVehicle", "core_vehicle_partmgmt",
    "core_vehicle_manager", "core_camera" }
  local missing = {}
  for _, name in ipairs(needed) do
    if g(name) == nil then missing[#missing + 1] = name end
  end
  if not ctx.check("engine pieces present", #missing == 0, table.concat(missing, ", ")) then
    return ctx.finish("error")
  end
  local MatrixF, Point2I, Point2F, Point3F, Point4F, vec3 =
    g("MatrixF"), g("Point2I"), g("Point2F"), g("Point3F"), g("Point4F"), g("vec3")

  local function playerVeh()
    return try("getPlayerVehicle", g("getPlayerVehicle"), 0)
  end
  local function modelOf(veh)
    return try("veh.JBeam", function() return veh.JBeam or veh.jbeam end)
  end
  local function vehData(veh)
    return try("getVehicleData", function() return g("core_vehicle_manager").getVehicleData(veh:getID()) end)
  end
  -- The paint_design node of a car's config (searched like vanilla setSkin does).
  local function paintNode(data)
    local found
    local function rec(node)
      if type(node) ~= "table" or found then return end
      if node.id == "paint_design" then
        found = node
        return
      end
      for _, child in pairs(node.children or {}) do rec(child) end
    end
    rec(data and data.config and data.config.partsTree)
    return found
  end
  local function skinOf(veh)
    local node = paintNode(vehData(veh))
    return P.skinOfPart(node and node.chosenPartName, modelOf(veh)), node and node.chosenPartName
  end

  local veh0 = playerVeh()
  if not ctx.check("player car found", veh0 ~= nil, "sit in a car first") then
    return ctx.finish("error")
  end
  local model0 = modelOf(veh0)
  local skinBefore, partBefore = skinOf(veh0)
  ctx.record("player", { model = model0, skinBefore = skinBefore, paintPartBefore = partBefore })

  ---------------------------------------------------------------------------------------------
  -- Step 1: where the camera looks, in the car's space
  ---------------------------------------------------------------------------------------------
  local cam = {}      -- W (world camera matrix), proj, rinv (world -> car), right/up (world unit vectors)
  local function captureCamera()
    local camPos = xyz(try("core_camera.getPosition", g("core_camera").getPosition))
    local camFwd = xyz(try("core_camera.getForward", g("core_camera").getForward))
    local vehPos = xyz(try("veh:getPosition", function() return veh0:getPosition() end))
    local vehDir = xyz(try("veh:getDirectionVector", function() return veh0:getDirectionVector() end))
    local vehUp = xyz(try("veh:getDirectionVectorUp", function() return veh0:getDirectionVectorUp() end))
      or { x = 0, y = 0, z = 1 }
    if not (camPos and camFwd and vehPos and vehDir) then
      ctx.check("camera and car vectors readable", false)
      return false
    end
    local ok, info = P.cameraCheck(camPos, camFwd, vehPos, vehDir, vehUp)
    ctx.record("camera", info)
    if not ctx.check("camera is beside the car, looking at its side", ok, info.reason) then
      say("put the camera beside the driver's door, 2 to 3 m away, looking straight at the door. Then run again.",
        15)
      return false
    end
    cam.vehPos, cam.vehDir, cam.vehUp = vehPos, vehDir, vehUp
    cam.W = try("getCameraTransform", g("getCameraTransform"))
    cam.proj = try("getCameraProjMatrix", g("getCameraProjMatrix"))
    if not ctx.check("camera matrices readable", cam.W ~= nil and cam.proj ~= nil) then
      return false
    end
    -- Which matrix axes are right / up / forward? (No assumption about the matrix convention.)
    local axes = try("camera axes", function()
      local o = xyz(cam.W:mulP3F(Point3F(0, 0, 0)))
      return {
        sub(xyz(cam.W:mulP3F(Point3F(1, 0, 0))), o),
        sub(xyz(cam.W:mulP3F(Point3F(0, 1, 0))), o),
        sub(xyz(cam.W:mulP3F(Point3F(0, 0, 1))), o),
        origin = o,
      }
    end)
    local pick = axes and P.cameraAxes(axes, camFwd)
    ctx.record("cameraMatrix", { world = matrixTable(cam.W), proj = matrixTable(cam.proj), axes = axes,
      pick = pick, originVsCameraM = axes and dist(axes.origin, camPos) or nil })
    if not ctx.check("camera matrix axes understood", pick ~= nil,
        "no matrix axis matches core_camera.getForward()") then
      return false
    end
    cam.right = axes[pick.right]
    cam.up = { x = axes[pick.up].x * pick.upSign, y = axes[pick.up].y * pick.upSign,
      z = axes[pick.up].z * pick.upSign }
    return true
  end

  -- The camera matrix in the stamped car's space for a stamp shifted (x, z) metres along the camera's
  -- right / up. The car's ref-node matrix is read fresh each time, copied before it is inverted, as vanilla
  -- app.getCameraM does: in-game run 2026-12-10 used one inverse taken before the paint-design respawn, for
  -- both cars, and every decal came back with NaN positions (nothing was painted).
  local function camAt(car, x, z)
    local veh = car and car.getVeh()
    if not veh then return nil end
    local m = try("shifted camera", function()
      local shift = MatrixF(true)
      shift:setPosition(vec3(cam.right.x * x + cam.up.x * z, cam.right.y * x + cam.up.y * z,
        cam.right.z * x + cam.up.z * z))
      local world = shift:mul(cam.W:copy())     -- vanilla: offsetM:mul(oldTransform) = moved transform
      return veh:getRefNodeMatrix():copy():fullInverse():mul(world)
    end)
    if m and not car.report.firstCamera then
      local pos = xyz(m:mulP3F(Point3F(0, 0, 0)))
      car.report.firstCamera = { matrix = matrixTable(m), pos = pos }
      local finite = pos ~= nil and pos.x == pos.x and pos.y == pos.y and pos.z == pos.z
        and math.abs(pos.x) < 1e4 and math.abs(pos.y) < 1e4 and math.abs(pos.z) < 1e4
      ctx.check(car.tag .. ": stamp camera is a real position in car space", finite,
        pos and string.format("%.2f %.2f %.2f", pos.x, pos.y, pos.z) or "unreadable")
    end
    return m
  end

  ---------------------------------------------------------------------------------------------
  -- Projections (one per car)
  ---------------------------------------------------------------------------------------------
  local cars = {}

  -- What the vanilla tool does every frame (app.onUpdate): hand the car its textures and the shape again.
  local function bind(car)
    local veh = car.getVeh()
    if not veh then return false end
    return try(car.tag .. " bind", function()
      veh:setTextureSet(TEXTURE_SET_TAG, car.set)
      car.dp:setShape(veh:getDecalProjectionShape())
      car.dp:setWorldTransform(veh:getRefNodeMatrix())
      car.dp:setTransform(veh:getRefNodeMatrix():copy():setPosition(vec3(0, 0, 0)):inverse())
      return true
    end) == true
  end

  local function combine(car)
    local ms = timed(function()
      try(car.tag .. " combineTextures", function() car.dp:combineTextures(car.set) end)
    end)
    car.combineMs[#car.combineMs + 1] = ms
  end

  local function bake(car, layers, bucket)
    local ms, res = timed(function()
      return try(car.tag .. " bakeLayers", function() return car.dp:bakeLayers(layers, car.model) end)
    end)
    local status = P.bakeCode(type(res) == "table" and res.status or nil)
    car.bakes = car.bakes + #layers
    if status ~= P.BAKE_OK then
      car.badBakes = car.badBakes + 1
      if not car.firstBadBake then
        car.firstBadBake = { status = status, text = P.bakeStatusText(status), result = res }
      end
    end
    if bucket then bucket[#bucket + 1] = ms end
    car.dirty = true
    return status, ms, res
  end

  local function makeProjection(tag, getVeh, resolution)
    local veh = getVeh()
    local car = { tag = tag, getVeh = getVeh, model = modelOf(veh), resolution = resolution, upkeep = true,
      bakes = 0, badBakes = 0, combineMs = {}, upkeepMs = {}, stampMs = {}, report = {} }
    car.dp = try(tag .. " DecalProjection()", function()
      return g("DecalProjection")("", Point2I(resolution[1], resolution[2]), 1, 0)
    end)
    if not ctx.check(tag .. ": own DecalProjection created", car.dp ~= nil) then return nil end
    car.set = try(tag .. " getTextureSet", function() return car.dp:getTextureSet() end)
    ctx.check(tag .. ": texture set available", car.set ~= nil)
    ctx.check(tag .. ": textures and shape bound to the car", bind(car))
    try(tag .. " setEnabled", function() car.dp:setEnabled(true) end)
    cars[#cars + 1] = car
    return car
  end

  -- Choose the paint material like the vanilla tool (one frame after the shape was set).
  local function pickMaterial(car)
    local names = try(car.tag .. " getShapeMaterialNames", function() return car.dp:getShapeMaterialNames() end)
    local plainNames = {}
    for k, v in pairs(type(names) == "table" and names or {}) do plainNames[k] = tostring(v) end
    local data = vehData(car.getVeh())
    local node = paintNode(data)
    local partId = node and node.chosenPartName
    local part = partId and data and data.vdata and data.vdata.activePartsData
      and data.vdata.activePartsData[partId]
    local pick = P.pickMaterials(plainNames, car.model, part and part.dynDecalMaterials)
    car.report.materials = { names = plainNames, pick = pick, paintPart = partId }
    if #pick.indices > 0 then
      try(car.tag .. " setMaterialIdx", function()
        car.dp:clearMaterialIdx()
        for _, k in ipairs(pick.indices) do car.dp:addMaterialIdx(k) end
      end)
    end
    local count = 0
    for _ in pairs(plainNames) do count = count + 1 end
    return ctx.check(car.tag .. ": paint material found", #pick.indices > 0,
      string.format("picked by '%s' among %d materials", pick.how, count))
  end

  local function bakeFill(car)
    local veh = car.getVeh()
    local color = try(car.tag .. " veh.color", function() return veh.color end)
    car.report.color = xyz(color)
    if color == nil then color = Point4F(0.5, 0.5, 0.5, 1) end
    try(car.tag .. " fill properties", function()
      car.dp.fillLayerColorPaletteMapId = P.OWN_COLOR_PALETTE_ID
      car.dp.fillLayerColor = color
    end)
    local status, ms = bake(car, { {
      type = P.LAYER_FILL, blendMode = P.BLEND_NORMAL, color = color,
      colorPaletteMapId = P.OWN_COLOR_PALETTE_ID, enabled = true, locked = false,
      uid = uid("f"), name = "pog fill", children = {},
    } })
    car.report.fill = { status = status, text = P.bakeStatusText(status), ms = ms }
    combine(car)
    return ctx.check(car.tag .. ": fill layer baked", status == P.BAKE_OK, P.bakeStatusText(status))
  end

  -- Set the projection's "next decal" properties.
  local function prepare(car, spec)
    try(car.tag .. " decal properties", function()
      local dp = car.dp
      dp:setDecalTexturePath("color", STAMP_DIR .. (spec.texture or "punch_1.png"))
      dp.decalColor = Point4F(1, 1, 1, 1)
      dp.decalScale = vec3(spec.scale, 1, spec.scale)
      dp.decalRotation = spec.rotation or 0
      dp.cursorPosition = Point2F(0.5, 0.5)
      dp.useSurfaceNormal = true
    end)
  end

  -- A decal layer for the camera matrix, with our ids and look settings.
  local function decalFor(car, camM, spec)
    local layer = try(car.tag .. " getDecalData", function() return car.dp:getDecalData(camM, cam.proj) end)
    if type(layer) ~= "table" then return nil end
    layer.uid = uid("d")
    layer.name = spec.label or "pog hole"
    layer.enabled, layer.locked, layer.children = true, false, {}
    layer.mirrored = false
    if spec.metallic then layer.metallicIntensity = spec.metallic end
    if spec.roughness then layer.roughnessIntensity = spec.roughness end
    if spec.metalMap then layer.decalMetallicTexturePath = STAMP_DIR .. spec.metalMap end
    if spec.roughMap then layer.decalRoughnessTexturePath = STAMP_DIR .. spec.roughMap end
    if spec.normalMap then layer.decalNormalTexturePath = STAMP_DIR .. spec.normalMap end
    return layer
  end

  -- Stamp one hole now (prepare, read the decal, bake). Returns the layer, or nil.
  local function stampNow(car, spec, bucket)
    local camM = camAt(car, spec.x, spec.z)
    if not camM then return nil end
    prepare(car, spec)
    local layer = decalFor(car, camM, spec)
    if not layer then return nil end
    bake(car, { layer }, bucket)
    return layer
  end

  -- Stamp a list of specs. slow = each stamp gets a preview pass and two frames before its bake.
  local function stampAll(car, specs, slow, bucket, done)
    local i = 0
    local function nextSlow()
      i = i + 1
      local spec = specs[i]
      if not spec then
        try(car.tag .. " flushDynamicTextures", function() car.dp:flushDynamicTextures() end)
        return done()
      end
      local camM = camAt(car, spec.x, spec.z)
      if not camM then return nextSlow() end
      prepare(car, spec)
      try(car.tag .. " projectDynamicDecals", function() car.dp:projectDynamicDecals(camM, cam.proj) end)
      afterFrames(2, function()
        prepare(car, spec)
        local layer = decalFor(car, camM, spec)
        if layer then bake(car, { layer }, bucket) end
        spec.layer = layer
        nextSlow()
      end)
    end
    if slow then return nextSlow() end
    ctx.onFrame(function()
      for _ = 1, STAMPS_PER_FRAME_FAST do
        i = i + 1
        local spec = specs[i]
        if not spec then
          done()
          return false
        end
        spec.layer = stampNow(car, spec, bucket)
      end
    end)
  end

  ---------------------------------------------------------------------------------------------
  -- Per-frame upkeep and cleanup
  ---------------------------------------------------------------------------------------------
  ctx.onFrame(function()
    for _, car in ipairs(cars) do
      if car.upkeep and car.dp then
        local ms = timed(function()
          bind(car)
          try(car.tag .. " combineTextures", function() car.dp:combineTextures(car.set) end)
        end)
        car.upkeepMs[#car.upkeepMs + 1] = ms
        car.dirty = false
      elseif car.dirty and car.dp then
        combine(car)
        car.dirty = false
      end
    end
  end)

  local copVeh, copId
  local skinSwapped = false
  ctx.onFinish(function()
    for _, car in ipairs(cars) do
      car.report.bakes, car.report.badBakes, car.report.firstBadBake = car.bakes, car.badBakes, car.firstBadBake
      car.report.combineMs, car.report.upkeepMs = P.stats(car.combineMs), P.stats(car.upkeepMs)
      car.report.resolution = car.resolution
      ctx.record("car_" .. car.tag, car.report)
      car.dp, car.set = nil, nil
    end
    if copVeh then
      pcall(function()
        local get = g("getObjectByID")
        local veh = (copId and type(get) == "function" and get(copId)) or copVeh
        veh:delete()
      end)
    end
    if skinSwapped then
      -- Back to the paint design the car wore. A part that is not "<model>_skin_<name>" cannot go through
      -- setSkin, so it is put back the way setSkin works inside.
      local restored = pcall(function()
        if skinBefore ~= nil or partBefore == nil or partBefore == "" then
          g("core_vehicle_partmgmt").setSkin(skinBefore)
        else
          local veh = g("getPlayerVehicle")(0)
          local data = g("core_vehicle_manager").getVehicleData(veh:getID())
          paintNode(data).chosenPartName = partBefore
          g("core_vehicles").replaceVehicle(veh.JBeam, { config = data.config }, veh)
        end
      end)
      ctx.record("skinRestored", restored)
    end
  end)

  ---------------------------------------------------------------------------------------------
  -- The run, as a list of steps
  ---------------------------------------------------------------------------------------------
  local steps = {}
  local function step(name, fn) steps[#steps + 1] = { name = name, fn = fn } end
  local stepIndex = 0
  local function nextStep()
    stepIndex = stepIndex + 1
    local s = steps[stepIndex]
    if not s then return ctx.finish("done") end
    ctx.log("step " .. stepIndex .. ": " .. s.name)
    s.fn(nextStep)
  end

  local A, B            -- player car, cop car
  local slowStamps = true
  local template        -- a baked punch layer on the player's car (copied for cluster B)

  step("baseline frame time", function(done)
    say("starting, hands off for about 90 seconds", 6)
    measureFrames("framesBaseline", MEASURE_S, done)
  end)

  step("remember the camera", function(done)
    if not captureCamera() then return ctx.finish("error") end
    done()
  end)

  step("switch the player's car to the Dynamic Textures paint design", function(done)
    if skinBefore == DYNAMIC_SKIN then
      ctx.log("already on the Dynamic Textures paint design")
      return done()
    end
    skinSwapped = true
    try("setSkin", function() g("core_vehicle_partmgmt").setSkin(DYNAMIC_SKIN) end)
    ctx.after(params.swapWaitS, function()
      local veh = playerVeh()
      local skinNow, partNow
      if veh then skinNow, partNow = skinOf(veh) end
      ctx.record("playerAfterSwap", { skin = skinNow, paintPart = partNow })
      if not ctx.check("player car now wears the Dynamic Textures paint design", skinNow == DYNAMIC_SKIN,
          "paint part is " .. tostring(partNow) .. " (a car without that vanilla skin cannot be painted)") then
        say("this car has no Dynamic Textures paint design; try a vanilla car", 12)
        return ctx.finish("error")
      end
      done()
    end)
  end)

  step("own projection for the player's car", function(done)
    A = makeProjection("player", playerVeh, params.resolution)
    if not A then return ctx.finish("error") end
    ctx.after(0.5, function()
      pickMaterial(A)
      bakeFill(A)
      say("check A: the car should look painted as before (no holes yet)", 5)
      ctx.after(3, done)
    end)
  end)

  step("timing probe: when can a stamp be read?", function(done)
    local spec = { x = 0, z = 0, scale = 0.10, texture = "marker.png", label = "marker" }
    local camM = camAt(A, spec.x, spec.z)
    local probe = {}
    local function read(tag)
      prepare(A, spec)
      local layer = decalFor(A, camM, spec)
      probe[tag] = layer and { decalPos = xyz(layer.decalPos), decalNorm = xyz(layer.decalNorm),
        zBufferDepth = layer.zBufferDepth } or "no data"
      return layer
    end
    if not camM then
      ctx.check("probe camera built", false)
      return done()
    end
    try("getSettings", function()
      local settings = A.dp:getSettings()
      probe.settings = settings
      if type(settings) == "number" and math.floor(settings / P.SETTING_USE_MOUSE_POS) % 2 == 1 then
        A.dp:toggleSetting(P.SETTING_USE_MOUSE_POS)   -- cursor at the screen centre, not at the mouse
        probe.mousePosTurnedOff = true
      end
    end)
    read("cold")                                       -- no preview pass ever ran
    try("player projectDynamicDecals", function() A.dp:projectDynamicDecals(camM, cam.proj) end)
    read("sameFrame")
    afterFrames(1, function()
      read("nextFrame")
      afterFrames(2, function()
        local layer = read("threeFrames")
        local final = type(probe.threeFrames) == "table" and probe.threeFrames.decalPos
        local function same(tag)
          local p = type(probe[tag]) == "table" and probe[tag].decalPos
          return (p and final) and dist(p, final) <= SAME_POS_M or false
        end
        probe.coldSame, probe.sameFrameSame, probe.nextFrameSame = same("cold"), same("sameFrame"),
          same("nextFrame")
        slowStamps = not probe.coldSame
        probe.slowStamps = slowStamps
        ctx.record("probe", probe)
        ctx.check("a decal could be read for the camera", layer ~= nil)
        ctx.log(slowStamps and "stamps need the preview pass and a wait: using the slow path"
          or "stamps can be read at once: using the fast path")
        if layer then
          local status = bake(A, { layer })
          ctx.check("marker stamp baked", status == P.BAKE_OK, P.bakeStatusText(status))
          ctx.record("markerLayer", plainLayer(layer))
        end
        try("flushDynamicTextures", function() A.dp:flushDynamicTextures() end)
        done()
      end)
    end)
  end)

  step("size row", function(done)
    local specs = P.scaleRow(SCALE_ROW, SCALE_ROW_SPACING_M, SCALE_ROW_Z)
    for _, s in ipairs(specs) do s.texture = "marker.png" end
    ctx.record("scaleRow", { scales = SCALE_ROW, spacingM = SCALE_ROW_SPACING_M })
    stampAll(A, specs, slowStamps, nil, done)
  end)

  step("look variants row", function(done)
    local s = params.stampScale
    local variants = {
      { label = "1 colour only", texture = "punch_1.png" },
      { label = "2 metallic 1 rough 0.4", texture = "punch_1.png", metallic = 1, roughness = 0.4 },
      { label = "3 metallic 0 rough 1", texture = "punch_1.png", metallic = 0, roughness = 1 },
      { label = "4 metal + rough maps", texture = "punch_1.png", metallic = 1, roughness = 1,
        metalMap = "punch_metal.png", roughMap = "punch_rough.png" },
      { label = "5 two parts: lip", texture = "lip_1.png", metallic = 1, roughness = 0.35 },
      { label = "6 big (x4) with maps", texture = "punch_2.png", metallic = 1, roughness = 1, big = true,
        metalMap = "punch_metal.png", roughMap = "punch_rough.png" },
    }
    local specs = {}
    for i, v in ipairs(variants) do
      v.x = (i - (#variants + 1) / 2) * VARIANT_ROW_SPACING_M
      v.z = VARIANT_ROW_Z
      v.scale = v.big and s * 4 or s
      specs[#specs + 1] = v
      if v.texture == "lip_1.png" then
        specs[#specs + 1] = { label = "5 two parts: core", texture = "core.png", metallic = 0, roughness = 1,
          x = v.x, z = v.z, scale = s }
      end
    end
    local labels = {}
    for _, v in ipairs(variants) do labels[#labels + 1] = v.label end
    ctx.record("variantRow", { labels = labels, spacingM = VARIANT_ROW_SPACING_M, stampScale = s })
    stampAll(A, specs, slowStamps, nil, done)
  end)

  local function clusterSpecs(count, box, seed)
    local specs = P.cluster(count, box.cx, box.cz, box.halfW, box.halfH, seed, 3)
    for _, s in ipairs(specs) do
      s.scale = params.stampScale
      s.texture = "punch_" .. s.variant .. ".png"
      s.metallic, s.roughness = 1, 0.45
    end
    return specs
  end

  step("cluster A: stamped one by one through cameras", function(done)
    local specs = clusterSpecs(params.clusterA, CLUSTER_A, 7)
    local t0 = ctx.elapsed()
    stampAll(A, specs, slowStamps, A.stampMs, function()
      local s = P.stats(A.stampMs)
      A.report.clusterA = { count = #specs, bakeMs = s, wallS = ctx.elapsed() - t0, slow = slowStamps }
      ctx.log(string.format("cluster A: %d stamps, bake mean %.2f ms, max %.2f ms", s.count, s.mean, s.max))
      template = specs[1] and specs[1].layer
      done()
    end)
  end)

  -- Copies of one baked stamp, moved with setDecalWorldTransform (no camera, no readback).
  local function cloneCluster(car, source, count, box, seed, key)
    local veh = car.getVeh()
    local report = { count = count }
    car.report[key] = report
    if type(source) ~= "table" then
      report.error = "no template layer"
      return
    end
    local m0 = try(car.tag .. " getDecalWorldTransform", function() return car.dp:getDecalWorldTransform(source) end)
    local p0 = m0 and xyz(try(car.tag .. " transform origin", function() return m0:mulP3F(Point3F(0, 0, 0)) end))
    local vehPos = veh and xyz(try("veh:getPosition", function() return veh:getPosition() end))
    if not (m0 and p0 and vehPos) then
      report.error = "decal transform not readable"
      return
    end
    -- Is the decal's "world transform" real world space, or the car's own space?
    report.templatePos, report.distanceToCarM = p0, dist(p0, vehPos)
    local inWorld = report.distanceToCarM <= NEAR_CAR_M
    report.space = inWorld and "world" or "car"
    local right, up = cam.right, cam.up
    if not inWorld then
      -- the car's own space: turn the camera's right / up with this car's inverse ref-node matrix, read now
      local rinv = try(car.tag .. " refNodeMatrix inverse", function()
        return veh:getRefNodeMatrix():copy():fullInverse()
      end)
      if not rinv then
        report.error = "ref-node matrix not readable"
        return
      end
      local o = xyz(rinv:mulP3F(Point3F(0, 0, 0)))
      right = sub(xyz(rinv:mulP3F(Point3F(cam.right.x, cam.right.y, cam.right.z))), o)
      up = sub(xyz(rinv:mulP3F(Point3F(cam.up.x, cam.up.y, cam.up.z))), o)
    end
    local specs = P.cluster(count, 0, 0, box.halfW, box.halfH, seed, 3)
    local layers = {}
    local buildMs = timed(function()
      for _, s in ipairs(specs) do
        local layer = try(car.tag .. " clone stamp", function()
          local copy = {}
          for k, v in pairs(source) do copy[k] = v end
          copy.viewToScreen = source.viewToScreen:copy()
          copy.worldToViewToScreen = source.worldToViewToScreen:copy()
          copy.uid, copy.name, copy.children = uid("c"), "pog hole copy", {}
          copy.decalColorTexturePath = STAMP_DIR .. "punch_" .. s.variant .. ".png"
          local shift = MatrixF(true)
          shift:setPosition(vec3(right.x * s.x + up.x * s.z, right.y * s.x + up.y * s.z,
            right.z * s.x + up.z * s.z))
          car.dp:setDecalWorldTransform(copy, shift:mul(m0:copy()))
          return copy
        end)
        if layer then layers[#layers + 1] = layer end
      end
    end)
    report.built, report.buildMs = #layers, buildMs
    if #layers == 0 then return end
    local single = {}
    local singles = math.min(20, #layers)
    for i = 1, singles do bake(car, { layers[i] }, single) end
    report.singleBakeMs = P.stats(single)
    local rest = {}
    for i = singles + 1, #layers do rest[#rest + 1] = layers[i] end
    if #rest > 0 then
      local status, ms = bake(car, rest)
      report.batch = { count = #rest, ms = ms, status = status, text = P.bakeStatusText(status) }
    end
    report.lastPos = xyz(try(car.tag .. " getDecalWorldPos", function()
      return car.dp:getDecalWorldPos(layers[#layers])
    end))
    ctx.check(car.tag .. ": moved copies baked (" .. key .. ")", report.singleBakeMs.count > 0
      and car.firstBadBake == nil, string.format("%d built, single bake mean %.2f ms", #layers,
      report.singleBakeMs.mean))
  end

  step("cluster B: moved copies baked without a camera", function(done)
    -- A template stamped at the centre of cluster B, then copies around it.
    local spec = { x = CLUSTER_B.cx, z = CLUSTER_B.cz, scale = params.stampScale, texture = "punch_1.png",
      metallic = 1, roughness = 0.45 }
    stampAll(A, { spec }, slowStamps, nil, function()
      cloneCluster(A, spec.layer or template, params.clusterB, CLUSTER_B, 19, "clusterB")
      done()
    end)
  end)

  step("frame time with per-frame upkeep", function(done)
    say("check B: holes on the car's side (two clusters, two rows)", 6)
    measureFrames("framesUpkeepOn", MEASURE_S, done)
  end)

  step("frame time without upkeep (do the holes stay?)", function(done)
    A.upkeep = false
    try("player setEnabled(false)", function()
      A.dp:setEnabled(false)
      A.dp:flushDynamicTextures()
      A.dp:combineTextures(A.set)
    end)
    measureFrames("framesUpkeepOff", MEASURE_S, done)
  end)

  step("second car: spawn a Roamer sheriff", function(done)
    if not params.cop then return done() end
    local pos = { x = cam.vehPos.x + cam.vehDir.x * COP_AHEAD_M, y = cam.vehPos.y + cam.vehDir.y * COP_AHEAD_M,
      z = cam.vehPos.z + cam.vehDir.z * COP_AHEAD_M + 0.3 }
    local ms
    ms, copVeh = timed(function()
      return try("spawnNewVehicle", function()
        local rot = g("quatFromDir")(vec3(cam.vehDir.x, cam.vehDir.y, 0), vec3(0, 0, 1))
        return g("core_vehicles").spawnNewVehicle(COP_MODEL, { config = COP_CONFIG, pos = vec3(pos.x, pos.y, pos.z),
          rot = rot, autoEnterVehicle = false, cling = true })
      end)
    end)
    if not ctx.check("second car spawned", copVeh ~= nil, string.format("%.0f ms", ms)) then
      return done()
    end
    copId = try("cop getID", function() return copVeh:getID() end)
    ctx.after(2, function()
      -- Same change vanilla setSkin makes, on a car that is not the player's.
      local data = vehData(copVeh)
      local node = paintNode(data)
      local ok = false
      if node then
        node.chosenPartName = COP_MODEL .. "_skin_" .. DYNAMIC_SKIN
        ok = try("replaceVehicle (cop paint design)", function()
          g("core_vehicles").replaceVehicle(COP_MODEL, { config = data.config }, copVeh)
          return true
        end) == true
      end
      ctx.check("second car: paint design change sent", ok, node and "" or "no paint_design slot in its config")
      ctx.after(params.swapWaitS, done)
    end)
  end)

  local function copNow()
    local get = g("getObjectByID")
    return (copId and type(get) == "function" and try("getObjectByID", get, copId)) or copVeh
  end

  step("second car: own projection, livery layer, holes", function(done)
    if not (params.cop and copVeh) then return done() end
    local veh = copNow()
    local skinNow, partNow
    if veh then skinNow, partNow = skinOf(veh) end
    ctx.check("second car wears the Dynamic Textures paint design", skinNow == DYNAMIC_SKIN,
      "paint part is " .. tostring(partNow))
    -- The camera of the player's car, re-used in the second car's own space: same spot on its side.
    B = makeProjection("cop", copNow, params.copResolution)
    if not B then return done() end
    ctx.after(0.5, function()
      pickMaterial(B)
      bakeFill(B)
      local livery = {}
      for _, path in ipairs(COP_LIVERY_PATHS) do
        local status = bake(B, { {
          type = P.LAYER_TEXTURE_FILL, blendMode = P.BLEND_NORMAL, color = Point4F(1, 1, 1, 1),
          colorPaletteMapId = P.OWN_COLOR_PALETTE_ID, fillTexturePath = path, scale = Point2F(1, 1),
          offset = Point2F(0, 0), enabled = true, locked = false, uid = uid("t"), name = "pog livery",
          children = {},
        } })
        livery[#livery + 1] = { path = path, status = status, text = P.bakeStatusText(status) }
        if status == P.BAKE_OK then break end
      end
      B.report.livery = livery
      ctx.check("second car: police livery baked as a layer", livery[#livery].status == P.BAKE_OK,
        livery[#livery].text)
      B.firstBadBake = nil          -- the path tries above are expected to fail until one fits
      local marker = { x = 0, z = 0, scale = 0.10, texture = "marker.png", label = "cop marker" }
      local specs = clusterSpecs(params.copCluster, CLUSTER_A, 31)
      table.insert(specs, 1, marker)
      local t0 = ctx.elapsed()
      stampAll(B, specs, slowStamps, B.stampMs, function()
        local s = P.stats(B.stampMs)
        B.report.clusterA = { count = #specs, bakeMs = s, wallS = ctx.elapsed() - t0, slow = slowStamps }
        ctx.check("second car: holes baked", s.count > 0 and B.firstBadBake == nil,
          string.format("%d stamps, bake mean %.2f ms", s.count, s.mean))
        local spec = { x = CLUSTER_B.cx, z = CLUSTER_B.cz, scale = params.stampScale, texture = "punch_1.png",
          metallic = 1, roughness = 0.45 }
        stampAll(B, { spec }, slowStamps, nil, function()
          cloneCluster(B, spec.layer, params.copCluster, CLUSTER_B, 43, "clusterB")
          done()
        end)
      end)
    end)
  end)

  step("frame time with both cars painted", function(done)
    if not B then return done() end
    say("check C: the sheriff car ahead should show its livery and holes on the same side", 6)
    measureFrames("framesTwoCarsUpkeepOn", MEASURE_S, function()
      B.upkeep = false
      try("cop setEnabled(false)", function()
        B.dp:setEnabled(false)
        B.dp:flushDynamicTextures()
        B.dp:combineTextures(B.set)
      end)
      measureFrames("framesTwoCarsUpkeepOff", MEASURE_S, done)
    end)
  end)

  step("look around", function(done)
    say(string.format("look around both cars now (%d s). Zoom in on the holes. Drive and crash if you like.",
      params.holdS), 12)
    local t0 = ctx.elapsed()
    ctx.every(1, function()
      if finishRequested or ctx.elapsed() - t0 >= params.holdS then
        done()
        return false
      end
    end)
  end)

  step("clear the player's car", function(done)
    local ms = timed(function()
      try("clearBakedTextures", function() A.dp:clearBakedTextures() end)
    end)
    A.report.clearMs = ms
    bakeFill(A)
    say("check D: the holes on YOUR car should be gone now (the sheriff car keeps its holes)", 6)
    ctx.after(5, done)
  end)

  nextStep()
end

return M
