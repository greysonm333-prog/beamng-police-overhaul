local load = require("modfile")

local mount = load("lua/ge/extensions/pog/parts/mount.lua")

-- A rough sedan in jbeam space (-Y forward, +Z up): roof from y=-0.5 to y=0.3 at z=1.4, rear glass
-- down to the trunk at y=1.0, z=1.0, trunk to y=2.0.
local function sedanNodes()
  local nodes = {}
  local function n(name, x, y, z) nodes[name] = { name = name, posX = x, posY = y, posZ = z, nodeWeight = 2 } end
  for _, x in ipairs({ -0.7, 0, 0.7 }) do
    local s = x < 0 and "l" or (x > 0 and "r" or "c")
    n("rf" .. s, x, -0.5, 1.40)
    n("rr" .. s, x, 0.30, 1.40)
    n("gl" .. s, x, 0.65, 1.20)
    n("tk" .. s, x, 1.00, 1.00)
    n("tr" .. s, x, 2.00, 0.95)
    n("fl" .. s, x, -2.2, 0.30)
    n("bl" .. s, x, 2.10, 0.30)
  end
  return nodes
end

local function vehicle(spec)
  return {
    options = { nodeWeight = 25, beamSpring = 4300000, frictionCoef = 0.7, nodeMaterial = "|NM_METAL" },
    nodes = sedanNodes(),
    beams = { [1] = { id1 = "rfl", id2 = "rrl" }, [2] = { id1 = "rrl", id2 = "gll" } },
    flexbodies = { { mesh = "body" }, { mesh = "pog_gapcam_mount" }, { mesh = "pog_gapcam_pole" },
      { mesh = "pog_gapcam_head" } },
    pogMounts = { gapcam = spec or { kind = "gapcam", length = 1.6, tilt = 35, yaw = 0, dx = 0, dy = 0, dz = 0 } },
  }
end

describe("parts mount: finding the spot", function()
  it("never bolts to parts that move or come off: doors, hatch, trunk, mirrors, glass", function()
    expect(mount.isLoose({ partOrigin = "barstow_door_FL" })).toBe(true)
    expect(mount.isLoose({ partOrigin = "etk800_tailgate" })).toBe(true)
    expect(mount.isLoose({ partOrigin = "covet_hatch" })).toBe(true)
    expect(mount.isLoose({ partOrigin = "body", group = { "pickup_mirror_L" } })).toBe(true)
    expect(mount.isLoose({ partOrigin = "pickup_glass_R", group = "pickup_rearglass" })).toBe(true)
    expect(mount.isLoose({ partOrigin = "barstow_cargo_load_roofbars", group = "roofbar_R" })).toBe(true)
    -- a glass part re-declaring the body's frame node keeps it (Barstow r1*: windshield + roof groups)
    expect(mount.isLoose({ partOrigin = "barstow_body", group = { "barstow_windshield", "barstow_roof" } }))
      .toBe(false)
    expect(mount.isLoose({ partOrigin = "barstow_body", group = { "barstow_body", "barstow_roof" } })).toBe(false)
    expect(mount.isLoose({})).toBe(false)
  end)

  it("finds the spot and the ties on the body when a hatch sits where they would be", function()
    local v = vehicle()
    for name, row in pairs(v.nodes) do
      if name:sub(1, 2) == "gl" or name:sub(1, 2) == "tk" then row.partOrigin = "sedan_hatch" end
    end
    v.nodes.hatchTop = { posX = 0, posY = 0.45, posZ = 1.42, partOrigin = "sedan_hatch" } -- would win the spot
    local report = mount.apply(v)
    expect(report.mounts.gapcam.spot.y).toBeNear(0.30, 1e-9) -- the roof's rear edge, not the hatch
    expect(report.skippedLoose).toBe(7)
    for _, list in ipairs({ report.mounts.gapcam.attached, report.mounts.gapcam.braced }) do
      for _, name in ipairs(list) do
        expect(name:sub(1, 2) ~= "gl" and name:sub(1, 2) ~= "tk" and name ~= "hatchTop").toBe(true)
      end
    end
  end)

  it("finds the rear of a cab roof that has no node on the centre line (pickup)", function()
    local nodes = {}
    for _, x in ipairs({ -1.0, 1.0 }) do -- car width from the body sides
      nodes["side" .. x] = { posX = x, posY = 0, posZ = 0.8 }
    end
    for _, y in ipairs({ 0.2, 1.25 }) do
      nodes["rl" .. y] = { posX = -0.337, posY = y, posZ = 1.85 }
      nodes["rr" .. y] = { posX = 0.337, posY = y, posZ = 1.85 }
    end
    local spot = mount.rearGlassTop(mount.carNodes(nodes))
    expect(spot ~= nil).toBe(true)
    expect(spot.y).toBeNear(1.25, 1e-9)
  end)

  it("stays to nodes of the same parts as the ties, not across to a bed that flexes on its own", function()
    local list = {
      { name = "c1", x = 0, y = 0, z = 1, part = "cab" }, { name = "c2", x = 1, y = 0, z = 1, part = "cab" },
      { name = "c3", x = 0, y = 1, z = 1, part = "cab" }, { name = "b1", x = 0, y = 3, z = 1, part = "bed" },
    }
    local same = mount.sameParts(list, { "c1" })
    expect(#same).toBe(3)
    expect(#mount.sameParts(list, { "b1" })).toBe(4) -- too few on the bed: everything
  end)

  it("keeps every node of a car whose part names it does not know", function()
    local list = { { name = "a", x = 0, y = 0, z = 0, loose = true } }
    expect(#mount.bodyNodes(list)).toBe(1)
  end)

  it("picks the rear edge of the roof on the centre line", function()
    local spot = mount.rearGlassTop(mount.carNodes(sedanNodes()))
    expect(spot.x).toBeNear(0, 1e-9)
    expect(spot.y).toBeNear(0.30, 1e-9)
    expect(spot.z).toBeNear(1.40, 1e-9)
  end)

  it("ignores our own nodes and finds nothing on an empty car", function()
    local nodes = sedanNodes()
    nodes.pog_gc_t = { posX = 0, posY = 5, posZ = 5 }
    expect(mount.rearGlassTop(mount.carNodes(nodes)).y).toBeNear(0.30, 1e-9)
    expect(mount.rearGlassTop({})).toBeNil()
  end)

  it("ties to the nearest nodes within reach, else the single nearest", function()
    local list = mount.carNodes(sedanNodes())
    -- rrl is 0.70 m away, past ATTACH_MAX_DIST
    expect(mount.nearest(list, { x = 0, y = 0.3, z = 1.45 }, 3)).toEqual({ "rrc", "glc" })
    expect(mount.nearest(list, { x = -0.11, y = 0.3, z = 1.4 }, 3)).toEqual({ "rrc", "glc", "rrl" })
    expect(mount.nearest(list, { x = 0, y = 0, z = 9 }, 3)).toEqual({ "rrc" })
  end)

  it("stays a point from three directions that are not in one plane", function()
    local list = mount.carNodes(sedanNodes())
    local p = { x = 0, y = 1.6, z = 2.4 }
    local picked = mount.braceNodes(list, p)
    expect(#picked).toBe(3)
    local u = {}
    for i, name in ipairs(picked) do
      local r = sedanNodes()[name]
      local dx, dy, dz = r.posX - p.x, r.posY - p.y, r.posZ - p.z
      local d = math.sqrt(dx * dx + dy * dy + dz * dz)
      u[i] = { dx / d, dy / d, dz / d }
    end
    local det = u[1][1] * (u[2][2] * u[3][3] - u[2][3] * u[3][2]) - u[1][2] * (u[2][1] * u[3][3] - u[2][3] * u[3][1])
      + u[1][3] * (u[2][1] * u[3][2] - u[2][2] * u[3][1])
    expect(math.abs(det) > 0.05).toBe(true)
    expect(#mount.braceNodes({ list[1], list[2] }, p)).toBe(2)
  end)
end)

describe("parts mount: gap camera", function()
  it("adds the camera nodes, pole beams, breakable ties and stays to the car", function()
    local v = vehicle()
    local report = mount.apply(v)
    expect(#report.errors).toBe(0)
    for _, name in ipairs({ "pog_gc_c1", "pog_gc_c2", "pog_gc_c3", "pog_gc_k", "pog_gc_t", "pog_gc_s" }) do
      expect(v.nodes[name] ~= nil).toBe(true)
      expect(v.nodes[name].collision).toBe(false)
      expect(v.nodes[name].frictionCoef).toBe(0.7) -- copied from the vehicle options
    end
    local count = { pole = 0, attach = 0, brace = 0 }
    for i, b in pairs(v.beams) do
      if i > 2 then
        expect(b.id1).toBeNil() -- link keys only, resolved to cids by jbeam/links
        for kind, nums in pairs(mount.BEAM) do
          if b.beamSpring == nums.beamSpring and b.beamStrength == nums.beamStrength then
            count[kind] = count[kind] + 1
            if kind ~= "pole" then expect(b["id2:"]:sub(1, 4) ~= "pog_").toBe(true) end
          end
        end
      end
    end
    expect(count.pole).toBe(15)
    expect(count.attach).toBe(12) -- 3 cups and the knuckle, 3 car nodes each
    expect(count.brace).toBe(6)   -- tip and side node, 3 stays each
    expect(#report.mounts.gapcam.attached).toBe(12)
    expect(#report.mounts.gapcam.braced).toBe(6)
  end)

  it("puts the tip at the pole length along the tilted direction and places the meshes", function()
    local v = vehicle({ kind = "gapcam", length = 2.0, tilt = 30, yaw = 0, dx = 0.1, dy = 0.05, dz = -0.04 })
    mount.apply(v)
    local k, t = v.nodes.pog_gc_k, v.nodes.pog_gc_t
    expect(k.posX).toBeNear(0.1, 1e-9)
    expect(k.posY).toBeNear(0.30 + 0.05 + mount.GAPCAM.knuckleBack, 1e-9)
    expect(k.posZ).toBeNear(1.40 + mount.GAPCAM.skin - 0.04 + mount.GAPCAM.knuckleUp, 1e-9) -- flat roof
    expect(t.posY - k.posY).toBeNear(2.0 * math.cos(math.rad(30)), 1e-9)
    expect(t.posZ - k.posZ).toBeNear(2.0 * math.sin(math.rad(30)), 1e-9)
    local pole, head = v.flexbodies[3], v.flexbodies[4]
    expect(pole.scale.y).toBeNear(2.0, 1e-9)
    expect(pole.rot.x).toBeNear(30, 1e-9)
    expect(pole.pos.y).toBeNear(k.posY, 1e-9)
    expect(head.pos.z).toBeNear(t.posZ, 1e-9)
    expect(v.flexbodies[1].pos).toBeNil() -- the car's own flexbodies are untouched
  end)

  it("sits every cup on the roof, not in it, and pitches the mount with the roof", function()
    -- roof that rises 6 cm towards the front between the rear glass top and the front cup
    local v = vehicle()
    for _, x in ipairs({ -0.7, 0, 0.7 }) do
      local s = x < 0 and "l" or (x > 0 and "r" or "c")
      v.nodes["rm" .. s] = { name = "rm" .. s, posX = x, posY = 0.0, posZ = 1.46, nodeWeight = 2 }
      v.nodes["rf" .. s].posZ = 1.50
    end
    local report = mount.apply(v)
    local list = mount.bodyNodes(mount.carNodes(v.nodes))
    for _, c in ipairs({ "pog_gc_c1", "pog_gc_c2", "pog_gc_c3" }) do
      local n = v.nodes[c]
      local surface = mount.surfaceZ(list, n.posX, n.posY)
      expect(n.posZ >= surface + mount.GAPCAM.skin - 1e-6).toBe(true)
      expect(n.posZ <= surface + mount.GAPCAM.skin + 0.03).toBe(true) -- on it, not floating
    end
    expect(report.mounts.gapcam.pitch < 0).toBe(true)            -- front up
    expect(v.flexbodies[2].rot.x).toBeNear(report.mounts.gapcam.pitch, 1e-9)
    -- the cup triangle in the nodes matches the pitched mesh: front cup frontCup ahead of the pair
    local c1, c3 = v.nodes.pog_gc_c1, v.nodes.pog_gc_c3
    local dy, dz = c3.posY - c1.posY, c3.posZ - c1.posZ
    expect(math.sqrt(dy * dy + dz * dz)).toBeNear(mount.GAPCAM.frontCup, 1e-9)
  end)

  it("reads the roof height from the top layer only, not the floor below", function()
    local list = mount.carNodes(sedanNodes())
    expect(mount.surfaceZ(list, 0, 0.30)).toBeNear(1.40, 1e-9)
    expect(mount.surfaceZ(list, 5, 5)).toBeNil()
  end)

  it("turns the pole with yaw the same way for nodes and mesh", function()
    local v = vehicle({ kind = "gapcam", length = 1, tilt = 0, yaw = 90 })
    mount.apply(v)
    local k, t = v.nodes.pog_gc_k, v.nodes.pog_gc_t
    expect(t.posX - k.posX).toBeNear(-1, 1e-9) -- +Y turned 90 deg about +Z points to -X
    expect(v.flexbodies[3].rot.z).toBeNear(90, 1e-9)
  end)

  it("clamps slider values and treats junk as defaults", function()
    local v = vehicle({ kind = "gapcam", length = 99, tilt = "abc", yaw = -400 })
    local report = mount.apply(v)
    expect(report.mounts.gapcam.length).toBe(mount.GAPCAM.maxLength)
    expect(v.flexbodies[3].rot.x).toBe(35)
    expect(v.flexbodies[3].rot.z).toBe(-mount.GAPCAM.maxYaw)
  end)

  it("applies once per vehicle table and reports unknown kinds and missing spots", function()
    local v = vehicle()
    expect(mount.apply(v) ~= nil).toBe(true)
    expect(mount.apply(v)).toBeNil()
    local bad = vehicle({ kind = "rocket" })
    expect(mount.apply(bad).errors[1]).toContain("unknown kind")
    local empty = vehicle()
    empty.nodes = {}
    expect(mount.apply(empty).errors[1]).toContain("no mount spot")
    expect(mount.apply({ nodes = {} })).toBeNil()
  end)
end)

-- What the game checks later: every beam end names a node, and every POG mesh has at least three
-- nodes of its group that are not in a line (flexbody binding, "VX node not found" in game).
describe("parts mount: loads in the game's terms", function()
  local function notInLine(pts)
    for i = 1, #pts do
      for j = i + 1, #pts do
        for k = j + 1, #pts do
          local a, b, c = pts[i], pts[j], pts[k]
          local ux, uy, uz = b.x - a.x, b.y - a.y, b.z - a.z
          local vx, vy, vz = c.x - a.x, c.y - a.y, c.z - a.z
          local cx, cy, cz = uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx
          if math.sqrt(cx * cx + cy * cy + cz * cz) > 1e-4 then return true end
        end
      end
    end
    return false
  end

  local mounts = { gapcam = { kind = "gapcam", length = 1.6, tilt = 35, yaw = 20 } }
  local meshes = { "pog_gapcam_mount", "pog_gapcam_pole", "pog_gapcam_head" }

  it("links every new beam to existing nodes with id1: / id2:", function()
    local v = vehicle()
    v.pogMounts = mounts
    mount.apply(v)
    for i, b in pairs(v.beams) do
      if i > 2 then
        expect(v.nodes[b["id1:"]] ~= nil).toBe(true)
        expect(v.nodes[b["id2:"]] ~= nil).toBe(true)
        expect(b.id1 == nil and b.id2 == nil).toBe(true)
      end
    end
  end)

  it("gives every POG mesh three or more group nodes that are not in a line", function()
    local v = vehicle()
    v.pogMounts = mounts
    mount.apply(v)
    for _, mesh in ipairs(meshes) do
      local pts = {}
      for name, n in pairs(v.nodes) do
        if name:sub(1, 4) == "pog_" then
          for _, g in ipairs(type(n.group) == "table" and n.group or { n.group }) do
            if g == mesh then pts[#pts + 1] = { x = n.posX, y = n.posY, z = n.posZ } end
          end
        end
      end
      expect(#pts >= 3).toBe(true)
      expect(notInLine(pts)).toBe(true)
    end
  end)
end)


-- Why items fell and spun off in game (2026-12-10): node weights too light for their springs, so the
-- explicit 2000 Hz solver blew them apart. These keep every POG node within the stiffness budget and
-- run the mount through a small solver of the same kind (tests/support/spring_sim.lua).
describe("parts mount: holds still", function()
  local sim = require("spring_sim")

  local function simSpec(v)
    local nodes, beams = {}, {}
    for name, r in pairs(v.nodes) do
      nodes[name] = { x = r.posX, y = r.posY, z = r.posZ, mass = r.nodeWeight, fixed = name:sub(1, 4) ~= "pog_" }
    end
    for _, b in pairs(v.beams) do
      if b["id1:"] then beams[#beams + 1] = { b["id1:"], b["id2:"], b.beamSpring, b.beamDamp } end
    end
    return nodes, beams
  end

  local SETTINGS = {
    { kind = "gapcam" },
    { kind = "gapcam", length = 2.6, tilt = 10 },
    { kind = "gapcam", length = 0.6, tilt = 85 },
    { kind = "gapcam", length = 2.0, tilt = 35, yaw = 60 },
    { kind = "gapcam", length = 1.6, tilt = 0, yaw = -90 },
  }

  it("keeps every POG node's springs within the budget for its weight", function()
    for _, spec in ipairs(SETTINGS) do
      local v = vehicle(spec)
      mount.apply(v)
      for name, row in pairs(v.nodes) do
        if name:sub(1, 4) == "pog_" then
          local k, c = 0, 0
          for _, b in pairs(v.beams) do
            if b["id1:"] == name or b["id2:"] == name then k, c = k + b.beamSpring, c + b.beamDamp end
          end
          expect(k / row.nodeWeight <= mount.MAX_SPRING_PER_KG).toBe(true)
          -- damping per step: vanilla's Barstow mirror runs at ~0.9 (0.3 kg, 9 beams at 60); stay at or under it
          expect(c / row.nodeWeight * sim.DT <= 0.9).toBe(true)
        end
      end
    end
  end)

  it("sits still, and moves only a few centimetres on a hard bumpy road, at any slider setting", function()
    for _, spec in ipairs(SETTINGS) do
      local v = vehicle(spec)
      mount.apply(v)
      local nodes, beams = simSpec(v)
      local still = sim.run({ nodes = nodes, beams = beams, seconds = 1.5, settleSeconds = 0.5 })
      local road = sim.run({ nodes = nodes, beams = beams, seconds = 2, carMotion = sim.bumpyRoad(0.01, 3) })
      local hard = sim.run({ nodes = nodes, beams = beams, seconds = 2, carMotion = sim.bumpyRoad(0.02, 8) })
      expect(still.exploded or road.exploded or hard.exploded).toBe(false)
      expect(still.maxDrift < 0.002).toBe(true)  -- no sag
      expect(road.maxDrift < 0.02).toBe(true)
      expect(hard.maxDrift < 0.05).toBe(true)
    end
  end)

  it("bounces lightly over a bump and is still again quickly (Greyson 2026-12-11)", function()
    for _, case in ipairs({
      { spec = { kind = "gapcam" }, min = 0.003, max = 0.02, quietBy = 0.4 },
      { spec = { kind = "gapcam", length = 2.6, tilt = 10 }, min = 0.005, max = 0.03, quietBy = 0.5 },
      { spec = { kind = "gapcam", length = 1.6, tilt = 0, yaw = -90 }, min = 0.005, max = 0.06, quietBy = 1.0 },
    }) do
      local v = vehicle(case.spec)
      mount.apply(v)
      local nodes, beams = simSpec(v)
      local r = sim.run({ nodes = nodes, beams = beams, seconds = 3, settleSeconds = 0.5,
        carMotion = sim.bump(0.05, 0.6, 0.15), watch = "pog_gc_t", quiet = 0.002 })
      expect(r.exploded).toBe(false)
      local tip = r.drift.pog_gc_t
      expect(tip >= case.min and tip <= case.max).toBe(true)
      expect((r.lastLoud or 0.6) - 0.6 <= case.quietBy).toBe(true)
    end
  end)

  it("blows up in the solver with the first mount's numbers (0.1 kg nodes, 400 kN/m, damping 15)", function()
    local v = vehicle()
    mount.apply(v)
    for name, row in pairs(v.nodes) do
      if name:sub(1, 4) == "pog_" then row.nodeWeight = 0.1 end
    end
    for _, b in pairs(v.beams) do
      if b["id1:"] then b.beamSpring, b.beamDamp = 400000, 15 end
    end
    local nodes, beams = simSpec(v)
    expect(sim.run({ nodes = nodes, beams = beams, seconds = 1 }).exploded).toBe(true)
  end)
end)
