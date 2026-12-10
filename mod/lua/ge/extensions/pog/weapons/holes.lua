-- pog_weapons_holes: bullet holes on walls and roads (pure, no engine calls): fixed points drawn as
-- decals, capped (oldest first out) so the per-frame cost stays bounded.
--
-- Cars get no drawn holes (removed 2026-12-10 after Greyson's run): flat triangles anchored to the
-- physics mesh floated off or sank into the visible paint (the collision skin is a coarse chord of the
-- curved body, 10-30 cm between nodes), showed on the wrong panel, and 10 shots cost ~40 fps.

local M = {}

M.DEFAULT_MAX_WORLD = 150

-- Texture and size per surface kind. size = diameter * sizeFactor (m), clamped to minSize.
-- Sizes after in-game run 2 ("way too big"): the visible hole is about half of the texture, so a 9 mm
-- round gives a ~2.5 cm pock mark in concrete.
M.LOOKS = {
  concrete = { texture = "art/pog/decals/hole_concrete.png", sizeFactor = 4, minSize = 0.03 },
  asphalt = { texture = "art/pog/decals/hole_concrete.png", sizeFactor = 3.5, minSize = 0.025 },
}

function M.look(kind, diameter)
  local l = M.LOOKS[kind] or M.LOOKS.concrete
  local size = math.max(l.minSize, (diameter or 0.009) * l.sizeFactor)
  return l.texture, size
end

local Store = {}
Store.__index = Store

function M.new(opts)
  opts = opts or {}
  return setmetatable({
    maxWorld = opts.maxWorld or M.DEFAULT_MAX_WORLD,
    world = {},      -- list of holes (oldest first)
    added = 0,
  }, Store)
end

function Store:setLimits(maxWorld)
  self.maxWorld = maxWorld or self.maxWorld
  while #self.world > self.maxWorld do table.remove(self.world, 1) end
end

--- hole = { pos, normal, kind, diameter, roll }
function Store:addWorld(hole)
  if not hole.pos or not hole.normal then return false end
  self.world[#self.world + 1] = hole
  while #self.world > self.maxWorld do table.remove(self.world, 1) end
  self.added = self.added + 1
  return true
end

function Store:clear()
  self.world = {}
end

function Store:counts()
  return { worldHoles = #self.world, added = self.added }
end

-- Geometry -------------------------------------------------------------------------------------------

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

function M.distance2(a, b)
  local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
  return dx * dx + dy * dy + dz * dz
end

return M
