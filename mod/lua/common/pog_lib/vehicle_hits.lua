-- pog_lib/vehicle_hits: pure hit model of one car for the bullet system (runs in the vehicle VM).
--
-- Loaded with require("pog_lib/vehicle_hits") by the vehicle extension pog_ballistics. No engine
-- calls: the glue passes plain copies of the jbeam data and a node-position getter.
--
-- build(src) turns jbeam data into a hit model, once per car (and after a reset):
--   * every collision triangle with its node cids and a kind: tire, glass, windshield, light,
--     plastic or steel (body skin);
--   * "components": parts that have no collision triangles but matter when a round gets
--     inside the car, as spheres around their nodes: engine block (engine device's
--     engineBlockNodes), radiator / oil pan (beams in the vanilla deformGroups the engine
--     reads), fuel tank (energy storage breakTriggerBeam), lights and mirrors (breakGroups).
--
-- trace(model, posOf, ray, round, speed, opts) follows one round through the car:
--   nearest triangle or component along the ray -> pog_lib/ballistics.impact -> penetrate
--   (slower, slightly deflected), ricochet (reflected) or stop; repeat. Each crossing yields
--   effects for the glue to apply (puncture, breakGroup, breakBeam, deformBeam, engineDamage,
--   dent) and a hole record for the decals on the GE side.
--
-- Field names read from jbeam data (nodes: cid, nodeMaterial, partOrigin; beams: cid, id1,
-- id2, name, breakGroup, deformGroup, wheelID; triangles: cid, id1..id3, breakGroup,
-- pressureGroup; wheels: pressureGroup) are the ones beamstate.lua uses. The string matches
-- on group names are heuristics (see docs/weapons.md) and every miss falls back to steel.

local B = require("pog_lib/ballistics")
local D = require("pog_lib/ballistics_data")

local M = {}

M.COMPONENT_MAX_RADIUS = 0.35   -- m, cap for a component sphere
M.COMPONENT_MIN_RADIUS = 0.06   -- m
M.ENGINE_RADIUS = 0.22          -- m, sphere around the engine block nodes' centre
M.STEP_EPS = 0.002              -- m, advance past a surface before looking for the next
M.MAX_CROSSINGS = 24            -- hard stop for one round inside one car
M.MAX_RICOCHETS = 2
M.REGATHER_DEG = 0.5            -- deg; a deflection above this rebuilds the broad phase
M.BROAD_SLACK = 0.08            -- m added to triangle bounding spheres in the broad phase
M.DENT_DURATION = 0.002         -- s over which a dent impulse is applied (force = impulse / this)

-- Glass: damage per hit = round energy at the pane / threshold; a pane gives way at 1.
-- Side/rear glass (Greyson, first run 2026-12-09: "one singular bullet shouldn't break a window, even if
-- it's not realistic ... a lot harder"): a hit never adds more than 1 / SIDE_GLASS_MIN_HITS, so a pane
-- stands that many rounds of any gun. The first rounds only leave their holes, from SIDE_GLASS_CRACK_AT
-- the pane shows the spiderweb, at 1 it breaks the vanilla way.
-- Laminated windshield (unchanged, "the front windshield is fine"): cracks from the first hit, ~4 pistol
-- hits or 2 rifle hits until the whole pane turns to the vanilla cracked look (it stays in place).
-- One round is one hit on a pane: vanilla side glass has a collision triangle on each face, so until
-- 2026-12-11 a round crossing a window counted twice (the self-test showed "glass:penetrate, glass:penetrate"
-- per round, and the "6 rounds" window broke on the 3rd). Greyson 2026-12-11: 3 rounds for a side window is
-- right; the rear window ("backlight" in vanilla jbeam) tougher, about 4.
M.SIDE_GLASS_SHATTER_J = 900   -- J; low enough that every gun reaches the per-round cap (3 rounds of any gun)
M.SIDE_GLASS_MIN_HITS = 3       -- rounds a side window stands at least
M.REAR_GLASS_MIN_HITS = 4       -- rounds the rear window stands at least
M.SIDE_GLASS_CRACK_AT = 0.45    -- damage share from which side glass shows the spiderweb
M.GLASS_BROKEN_EPS = 1e-6       -- six hits of 1/6 must count as 1
M.PANE_MAX_NODES = 16           -- a pane without a glass-material node larger than this is not trusted
M.PANE_BOX_TOL = 0.02           -- m; a frame node this close to the box of a pane's glass beams still counts
M.WINDSHIELD_BREAK_J = 2000
-- Bolt-on pieces (lightbars, spotlights, lights, mirrors, antennas) that hang on a breakable mount: a dent
-- kick on any of their nodes can tear the mount (bastion_police.jbeam lightbar mounts 12000 N, antenna 3200 N),
-- so none of their nodes is pushed. A piece larger than this is not a bolt-on (doors have 15-16 nodes and
-- never count: their mounts are hinges, not one of these groups).
M.BOLT_ON_MAX_NODES = 40
M.BOLT_ON_WORDS = { "antenna", "siren" } -- breakGroup words for small parts besides lights and mirrors

-- Small dents (optional): a dent is a short velocity kick of the hit nodes, sized so a 9 mm round
-- leaves roughly a 1-2 cm dimple on a door (the momentum of a real bullet is far too small to bend a
-- BeamNG panel; dentScale 15 still gave only millimetres in game).
M.SMALL_DENT_KICK = 14          -- m/s node velocity kick for a 9 mm round (DENT_REF_J)
M.SMALL_DENT_MAX_KICK = 40      -- m/s cap (.50)
M.DENT_REF_J = 500              -- J, reference energy given to the panel

local RADIATOR_GROUPS = { radiator_damage = "radiator", oilpan_damage = "oilPan", oilradiator_damage = "oilRadiator" }

local function lower(s) return type(s) == "string" and s:lower() or "" end

local function list(x)
  if x == nil then return {} end
  if type(x) == "table" then return x end
  return { x }
end

--- Velocity kick (m/s) for the hit nodes of a small dent from the energy a panel absorbed:
-- SMALL_DENT_KICK at DENT_REF_J, growing with the square root of energy, capped.
function M.smallDentKick(joules)
  if not joules or joules <= 0 then return 0 end
  return math.min(M.SMALL_DENT_MAX_KICK, M.SMALL_DENT_KICK * math.sqrt(joules / M.DENT_REF_J))
end

--- Is a breakGroup / deformGroup the rear window? ("backlight", "backglass", "rear_window", "rearglass" ...)
function M.isRearGlass(name)
  local s = lower(name)
  return s:find("backlight", 1, true) ~= nil or s:find("backglass", 1, true) ~= nil
    or s:find("rearglass", 1, true) ~= nil or s:find("rear_glass", 1, true) ~= nil
    or s:find("rearwindow", 1, true) ~= nil or s:find("rear_window", 1, true) ~= nil
end

--- Kind of a breakGroup / part from its name: windshield, glass, light, mirror, fuelTank or nil.
function M.groupKind(name)
  local s = lower(name)
  if s == "" then return nil end
  if s:find("windshield", 1, true) or s:find("windscreen", 1, true) then return "windshield" end
  -- vanilla calls the rear window "backlight" (etkc/etk800/bastion _glass.jbeam: breakGroup "backlight",
  -- deformGroup "backlight_break"); it held "light", so until 2026-12-11 it was taken for a lamp lens and
  -- cracked on the first round
  if M.isRearGlass(s) then return "glass" end
  -- before "glass": "headlightglass_L_break" is a light lens, not a window
  if s:find("light", 1, true) or s:find("lamp", 1, true) or s:find("signal", 1, true) then return "light" end
  if s:find("mirror", 1, true) then return "mirror" end
  if s:find("glass", 1, true) or s:find("window", 1, true) then return "glass" end
  if s:find("fueltank", 1, true) or s:find("fuel_tank", 1, true) or s:find("gastank", 1, true) then
    return "fuelTank"
  end
  return nil
end

local KIND_MATERIAL = {
  tire = "rubber", glass = "glass", windshield = "windshield", light = "plastic", mirror = "glass",
  plastic = "plastic", steel = "steel", engine = "engine", radiator = "plastic", oilPan = "steel",
  oilRadiator = "plastic", fuelTank = "steel",
}
M.KIND_MATERIAL = KIND_MATERIAL

-- Model ----------------------------------------------------------------------------------------------

--- True for a breakGroup that holds a bolt-on piece on the car: a light (lightbar, spotlight, lamp), a mirror,
-- or a name with one of BOLT_ON_WORDS (antenna).
function M.isBoltOnGroup(name)
  local gk = M.groupKind(name)
  if gk == "light" or gk == "mirror" then return true end
  local s = lower(name)
  for _, w in ipairs(M.BOLT_ON_WORDS) do
    if s:find(w, 1, true) then return true end
  end
  return false
end

--- Mark every node of the bolt-on pieces as fragile (no dent push). A piece = nodes joined by beams without a
-- breakGroup. For each bolt-on breakGroup, every piece its beams touch is the part, except the largest one,
-- which is what the part is bolted to (roof, trunk, door), and except pieces another breakGroup also holds
-- (bumper, fender, hood carry the headlights). Pieces above BOLT_ON_MAX_NODES never count.
-- Greyson 2026-12-10: police lightbars "physically drop and tumble off the roof" when shot: the mount nodes
-- were spared, but kicks on the lightbar's own shell nodes still tore its 12 kN mounts.
function M.markBoltOns(fragile, groupNodes, plainBeams)
  local parent = {}
  local function find(x)
    local r = x
    while parent[r] and parent[r] ~= r do r = parent[r] end
    while parent[x] and parent[x] ~= r do parent[x], x = r, parent[x] end
    return r
  end
  local function add(x) if parent[x] == nil then parent[x] = x end end
  for _, pr in ipairs(plainBeams) do
    local a, b = pr[1], pr[2]
    if a and b then
      add(a)
      add(b)
      local ra, rb = find(a), find(b)
      if ra ~= rb then parent[ra] = rb end
    end
  end
  local size = {}
  for x in pairs(parent) do
    local r = find(x)
    size[r] = (size[r] or 0) + 1
  end
  -- a piece that any other breakGroup also holds (bumper, fender, hood: headlights hang on them) is a body
  -- panel, not a bolt-on
  local panel = {}
  for g, set in pairs(groupNodes) do
    if not M.isBoltOnGroup(g) then
      for cid in pairs(set) do panel[parent[cid] and find(cid) or cid] = true end
    end
  end
  local members = nil -- piece root -> list of cids, built on first need
  for g, set in pairs(groupNodes) do
    if M.isBoltOnGroup(g) then
      local pieces, largest = {}, nil
      for cid in pairs(set) do
        local r = parent[cid] and find(cid) or cid
        pieces[r] = true
        if largest == nil or (size[r] or 1) > (size[largest] or 1)
            or ((size[r] or 1) == (size[largest] or 1) and r < largest) then
          largest = r
        end
      end
      for r in pairs(pieces) do
        if r ~= largest and not panel[r] and (size[r] or 1) <= M.BOLT_ON_MAX_NODES then
          if not members then
            members = {}
            for x in pairs(parent) do
              local root = find(x)
              members[root] = members[root] or {}
              members[root][#members[root] + 1] = x
            end
          end
          fragile[r] = true
          for _, cid in ipairs(members[r] or {}) do fragile[cid] = true end
        end
      end
    end
  end
end

local function centreAndRadius(cids, posOf, minR, maxR)
  local n, cx, cy, cz = 0, 0, 0, 0
  for _, cid in ipairs(cids) do
    local p = posOf(cid)
    if p then
      n = n + 1
      cx, cy, cz = cx + p.x, cy + p.y, cz + p.z
    end
  end
  if n == 0 then return nil end
  local c = B.vec(cx / n, cy / n, cz / n)
  local r = 0
  for _, cid in ipairs(cids) do
    local p = posOf(cid)
    if p then
      local d = B.len(B.sub(p, c))
      if d > r then r = d end
    end
  end
  if r < minR then r = minR end
  if r > maxR then r = maxR end
  return c, r
end
M.centreAndRadius = centreAndRadius

--- Build the hit model from plain jbeam-like tables.
-- src = { nodes, beams, triangles, wheels, engines = { {name, blockNodes = {cid...}} },
--         storages = { {name, triggerBeams = {beamName...}} } }
function M.build(src)
  local nodes = src.nodes or {}
  local beams = src.beams or {}
  -- lens: light/mirror breakGroup -> the deformGroup that cracks its lens; fragile: node cid -> true for
  -- nodes a dent must not push (mounts of lights and mirrors, nodes that hold brittle side glass)
  local model = { tris = {}, components = {}, counts = {}, groups = {}, lens = {}, fragile = {} }

  local cidOf = {}
  local nodeMat = {}
  local posOf = {}
  for key, n in pairs(nodes) do
    if type(n) == "table" and n.cid then
      cidOf[key] = n.cid
      nodeMat[n.cid] = n.nodeMaterial
      if type(n.pos) == "table" or type(n.pos) == "userdata" then
        local ok, x, y, z = pcall(function() return n.pos.x, n.pos.y, n.pos.z end)
        if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
          posOf[n.cid] = { x = x, y = y, z = z }
        end
      end
    end
  end

  -- wheels: pressure group name -> wheel id; node cid -> wheel id (from tire beams)
  local wheelOfPG = {}
  for wid, w in pairs(src.wheels or {}) do
    if type(w) == "table" and w.pressureGroup then wheelOfPG[w.pressureGroup] = wid end
  end
  local wheelOfNode = {}
  local groupNodes = {}       -- breakGroup -> set of node cids
  local deformBeams = {}      -- component kind -> { beamCid = first beam, nodes = {cid...} }
  local beamByName = {}
  local plainBeams = {}       -- {c1, c2} of beams without a breakGroup (what holds a piece together)
  local glassPanes = {}       -- glass deformGroup -> { name, kind, nodes (set), beams, breakGroup, hasGlassNode }
  local lightDeform = {}      -- light deformGroup -> set of node cids of the beams that trigger it
  local spiderMat, spiderScore = nil, nil -- the windshield's cracked material, see below
  for _, b in pairs(beams) do
    if type(b) == "table" and b.cid then
      local c1, c2 = cidOf[b.id1], cidOf[b.id2]
      if b.name then beamByName[b.name] = { cid = b.cid, c1 = c1, c2 = c2 } end
      if b.wheelID ~= nil then
        if c1 then wheelOfNode[c1] = b.wheelID end
        if c2 then wheelOfNode[c2] = b.wheelID end
      end
      if b.breakGroup == nil or b.breakGroup == "" then plainBeams[#plainBeams + 1] = { c1, c2 } end
      for _, g in ipairs(list(b.breakGroup)) do
        local set = groupNodes[g] or {}
        if c1 then set[c1] = true end
        if c2 then set[c2] = true end
        groupNodes[g] = set
      end
      -- Only brittle glass beams define a pane: a glass breakGroup (roamer "doorglass_FR") or a beam on a
      -- glass-material node (windshield centre). In-game run 3 (ETK 800): trusting every beam of a
      -- "*glass*_break" deformGroup pulled whole doors and roof rails into the panes.
      -- A car whose glass beams carry no glass breakGroup falls back to the pane's other beams, but only
      -- while that set stays small (PANE_MAX_NODES, checked in paneOf).
      local bk = M.groupKind(list(b.breakGroup)[1])
      local brittle = bk == "glass" or bk == "windshield" or nodeMat[c1] == 5 or nodeMat[c2] == 5
      for _, g in ipairs(list(b.deformGroup)) do
        local gk = M.groupKind(g)
        if gk == "light" then
          -- lights without breakable beams of their own (roamer tailgate lights, ETK 800 trunk lights):
          -- the lens flexbody switches to its damaged material when these body beams deform
          local set = lightDeform[g] or {}
          if c1 then set[c1] = true end
          if c2 then set[c2] = true end
          lightDeform[g] = set
        end
        if gk == "glass" or gk == "windshield" then
          -- vanilla windows: brittle beams between body/door nodes in a "<pane>_break" deformGroup;
          -- side glass has no own triangles (the door's triangles cover the opening), see docs/weapons.md
          local pane = glassPanes[g] or { name = g, kind = gk, nodes = {}, beams = {}, hasGlassNode = false,
            meshes = {}, mscs = {}, looseNodes = {}, looseBeams = {} }
          -- the pane's visible meshes: vanilla material.lua switches beam.deformSwitches[msc] = { mesh,
          -- deformGroup, dmgMat } per deformGroup (obj:switchMaterial(msc, dmgMat))
          for msc, sw in pairs(type(b.deformSwitches) == "table" and b.deformSwitches or {}) do
            if type(sw) == "table" and sw.mesh and (sw.deformGroup == nil or sw.deformGroup == g) then
              pane.meshes[sw.mesh] = true
              pane.mscs[msc] = true
              if gk == "windshield" and type(sw.dmgMat) == "string" then
                -- the cracked windshield look, reused as the first-hit spiderweb on side glass: prefer the
                -- windshield's own damaged material (roamer: roamer_windshield -> roamer_windshield_dmg) over
                -- helper meshes that switch to something else (glass_invisible -> glass_mirror)
                local m = lower(sw.dmgMat)
                local score = (m:find("windshield", 1, true) or m:find("windscreen", 1, true)) and 2
                  or (m:find("dmg", 1, true) or m:find("damage", 1, true) or m:find("crack", 1, true)) and 1 or 0
                if score > (spiderScore or 0) then spiderMat, spiderScore = sw.dmgMat, score end
              end
            end
          end
          if brittle then
            pane.beams[#pane.beams + 1] = b.cid
            for _, c in ipairs({ c1, c2 }) do
              pane.nodes[c] = true
              if nodeMat[c] == 5 then pane.hasGlassNode = true end
            end
            if pane.breakGroup == nil then pane.breakGroup = list(b.breakGroup)[1] end
          else
            pane.looseBeams[#pane.looseBeams + 1] = b.cid
            if c1 then pane.looseNodes[c1] = true end
            if c2 then pane.looseNodes[c2] = true end
          end
          glassPanes[g] = pane
        end
        local kind = RADIATOR_GROUPS[lower(g)]
        if kind then
          local entry = deformBeams[kind] or { beamCid = b.cid, nodes = {}, seen = {} }
          for _, c in ipairs({ c1, c2 }) do
            if c and not entry.seen[c] then
              entry.seen[c] = true
              entry.nodes[#entry.nodes + 1] = c
            end
          end
          deformBeams[kind] = entry
        end
      end
    end
  end

  local function count(kind) model.counts[kind] = (model.counts[kind] or 0) + 1 end

  local paneNames = {}
  for g, pane in pairs(glassPanes) do
    paneNames[#paneNames + 1] = g
    pane.brittle = next(pane.nodes) ~= nil
    if not pane.brittle then pane.nodes, pane.beams = pane.looseNodes, pane.looseBeams end
    local n = 0
    local box = nil
    for c in pairs(pane.nodes) do
      n = n + 1
      local p = posOf[c]
      if p then
        box = box or { minX = p.x, maxX = p.x, minY = p.y, maxY = p.y, minZ = p.z, maxZ = p.z }
        box.minX, box.maxX = math.min(box.minX, p.x), math.max(box.maxX, p.x)
        box.minY, box.maxY = math.min(box.minY, p.y), math.max(box.maxY, p.y)
        box.minZ, box.maxZ = math.min(box.minZ, p.z), math.max(box.maxZ, p.z)
      end
    end
    pane.nodeCount = n
    pane.box = box
  end
  table.sort(paneNames)
  model.glass = {}
  for _, g in ipairs(paneNames) do
    local pane = glassPanes[g]
    table.sort(pane.beams)
    local meshes, cids, mscs = {}, {}, {}
    for m in pairs(pane.meshes) do meshes[#meshes + 1] = m end
    for m in pairs(pane.mscs) do mscs[#mscs + 1] = m end
    table.sort(mscs, function(x, y) return tostring(x) < tostring(y) end)
    for c in pairs(pane.nodes) do cids[#cids + 1] = c end
    table.sort(meshes)
    table.sort(cids)
    model.glass[g] = { kind = pane.kind, beams = pane.beams, breakGroup = pane.breakGroup, meshes = meshes,
      mscs = mscs, nodes = cids, brittle = pane.brittle, rear = M.isRearGlass(g) or nil,
      used = pane.hasGlassNode or pane.nodeCount <= M.PANE_MAX_NODES }
    -- Brittle side glass beams are weak (roamer_glass.jbeam: beamStrength 9100 N, deformationTriggerRatio
    -- 0.02) and run to the door's belt-line nodes: a dent kick on such a node breaks the whole window.
    if pane.kind == "glass" and pane.brittle then
      for _, c in ipairs(cids) do model.fragile[c] = true end
    end
  end
  model.spiderMat = spiderMat
  -- A triangle is part of a pane when all three nodes are on the pane's glass beams (and, for panes
  -- with a glass-material centre node like a windshield's, one of them is that node: keeps the roof
  -- triangles next to the windshield out).
  -- Side glass whose brittle beams skip some of the window's frame nodes (bastion/Battlehawk rear doors: the
  -- glass beams join d21/d23/d25/d26/d27 but every window triangle also uses d22 or d24, in-game run 4): a
  -- triangle also belongs to such a pane when it uses at least one glass-beam node and all three nodes lie
  -- inside the box of the glass-beam nodes. The box is thin across the car, so roof and door-skin triangles
  -- stay out.
  local function inBox(box, cid)
    local p = posOf[cid]
    local t = M.PANE_BOX_TOL
    return p ~= nil and p.x >= box.minX - t and p.x <= box.maxX + t and p.y >= box.minY - t
      and p.y <= box.maxY + t and p.z >= box.minZ - t and p.z <= box.maxZ + t
  end
  local function paneOf(a, b, c)
    for _, g in ipairs(paneNames) do
      local pane = glassPanes[g]
      local set = pane.nodes
      if set[a] and set[b] and set[c] and (pane.hasGlassNode or pane.nodeCount <= M.PANE_MAX_NODES) then
        if not pane.hasGlassNode or nodeMat[a] == 5 or nodeMat[b] == 5 or nodeMat[c] == 5 then
          return pane
        end
      end
    end
    for _, g in ipairs(paneNames) do
      local pane = glassPanes[g]
      local set, box = pane.nodes, pane.box
      if box and not pane.hasGlassNode and pane.kind == "glass" and pane.nodeCount <= M.PANE_MAX_NODES
          and (set[a] or set[b] or set[c]) and inBox(box, a) and inBox(box, b) and inBox(box, c) then
        return pane
      end
    end
    return nil
  end

  -- triangles
  for _, t in pairs(src.triangles or {}) do
    if type(t) == "table" and t.cid then
      local a, b, c = cidOf[t.id1], cidOf[t.id2], cidOf[t.id3]
      if a and b and c then
        local kind, group, wheelId, rim
        if t.pressureGroup and wheelOfPG[t.pressureGroup] ~= nil then
          kind, wheelId = "tire", wheelOfPG[t.pressureGroup]
        elseif wheelOfNode[a] ~= nil and wheelOfNode[a] == wheelOfNode[b] and wheelOfNode[b] == wheelOfNode[c] then
          -- a wheel triangle outside the tyre's pressure group: the rim or hub (only its sound differs)
          kind, wheelId, rim = "tire", wheelOfNode[a], true
        end
        if not kind then
          for _, g in ipairs(list(t.breakGroup)) do
            local gk = M.groupKind(g)
            if gk == "windshield" or gk == "glass" or gk == "light" or gk == "mirror" then
              kind, group = gk, g
              break
            end
          end
        end
        local pane
        if not kind or kind == "glass" or kind == "windshield" then
          pane = paneOf(a, b, c)
          if pane then kind, group = pane.kind, group or pane.breakGroup end
        end
        if not kind then
          local glass, plastic = 0, 0
          for _, cid in ipairs({ a, b, c }) do
            if nodeMat[cid] == 5 then glass = glass + 1 end
            if nodeMat[cid] == 3 then plastic = plastic + 1 end
          end
          if glass >= 2 then
            kind = "glass"
            group = list(t.breakGroup)[1]
          elseif plastic >= 2 then
            kind = "plastic"
          else
            kind = "steel"
          end
        end
        model.tris[#model.tris + 1] = { cid = t.cid, a = a, b = b, c = c, kind = kind, group = group,
          wheelId = wheelId, pane = pane and pane.name or nil, rim = rim }
        count(kind)
      end
    end
  end

  -- components (sphere centres are computed on demand from live node positions)
  local function addComponent(kind, cids, extra)
    if #cids == 0 then return end
    local comp = { kind = kind, nodes = cids }
    for k, val in pairs(extra or {}) do comp[k] = val end
    model.components[#model.components + 1] = comp
    count(kind)
  end

  for _, e in ipairs(src.engines or {}) do
    addComponent("engine", e.blockNodes or {}, { device = e.name, fixedRadius = M.ENGINE_RADIUS })
  end
  for kind, entry in pairs(deformBeams) do
    addComponent(kind, entry.nodes, { beamCid = entry.beamCid })
  end
  for _, s in ipairs(src.storages or {}) do
    local cids, trigger = {}, nil
    for _, name in ipairs(list(s.triggerBeams)) do
      local b = beamByName[name]
      if b then
        trigger = trigger or b.cid
        if b.c1 then cids[#cids + 1] = b.c1 end
        if b.c2 then cids[#cids + 1] = b.c2 end
      end
    end
    if trigger then addComponent("fuelTank", cids, { beamCid = trigger, storage = s.name }) end
  end
  local lightNodes = {}       -- nodes already in a breakGroup light/mirror component
  for g, set in pairs(groupNodes) do
    local gk = M.groupKind(g)
    if gk == "light" or gk == "mirror" then
      for cid in pairs(set) do
        lightNodes[cid] = true
        model.fragile[cid] = true
      end
    end
  end
  M.markBoltOns(model.fragile, groupNodes, plainBeams)
  local lightNames = {}
  for g in pairs(lightDeform) do lightNames[#lightNames + 1] = g end
  table.sort(lightNames)
  -- The lens of a light that hangs on a breakGroup (roamer_headlights.jbeam: mounting beams breakGroup
  -- "headlight_R", lens beams deformGroup "headlightglass_R_break" on the same nodes): the light deformGroup
  -- sharing the most nodes with the group. A round cracks that lens; the mounts are never broken.
  for g, set in pairs(groupNodes) do
    local gk = M.groupKind(g)
    if gk == "light" or gk == "mirror" then
      local best, bestShared = nil, 0
      for _, name in ipairs(lightNames) do
        local shared = 0
        for cid in pairs(lightDeform[name]) do
          if set[cid] then shared = shared + 1 end
        end
        if shared > bestShared then best, bestShared = name, shared end
      end
      model.lens[g] = best
    end
  end
  for _, g in ipairs(lightNames) do
    local cids, covered = {}, 0
    for cid in pairs(lightDeform[g]) do
      cids[#cids + 1] = cid
      if lightNodes[cid] then covered = covered + 1 end
    end
    table.sort(cids)
    if covered * 2 < #cids then addComponent("light", cids, { deformGroup = g }) end
  end
  local groupNames = {}
  for g in pairs(groupNodes) do groupNames[#groupNames + 1] = g end
  table.sort(groupNames)
  for _, g in ipairs(groupNames) do
    local gk = M.groupKind(g)
    model.groups[#model.groups + 1] = { name = g, kind = gk }
    if gk == "light" or gk == "mirror" or gk == "fuelTank" then
      local cids = {}
      for cid in pairs(groupNodes[g]) do cids[#cids + 1] = cid end
      table.sort(cids)
      addComponent(gk, cids, { group = g, deformGroup = model.lens[g] })
    end
  end
  return model
end

-- Trace ----------------------------------------------------------------------------------------------

local function componentSphere(comp, posOf)
  local c, r = centreAndRadius(comp.nodes, posOf, M.COMPONENT_MIN_RADIUS, M.COMPONENT_MAX_RADIUS)
  if c and comp.fixedRadius then r = comp.fixedRadius end
  return c, r
end

--- Follow one round through the car.
-- posOf(cid) -> {x,y,z} world position (cached by the caller or here).
-- ray = { origin, dir (unit), length }
-- round = { mass, diameter }
-- opts = { rand, thicknessScale, isTriBroken(cid), openPanes (set of pane names rounds pass through),
--          glassDamage (table pane -> damage 0..1+, updated),
--          sideGlassShatterJ, sideGlassMinHits, rearGlassMinHits, windshieldBreakJ, dentScale, smallDents,
--          maxCrossings,
--          maxRicochets }
-- Returns { crossings, effects, holes, exit = {pos, dir, speed} | nil, stopped = bool, tested }.
function M.trace(model, posOf, ray, round, speed, opts)
  opts = opts or {}
  local cache = {}
  local function P(cid)
    local p = cache[cid]
    if p == nil then
      p = posOf(cid) or false
      cache[cid] = p
    end
    return p or nil
  end

  local spheres = {}
  for i, comp in ipairs(model.components) do
    local c, r = componentSphere(comp, P)
    if c then spheres[i] = { c = c, r = r } end
  end

  local o, d = ray.origin, ray.dir
  local remaining = ray.length
  local out = { crossings = {}, effects = {}, holes = {}, stopped = false, tested = 0 }
  local used = {}           -- component index -> true once crossed
  local lastTri = nil
  local ricochets = 0
  local maxCross = opts.maxCrossings or M.MAX_CROSSINGS
  local maxRic = opts.maxRicochets or M.MAX_RICOCHETS
  local thickness = opts.thicknessScale or 1
  local glassDmg = opts.glassDamage or {}
  local function paneKey(tri) return tri.pane or tri.group end
  local hitPanes = {} -- panes this round already hit (a window's two faces are one hit)
  local openPanes = opts.openPanes or {}
  local function paneGone(tri)
    -- a shattered or rolled-down side window is an open hole: rounds fly through the door's window triangles
    if tri.pane and openPanes[tri.pane] then return true end
    local key = tri.kind == "glass" and paneKey(tri)
    return key and (glassDmg[key] or 0) >= 1
  end

  local function effect(e) out.effects[#out.effects + 1] = e end

  -- Broad phase: only triangles whose bounding sphere comes near the (straight) path. Rebuilt
  -- after a ricochet; small deflections after a penetration stay inside the slack.
  local candidates
  local function gather()
    candidates = {}
    local len = remaining
    for _, tri in ipairs(model.tris) do
      local a, b, c = P(tri.a), P(tri.b), P(tri.c)
      if a and b and c then
        local cx, cy, cz = (a.x + b.x + c.x) / 3, (a.y + b.y + c.y) / 3, (a.z + b.z + c.z) / 3
        local r2 = 0
        for _, q in ipairs({ a, b, c }) do
          local dx, dy, dz = q.x - cx, q.y - cy, q.z - cz
          local dd = dx * dx + dy * dy + dz * dz
          if dd > r2 then r2 = dd end
        end
        local r = math.sqrt(r2) + M.BROAD_SLACK
        local rx, ry, rz = cx - o.x, cy - o.y, cz - o.z
        local along = rx * d.x + ry * d.y + rz * d.z
        if along > -r and along < len + r then
          if along < 0 then along = 0 elseif along > len then along = len end
          local px, py, pz = rx - d.x * along, ry - d.y * along, rz - d.z * along
          if px * px + py * py + pz * pz <= r * r then candidates[#candidates + 1] = tri end
        end
      end
    end
    out.candidates = (out.candidates or 0) + #candidates
  end
  gather()

  while remaining > M.STEP_EPS and #out.crossings < maxCross do
    -- nearest triangle
    local bestT, bestTri, bu, bw = remaining, nil, nil, nil
    for _, tri in ipairs(candidates) do
      if tri ~= lastTri and not (opts.isTriBroken and opts.isTriBroken(tri.cid)) and not paneGone(tri) then
        local a, b, c = P(tri.a), P(tri.b), P(tri.c)
        if a and b and c then
          out.tested = out.tested + 1
          local t, u, w = B.rayTriangle(o, d, a, b, c, bestT)
          if t and t > M.STEP_EPS * 0.5 and t < bestT then
            bestT, bestTri, bu, bw = t, tri, u, w
          end
        end
      end
    end
    -- nearest component (only ones not crossed yet)
    local bestComp = nil
    local segEnd = B.add(o, B.scale(d, bestT))
    for i, s in pairs(spheres) do
      if not used[i] then
        local f = B.segmentSphere(o, segEnd, s.c, s.r)
        if f and f * bestT > M.STEP_EPS * 0.5 then
          local t = f * bestT
          bestT, bestComp, bestTri = t, i, nil
          segEnd = B.add(o, B.scale(d, bestT))
        end
      end
    end
    if not bestTri and not bestComp then break end

    local pos = B.add(o, B.scale(d, bestT))
    local kind, normal, nodes, bary, comp
    if bestTri then
      kind = bestTri.kind
      local a, b, c = P(bestTri.a), P(bestTri.b), P(bestTri.c)
      normal = B.triangleNormal(a, b, c) or B.scale(d, -1)
      if B.dot(normal, d) > 0 then normal = B.scale(normal, -1) end -- face the incoming round
      nodes = { bestTri.a, bestTri.b, bestTri.c }
      bary = { 1 - bu - bw, bu, bw }
    else
      comp = model.components[bestComp]
      used[bestComp] = true
      kind = comp.kind
      normal = B.scale(d, -1)
    end

    local material = D.material(KIND_MATERIAL[kind] or "steel")
    local grazing = bestTri and B.grazingDeg(d, normal) or 90
    local res = B.impact(round, speed, grazing, material, { rand = opts.rand, thicknessScale = thickness,
      noRicochet = (comp ~= nil) })
    local crossing = { t = bestT, pos = pos, normal = normal, kind = kind, result = res.kind,
      speedIn = speed, speedOut = res.speedOut, absorbed = res.absorbed, grazing = grazing,
      tri = bestTri and bestTri.cid or nil, group = bestTri and bestTri.group or (comp and comp.group),
      rim = bestTri and bestTri.rim or nil }
    out.crossings[#out.crossings + 1] = crossing

    -- effects of this crossing
    if kind == "tire" then
      effect({ type = "puncture", wheelId = bestTri.wheelId, diameter = round.diameter })
    elseif (kind == "glass" or kind == "windshield") and bestTri then
      local key = paneKey(bestTri) or ("tri" .. tostring(bestTri.cid))
      crossing.group = key
      local before = glassDmg[key] or 0
      local again = kind == "glass" and hitPanes[key]
      hitPanes[key] = true
      if before < 1 and not again then
        local threshold = kind == "windshield" and (opts.windshieldBreakJ or M.WINDSHIELD_BREAK_J)
          or (opts.sideGlassShatterJ or M.SIDE_GLASS_SHATTER_J)
        local share = 0.5 * round.mass * speed * speed / threshold
        if kind == "glass" then
          local paneRow = bestTri.pane and model.glass and model.glass[bestTri.pane]
          local rear = (paneRow and paneRow.rear) or M.isRearGlass(key)
          local hits = rear and (opts.rearGlassMinHits or M.REAR_GLASS_MIN_HITS)
            or (opts.sideGlassMinHits or M.SIDE_GLASS_MIN_HITS)
          share = math.min(share, 1 / math.max(1, hits))
        end
        local after = before + share
        glassDmg[key] = after
        crossing.glassDamage = after
        -- Splinter: side glass gets the windshield's cracked (spiderweb) material, a windshield its own.
        -- Shatter: side glass breaks the vanilla way: its glass-only breakGroup (brittle beams; the door's
        -- structure beams are never in it, run 3) gives the shard material, sound and glass particles. A pane
        -- without such a group only switches to its damaged (shards) material. A windshield stays in place.
        local pane = bestTri.pane and model.glass and model.glass[bestTri.pane]
        if after >= 1 - M.GLASS_BROKEN_EPS then
          after = math.max(after, 1)
          glassDmg[key] = after
          crossing.glassDamage = after
          crossing.shattered = true
          out.shatterNodes = out.shatterNodes or nodes
          local bg = nil
          if kind == "glass" then
            if pane then bg = pane.brittle and pane.breakGroup or nil else bg = bestTri.group end
          end
          effect({ type = "glassShatter", kind = kind, pane = bestTri.pane, group = key, breakGroup = bg })
        elseif kind == "windshield" or after >= M.SIDE_GLASS_CRACK_AT then
          effect({ type = "glassCrack", kind = kind, pane = bestTri.pane, group = key, damage = after,
            spiderMat = kind == "glass" and model.spiderMat or nil,
            mscs = (kind == "glass" and pane) and pane.mscs or nil })
        end
      end
    elseif kind == "light" or kind == "mirror" then
      -- Greyson, first run 2026-12-09: lights and mirrors must not fall off; a cracked lens is what he
      -- likes. So never the part's breakGroup (its mounting beams), only the lens deformGroup if it has one.
      local lens = (comp and comp.deformGroup) or (crossing.group and model.lens and model.lens[crossing.group])
      crossing.group = crossing.group or lens
      if lens then effect({ type = "deformGroup", group = lens, kind = kind }) end
    elseif kind == "fuelTank" and comp then
      if comp.beamCid then
        effect({ type = "breakBeam", beamCid = comp.beamCid, kind = "fuelTank", storage = comp.storage })
      elseif comp.group then
        effect({ type = "breakGroup", group = comp.group, kind = "fuelTank" })
      end
    elseif (kind == "radiator" or kind == "oilPan" or kind == "oilRadiator") and comp then
      effect({ type = "deformBeam", beamCid = comp.beamCid, kind = kind })
    elseif kind == "engine" and comp then
      effect({ type = "engineDamage", device = comp.device, joules = res.absorbed })
    end
    if bestTri and (kind == "steel" or kind == "plastic") then
      -- no push on fragile nodes (model.fragile): their share is dropped, not handed to the other nodes
      local weights, pushed = bary, false
      local fragile = model.fragile or {}
      for i, cid in ipairs(nodes) do
        if fragile[cid] then
          if weights == bary then weights = { bary[1], bary[2], bary[3] } end
          weights[i] = 0
        elseif (bary[i] or 0) > 0 then
          pushed = true
        end
      end
      if not pushed then -- luacheck: ignore 542
        -- every node is fragile: no dent here
      elseif opts.smallDents then
        local kick = M.smallDentKick(res.absorbed or 0) * (opts.dentScale or 1)
        if kick > 0 then
          effect({ type = "dent", nodes = nodes, weights = weights, kick = B.scale(d, kick),
            duration = M.DENT_DURATION })
        end
      else
        local j = B.impulse(round.mass, speed, res.speedOut) * (opts.dentScale or 1)
        if j > 0 then
          effect({ type = "dent", nodes = nodes, weights = weights, impulse = B.scale(d, j),
            duration = M.DENT_DURATION })
        end
      end
    end
    if bestTri and kind ~= "tire" and not (kind == "glass" and crossing.shattered) then
      local triN = B.triangleNormal(P(bestTri.a), P(bestTri.b), P(bestTri.c))
      out.holes[#out.holes + 1] = { kind = kind, group = crossing.group, pos = pos, normal = normal, nodes = nodes,
        bary = bary, exit = (#out.crossings > 1), result = res.kind,
        normalSign = (triN and B.dot(triN, normal) < 0) and -1 or 1 }
    end

    remaining = remaining - bestT
    lastTri = bestTri
    if res.kind == "stop" then
      out.stopped = true
      out.stopPos = pos
      return out
    elseif res.kind == "ricochet" then
      ricochets = ricochets + 1
      if ricochets > maxRic then
        out.stopped = true
        out.stopPos = pos
        return out
      end
      d = B.jitter(B.reflect(d, normal), res.deflectDeg, opts.rand or math.random)
      remaining = math.max(remaining, 3) -- a ricochet may leave the box another way
      o = B.add(pos, B.scale(d, M.STEP_EPS))
      gather()
    else
      d = B.jitter(d, res.deflectDeg, opts.rand or math.random)
      o = B.add(pos, B.scale(d, M.STEP_EPS))
      if res.deflectDeg > M.REGATHER_DEG then gather() end
    end
    speed = res.speedOut
    o = B.add(pos, B.scale(d, M.STEP_EPS))
  end

  out.exit = { pos = o, dir = d, speed = speed }
  return out
end

return M
