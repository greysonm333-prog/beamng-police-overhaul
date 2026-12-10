-- pog_lib/selftest_targets: where the self-test shoots a car. Pure logic, runs in the car's VM.
--
-- The self-test (GE pog_selftest_main) fires real rounds at one part of a car after another and checks
-- what the car reports. This module finds, on the car's own hit model, a ray for each part that really
-- reaches it: it proposes rays from the model's geometry and keeps the first one a dry trace (no damage)
-- confirms. So the test never blames the damage code for a ray that hit a mirror on the way.
--
--   local T = require("pog_lib/selftest_targets")
--   local targets = T.pick(model, posOf, { fwd, right, up })   -- model from pog_lib/vehicle_hits.build
--   -- targets[i] = { id, found, from, to, weapon, tries, pane, breakGroup, group, wheelId, device, reason }

local B = require("pog_lib/ballistics")
local D = require("pog_lib/ballistics_data")
local H = require("pog_lib/vehicle_hits")

local M = {}

M.STANDOFF_M = 4          -- m from the aim point to where the round starts
M.OVERSHOOT_M = 3         -- m the dry trace continues past the aim point (components sit behind panels)
M.MAX_TRIES = 8           -- dry traces per target at most (each costs about a millisecond in the car's VM)
M.SIDE_FACING = 0.85      -- |normal . right| above this counts as a panel facing sideways
M.GLASS_FACING = 0.5      -- side glass leans in at the top
M.DOOR_HEIGHT = { 0.25, 0.6 }   -- fraction of the car's height where a door skin is looked for
M.DOOR_LENGTH = { 0.25, 0.75 }  -- fraction of the car's length (0 = rear bumper)
M.MIN_AREA_M2 = 0.002     -- smaller triangles are too easy to miss

--- Every target the self-test knows, in firing order. `weapon` is the gun the ray is confirmed with (and
-- fired with); `kind` the crossing kind the dry trace must show; `first` = it must be the first thing hit.
M.TARGETS = {
  { id = "door", weapon = "pistol", kind = "steel", first = true },
  { id = "sideGlass", weapon = "pistol", kind = "glass", first = true },
  { id = "windshield", weapon = "pistol", kind = "windshield", first = true },
  { id = "tire", weapon = "pistol", kind = "tire", first = true },
  { id = "light", weapon = "pistol", kind = "light" },
  { id = "radiator", weapon = "rifle", kind = "radiator" },
  { id = "fuelTank", weapon = "rifle", kind = "fuelTank" },
  { id = "engine", weapon = "rifle", kind = "engine" },
}

local function sign(x) return x < 0 and -1 or 1 end

--- Car-frame box of every triangle node: returns centre (world) and half sizes along fwd / right / up.
local function frameBox(model, posOf, ax)
  local lo, hi = { math.huge, math.huge, math.huge }, { -math.huge, -math.huge, -math.huge }
  local origin
  local seen = {}
  for _, t in ipairs(model.tris) do
    for _, cid in ipairs({ t.a, t.b, t.c }) do
      if not seen[cid] then
        seen[cid] = true
        local p = posOf(cid)
        if p then
          origin = origin or p
          local d = B.sub(p, origin)
          local c = { B.dot(d, ax.fwd), B.dot(d, ax.right), B.dot(d, ax.up) }
          for i = 1, 3 do
            if c[i] < lo[i] then lo[i] = c[i] end
            if c[i] > hi[i] then hi[i] = c[i] end
          end
        end
      end
    end
  end
  if not origin then return nil end
  local mid = { (lo[1] + hi[1]) / 2, (lo[2] + hi[2]) / 2, (lo[3] + hi[3]) / 2 }
  local centre = B.add(origin, B.add(B.scale(ax.fwd, mid[1]), B.add(B.scale(ax.right, mid[2]),
    B.scale(ax.up, mid[3]))))
  return { centre = centre, half = { (hi[1] - lo[1]) / 2, (hi[2] - lo[2]) / 2, (hi[3] - lo[3]) / 2 } }
end

--- Triangle facts in world space: centroid, outward unit normal (away from the car's centre), area and
-- the centroid's place in the car as fractions 0..1 of length (rear to front) and height (bottom to top).
local function triFacts(t, posOf, ax, box)
  local a, b, c = posOf(t.a), posOf(t.b), posOf(t.c)
  if not (a and b and c) then return nil end
  local cross = B.cross(B.sub(b, a), B.sub(c, a))
  local area = B.len(cross) / 2
  if area < M.MIN_AREA_M2 then return nil end
  local centroid = B.scale(B.add(a, B.add(b, c)), 1 / 3)
  local n = B.scale(cross, 1 / (2 * area))
  local rel = B.sub(centroid, box.centre)
  if B.dot(n, rel) < 0 then n = B.scale(n, -1) end
  return {
    tri = t, centroid = centroid, normal = n, area = area,
    alongLength = (B.dot(rel, ax.fwd) + box.half[1]) / math.max(2 * box.half[1], 1e-6),
    alongHeight = (B.dot(rel, ax.up) + box.half[3]) / math.max(2 * box.half[3], 1e-6),
    side = sign(B.dot(rel, ax.right)),
  }
end

local function byAreaDesc(a, b)
  if a.area ~= b.area then return a.area > b.area end
  return a.tri.cid < b.tri.cid
end

--- Rays to try for a triangle-based target: { to, out (unit, pointing away from the car), facts }.
local function triangleRays(id, facts, ax, model)
  local out = {}
  for _, f in ipairs(facts) do
    local t = f.tri
    local lateral = math.abs(B.dot(f.normal, ax.right))
    local sideways = B.scale(ax.right, f.side)
    if id == "door" then
      if t.kind == "steel" and not t.pane and lateral >= M.SIDE_FACING
        and f.alongHeight >= M.DOOR_HEIGHT[1] and f.alongHeight <= M.DOOR_HEIGHT[2]
        and f.alongLength >= M.DOOR_LENGTH[1] and f.alongLength <= M.DOOR_LENGTH[2] then
        out[#out + 1] = { to = f.centroid, out = sideways, area = f.area, tri = t }
      end
    elseif id == "sideGlass" then
      local pane = t.pane and model.glass and model.glass[t.pane]
      if t.kind == "glass" and pane and pane.kind == "glass" and lateral >= M.GLASS_FACING then
        out[#out + 1] = { to = f.centroid, out = sideways, area = f.area, tri = t }
      end
    elseif id == "windshield" then
      if t.kind == "windshield" and B.dot(f.normal, ax.fwd) > 0 then
        out[#out + 1] = { to = f.centroid, out = f.normal, area = f.area, tri = t }
      end
    elseif id == "tire" then
      if t.kind == "tire" and lateral >= M.SIDE_FACING then
        out[#out + 1] = { to = f.centroid, out = sideways, area = f.area, tri = t }
      end
    end
  end
  table.sort(out, byAreaDesc)
  return out
end

--- Rays to try for a component (a sphere inside the car): from the front for the radiator, from the side
-- for the engine and the tank, from the end of the car a light sits on.
local function componentRays(id, model, posOf, ax, box)
  local out = {}
  for index, comp in ipairs(model.components) do
    -- a light is only a target when it has a lens to crack: rounds never break a light's mounts
    if comp.kind == id and (id ~= "light" or comp.deformGroup) then
      local c = H.centreAndRadius(comp.nodes, posOf, H.COMPONENT_MIN_RADIUS, H.COMPONENT_MAX_RADIUS)
      if c then
        local rel = B.sub(c, box.centre)
        local lengthwise = B.scale(ax.fwd, sign(B.dot(rel, ax.fwd)))
        local sideways = B.scale(ax.right, sign(B.dot(rel, ax.right)))
        local dirs
        if id == "radiator" then
          dirs = { ax.fwd, sideways }
        elseif id == "light" then
          dirs = { lengthwise, B.norm(B.add(lengthwise, sideways)), sideways }
        else
          dirs = { sideways, B.scale(sideways, -1), lengthwise }
        end
        for rank, dir in ipairs(dirs) do
          out[#out + 1] = { to = c, out = dir, comp = comp, index = index, rank = rank,
            forward = B.dot(rel, ax.fwd) }
        end
      end
    end
  end
  -- best direction of every component first, front components before rear ones
  table.sort(out, function(a, b)
    if a.rank ~= b.rank then return a.rank < b.rank end
    if a.forward ~= b.forward then return a.forward > b.forward end
    return a.index < b.index
  end)
  return out
end

--- Dry trace of one candidate: does a round of `weapon` from `from` reach a crossing of `spec.kind`?
-- Returns the matching crossing or nil.
local function confirms(model, posOf, spec, from, dir, length)
  local w = D.weapon(spec.weapon)
  if not w then return nil end
  local res = H.trace(model, posOf, { origin = from, dir = dir, length = length },
    { mass = w.mass, diameter = w.diameter }, w.speed,
    { rand = B.rng(1), glassDamage = {}, openPanes = {}, smallDents = true })
  if not res then return nil end
  for i, c in ipairs(res.crossings) do
    if c.kind == spec.kind then return c end
    if spec.first and i >= 1 then return nil end
  end
  return nil
end

--- Pick a confirmed ray for every target in M.TARGETS.
-- model: pog_lib/vehicle_hits.build result; posOf(cid) -> world {x,y,z}; ax = { fwd, right, up } unit vectors.
-- Returns a list in M.TARGETS order; an entry without a ray has found = false and a reason.
function M.pick(model, posOf, ax)
  local targets = {}
  local box = model and frameBox(model, posOf, ax)
  if not box then
    for i, spec in ipairs(M.TARGETS) do
      targets[i] = { id = spec.id, weapon = spec.weapon, found = false, tries = 0, reason = "no collision triangles" }
    end
    return targets
  end
  local facts = {}
  for _, t in ipairs(model.tris) do
    local f = triFacts(t, posOf, ax, box)
    if f then facts[#facts + 1] = f end
  end
  for i, spec in ipairs(M.TARGETS) do
    local rays = triangleRays(spec.id, facts, ax, model)
    if #rays == 0 then rays = componentRays(spec.id, model, posOf, ax, box) end
    local entry = { id = spec.id, weapon = spec.weapon, found = false, tries = 0 }
    if #rays == 0 then
      entry.reason = "this car has no " .. spec.id .. " in its hit model"
      for _, comp in ipairs(model.components) do
        if spec.id == "light" and comp.kind == "light" then
          entry.reason = "this car's lights have no lens group to crack in its hit model"
        end
      end
    end
    for _, ray in ipairs(rays) do
      if entry.tries >= M.MAX_TRIES then break end
      entry.tries = entry.tries + 1
      local from = B.add(ray.to, B.scale(ray.out, M.STANDOFF_M))
      local dir = B.scale(ray.out, -1)
      local crossing = confirms(model, posOf, spec, from, dir, M.STANDOFF_M + M.OVERSHOOT_M)
      if crossing then
        entry.found, entry.from, entry.to = true, from, ray.to
        local pane = ray.tri and ray.tri.pane and model.glass and model.glass[ray.tri.pane]
        entry.pane = ray.tri and ray.tri.pane or nil
        entry.breakGroup = pane and pane.brittle and pane.breakGroup or nil
        entry.wheelId = ray.tri and ray.tri.wheelId or nil
        entry.group = crossing.group or (ray.comp and (ray.comp.group or ray.comp.deformGroup)) or nil
        entry.deformGroup = ray.comp and ray.comp.deformGroup or nil
        entry.device = ray.comp and ray.comp.device or nil
        break
      end
    end
    if not entry.found and not entry.reason then
      entry.reason = string.format("no clear line to the %s in %d tries", spec.id, entry.tries)
    end
    targets[i] = entry
  end
  return targets
end

return M
