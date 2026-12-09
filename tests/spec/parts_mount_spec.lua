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
end)

describe("parts mount: gap camera", function()
  it("adds the camera nodes, pole beams and breakable ties to the car", function()
    local v = vehicle()
    local report = mount.apply(v)
    expect(#report.errors).toBe(0)
    for _, name in ipairs({ "pog_gc_c1", "pog_gc_c2", "pog_gc_k", "pog_gc_m", "pog_gc_t" }) do
      expect(v.nodes[name] ~= nil).toBe(true)
      expect(v.nodes[name].collision).toBe(false)
      expect(v.nodes[name].frictionCoef).toBe(0.7) -- copied from the vehicle options
    end
    local poles, ties = 0, 0
    for i, b in pairs(v.beams) do
      if i > 2 then
        if b.beamStrength == mount.BEAM.attach.beamStrength then
          ties = ties + 1
          expect(b["id2:"]:sub(1, 4) ~= "pog_").toBe(true)
          expect(b.id1).toBeNil() -- link keys only, resolved to cids by jbeam/links
        else
          poles = poles + 1
        end
      end
    end
    expect(poles).toBe(14)
    expect(ties).toBe(8) -- cups to 3 car nodes each, the knuckle to the 2 within reach
    expect(#report.mounts.gapcam.attached).toBe(8)
  end)

  it("puts the tip at the pole length along the tilted direction and places the meshes", function()
    local v = vehicle({ kind = "gapcam", length = 2.0, tilt = 30, yaw = 0, dx = 0.1, dy = 0.05, dz = -0.04 })
    mount.apply(v)
    local k, t = v.nodes.pog_gc_k, v.nodes.pog_gc_t
    expect(k.posX).toBeNear(0.1, 1e-9)
    expect(k.posY).toBeNear(0.30 + 0.05 + mount.GAPCAM.knuckleBack, 1e-9)
    expect(k.posZ).toBeNear(1.40 - 0.04 + mount.GAPCAM.knuckleUp, 1e-9)
    expect(t.posY - k.posY).toBeNear(2.0 * math.cos(math.rad(30)), 1e-9)
    expect(t.posZ - k.posZ).toBeNear(2.0 * math.sin(math.rad(30)), 1e-9)
    local pole, head = v.flexbodies[3], v.flexbodies[4]
    expect(pole.scale.y).toBeNear(2.0, 1e-9)
    expect(pole.rot.x).toBeNear(30, 1e-9)
    expect(pole.pos.y).toBeNear(k.posY, 1e-9)
    expect(head.pos.z).toBeNear(t.posZ, 1e-9)
    expect(v.flexbodies[1].pos).toBeNil() -- the car's own flexbodies are untouched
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

describe("parts mount: dash cams", function()
  local function dashVehicle(mounts)
    local v = vehicle()
    v.pogMounts = mounts
    v.flexbodies = { { mesh = "body" }, { mesh = "pog_dashcam_front" }, { mesh = "pog_dashcam_rear" } }
    return v
  end

  it("finds the top of the windshield at the front edge of the roof", function()
    local spot = mount.windshieldTop(mount.carNodes(sedanNodes()))
    expect(spot.y).toBeNear(-0.5, 1e-9)
    expect(spot.z).toBeNear(1.40, 1e-9)
    expect(mount.windshieldTop({})).toBeNil()
  end)

  it("hangs the front cam inside the windshield and the rear cam inside the rear glass", function()
    local v = dashVehicle({ dashcamFront = { kind = "dashcamFront", dy = 0, dz = 0 },
      dashcamRear = { kind = "dashcamRear", dy = 0, dz = 0 } })
    local report = mount.apply(v)
    expect(#report.errors).toBe(0)
    local f, r = v.nodes.pog_dcf, v.nodes.pog_dcr
    expect(f.posY).toBeNear(-0.5 + mount.DASHCAM.front.insetY, 1e-9)
    expect(f.posZ).toBeNear(1.40 + mount.DASHCAM.front.insetZ, 1e-9)
    expect(r.posY).toBeNear(0.30 + mount.DASHCAM.rear.insetY, 1e-9)
    expect(f.collision).toBe(false)
    expect(#report.mounts.dashcamFront.attached >= mount.ATTACH_COUNT + 3).toBe(true) -- cam + 3 helpers
    local ties = 0
    for _, b in pairs(v.beams) do
      if (b["id1:"] == "pog_dcf" or b["id1:"] == "pog_dcr") and b["id2:"]:sub(1, 4) ~= "pog_" then
        ties = ties + 1
        expect(b.beamStrength).toBe(mount.BEAM.attach.beamStrength)
      end
    end
    expect(ties).toBe(2 * mount.ATTACH_COUNT)
    expect(v.flexbodies[2].pos.y).toBeNear(f.posY, 1e-9)
    expect(v.flexbodies[3].rot.z).toBe(180)
  end)

  it("moves the cams with the sliders, within limits", function()
    local v = dashVehicle({ dashcamFront = { kind = "dashcamFront", dy = 0.1, dz = -9 } })
    mount.apply(v)
    expect(v.nodes.pog_dcf.posY).toBeNear(-0.5 + mount.DASHCAM.front.insetY + 0.1, 1e-9)
    expect(v.nodes.pog_dcf.posZ).toBeNear(1.40 + mount.DASHCAM.front.insetZ - mount.DASHCAM.maxOffset, 1e-9)
  end)
end)

describe("parts mount: drag pack", function()
  it("finds the top of the rear bumper", function()
    local spot = mount.rearBumperTop(mount.carNodes(sedanNodes()))
    expect(spot.y).toBeNear(2.10, 1e-9)
    expect(spot.z).toBeNear(0.30, 1e-9)
    expect(mount.rearBumperTop({})).toBeNil()
  end)

  it("builds a rigid frame with the bag behind the bumper, tied on with breakable beams", function()
    local v = vehicle()
    v.pogMounts = { dragpack = { kind = "dragpack", dy = 0, dz = 0.05 } }
    v.flexbodies = { { mesh = "pog_dragpack_frame" }, { mesh = "pog_dragpack_bag" } }
    local report = mount.apply(v)
    expect(#report.errors).toBe(0)
    local bag = v.nodes.pog_dp_bag
    expect(bag.posY).toBeNear(2.10 + mount.DRAGPACK.reach, 1e-9)
    expect(bag.posZ).toBeNear(0.35 + mount.DRAGPACK.rise, 1e-9)
    local frame, ties = 0, 0
    for _, b in pairs(v.beams) do
      local a, c = b["id1:"] or b.id1, b["id2:"] or b.id2
      if a:sub(1, 7) == "pog_dp_" and c:sub(1, 7) == "pog_dp_" then frame = frame + 1
      elseif a:sub(1, 7) == "pog_dp_" then ties = ties + 1 end
    end
    expect(frame).toBe(6)            -- tetrahedron
    expect(ties >= 3 * mount.ATTACH_COUNT).toBe(true)
    expect(v.flexbodies[2].pos.y).toBeNear(bag.posY, 1e-9)
  end)
end)

describe("parts mount: small items", function()
  it("finds the top of the front bumper for the laser jammer", function()
    local spot = mount.rearBumperTop(mount.carNodes(sedanNodes()), true)
    expect(spot.y).toBeNear(-2.2, 1e-9)
    expect(spot.z).toBeNear(0.30, 1e-9)
  end)

  it("puts the detector, scanner and Dragy box inside the windshield and the jammer on the bumper", function()
    local v = vehicle()
    v.pogMounts = { detector = { kind = "detector" }, scanner = { kind = "scanner", dz = 0.05 },
      dragybox = { kind = "dragybox" }, jammer = { kind = "jammer" } }
    v.flexbodies = { { mesh = "pog_detector" }, { mesh = "pog_scanner" }, { mesh = "pog_dragybox" },
      { mesh = "pog_jammer" } }
    local report = mount.apply(v)
    expect(#report.errors).toBe(0)
    local rd, sc, db, lj = v.nodes.pog_rd, v.nodes.pog_sc, v.nodes.pog_db, v.nodes.pog_lj
    expect(rd ~= nil and sc ~= nil and db ~= nil and lj ~= nil).toBe(true)
    -- inside the cabin: behind the windshield top (y=-0.5) and below the roof (z=1.4)
    expect(rd.posY > -0.5).toBe(true)
    expect(rd.posZ < 1.4).toBe(true)
    expect(sc.posZ < rd.posZ).toBe(true)          -- scanner sits lower, on the dash
    expect(db.posX ~= sc.posX).toBe(true)         -- Dragy box beside it, not on top of it
    expect(lj.posY < -2.0).toBe(true)             -- front bumper
    for i, fb in ipairs(v.flexbodies) do expect(fb.pos ~= nil).toBe(true, "mesh " .. i .. " placed") end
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

  local mounts = {
    gapcam = { kind = "gapcam", length = 1.6, tilt = 35, yaw = 20 },
    dashcamFront = { kind = "dashcamFront" }, dashcamRear = { kind = "dashcamRear" },
    dragpack = { kind = "dragpack" },
    detector = { kind = "detector" }, scanner = { kind = "scanner" }, dragybox = { kind = "dragybox" },
    jammer = { kind = "jammer" },
  }
  local meshes = { "pog_gapcam_mount", "pog_gapcam_pole", "pog_gapcam_head", "pog_dashcam_front",
    "pog_dashcam_rear", "pog_dragpack_frame", "pog_dragpack_bag", "pog_detector", "pog_scanner",
    "pog_dragybox", "pog_jammer" }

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

