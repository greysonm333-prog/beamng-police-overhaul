--- What flies off a car where a round hits it (pure, unit-tested).
--
-- Greyson's pick 5 (2026-12-09, "impact feel"): a puff of paint chips, sparks and glass bits at every hit on
-- a car. Each bit is a tiny particle the GE side draws as one solid triangle (pog_weapons_main, through the
-- adapter's drawTriSolid, the same call the car holes and world sparks use):
--
--   chip   paint flake (the car's colour, some primer grey and bare metal), dark bits for plastic and rubber;
--          thrown off the surface, tumbles, falls and slows in the air;
--   shard  glass bit, the same flight, pale;
--   spark  hot sliver along its flight, bright to dull red over its short life.
--
-- Where: at the entry of a round (off the panel, toward the shooter; along the glancing path for a ricochet)
-- and where it leaves the car again (blown out along the round's path). Panels crossed inside the car and
-- parts under the skin (engine, radiator, tank) throw nothing that could be seen.
--
--   local ps = FX.bursts(crossings, { dir, exitDir, exited, rand, paint = {r,g,b}, carVel })
--   local store = FX.newStore(300); store:add(ps); store:update(dt, camPos, drawTriangle)
local B = require("pog_lib/ballistics")

local M = {}

M.GRAVITY = 9.81            -- m/s2
M.DRAG = 2.5                -- 1/s, how fast flakes and glass bits lose speed in the air
M.REF_J = 300               -- J absorbed by the panel that gives the base counts below
M.ENERGY_SCALE = { 0.6, 1.6 } -- fewest / most bits relative to the base counts
M.SURFACE_OFFSET_M = 0.012  -- bits start this far off the surface (the render skin sits off the physics skin)
M.SCATTER_M = 0.006         -- and this far around the hit point
M.FADE_FROM = 0.7           -- share of its life after which a bit shrinks away
M.SPARK_TRAIL_S = 0.018     -- s of flight a spark sliver shows (its length = speed x this)
M.SPARK_COLOURS = { { 1, 0.96, 0.8, 1 }, { 1, 0.72, 0.3, 0.95 }, { 0.9, 0.35, 0.12, 0.8 } } -- by age

-- kind -> { speed m/s, life s, size m (triangle radius; larger than life so it reads from the chase camera) }
-- Greyson 2026-12-11 night: fast sparks and chips flying back off a car hit close up looked like the round
-- bounced off; rounds go into a car. So a round that goes in (or stops in a panel) only leaves a quick sizzle
-- and a few slow paint flakes at the hole; the fast spark spray is kept for a real ricochet (sparkRicochet).
M.KINDS = {
  chip = { speed = { 0.6, 2.6 }, life = { 0.45, 0.9 }, size = { 0.006, 0.013 }, spread = 0.9 },
  shard = { speed = { 2, 7 }, life = { 0.4, 0.75 }, size = { 0.005, 0.011 }, spread = 0.8 },
  spark = { speed = { 1, 3.2 }, life = { 0.06, 0.13 }, size = { 0.006, 0.006 }, spread = 1.2 },
  sparkRicochet = { speed = { 5, 14 }, life = { 0.14, 0.3 }, size = { 0.006, 0.006 }, spread = 0.6 },
}

M.COLOURS = {
  primer = { 0.55, 0.55, 0.53, 1 },
  metal = { 0.82, 0.83, 0.85, 1 },
  plastic = { 0.07, 0.07, 0.08, 1 },
  rubber = { 0.04, 0.04, 0.04, 1 },
  glass = { 0.82, 0.93, 0.97, 1 },
  lens = { 0.95, 0.9, 0.85, 1 },
  defaultPaint = { 0.5, 0.5, 0.52 },
}
M.PAINT_SHARE = { paint = 0.6, primer = 0.25 } -- of steel chips; the rest is bare metal
M.PLASTIC_PAINT_SHARE = 0.4                    -- painted bumpers: this share of plastic bits is paint

-- Base counts for a hit that absorbs REF_J: surface kind -> result -> { chip, spark, shard }.
local COUNTS = {
  steel = { penetrate = { chip = 6, spark = 1 }, stop = { chip = 4, spark = 2 }, ricochet = { chip = 3, spark = 7 },
    exit = { chip = 5 } },
  plastic = { any = { chip = 4 }, exit = { chip = 3 } },
  tire = { any = { chip = 3 } },
  glass = { any = { shard = 6 }, shattered = { shard = 14 }, exit = { shard = 6 } },
  windshield = { any = { shard = 6 }, exit = { shard = 5 } },
  light = { any = { shard = 5 } },
  mirror = { any = { shard = 4 } },
}

local function between(range, r) return range[1] + (range[2] - range[1]) * r end

local function countsFor(c, exit)
  local byKind = COUNTS[c.kind]
  if not byKind then return nil end
  if exit then return byKind.exit end
  if c.shattered and byKind.shattered then return byKind.shattered end
  return byKind[c.result] or byKind.any or byKind.penetrate
end

local function chipColour(kind, paint, rand)
  if kind == "tire" then return M.COLOURS.rubber end
  local r = rand()
  if kind == "plastic" then
    if r < M.PLASTIC_PAINT_SHARE then return { paint[1], paint[2], paint[3], 1 } end
    return M.COLOURS.plastic
  end
  if r < M.PAINT_SHARE.paint then return { paint[1], paint[2], paint[3], 1 } end
  if r < M.PAINT_SHARE.paint + M.PAINT_SHARE.primer then return M.COLOURS.primer end
  return M.COLOURS.metal
end

-- A direction around `axis`, never pointing back into the surface (`outward` is the way off it).
local function scatter(axis, outward, spread, rand)
  local j = { x = rand() * 2 - 1, y = rand() * 2 - 1, z = rand() * 2 - 1 }
  local d = B.norm(B.add(axis, B.scale(j, spread))) or axis
  local off = B.dot(d, outward)
  if off < 0.1 then d = B.norm(B.add(d, B.scale(outward, 0.2 - off))) or outward end
  return d
end

--- The bits one crossing throws. c = { pos, normal (faces the incoming round), kind, result, absorbed,
-- shattered }; opts = { dir (the round's direction, unit), rand, paint = {r,g,b}, carVel, exit (this is
-- where the round leaves the car: the debris goes with it) }. Returns a list of particles
-- { kind, pos, vel, age = 0, life, size, rgba, spin, spinRate }.
function M.burst(c, opts)
  local counts = countsFor(c, opts.exit)
  if not counts then return {} end
  local rand = opts.rand or math.random
  local paint = opts.paint or M.COLOURS.defaultPaint
  local dir = opts.dir
  local outward = opts.exit and dir or c.normal
  local glance = (not opts.exit and c.result == "ricochet") and B.norm(B.reflect(dir, c.normal)) or nil
  local energy = math.sqrt(math.max(c.absorbed or M.REF_J, 0) / M.REF_J)
  energy = math.max(M.ENERGY_SCALE[1], math.min(M.ENERGY_SCALE[2], energy))
  local carVel = opts.carVel or { x = 0, y = 0, z = 0 }
  local out = {}
  for _, kind in ipairs({ "chip", "spark", "shard" }) do
    local spec = (kind == "spark" and glance) and M.KINDS.sparkRicochet or M.KINDS[kind]
    local n = math.floor((counts[kind] or 0) * energy + 0.5)
    for _ = 1, n do
      -- sparks follow a ricochet's glancing path; everything else leaves the surface in a cone
      local axis = (kind == "spark" and glance) or outward
      local d = scatter(axis, outward, spec.spread, rand)
      local speed = between(spec.speed, rand())
      local side = { x = rand() * 2 - 1, y = rand() * 2 - 1, z = rand() * 2 - 1 }
      local p = {
        kind = kind, age = 0, life = between(spec.life, rand()), size = between(spec.size, rand()),
        pos = B.add(B.add(c.pos, B.scale(outward, M.SURFACE_OFFSET_M)), B.scale(side, M.SCATTER_M * 0.5)),
        vel = B.add(B.scale(d, speed), carVel),
        spin = rand() * 6.283, spinRate = (rand() * 2 - 1) * 25,
      }
      if kind == "chip" then
        p.rgba = chipColour(c.kind, paint, rand)
      elseif kind == "shard" then
        p.rgba = (c.kind == "light") and M.COLOURS.lens or M.COLOURS.glass
      else
        p.rgba = M.SPARK_COLOURS[1]
      end
      out[#out + 1] = p
    end
  end
  return out
end

--- The bits of one round's way through a car: its entry (first crossing) and, when it left the car again
-- through a panel, its exit (last crossing). o = { dir, exitDir, exited, rand, paint, carVel }.
function M.bursts(crossings, o)
  local first = crossings and crossings[1]
  if not first or not o.dir then return {} end
  local out = M.burst(first, { dir = o.dir, rand = o.rand, paint = o.paint, carVel = o.carVel })
  local last = crossings[#crossings]
  if o.exited and #crossings > 1 and last.result == "penetrate" then
    local more = M.burst(last, { dir = o.exitDir or o.dir, rand = o.rand, paint = o.paint, carVel = o.carVel,
      exit = true })
    for _, p in ipairs(more) do out[#out + 1] = p end
  end
  return out
end

--- Advance one particle by dt seconds. Returns false when its life is over.
function M.step(p, dt)
  p.age = p.age + dt
  if p.age >= p.life then return false end
  local keep = (p.kind == "spark") and 1 or math.exp(-M.DRAG * dt)
  p.vel = { x = p.vel.x * keep, y = p.vel.y * keep, z = (p.vel.z - M.GRAVITY * dt) * keep }
  p.pos = B.add(p.pos, B.scale(p.vel, dt))
  return true
end

local UP = { x = 0, y = 0, z = 1 }
local CORNERS = { { 0, 1 }, { 2.2, 0.8 }, { 4.3, 0.9 } } -- angle (rad) and radius share of a flake's corners

--- Append the triangle(s) that draw particle p for a camera at camPos to `out` as { a, b, c, rgba }.
function M.triangles(p, camPos, out)
  local view = camPos and B.norm(B.sub(camPos, p.pos)) or UP
  if p.kind == "spark" then
    local side = B.norm(B.cross(p.vel, view))
    if not side then return out end
    local f = p.age / p.life
    local w = p.size * (1 - 0.6 * f)
    local tail = B.sub(p.pos, B.scale(p.vel, M.SPARK_TRAIL_S))
    out[#out + 1] = { a = B.add(p.pos, B.scale(side, w)), b = B.sub(p.pos, B.scale(side, w)), c = tail,
      rgba = M.SPARK_COLOURS[math.min(3, 1 + math.floor(3 * f))] }
    return out
  end
  local u = B.norm(B.cross(view, UP)) or { x = 1, y = 0, z = 0 }
  local v = B.cross(view, u)
  local f = p.age / p.life
  local size = p.size * (f > M.FADE_FROM and (1 - f) / (1 - M.FADE_FROM) or 1)
  local angle = (p.spin or 0) + (p.spinRate or 0) * p.age
  local pts = {}
  for i, corner in ipairs(CORNERS) do
    local a, r = angle + corner[1], size * corner[2]
    pts[i] = B.add(p.pos, B.add(B.scale(u, math.cos(a) * r), B.scale(v, math.sin(a) * r)))
  end
  out[#out + 1] = { a = pts[1], b = pts[2], c = pts[3], rgba = p.rgba }
  return out
end

local Store = {}
Store.__index = Store

--- A capped list of live particles: add(list), update(dt, camPos, draw(a, b, c, rgba)), count(), clear().
function M.newStore(cap)
  return setmetatable({ cap = cap or 300, list = {} }, Store)
end

function Store:add(particles)
  for _, p in ipairs(particles) do self.list[#self.list + 1] = p end
  local over = #self.list - self.cap
  if over > 0 then
    for i = 1, #self.list - over do self.list[i] = self.list[i + over] end
    for i = #self.list, #self.list - over + 1, -1 do self.list[i] = nil end
  end
end

function Store:count() return #self.list end

function Store:clear() self.list = {} end

--- Move every particle by dt, drop the dead ones, and draw the rest.
function Store:update(dt, camPos, draw)
  local live, tris = {}, {}
  for _, p in ipairs(self.list) do
    if M.step(p, dt) then
      live[#live + 1] = p
      M.triangles(p, camPos, tris)
    end
  end
  self.list = live
  for _, t in ipairs(tris) do draw(t.a, t.b, t.c, t.rgba) end
end

return M
