-- The paint spike against a small stand-in for the livery engine: the flow must hold together in plain
-- Lua (order of steps, bookkeeping, cleanup) before it costs an in-game run. It proves nothing about
-- the real engine calls.
local load = require("modfile")
local Session = load("lua/ge/extensions/pog/spike/session.lua")

local SAVED = {}
local GLOBALS = { "pog_spike_paint_plan", "DecalProjection", "MatrixF", "Point2I", "Point2F", "Point3F", "Point4F",
  "vec3", "getCameraTransform", "getCameraProjMatrix", "getPlayerVehicle", "core_vehicle_partmgmt",
  "core_vehicle_manager", "core_camera", "core_vehicles", "getObjectByID", "quatFromDir", "hptimer",
  "ui_message" }

local world            -- the fake world of one test

local function v3(x, y, z) return { x = x, y = y, z = z } end

-- Translation-only matrices are enough: the spike only shifts cameras and reads positions.
local Matrix = {}
Matrix.__index = Matrix
local function matrix(t) return setmetatable({ t = t or v3(0, 0, 0) }, Matrix) end
function Matrix:copy() return matrix(v3(self.t.x, self.t.y, self.t.z)) end
function Matrix:setPosition(p)
  self.t = v3(p.x, p.y, p.z)
  return self
end
function Matrix:mul(o)
  self.t = v3(self.t.x + o.t.x, self.t.y + o.t.y, self.t.z + o.t.z)
  return self
end
function Matrix:fullInverse()
  self.t = v3(-self.t.x, -self.t.y, -self.t.z)
  return self
end
Matrix.inverse = Matrix.fullInverse
function Matrix:mulP3F(p) return v3(p.x + self.t.x, p.y + self.t.y, p.z + self.t.z) end
function Matrix:getColumn4F(i)
  local t = self.t
  local cols = { { 1, 0, 0, 0 }, { 0, 1, 0, 0 }, { 0, 0, 1, 0 }, { t.x, t.y, t.z, 1 } }
  return { toTable = function() return cols[i + 1] end }
end

local function newVehicle(model, pos, paintPart)
  world.nextId = world.nextId + 1
  local veh = { id = world.nextId, JBeam = model, pos = pos, color = { x = 0.1, y = 0.2, z = 0.3, w = 1 },
    textureSets = 0, deleted = false }
  veh.data = { config = { partsTree = { id = "root", children = {
    body = { id = "body", children = { paint_design = { id = "paint_design", chosenPartName = paintPart } } },
  } } }, vdata = { activePartsData = {} } }
  function veh:getID() return self.id end
  function veh:getPosition() return self.pos end
  function veh.getDirectionVector(_) return v3(1, 0, 0) end
  function veh.getDirectionVectorUp(_) return v3(0, 0, 1) end
  -- In-game run 2026-12-10: decals read through a ref-node matrix taken before the paint-design respawn came
  -- back with NaN positions. The stand-in hands out the car's own matrix object, and a respawn spoils it.
  veh.ref = matrix(v3(pos.x, pos.y, pos.z))
  function veh:getRefNodeMatrix() return self.ref end
  function veh:respawn()
    self.ref.t = v3(0 / 0, 0 / 0, 0 / 0)
    self.ref = matrix(v3(self.pos.x, self.pos.y, self.pos.z))
  end
  function veh:getDecalProjectionShape() return { shapeOf = self.id } end
  function veh:setTextureSet(tag, set)
    self.textureSets = self.textureSets + 1
    self.textureTag, self.textureSet = tag, set
  end
  function veh:delete() self.deleted = true end
  world.vehicles[veh.id] = veh
  return veh
end

local function paintPartOf(veh)
  return veh.data.config.partsTree.children.body.children.paint_design.chosenPartName
end

local function newProjection(_, resolution)
  local dp = { resolution = resolution, baked = {}, cleared = 0, settings = world.settings or 0,
    set = { id = #world.projections + 1 }, previews = 0 }
  function dp:getTextureSet() return self.set end
  function dp:setShape(shape) self.shape = shape end
  function dp.setWorldTransform(_) end
  function dp.setTransform(_) end
  function dp:setEnabled(on) self.enabled = on end
  function dp:getShapeMaterialNames()
    local model = world.vehicles[self.shape.shapeOf].JBeam
    return { [0] = model .. "_glass", [1] = world.bodyMaterial or model }
  end
  function dp:clearMaterialIdx() self.materials = {} end
  function dp:addMaterialIdx(k) self.materials[#self.materials + 1] = k end
  function dp:getSettings() return self.settings end
  function dp:toggleSetting(flag) self.settings = self.settings - flag end
  function dp:setDecalTexturePath(kind, path) self["path_" .. kind] = path end
  function dp:projectDynamicDecals() self.previews = self.previews + 1 end
  function dp:flushDynamicTextures() self.flushed = (self.flushed or 0) + 1 end
  function dp:combineTextures() self.combined = (self.combined or 0) + 1 end
  function dp:clearBakedTextures()
    self.cleared = self.cleared + 1
    self.baked = {}
  end
  function dp:getDecalData(camM)
    if world.failDecalData then error("no decal under the cursor") end
    -- "Cold" reads (no preview pass yet) land elsewhere when the world needs a preview first.
    local wobble = (world.needsPreview and self.previews == 0) and 1 or 0
    return { type = 0, decalPos = v3(camM.t.x + wobble, camM.t.y + 3, camM.t.z), decalNorm = v3(0, -1, 0),
      zBufferDepth = 0.5, decalColorTexturePath = self.path_color, decalScale = self.decalScale,
      viewToScreen = matrix(), worldToViewToScreen = matrix() }
  end
  function dp:bakeLayers(layers, jbeam)
    self.jbeam = jbeam
    local status = 0
    for _, layer in ipairs(layers) do
      if layer.type == 2 and not layer.fillTexturePath:find("%.DDS$") then
        status = 16
      else
        self.baked[#self.baked + 1] = layer
      end
    end
    return { status = { code = status }, layers = {} } -- the game answers status = { code = n }
  end
  function dp:getDecalWorldTransform(layer)
    local base = world.vehicles[self.shape.shapeOf].pos
    return matrix(v3(base.x + layer.decalPos.x, base.y + layer.decalPos.y, base.z + layer.decalPos.z))
  end
  function dp.setDecalWorldTransform(_, layer, m) layer.movedTo = v3(m.t.x, m.t.y, m.t.z) end
  function dp.getDecalWorldPos(_, layer) return layer.movedTo or layer.decalPos end
  world.projections[#world.projections + 1] = dp
  return dp
end

local function install(options)
  options = options or {}
  world = { nextId = 0, vehicles = {}, projections = {}, messages = {}, skinCalls = {}, replaced = 0,
    settings = options.settings, needsPreview = options.needsPreview, failDecalData = options.failDecalData,
    bodyMaterial = options.bodyMaterial }
  world.player = newVehicle("etk800", v3(100, 200, 0.5), options.paintPart)
  for _, name in ipairs(GLOBALS) do SAVED[name] = rawget(_G, name) end
  _G.pog_spike_paint_plan = load("lua/ge/extensions/pog/spike/paint/plan.lua")
  _G.DecalProjection = newProjection
  _G.MatrixF = function() return matrix() end
  _G.Point2I = function(x, y) return { x = x, y = y } end
  _G.Point2F = function(x, y) return { x = x, y = y } end
  _G.Point3F = v3
  _G.Point4F = function(x, y, z, w) return { x = x, y = y, z = z, w = w } end
  _G.vec3 = v3
  local camPos = options.camPos or v3(100, 197, 1.3)
  _G.getCameraTransform = function() return matrix(v3(camPos.x, camPos.y, camPos.z)) end
  _G.getCameraProjMatrix = function() return matrix() end
  _G.core_camera = {
    getPosition = function() return camPos end,
    getForward = function() return options.camForward or v3(0, 1, 0) end,
  }
  _G.getPlayerVehicle = function() return world.player end
  _G.getObjectByID = function(id) return world.vehicles[id] end
  _G.core_vehicle_manager = { getVehicleData = function(id) return world.vehicles[id].data end }
  _G.core_vehicle_partmgmt = {
    setSkin = function(skin)
      world.skinCalls[#world.skinCalls + 1] = skin == nil and "<none>" or skin
      if skin == "dynamicTextures" and options.noDynamicSkin then return end
      world.player.data.config.partsTree.children.body.children.paint_design.chosenPartName =
        skin and (world.player.JBeam .. "_skin_" .. skin) or nil
      world.player:respawn()
    end,
  }
  _G.core_vehicles = {
    spawnNewVehicle = function(model, opts)
      world.cop = newVehicle(model, v3(opts.pos.x, opts.pos.y, opts.pos.z), model .. "_skin_sheriff")
      world.copConfig = opts.config
      return world.cop
    end,
    replaceVehicle = function(_, data, veh)
      world.replaced = world.replaced + 1
      veh.data.config = data.config
      veh:respawn()
    end,
  }
  _G.quatFromDir = function() return { x = 0, y = 0, z = 0, w = 1 } end
  _G.hptimer = function() return { stopAndReset = function() return 0.25 end } end
  _G.ui_message = function(text) world.messages[#world.messages + 1] = text end
end

local function uninstall()
  for _, name in ipairs(GLOBALS) do _G[name] = SAVED[name] end
end

local function run(params)
  local spike = load("lua/ge/extensions/pog/spike/paint.lua")
  local defaults = { holdS = 2, clusterA = 12, clusterB = 30, copCluster = 8, swapWaitS = 0.1 }
  for k, v in pairs(params or {}) do defaults[k] = v end
  local s = Session.new("paint", spike, { params = defaults, timeout = spike.spikeInfo.timeout })
  s:start()
  local t = 0
  while not s.finished and t < 400 do
    s:step(1 / 60)
    t = t + 1 / 60
  end
  return s.result, spike
end

local function failed(result)
  local out = {}
  for _, c in ipairs(result.checks) do
    if not c.ok then out[#out + 1] = c.name .. " (" .. tostring(c.detail) .. ")" end
  end
  return out
end

local function countType(dp, layerType)
  local n = 0
  for _, layer in ipairs(dp.baked) do
    if layer.type == layerType then n = n + 1 end
  end
  return n
end

describe("paint spike (stand-in livery engine)", function()
  it("paints both cars, measures, clears the player's car and puts everything back", function()
    install({ paintPart = "etk800_skin_stripes", settings = 4 })
    local r = run()
    uninstall()
    expect(failed(r)).toEqual({})
    expect(r.status).toBe("done")
    -- player: one projection at the vanilla resolution on the dynamic skin, restored afterwards
    expect(world.skinCalls).toEqual({ "dynamicTextures", "stripes" })
    expect(paintPartOf(world.player)).toBe("etk800_skin_stripes")
    local a, b = world.projections[1], world.projections[2]
    expect(a.resolution).toEqual({ x = 4096, y = 2048 })
    expect(a.materials).toEqual({ 1 })
    expect(a.jbeam).toBe("etk800")
    expect(a.settings).toBe(0)                    -- mouse-position cursor turned off
    expect(world.player.textureTag).toBe("@DynamicTexture")
    expect(a.cleared).toBe(1)
    expect(#a.baked).toBe(1)                      -- only the fresh fill is left after the clear
    local car = r.records.car_player
    -- fill + marker + 4 size stamps + 7 variant stamps + cluster A + template + cluster B + fill again
    expect(car.bakes).toBe(1 + 1 + 4 + 7 + 12 + 1 + 30 + 1)
    expect(car.badBakes).toBe(0)
    -- every stamp was read through a sound camera: real numbers, in the stamped car's own space
    local function finite(p) return p.x == p.x and p.y == p.y and p.z == p.z end
    for _, layer in ipairs(a.baked) do
      if layer.type == 0 then expect(finite(layer.decalPos)).toBe(true) end
    end
    for _, layer in ipairs(b.baked) do
      if layer.type == 0 and not layer.movedTo then
        expect(finite(layer.decalPos)).toBe(true)
        expect(layer.decalPos.x).toBeNear(100 - 109, 1.5) -- camera x 100, sheriff car at x 109
      end
    end
    expect(car.clusterA.count).toBe(12)
    expect(car.clusterB.built).toBe(30)
    expect(car.clusterB.singleBakeMs.count).toBe(20)
    expect(car.clusterB.batch.count).toBe(10)
    expect(car.clusterB.space).toBe("world")
    -- cop: spawned ahead, switched to the dynamic skin by config, own smaller projection, livery layer
    expect(world.copConfig).toBe("vehicles/roamer/sheriff.pc")
    expect(world.replaced).toBe(1)
    expect(world.cop.pos.x).toBeNear(109, 1e-6)
    expect(b.resolution).toEqual({ x = 2048, y = 1024 })
    expect(b.jbeam).toBe("roamer")
    expect(countType(b, 1)).toBe(1)
    expect(countType(b, 2)).toBe(1)
    expect(countType(b, 0)).toBe(1 + 8 + 1 + 8)   -- marker, cluster, template, copies
    expect(#r.records.car_cop.livery).toBe(3)     -- two paths refused, the third fits
    expect(world.cop.deleted).toBe(true)
    -- measurements and the fast path
    expect(r.records.probe.slowStamps).toBe(false)
    expect(r.records.probe.mousePosTurnedOff).toBe(true)
    expect(r.records.framesBaseline.count > 100).toBeTruthy()
    expect(r.records.framesUpkeepOff.mean).toBeNear(1000 / 60, 0.01)
    expect(r.records.framesTwoCarsUpkeepOn.count > 100).toBeTruthy()
    expect(a.enabled).toBe(false)
    expect(#world.messages >= 5).toBeTruthy()
  end)

  it("uses the slow path when a stamp cannot be read without a preview pass", function()
    install({ paintPart = "etk800_skin_stripes", needsPreview = true })
    local r = run({ cop = false })
    uninstall()
    expect(failed(r)).toEqual({})
    expect(r.records.probe.slowStamps).toBe(true)
    expect(r.records.probe.coldSame).toBe(false)
    expect(r.records.probe.sameFrameSame).toBe(true)
    expect(r.records.car_player.clusterA.slow).toBe(true)
    expect(world.projections[1].previews >= 12).toBeTruthy()
    expect(#world.projections).toBe(1)
    expect(world.cop).toBeNil()
  end)

  it("ends early on finish()", function()
    install({ paintPart = "etk800_skin_stripes" })
    local spike = load("lua/ge/extensions/pog/spike/paint.lua")
    local s = Session.new("paint", spike, { params = { holdS = 300, clusterA = 4, clusterB = 4, cop = false,
      swapWaitS = 0.1 }, timeout = 600 })
    s:start()
    local t = 0
    while not s.finished and t < 60 do
      s:step(1 / 60)
      t = t + 1 / 60
      if t > 30 then spike.finish() end
    end
    uninstall()
    expect(s.finished).toBe(true)
    expect(s.result.status).toBe("done")
    expect(t < 45).toBeTruthy()
  end)

  it("refuses to start when the camera is not beside the car, and changes nothing", function()
    install({ paintPart = "etk800_skin_stripes", camPos = v3(94, 200, 1.5), camForward = v3(1, 0, 0) })
    local r = run()
    uninstall()
    expect(r.status).toBe("error")
    expect(failed(r)[1]).toContain("camera is beside the car")
    expect(world.skinCalls).toEqual({})
    expect(#world.projections).toBe(0)
    expect(world.messages[#world.messages]).toContain("beside the driver's door")
  end)

  it("stops and restores when the car has no Dynamic Textures paint design", function()
    install({ paintPart = "etk800_skin_stripes", noDynamicSkin = true })
    local r = run()
    uninstall()
    expect(r.status).toBe("error")
    expect(failed(r)[1]).toContain("Dynamic Textures")
    expect(#world.projections).toBe(0)
    expect(world.skinCalls).toEqual({ "dynamicTextures", "stripes" })
  end)

  it("keeps going and still cleans up when the engine refuses to read a decal", function()
    install({ paintPart = nil, failDecalData = true })
    local r = run()
    uninstall()
    expect(r.status).toBe("done")
    expect(#failed(r) > 0).toBeTruthy()
    expect(r.records.calls["player getDecalData"].failed > 0).toBeTruthy()
    expect(r.records.calls["player getDecalData"].error).toContain("no decal under the cursor")
    expect(world.skinCalls).toEqual({ "dynamicTextures", "<none>" })
    expect(world.cop.deleted).toBe(true)
    expect(r.records.car_player.clusterB.error).toBe("no template layer")
  end)

  it("puts back a paint part that setSkin cannot name", function()
    install({ paintPart = "common_wrap_carbon" })
    local r = run({ cop = false })
    uninstall()
    expect(r.status).toBe("done")
    expect(paintPartOf(world.player)).toBe("common_wrap_carbon")
    expect(r.records.skinRestored).toBe(true)
  end)

  it("skips the swap when the car already wears the dynamic skin", function()
    install({ paintPart = "etk800_skin_dynamicTextures" })
    local r = run({ cop = false })
    uninstall()
    expect(failed(r)).toEqual({})
    expect(world.skinCalls).toEqual({})
  end)
end)
