-- pog_weapons_holes: bullet hole bookkeeping and placement (pure, no engine calls).
--
-- Holes on cars are anchored to the three nodes of the collision triangle that was hit,
-- with barycentric weights, so they move and bend with the car; each frame the glue reads
-- those nodes' positions and asks place() where to draw. World holes are fixed points.
-- Both lists are capped (oldest first out) so the per-frame cost stays bounded.

local M = {}

M.DEFAULT_MAX_PER_CAR = 48
M.DEFAULT_MAX_WORLD = 150

-- Texture and size per surface kind. size = diameter * sizeFactor (m), clamped to minSize.
-- Sizes after in-game run 2 ("way too big"): the visible hole is about half of the texture, so a 9 mm
-- round gives a ~1.2 cm hole with a chipped ring on steel, a ~2.5 cm pock mark in concrete and a
-- ~11 cm crack star in glass.
M.LOOKS = {
  steel = { texture = "art/pog/decals/hole_metal.png", sizeFactor = 2.7, minSize = 0.018 },
  plastic = { texture = "art/pog/decals/hole_plastic.png", sizeFactor = 2.7, minSize = 0.018 },
  light = { texture = "art/pog/decals/hole_plastic.png", sizeFactor = 2.7, minSize = 0.018 },
  windshield = { texture = "art/pog/decals/hole_glass.png", sizeFactor = 12, minSize = 0.08 },
  glass = { texture = "art/pog/decals/hole_glass.png", sizeFactor = 12, minSize = 0.08 },
  concrete = { texture = "art/pog/decals/hole_concrete.png", sizeFactor = 4, minSize = 0.03 },
  asphalt = { texture = "art/pog/decals/hole_concrete.png", sizeFactor = 3.5, minSize = 0.025 },
  terrain = { texture = "art/pog/decals/hole_concrete.png", sizeFactor = 3.5, minSize = 0.025 },
}

function M.look(kind, diameter)
  local l = M.LOOKS[kind] or M.LOOKS.steel
  local size = math.max(l.minSize, (diameter or 0.009) * l.sizeFactor)
  return l.texture, size
end

local Store = {}
Store.__index = Store

function M.new(opts)
  opts = opts or {}
  return setmetatable({
    maxPerCar = opts.maxPerCar or M.DEFAULT_MAX_PER_CAR,
    maxWorld = opts.maxWorld or M.DEFAULT_MAX_WORLD,
    cars = {},       -- vehId -> list of holes (oldest first)
    world = {},      -- list of holes (oldest first)
    added = 0,
  }, Store)
end

function Store:setLimits(maxPerCar, maxWorld)
  self.maxPerCar = maxPerCar or self.maxPerCar
  self.maxWorld = maxWorld or self.maxWorld
  for _, list in pairs(self.cars) do
    while #list > self.maxPerCar do table.remove(list, 1) end
  end
  while #self.world > self.maxWorld do table.remove(self.world, 1) end
end

--- hole = { nodes = {a, b, c}, bary = {wa, wb, wc}, kind, diameter, normalSign (+1/-1), roll (rad) }
function Store:addCar(vehId, hole)
  if type(hole.nodes) ~= "table" or #hole.nodes ~= 3 or type(hole.bary) ~= "table" then return false end
  local list = self.cars[vehId] or {}
  list[#list + 1] = hole
  while #list > self.maxPerCar do table.remove(list, 1) end
  self.cars[vehId] = list
  self.added = self.added + 1
  return true
end

--- hole = { pos, normal, kind, diameter, roll }
function Store:addWorld(hole)
  if not hole.pos or not hole.normal then return false end
  self.world[#self.world + 1] = hole
  while #self.world > self.maxWorld do table.remove(self.world, 1) end
  self.added = self.added + 1
  return true
end

function Store:clearCar(vehId)
  self.cars[vehId] = nil
end

--- Drop a car's holes on one break group (a pane or light that just broke: its holes would float in the air).
function Store:clearCarGroup(vehId, group)
  local list = self.cars[vehId]
  if not list or group == nil then return 0 end
  local removed = 0
  for i = #list, 1, -1 do
    if list[i].group == group then
      table.remove(list, i)
      removed = removed + 1
    end
  end
  return removed
end

function Store:clear()
  self.cars = {}
  self.world = {}
end

function Store:counts()
  local cars, holes = 0, 0
  for _, list in pairs(self.cars) do
    cars = cars + 1
    holes = holes + #list
  end
  return { cars = cars, carHoles = holes, worldHoles = #self.world, added = self.added }
end

--- Unique node cids a car's holes need, in a stable order.
function Store:carNodes(vehId)
  local list = self.cars[vehId]
  if not list then return {} end
  local seen, out = {}, {}
  for _, h in ipairs(list) do
    for _, cid in ipairs(h.nodes) do
      if not seen[cid] then
        seen[cid] = true
        out[#out + 1] = cid
      end
    end
  end
  return out
end

-- Geometry -------------------------------------------------------------------------------------------

local function sub(a, b) return { x = a.x - b.x, y = a.y - b.y, z = a.z - b.z } end
local function cross(a, b)
  return { x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x }
end
local function norm(a)
  local l = math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
  if l < 1e-9 then return nil end
  return { x = a.x / l, y = a.y / l, z = a.z / l }
end

--- A unit vector perpendicular to n, turned by roll radians around n.
function M.forward(n, roll)
  local ref = math.abs(n.z) < 0.9 and { x = 0, y = 0, z = 1 } or { x = 1, y = 0, z = 0 }
  local a = norm(cross(n, ref))
  local b = cross(n, a)
  local c, s = math.cos(roll or 0), math.sin(roll or 0)
  return { x = a.x * c + b.x * s, y = a.y * c + b.y * s, z = a.z * c + b.z * s }
end

--- Where a car hole is now. pa, pb, pc = current world positions of its nodes.
-- Returns pos, normal, forward or nil for a collapsed triangle.
function M.place(hole, pa, pb, pc)
  if not (pa and pb and pc) then return nil end
  local w = hole.bary
  local pos = {
    x = pa.x * w[1] + pb.x * w[2] + pc.x * w[3],
    y = pa.y * w[1] + pb.y * w[2] + pc.y * w[3],
    z = pa.z * w[1] + pb.z * w[2] + pc.z * w[3],
  }
  local n = norm(cross(sub(pb, pa), sub(pc, pa)))
  if not n then return nil end
  local s = hole.normalSign or 1
  n = { x = n.x * s, y = n.y * s, z = n.z * s }
  return pos, n, M.forward(n, hole.roll)
end

--- +1 if the reported (round-facing) normal agrees with the triangle's right-hand normal.
function M.normalSign(pa, pb, pc, reported)
  local n = norm(cross(sub(pb, pa), sub(pc, pa)))
  if not n or not reported then return 1 end
  local d = n.x * reported.x + n.y * reported.y + n.z * reported.z
  return d >= 0 and 1 or -1
end

function M.distance2(a, b)
  local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
  return dx * dx + dy * dy + dz * dz
end

return M
