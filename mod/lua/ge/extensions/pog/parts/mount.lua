-- pog_parts_mount: universal mount for the POG gap camera. Pure logic, no engine calls.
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
--                              "dx": 0, "dy": 0, "dz": 0 } }

local M = {}

M.PREFIX = "pog_"              -- our node names; never used as attachment points
M.ATTACH_MAX_DIST = 0.6        -- m, car nodes further than this from a mount node are not used
M.ATTACH_MIN_DIST = 0.01       -- m, skip coincident nodes (a zero-length beam breaks the solver)
M.ATTACH_COUNT = 3             -- car nodes each mount node is tied to
M.CENTER_BAND = 0.25           -- fraction of the car's half width counted as "on the centre line"
M.ROOF_BAND = 0.12             -- m below the highest node still counted as roof

-- Beam numbers and the stiffness budget. BeamNG steps physics explicitly at 2000 Hz, so a node whose
-- springs are too stiff for its weight vibrates harder every step until the item tears off. The first
-- mounts (0.1-0.3 kg nodes on 300-400 kN/m springs, damping 12-15) had 1.2e7-1.6e7 N/m of spring per
-- kg on their nodes and shook apart: the reports of items "falling and spinning off" (2026-12-10).
-- Vanilla's Barstow mirror runs at about 8e6 N/m per kg (0.3 kg nodes, 301 kN/m, damping 60); ours
-- stay at or under half of that (MAX_SPRING_PER_KG, checked by a spec) with the same damping.
M.MAX_SPRING_PER_KG = 4e6
M.BEAM = {
  -- inside the item: never bends in normal driving, so the pole does not droop for good after a bump
  pole = { beamSpring = 150000, beamDamp = 50, beamDeform = 20000, beamStrength = 60000 },
  -- item to car: about as strong as vanilla's mirror-to-door beams (5.1 kN), so it only comes off
  -- when that part of the car is crushed, not from the item's own weight
  attach = { beamSpring = 150000, beamDamp = 50, beamDeform = 5000, beamStrength = 8000 },
  -- pole tip to the car: invisible stays. A pole held only at its 30 cm foot bends with (foot/length)^2
  -- of its springs and nearly no damping, so the tip swung for seconds after every bump; with stiff stays
  -- (80 kN/m) it never moved at all. Greyson (2026-12-11) wants a VERY light bounce over bumps, so the
  -- stays are soft but well damped: in the solver stand-in a sharp 5 cm bump moves the tip of the
  -- default 1.6 m pole about 5 mm and it is still again within 0.2 s (2.6 m pole: about 1 cm; a level
  -- pole turned to the side, the softest setting: about 4 cm, still within 0.7 s). Softer stays with
  -- little damping swung for seconds on turned poles. Spec "bounces lightly".
  brace = { beamSpring = 1500, beamDamp = 40, beamDeform = 4000, beamStrength = 6000 },
}

-- Parts that move, open or fall off on their own (doors, hood, trunk, hatch, mirrors, bumpers, lights,
-- glass, wheels...). Car nodes from these parts are never used as mount points: a gap cam tied to a
-- hatch or a door goes with it. Matched as lower-case words inside the node's part name (partOrigin,
-- set on every row by vanilla jbeam/slotSystem) and its flexbody groups.
M.LOOSE_PART_WORDS = {
  "door", "hood", "bonnet", "trunk", "tailgate", "hatch", "liftgate", "decklid", "mirror", "spoiler", "wing",
  "bumper", "fascia", "valance", "grille", "light", "wiper", "roofbar", "cargo", "antenna", "rack", "seat",
  "cushion", "armchair", "couch", "bench", "interior", "cage", "wheel", "tire", "tyre", "hub", "axle", "shock",
  "spring", "coil", "sway", "tierod", "steer", "engine", "exhaust", "muffler", "intake", "radiator", "plate",
  "flare", "spare", "shell", "ladder", "crate", "toolbox", "flasher", "beacon", "snorkel", "fuel", "brake",
  "transmission", "driveshaft", "diff",
}
-- Glass breaks, but vanilla glass parts re-declare the body's own window-frame nodes (Barstow r4*, the top
-- of the rear glass, come from barstow_glass_R; r1* carry the group barstow_windshield). So a glass word
-- makes a node loose only when nothing on the row also says roof or body.
M.GLASS_WORDS = { "glass", "windshield", "windshiels" }
M.BODY_WORDS = { "roof", "body" }

-- Gap camera geometry (metres, degrees) and node weights (kg).
M.GAPCAM = {
  cupHalfSpacing = 0.11, knuckleUp = 0.09, knuckleBack = 0.03,
  frontCup = 0.3, -- m, third cup ahead of the pair on the roof: with only the side-by-side pair, the
                  -- pole hinged up and down on a 9 cm base and whipped about (spec "holds still")
  minLength = 0.6, maxLength = 2.6, minTilt = 0, maxTilt = 85, maxYaw = 90,
  weights = { cup = 0.5, knuckle = 0.5, mid = 0.35, tip = 0.45, side = 0.3 }, -- kg, see MAX_SPRING_PER_KG
  sideOffset = 0.06, -- m, node beside the tip: pole nodes alone are in a line, and a flexbody
                     -- needs three nodes not in a line to bind to ("VX node not found", in game)
  meshes = { mount = "pog_gapcam_mount", pole = "pog_gapcam_pole", head = "pog_gapcam_head" },
  -- Sitting on the body, not in it (Greyson 2026-12-11: the mount clipped into the roof on 4 cars). The
  -- cups used to sit at the height of the single node at the top of the rear glass, flat, while the roof
  -- rises ahead of it (the front cup sank in) and the painted skin sits outside the node frame. Now each
  -- cup is put on the local roof height under it (surfaceZ) plus `skin`, and the mount pitches to the
  -- roof's slope between the rear pair and the front cup.
  skin = 0.025,          -- m, cups this far above the node surface (body panels sit just outside nodes)
  surfaceRadius = 0.3,   -- m, roof nodes this close (in plan) shape the height under a cup
  surfaceLayer = 0.08,   -- m, only nodes this close to the highest one there (not the floor below)
  maxPitch = 25,         -- deg, steepest roof slope the mount follows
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

local function words(v, out)
  if type(v) == "string" then
    out[#out + 1] = v:lower()
  elseif type(v) == "table" then
    for _, g in pairs(v) do
      if type(g) == "string" then out[#out + 1] = g:lower() end
    end
  end
  return out
end

-- Does this node row belong to a part that moves or comes off (M.LOOSE_PART_WORDS)?
function M.isLoose(row)
  local names = words(row.group, words(row.partOrigin, {}))
  local function any(list)
    for _, name in ipairs(names) do
      for _, w in ipairs(list) do
        if name:find(w, 1, true) then return true end
      end
    end
    return false
  end
  if any(M.LOOSE_PART_WORDS) then return true end
  return any(M.GLASS_WORDS) and not any(M.BODY_WORDS)
end

-- Car nodes as a list { name, x, y, z, loose }, ours excluded.
function M.carNodes(nodes)
  local out = {}
  for name, row in pairs(type(nodes) == "table" and nodes or {}) do
    if type(name) == "string" and name:sub(1, #M.PREFIX) ~= M.PREFIX and type(row) == "table" then
      local x, y, z = nodePos(row)
      if x then
        out[#out + 1] = { name = name, x = x, y = y, z = z, loose = M.isLoose(row),
          part = type(row.partOrigin) == "string" and row.partOrigin or nil }
      end
    end
  end
  table.sort(out, function(a, b) return a.name < b.name end) -- deterministic
  return out
end

-- The car's fixed body nodes (no loose parts). A car whose part names say nothing we know keeps
-- all its nodes rather than none.
function M.bodyNodes(list)
  local out = {}
  for _, n in ipairs(list) do
    if not n.loose then out[#out + 1] = n end
  end
  if #out == 0 then return list end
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
M.CENTER_BANDS = { M.CENTER_BAND, 0.5, 1.0 } -- tried in turn: a pickup's cab roof has no centre node

function M.rearGlassTop(list)
  if #list == 0 then return nil end
  local b = bounds(list)
  local halfWidth = math.max((b.maxX - b.minX) / 2, 0.1)
  local midX = (b.maxX + b.minX) / 2
  for _, fraction in ipairs(M.CENTER_BANDS) do
    local band = halfWidth * fraction
    local best
    for _, n in ipairs(list) do
      if math.abs(n.x - midX) <= band and n.z >= b.maxZ - M.ROOF_BAND then
        if not best or n.y > best.y then best = n end
      end
    end
    if best then return { x = midX, y = best.y, z = best.z } end
  end
  return nil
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

-- Car nodes from the same parts as the named ones (the ties), so the stays do not reach across to a
-- part that flexes on its own (a pickup's bed behind the cab). All of `list` if fewer than 3 match or
-- the rows carry no part names.
function M.sameParts(list, names)
  local wanted, byName = {}, {}
  for _, n in ipairs(list) do byName[n.name] = n end
  for _, name in ipairs(names) do
    local n = byName[name]
    if n and n.part then wanted[n.part] = true end
  end
  local out = {}
  for _, n in ipairs(list) do
    if n.part and wanted[n.part] then out[#out + 1] = n end
  end
  if #out < 3 then return list end
  return out
end

-- Three car nodes to stay a point from, pulling from directions as different as possible: of the
-- BRACE_CANDIDATES nearest nodes, the three whose directions from the point span the most volume
-- (largest |det| of the unit vectors), so the point is held in every direction. Fewer if the car
-- has fewer nodes.
M.BRACE_CANDIDATES = 16

function M.braceNodes(list, p)
  local found = {}
  for _, n in ipairs(list) do
    local dx, dy, dz = n.x - p.x, n.y - p.y, n.z - p.z
    local d = math.sqrt(dx * dx + dy * dy + dz * dz)
    if d >= M.ATTACH_MIN_DIST then found[#found + 1] = { name = n.name, d = d, u = { dx / d, dy / d, dz / d } } end
  end
  table.sort(found, function(a, b)
    if a.d == b.d then return a.name < b.name end
    return a.d < b.d
  end)
  local c = math.min(#found, M.BRACE_CANDIDATES)
  if c < 3 then
    local out = {}
    for i = 1, c do out[i] = found[i].name end
    return out
  end
  local best, bi, bj, bk = -1, 1, 2, 3
  for i = 1, c - 2 do
    local a = found[i].u
    for j = i + 1, c - 1 do
      local b = found[j].u
      -- a x b, then dot with each third direction
      local x, y, z = a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1]
      for k = j + 1, c do
        local u = found[k].u
        local det = math.abs(x * u[1] + y * u[2] + z * u[3])
        if det > best + 1e-9 then best, bi, bj, bk = det, i, j, k end
      end
    end
  end
  return { found[bi].name, found[bj].name, found[bk].name }
end

-- Height of the car's top surface at plan position (x, y): inverse-distance mean of the top layer of
-- body nodes within GAPCAM.surfaceRadius (the floor and seats below are left out). nil if none.
function M.surfaceZ(list, x, y)
  local G = M.GAPCAM
  local near, top = {}, -math.huge
  for _, n in ipairs(list or {}) do
    local d = math.sqrt((n.x - x) ^ 2 + (n.y - y) ^ 2)
    if d <= G.surfaceRadius then
      near[#near + 1] = { d = d, z = n.z }
      if n.z > top then top = n.z end
    end
  end
  if #near == 0 then return nil end
  local wsum, zsum = 0, 0
  for _, n in ipairs(near) do
    if n.z >= top - G.surfaceLayer then
      if n.d < 1e-3 then return n.z end
      local w = 1 / (n.d * n.d)
      wsum, zsum = wsum + w, zsum + w * n.z
    end
  end
  return zsum / wsum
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
-- `list` (the car's body nodes) sets the cup heights from the roof under them; without it the cups
-- sit at base height, flat.
function M.gapcam(spec, base, list)
  local G = M.GAPCAM
  local length = clamp(num(spec.length, 1.6), G.minLength, G.maxLength)
  local tilt = clamp(num(spec.tilt, 35), G.minTilt, G.maxTilt)
  local yaw = clamp(num(spec.yaw, 0), -G.maxYaw, G.maxYaw)
  local cw, sw = math.cos(math.rad(yaw)), math.sin(math.rad(yaw))
  local function plan(origin, x, y) return origin.x + x * cw - y * sw, origin.y + x * sw + y * cw end
  local b0 = { x = base.x + num(spec.dx, 0), y = base.y + num(spec.dy, 0), z = base.z }
  local zr, zf = base.z, nil
  if list then
    local x1, y1 = plan(b0, -G.cupHalfSpacing, 0)
    local x2, y2 = plan(b0, G.cupHalfSpacing, 0)
    local x3, y3 = plan(b0, 0, -G.frontCup)
    zr = math.max(M.surfaceZ(list, x1, y1) or base.z, M.surfaceZ(list, x2, y2) or base.z,
      M.surfaceZ(list, b0.x, b0.y) or base.z)
    zf = M.surfaceZ(list, x3, y3)
    zr = zr + G.skin
  end
  local b = { x = b0.x, y = b0.y, z = zr + num(spec.dz, 0) }
  -- pitch (deg, about the mount's x axis; + tips the front down, like the flexbody rot.x): follow the roof
  local rise = zf and (zf + G.skin - zr) or 0
  local maxRise = G.frontCup * math.sin(math.rad(G.maxPitch))
  local pitch = -math.deg(math.asin(clamp(rise, -maxRise, maxRise) / G.frontCup))
  local cp, sp = math.cos(math.rad(pitch)), math.sin(math.rad(pitch))
  local dir = M.poleDir(tilt, yaw)
  -- an offset in the mount's own frame (x: right, y: back along the pole, z: up), pitched, then turned
  -- with the yaw (flexbody order: Z, then X in the turned frame)
  local function at(origin, x, y, z)
    local y2, z2 = y * cp - z * sp, y * sp + z * cp
    return add(origin, { x = x * cw - y2 * sw, y = x * sw + y2 * cw, z = z2 })
  end
  local knuckle = at(b, 0, G.knuckleBack, G.knuckleUp)
  local P = M.PREFIX .. "gc_"
  local all = { "pog_gapcam_mount", "pog_gapcam_pole", "pog_gapcam_head" }
  local poleHead = { "pog_gapcam_pole", "pog_gapcam_head" }
  local tip = add(knuckle, dir, length)
  local tie = M.ATTACH_COUNT
  local nodes = {
    { name = P .. "c1", pos = at(b, -G.cupHalfSpacing, 0, 0), weight = G.weights.cup, groups = all, attach = true,
      minTies = tie },
    { name = P .. "c2", pos = at(b, G.cupHalfSpacing, 0, 0), weight = G.weights.cup, groups = all, attach = true,
      minTies = tie },
    { name = P .. "c3", pos = at(b, 0, -G.frontCup, 0), weight = G.weights.cup, groups = all, attach = true,
      minTies = tie },
    { name = P .. "k", pos = knuckle, weight = G.weights.knuckle, groups = all, attach = true, minTies = tie },
    { name = P .. "t", pos = tip, weight = G.weights.tip, groups = poleHead, brace = true },
    { name = P .. "s", pos = at(tip, G.sideOffset, 0, 0), weight = G.weights.side, groups = poleHead, brace = true },
  }
  local pairsList = {
    { "c1", "c2" }, { "c1", "c3" }, { "c2", "c3" }, { "c1", "k" }, { "c2", "k" }, { "c3", "k" },
    { "k", "t" }, { "c1", "t" }, { "c2", "t" }, { "c3", "t" },
    { "s", "t" }, { "s", "k" }, { "s", "c1" }, { "s", "c2" }, { "s", "c3" },
  }
  local beams = {}
  for _, p in ipairs(pairsList) do
    beams[#beams + 1] = { id1 = P .. p[1], id2 = P .. p[2], kind = "pole" }
  end
  local flex = {
    [M.GAPCAM.meshes.mount] = { pos = knuckle, rot = { x = pitch, y = 0, z = yaw },
      scale = { x = 1, y = 1, z = 1 } },
    [M.GAPCAM.meshes.pole] = { pos = knuckle, rot = { x = tilt, y = 0, z = yaw },
      scale = { x = 1, y = length, z = 1 } },
    [M.GAPCAM.meshes.head] = { pos = tip, rot = { x = 0, y = 0, z = yaw },
      scale = { x = 1, y = 1, z = 1 } },
  }
  return { nodes = nodes, beams = beams, flex = flex, length = length, tilt = tilt, yaw = yaw, base = b, tip = tip,
    pitch = pitch }
end

M.KINDS = {
  gapcam = { spot = M.rearGlassTop, build = M.gapcam },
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
  local all = M.carNodes(vehicle.nodes)
  local list = M.bodyNodes(all)
  report.skippedLoose = #all - #list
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
      local spot = kind.spot(list) or kind.spot(all) -- a car whose roof part names a loose word
      if not spot then
        report.errors[#report.errors + 1] = tostring(key) .. ": no mount spot on this car"
      else
        local built = kind.build(spec, spot, list)
        local attached, braced = {}, {}
        for _, n in ipairs(built.nodes) do
          vehicle.nodes[n.name] = nodeRow(vehicle.options, n)
          if n.attach then
            for _, carNode in ipairs(M.nearest(list, n.pos, M.ATTACH_COUNT, n.minTies)) do
              built.beams[#built.beams + 1] = { id1 = n.name, id2 = carNode, kind = "attach" }
              attached[#attached + 1] = carNode
            end
          end
          if n.brace then
            for _, carNode in ipairs(M.braceNodes(M.sameParts(list, attached), n.pos)) do
              built.beams[#built.beams + 1] = { id1 = n.name, id2 = carNode, kind = "brace" }
              braced[#braced + 1] = carNode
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
        report.mounts[key] = { spot = spot, tip = built.tip, attached = attached, braced = braced,
          length = built.length, pitch = built.pitch, base = built.base }
      end
    end
  end
  return report
end

return M
