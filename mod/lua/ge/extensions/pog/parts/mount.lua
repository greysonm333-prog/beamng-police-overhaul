-- pog_parts_mount: universal mounts for POG items (gap camera, dash cams, drag pack). Pure logic, no engine calls.
--
-- A POG item part cannot know the car it is fitted to, and jbeam node names differ per car. So the
-- item's part only declares a "pogMounts" section; while the car loads, pog_adapter's jbeam table
-- hook hands the unified vehicle table to apply() right after jbeam/tableSchema.process, i.e. after
-- variables are resolved and every node is a named row, and before CIDs are assigned (vanilla
-- 0.40.6 jbeam/loader.lua: "Items cannot be added or deleted afterwards"). apply() then:
--   1. finds the mount spot from the car's own nodes (e.g. the top of the rear glass),
--   2. adds the item's nodes and beams there, with breakable beams to the nearest car nodes,
--   3. places the item's flexbodies (pos / rot / scale) to match the nodes.
-- Unverified in game: the hook point, the jbeam axis convention (-Y forward, +Z up), the flexbody
-- rotation order (vanilla meshs.lua: euler +Z +X +Y intrinsic, degrees) and the beam numbers.
--
--   local report = pog_parts_mount.apply(vehicle)   -- nil if the vehicle has no pogMounts section
--
-- Section format (from the part, variables already resolved by the loader):
--   "pogMounts": { "gapcam": { "kind": "gapcam", "length": 1.6, "tilt": 35, "yaw": 0,
--                              "dx": 0, "dy": 0, "dz": 0 },
--                  "dashcamFront": { "kind": "dashcamFront", "dy": 0, "dz": 0 } }

local M = {}

M.PREFIX = "pog_"              -- our node names; never used as attachment points
M.ATTACH_MAX_DIST = 0.6        -- m, car nodes further than this from a mount node are not used
M.ATTACH_MIN_DIST = 0.01       -- m, skip coincident nodes (a zero-length beam breaks the solver)
M.ATTACH_COUNT = 3             -- car nodes each mount node is tied to
M.CENTER_BAND = 0.25           -- fraction of the car's half width counted as "on the centre line"
M.ROOF_BAND = 0.12             -- m below the highest node still counted as roof

-- Beam numbers. Nodes are light (0.1-0.4 kg), so springs stay well under the solver limit
-- (k < m * (2 / dt)^2 with dt = 1/2000 s gives ~1.6e6 N/m for 0.1 kg).
M.BEAM = {
  pole = { beamSpring = 400000, beamDamp = 15, beamDeform = 12000, beamStrength = 18000 },
  attach = { beamSpring = 300000, beamDamp = 12, beamDeform = 4000, beamStrength = 2500 },
}

-- Gap camera geometry (metres, degrees) and node weights (kg).
M.GAPCAM = {
  cupHalfSpacing = 0.11, knuckleUp = 0.09, knuckleBack = 0.03,
  minLength = 0.6, maxLength = 2.6, minTilt = 0, maxTilt = 85, maxYaw = 90,
  weights = { cup = 0.25, knuckle = 0.2, mid = 0.15, tip = 0.3, side = 0.1 },
  sideOffset = 0.06, -- m, node beside the tip: pole nodes alone are in a line, and a flexbody
                     -- needs three nodes not in a line to bind to ("VX node not found", in game)
  meshes = { mount = "pog_gapcam_mount", pole = "pog_gapcam_pole", head = "pog_gapcam_head" },
}

local function num(v, default)
  v = tonumber(v)
  if v == nil or v ~= v then return default end
  return v
end

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function nodePos(row)
  local x, y, z = tonumber(row.posX), tonumber(row.posY), tonumber(row.posZ)
  if x and y and z then return x, y, z end
  return nil
end

-- Car nodes as a list { name, x, y, z }, ours excluded.
function M.carNodes(nodes)
  local out = {}
  for name, row in pairs(type(nodes) == "table" and nodes or {}) do
    if type(name) == "string" and name:sub(1, #M.PREFIX) ~= M.PREFIX and type(row) == "table" then
      local x, y, z = nodePos(row)
      if x then out[#out + 1] = { name = name, x = x, y = y, z = z } end
    end
  end
  table.sort(out, function(a, b) return a.name < b.name end) -- deterministic
  return out
end

local function bounds(list)
  local b = { minX = math.huge, maxX = -math.huge, minY = math.huge, maxY = -math.huge, minZ = math.huge,
    maxZ = -math.huge }
  for _, n in ipairs(list) do
    b.minX, b.maxX = math.min(b.minX, n.x), math.max(b.maxX, n.x)
    b.minY, b.maxY = math.min(b.minY, n.y), math.max(b.maxY, n.y)
    b.minZ, b.maxZ = math.min(b.minZ, n.z), math.max(b.maxZ, n.z)
  end
  return b
end

-- Top of the rear glass: the rearmost roof-level node near the centre line. Jbeam cars face -Y,
-- so "rear" is +Y. Returns { x, y, z } or nil.
function M.rearGlassTop(list)
  if #list == 0 then return nil end
  local b = bounds(list)
  local halfWidth = math.max((b.maxX - b.minX) / 2, 0.1)
  local midX = (b.maxX + b.minX) / 2
  local band = halfWidth * M.CENTER_BAND
  local best
  for _, n in ipairs(list) do
    if math.abs(n.x - midX) <= band and n.z >= b.maxZ - M.ROOF_BAND then
      if not best or n.y > best.y then best = n end
    end
  end
  if not best then return nil end
  return { x = midX, y = best.y, z = best.z }
end

-- Top of the windshield: the frontmost roof-level node near the centre line (front is -Y).
function M.windshieldTop(list)
  if #list == 0 then return nil end
  local b = bounds(list)
  local halfWidth = math.max((b.maxX - b.minX) / 2, 0.1)
  local midX = (b.maxX + b.minX) / 2
  local band = halfWidth * M.CENTER_BAND
  local best
  for _, n in ipairs(list) do
    if math.abs(n.x - midX) <= band and n.z >= b.maxZ - M.ROOF_BAND then
      if not best or n.y < best.y then best = n end
    end
  end
  if not best then return nil end
  return { x = midX, y = best.y, z = best.z }
end

-- Top of the rear (or, with `front`, the front) bumper: among the low nodes (lower BUMPER_BAND of
-- the car's height) near the centre line, the highest of the end-most ones (within BUMPER_DEPTH).
M.BUMPER_BAND = 0.45
M.BUMPER_DEPTH = 0.1

function M.rearBumperTop(list, front)
  if #list == 0 then return nil end
  local b = bounds(list)
  local halfWidth = math.max((b.maxX - b.minX) / 2, 0.1)
  local midX = (b.maxX + b.minX) / 2
  local band = halfWidth * M.CENTER_BAND
  local topZ = b.minZ + (b.maxZ - b.minZ) * M.BUMPER_BAND
  local low = {}
  local sign = front and -1 or 1 -- front bumper: the most negative y
  local backY = -math.huge
  for _, n in ipairs(list) do
    if math.abs(n.x - midX) <= band and n.z <= topZ then
      low[#low + 1] = n
      if n.y * sign > backY then backY = n.y * sign end
    end
  end
  local best
  for _, n in ipairs(low) do
    if n.y * sign >= backY - M.BUMPER_DEPTH and (not best or n.z > best.z) then best = n end
  end
  if not best then return nil end
  return { x = midX, y = best.y, z = best.z }
end

-- The `count` nearest car nodes to a point within [ATTACH_MIN_DIST, ATTACH_MAX_DIST]. If fewer than
-- `minCount` (default 1) are that close, the next nearest nodes fill up to `minCount` whatever their
-- distance (the mount must hang on something; a single-node mount needs 3 ties to not swing).
function M.nearest(list, p, count, minCount)
  local found = {}
  for _, n in ipairs(list) do
    local d = math.sqrt((n.x - p.x) ^ 2 + (n.y - p.y) ^ 2 + (n.z - p.z) ^ 2)
    if d >= M.ATTACH_MIN_DIST then found[#found + 1] = { name = n.name, d = d } end
  end
  table.sort(found, function(a, b)
    if a.d == b.d then return a.name < b.name end
    return a.d < b.d
  end)
  local out = {}
  minCount = math.min(minCount or 1, count)
  for _, f in ipairs(found) do
    if #out >= count or (f.d > M.ATTACH_MAX_DIST and #out >= minCount) then break end
    out[#out + 1] = f.name
  end
  return out
end

-- Unit direction for a pole that leans back (+Y) and up (+Z) by `tilt` degrees, turned `yaw`
-- degrees about +Z. Must match the flexbody rotation in gapcamFlex().
function M.poleDir(tiltDeg, yawDeg)
  local t, w = math.rad(tiltDeg), math.rad(yawDeg)
  return { x = -math.sin(w) * math.cos(t), y = math.cos(w) * math.cos(t), z = math.sin(t) }
end

local function add(a, b, s)
  s = s or 1
  return { x = a.x + b.x * s, y = a.y + b.y * s, z = a.z + b.z * s }
end

-- Nodes, beams and flexbody transforms of a gap camera mounted at `base`. Meshes are authored with
-- the knuckle (top of the suction mount) at the origin; the pole mesh is 1 m long along +Y.
function M.gapcam(spec, base)
  local G = M.GAPCAM
  local length = clamp(num(spec.length, 1.6), G.minLength, G.maxLength)
  local tilt = clamp(num(spec.tilt, 35), G.minTilt, G.maxTilt)
  local yaw = clamp(num(spec.yaw, 0), -G.maxYaw, G.maxYaw)
  local b = { x = base.x + num(spec.dx, 0), y = base.y + num(spec.dy, 0), z = base.z + num(spec.dz, 0) }
  local dir = M.poleDir(tilt, yaw)
  local knuckle = add(b, { x = 0, y = G.knuckleBack, z = G.knuckleUp })
  local P = M.PREFIX .. "gc_"
  local side = { x = math.cos(math.rad(yaw)) * G.sideOffset, y = math.sin(math.rad(yaw)) * G.sideOffset, z = 0 }
  local all = { "pog_gapcam_mount", "pog_gapcam_pole", "pog_gapcam_head" }
  local poleHead = { "pog_gapcam_pole", "pog_gapcam_head" }
  local nodes = {
    { name = P .. "c1", pos = add(b, { x = -G.cupHalfSpacing, y = 0, z = 0 }), weight = G.weights.cup,
      groups = all, attach = true },
    { name = P .. "c2", pos = add(b, { x = G.cupHalfSpacing, y = 0, z = 0 }), weight = G.weights.cup,
      groups = all, attach = true },
    { name = P .. "k", pos = knuckle, weight = G.weights.knuckle, groups = all, attach = true },
    { name = P .. "m", pos = add(knuckle, dir, length / 2), weight = G.weights.mid, groups = poleHead },
    { name = P .. "t", pos = add(knuckle, dir, length), weight = G.weights.tip, groups = poleHead },
    { name = P .. "s", pos = add(add(knuckle, dir, length), side), weight = G.weights.side, groups = poleHead },
  }
  local pairsList = {
    { "c1", "c2" }, { "c1", "k" }, { "c2", "k" }, { "k", "m" }, { "c1", "m" }, { "c2", "m" },
    { "m", "t" }, { "k", "t" }, { "c1", "t" }, { "c2", "t" }, { "s", "t" }, { "s", "m" }, { "s", "k" },
    { "s", "c1" },
  }
  local beams = {}
  for _, p in ipairs(pairsList) do
    beams[#beams + 1] = { id1 = P .. p[1], id2 = P .. p[2], kind = "pole" }
  end
  local flex = {
    [M.GAPCAM.meshes.mount] = { pos = knuckle, rot = { x = 0, y = 0, z = yaw }, scale = { x = 1, y = 1, z = 1 } },
    [M.GAPCAM.meshes.pole] = { pos = knuckle, rot = { x = tilt, y = 0, z = yaw },
      scale = { x = 1, y = length, z = 1 } },
    [M.GAPCAM.meshes.head] = { pos = add(knuckle, dir, length), rot = { x = 0, y = 0, z = yaw },
      scale = { x = 1, y = 1, z = 1 } },
  }
  return { nodes = nodes, beams = beams, flex = flex, length = length, tilt = tilt, yaw = yaw, base = b,
    tip = add(knuckle, dir, length) }
end

-- Small items (dash cams, radar detector, scanner, Dragy box, laser jammer): one small box placed
-- from a spot on the car. `inset` moves it from the spot (x: +right, y: +back, z: +up); the dash
-- cams hang from the roof edge into the cabin, the dash items sit lower on the dash, the jammer
-- heads sit in front of the front bumper. `back` = which way the helper nodes lean (+1 rearward).
M.DASHCAM = {
  front = { node = "pog_dcf", mesh = "pog_dashcam_front", group = "pog_dashcam_front", insetY = 0.12,
    insetZ = -0.08, yaw = 0, back = 1 },
  rear = { node = "pog_dcr", mesh = "pog_dashcam_rear", group = "pog_dashcam_rear", insetY = -0.12,
    insetZ = -0.08, yaw = 180, back = -1 },
  detector = { node = "pog_rd", mesh = "pog_detector", group = "pog_detector", insetX = 0.1, insetY = 0.2,
    insetZ = -0.22, yaw = 0, back = 1 },
  scanner = { node = "pog_sc", mesh = "pog_scanner", group = "pog_scanner", insetX = 0.25, insetY = 0.3,
    insetZ = -0.32, yaw = 0, back = 1 },
  dragybox = { node = "pog_db", mesh = "pog_dragybox", group = "pog_dragybox", insetX = -0.15, insetY = 0.3,
    insetZ = -0.32, yaw = 0, back = 1 },
  jammer = { node = "pog_lj", mesh = "pog_jammer", group = "pog_jammer", insetY = -0.04, insetZ = 0.0, yaw = 0,
    back = 1 },
  maxOffset = 0.4, weight = 0.2,
  -- Three light helper nodes above the cam make a small rigid tetrahedron: a flexbody needs three
  -- nodes not in a line to bind to, and the mount must not spin around a single node.
  helper = { spread = 0.05, rise = 0.03, weight = 0.1 },
}

local function dashcam(which, spec, base)
  local D, c = M.DASHCAM, M.DASHCAM[which]
  local dy = clamp(num(spec.dy, 0), -D.maxOffset, D.maxOffset)
  local dz = clamp(num(spec.dz, 0), -D.maxOffset, D.maxOffset)
  local p = { x = base.x + (c.insetX or 0), y = base.y + c.insetY + dy, z = base.z + c.insetZ + dz }
  local H = D.helper
  local back = c.back or 1
  local nodes = { { name = c.node, pos = p, weight = D.weight, groups = { c.group }, attach = true,
    minTies = M.ATTACH_COUNT } }
  for i, off in ipairs({ { x = -H.spread, y = 0, z = H.rise }, { x = H.spread, y = 0, z = H.rise },
    { x = 0, y = H.spread * back, z = H.rise } }) do
    nodes[#nodes + 1] = { name = c.node .. "_" .. i, pos = add(p, off), weight = H.weight, groups = { c.group },
      attach = true, minTies = 1 }
  end
  local beams = {}
  for i = 1, #nodes - 1 do
    for j = i + 1, #nodes do
      beams[#beams + 1] = { id1 = nodes[i].name, id2 = nodes[j].name, kind = "pole" }
    end
  end
  return {
    nodes = nodes,
    beams = beams,
    flex = { [c.mesh] = { pos = p, rot = { x = 0, y = 0, z = c.yaw }, scale = { x = 1, y = 1, z = 1 } } },
    tip = p, base = base,
  }
end

function M.dashcamFront(spec, base) return dashcam("front", spec, base) end
function M.dashcamRear(spec, base) return dashcam("rear", spec, base) end
function M.detector(spec, base) return dashcam("detector", spec, base) end
function M.scanner(spec, base) return dashcam("scanner", spec, base) end
function M.dragybox(spec, base) return dashcam("dragybox", spec, base) end
function M.jammer(spec, base) return dashcam("jammer", spec, base) end

-- Drag pack: a tube frame off the rear bumper holding the chute bag behind the car (cosmetic).
-- Four nodes make a rigid tetrahedron: two bumper ties, one lower tie and the bag node.
M.DRAGPACK = {
  halfSpacing = 0.15, lowerDrop = 0.12, reach = 0.35, rise = 0.18, maxOffset = 0.4,
  weights = { mount = 0.3, bag = 0.8 },
  meshes = { frame = "pog_dragpack_frame", bag = "pog_dragpack_bag" },
}

function M.dragpack(spec, base)
  local D = M.DRAGPACK
  local b = { x = base.x, y = base.y + clamp(num(spec.dy, 0), -D.maxOffset, D.maxOffset),
    z = base.z + clamp(num(spec.dz, 0), -D.maxOffset, D.maxOffset) }
  local P = M.PREFIX .. "dp_"
  local bag = add(b, { x = 0, y = D.reach, z = D.rise })
  local groups = { "pog_dragpack_frame", "pog_dragpack_bag" } -- the bag binds to the frame nodes too
  local nodes = {
    { name = P .. "a1", pos = add(b, { x = -D.halfSpacing, y = 0, z = 0 }), weight = D.weights.mount,
      groups = groups, attach = true, minTies = M.ATTACH_COUNT },
    { name = P .. "a2", pos = add(b, { x = D.halfSpacing, y = 0, z = 0 }), weight = D.weights.mount,
      groups = groups, attach = true, minTies = M.ATTACH_COUNT },
    { name = P .. "lo", pos = add(b, { x = 0, y = 0, z = -D.lowerDrop }), weight = D.weights.mount,
      groups = groups, attach = true, minTies = M.ATTACH_COUNT },
    { name = P .. "bag", pos = bag, weight = D.weights.bag, groups = { "pog_dragpack_frame", "pog_dragpack_bag" } },
  }
  local beams = {}
  for _, pr in ipairs({ { "a1", "a2" }, { "a1", "lo" }, { "a2", "lo" }, { "a1", "bag" }, { "a2", "bag" },
    { "lo", "bag" } }) do
    beams[#beams + 1] = { id1 = P .. pr[1], id2 = P .. pr[2], kind = "pole" }
  end
  local one = { x = 1, y = 1, z = 1 }
  return {
    nodes = nodes, beams = beams, base = b, tip = bag,
    flex = { [D.meshes.frame] = { pos = b, rot = { x = 0, y = 0, z = 0 }, scale = one },
      [D.meshes.bag] = { pos = bag, rot = { x = 0, y = 0, z = 0 }, scale = one } },
  }
end

M.KINDS = {
  dragpack = { spot = M.rearBumperTop, build = M.dragpack },
  gapcam = { spot = M.rearGlassTop, build = M.gapcam },
  dashcamFront = { spot = M.windshieldTop, build = M.dashcamFront },
  dashcamRear = { spot = M.rearGlassTop, build = M.dashcamRear },
  detector = { spot = M.windshieldTop, build = M.detector },
  scanner = { spot = M.windshieldTop, build = M.scanner },
  dragybox = { spot = M.windshieldTop, build = M.dragybox },
  jammer = { spot = function(list) return M.rearBumperTop(list, true) end, build = M.jammer },
}

-- Rows start from the vehicle's global options, like vanilla jbeam/utils addNodeWithOptions /
-- addBeamWithOptions and like every table row (tableSchema copies the options into each row).
local function fromOptions(options)
  local row = {}
  for k, v in pairs(type(options) == "table" and options or {}) do
    if type(v) ~= "table" then row[k] = v end
  end
  return row
end

local function nodeRow(options, n)
  local row = fromOptions(options)
  row.name, row.posX, row.posY, row.posZ = n.name, n.pos.x, n.pos.y, n.pos.z
  row.nodeWeight, row.group = n.weight, n.groups
  row.collision, row.selfCollision = false, false
  row.partOrigin = "pog_mount"
  return row
end

-- Beam ends use the link keys "id1:" / "id2:" like rows from a jbeam "beams" table: jbeam/links
-- turns every "<field>:" cell into a node cid after this point (vanilla 0.40.6 jbeam/links.lua).
-- Plain id1/id2 strings reach the vehicle VM unresolved and crash it (stage2 processBeams, in game
-- 2026-12-09).
M.LINK_ID1, M.LINK_ID2 = "id1:", "id2:"

local function beamRow(options, id1, id2, numbers)
  local row = fromOptions(options)
  row[M.LINK_ID1], row[M.LINK_ID2], row.partOrigin = id1, id2, "pog_mount"
  for k, v in pairs(numbers) do row[k] = v end
  return row
end

local applied = setmetatable({}, { __mode = "k" })

local function nextIndex(t)
  local n = 0
  for k in pairs(t) do
    if type(k) == "number" and k > n then n = k end
  end
  return n + 1
end

-- Apply every pogMounts entry to a unified vehicle table (after tableSchema.process). Returns a
-- report { mounts = { key = {spot, tip, attached = {...}} }, errors = {...} } or nil.
function M.apply(vehicle)
  if type(vehicle) ~= "table" or type(vehicle.pogMounts) ~= "table" or applied[vehicle] then
    return nil
  end
  applied[vehicle] = true -- no flag on the vehicle table: later loader stages walk its keys
  vehicle.nodes = type(vehicle.nodes) == "table" and vehicle.nodes or {}
  vehicle.beams = type(vehicle.beams) == "table" and vehicle.beams or {}
  local report = { mounts = {}, errors = {} }
  local list = M.carNodes(vehicle.nodes)
  local keys = {}
  for key, spec in pairs(vehicle.pogMounts) do
    if type(spec) == "table" then keys[#keys + 1] = key end
  end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local spec = vehicle.pogMounts[key]
    local kind = type(spec) == "table" and M.KINDS[spec.kind] or nil
    if not kind then
      report.errors[#report.errors + 1] = tostring(key) .. ": unknown kind " .. tostring(spec and spec.kind)
    else
      local spot = kind.spot(list)
      if not spot then
        report.errors[#report.errors + 1] = tostring(key) .. ": no mount spot on this car"
      else
        local built = kind.build(spec, spot)
        local attached = {}
        for _, n in ipairs(built.nodes) do
          vehicle.nodes[n.name] = nodeRow(vehicle.options, n)
          if n.attach then
            for _, carNode in ipairs(M.nearest(list, n.pos, M.ATTACH_COUNT, n.minTies)) do
              built.beams[#built.beams + 1] = { id1 = n.name, id2 = carNode, kind = "attach" }
              attached[#attached + 1] = carNode
            end
          end
        end
        local idx = nextIndex(vehicle.beams)
        for _, bm in ipairs(built.beams) do
          vehicle.beams[idx] = beamRow(vehicle.options, bm.id1, bm.id2, M.BEAM[bm.kind])
          idx = idx + 1
        end
        for _, fb in pairs(type(vehicle.flexbodies) == "table" and vehicle.flexbodies or {}) do
          local t = type(fb) == "table" and built.flex[fb.mesh] or nil
          if t then fb.pos, fb.rot, fb.scale = t.pos, t.rot, t.scale end
        end
        report.mounts[key] = { spot = spot, tip = built.tip, attached = attached, length = built.length }
      end
    end
  end
  return report
end

return M
