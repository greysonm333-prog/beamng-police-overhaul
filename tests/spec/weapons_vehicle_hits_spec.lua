package.path = "./mod/lua/common/?.lua;" .. package.path
local H = require("pog/vehicle_hits")
local D = require("pog/ballistics_data")

local function v(x, y, z) return { x = x, y = y, z = z } end

-- A toy car built from labelled panels. Node keys are 1..n, cids are key + 100 so a
-- key/cid mix-up shows. Every quad is two triangles.
local function toyCar()
  local nodes, beams, tris, pos = {}, {}, {}, {}
  local function node(p, mat)
    local key = #nodes + 1
    nodes[key] = { cid = key + 100, nodeMaterial = mat or 2 }
    pos[key + 100] = p
    return key
  end
  local function beam(k1, k2, extra)
    local b = { cid = 5000 + #beams, id1 = k1, id2 = k2 }
    for k, val in pairs(extra or {}) do b[k] = val end
    beams[#beams + 1] = b
    return b
  end
  -- quad in the plane y = y0 spanning x0..x1, z0..z1
  local function quad(y0, x0, x1, z0, z1, extra, mat)
    local a = node(v(x0, y0, z0), mat)
    local b = node(v(x1, y0, z0), mat)
    local c = node(v(x1, y0, z1), mat)
    local d = node(v(x0, y0, z1), mat)
    for _, t in ipairs({ { a, b, c }, { a, c, d } }) do
      local tri = { cid = 9000 + #tris, id1 = t[1], id2 = t[2], id3 = t[3] }
      for k, val in pairs(extra or {}) do tri[k] = val end
      tris[#tris + 1] = tri
    end
    return { a, b, c, d }
  end
  -- door: outer and inner skin
  quad(-0.9, -0.5, 0.5, 0, 1)
  quad(-0.8, -0.5, 0.5, 0, 1)
  -- side window (glass breakGroup) and windshield, a plastic bumper
  quad(-0.85, -0.5, 0.5, 1.05, 1.5, { breakGroup = "door_FL_glass" })
  quad(-0.85, 2.5, 3.0, 1.05, 1.5, { breakGroup = "windshield" })
  quad(-0.9, 3.5, 4.0, 0, 0.4, nil, 3)
  -- tire sidewall (pressure group of wheel 0)
  quad(-0.95, 1.0, 1.6, 0, 0.6, { pressureGroup = "wheel_FL" })
  -- engine block nodes near the middle
  local e1 = node(v(0, 0, 0.4))
  local e2 = node(v(0, 0.1, 0.6))
  -- radiator deform group beams
  local r1, r2 = node(v(5, -0.3, 0.5)), node(v(5, 0.3, 0.5))
  beam(r1, r2, { deformGroup = "radiator_damage" })
  -- fuel tank trigger beam
  local f1, f2 = node(v(-1.5, -0.2, 0.4)), node(v(-1.5, 0.2, 0.4))
  beam(f1, f2, { name = "fueltank_break" })
  -- headlight breakGroup
  local l1, l2 = node(v(6, -0.6, 0.7)), node(v(6, -0.5, 0.7))
  beam(l1, l2, { breakGroup = "headlight_L" })
  local src = {
    nodes = nodes, beams = beams, triangles = tris, wheels = { [0] = { pressureGroup = "wheel_FL" } },
    engines = { { name = "mainEngine", blockNodes = { nodes[e1].cid, nodes[e2].cid } } },
    storages = { { name = "mainTank", triggerBeams = { "fueltank_break" } } },
  }
  return src, function(cid) return pos[cid] end
end

local function rand0() return 0.5 end
local round9 = D.weapon("pistol")

local function trace(model, posOf, origin, dir, len, opts)
  opts = opts or {}
  opts.rand = opts.rand or rand0
  return H.trace(model, posOf, { origin = origin, dir = dir, length = len or 3 }, round9, round9.speed, opts)
end

local function effectsOf(res, kind)
  local out = {}
  for _, e in ipairs(res.effects) do
    if e.type == kind then out[#out + 1] = e end
  end
  return out
end

describe("vehicle hits: group names", function()
  it("classifies common jbeam group names", function()
    expect(H.groupKind("windshield")).toBe("windshield")
    expect(H.groupKind("door_FL_glass")).toBe("glass")
    expect(H.groupKind("rearwindow")).toBe("glass")
    expect(H.groupKind("headlight_L")).toBe("light")
    expect(H.groupKind("taillight_R")).toBe("light")
    expect(H.groupKind("mirror_L")).toBe("mirror")
    expect(H.groupKind("fueltank")).toBe("fuelTank")
    expect(H.groupKind("door_FL")).toBeNil()
    expect(H.groupKind(nil)).toBeNil()
  end)
end)

describe("vehicle hits: model", function()
  local src = toyCar()
  local model = H.build(src)

  it("classifies triangles", function()
    expect(model.counts.steel).toBe(4)
    expect(model.counts.glass).toBe(2)
    expect(model.counts.windshield).toBe(2)
    expect(model.counts.plastic).toBe(2)
    expect(model.counts.tire).toBe(2)
  end)

  it("finds the components", function()
    local kinds = {}
    for _, c in ipairs(model.components) do kinds[c.kind] = c end
    expect(kinds.engine.device).toBe("mainEngine")
    expect(kinds.radiator.beamCid).toBeTruthy()
    expect(kinds.fuelTank.storage).toBe("mainTank")
    expect(kinds.light.group).toBe("headlight_L")
  end)

  it("survives empty or partial data", function()
    local m = H.build({})
    expect(#m.tris).toBe(0)
    m = H.build({ nodes = { [1] = { cid = 1 } }, triangles = { { cid = 1, id1 = 1, id2 = 2, id3 = 3 } } })
    expect(#m.tris).toBe(0)
  end)
end)

describe("vehicle hits: trace", function()
  local src, posOf = toyCar()
  local model = H.build(src)

  it("sends a 9 mm round through both door skins, denting and holing each", function()
    local res = trace(model, posOf, v(0, -2, 0.5), v(0, 1, 0), 1.5)
    expect(#res.crossings).toBe(2)
    expect(res.crossings[1].result).toBe("penetrate")
    expect(res.crossings[2].result).toBe("penetrate")
    expect(res.exit).toBeTruthy()
    expect(res.exit.speed < round9.speed).toBeTruthy()
    expect(#effectsOf(res, "dent")).toBe(2)
    expect(#res.holes).toBe(2)
    expect(res.holes[1].exit).toBe(false)
    expect(res.holes[2].exit).toBe(true)
    local dent = effectsOf(res, "dent")[1]
    local w = dent.weights
    expect(w[1] + w[2] + w[3]).toBeNear(1, 1e-9)
    expect(dent.impulse.y > 0).toBeTruthy()
  end)

  it("scales dents with dentScale", function()
    local a = effectsOf(trace(model, posOf, v(0, -2, 0.5), v(0, 1, 0), 1.5), "dent")[1]
    local b = effectsOf(trace(model, posOf, v(0, -2, 0.5), v(0, 1, 0), 1.5, { dentScale = 10 }), "dent")[1]
    expect(b.impulse.y).toBeNear(a.impulse.y * 10, 1e-9)
  end)

  it("glances off the door at a shallow angle", function()
    local d = { x = math.cos(math.rad(4)), y = math.sin(math.rad(4)), z = 0 }
    local res = trace(model, posOf, v(-0.1 / math.tan(math.rad(4)), -1.0, 0.5), d, 3)
    expect(res.crossings[1].result).toBe("ricochet")
    expect(res.crossings[1].normal.y < 0).toBeTruthy()
  end)

  it("stops in the engine block and reports engine damage", function()
    local res = trace(model, posOf, v(0, -2, 0.5), v(0, 1, 0), 3)
    expect(res.stopped).toBe(true)
    local eng = effectsOf(res, "engineDamage")
    expect(#eng).toBe(1)
    expect(eng[1].device).toBe("mainEngine")
    expect(eng[1].joules > 0).toBeTruthy()
  end)

  it("punctures a tire", function()
    local res = trace(model, posOf, v(1.3, -2, 0.3), v(0, 1, 0), 1.5)
    local p = effectsOf(res, "puncture")
    expect(#p).toBe(1)
    expect(p[1].wheelId).toBe(0)
    expect(#res.holes).toBe(0)
  end)

  it("shatters a side window but needs several hits for the windshield", function()
    local res = trace(model, posOf, v(0, -2, 1.3), v(0, 1, 0), 1.5)
    local g = effectsOf(res, "breakGroup")
    expect(#g).toBe(1)
    expect(g[1].group).toBe("door_FL_glass")
    local hits = {}
    for i = 1, 3 do
      local r = trace(model, posOf, v(2.75, -2, 1.3), v(0, 1, 0), 1.5,
        { windshieldHits = hits, windshieldHitsToBreak = 3 })
      local brk = effectsOf(r, "breakGroup")
      expect(#brk).toBe(i == 3 and 1 or 0)
      expect(#r.holes).toBe(1)
    end
  end)

  it("skips broken triangles", function()
    local res = trace(model, posOf, v(0, -2, 1.3), v(0, 1, 0), 1.5, { isTriBroken = function() return true end })
    expect(#res.crossings).toBe(0)
    expect(res.exit.speed).toBe(round9.speed)
  end)

  it("breaks the fuel tank trigger beam, the headlight and hits the radiator", function()
    local fuel = trace(model, posOf, v(-1.5, -2, 0.4), v(0, 1, 0), 3)
    local fb = effectsOf(fuel, "breakBeam")
    expect(#fb).toBe(1)
    expect(fb[1].storage).toBe("mainTank")
    local light = trace(model, posOf, v(6, -2, 0.7), v(0, 1, 0), 3)
    expect(effectsOf(light, "breakGroup")[1].group).toBe("headlight_L")
    local rad = trace(model, posOf, v(5, -2, 0.5), v(0, 1, 0), 3)
    expect(effectsOf(rad, "deformBeam")[1].kind).toBe("radiator")
  end)

  it("treats a plastic bumper as plastic", function()
    local res = trace(model, posOf, v(3.75, -2, 0.2), v(0, 1, 0), 1.5)
    expect(res.crossings[1].kind).toBe("plastic")
    expect(res.crossings[1].result).toBe("penetrate")
  end)

  it("caps the work for one round", function()
    local res = trace(model, posOf, v(0, -2, 0.5), v(0, 1, 0), 1.5, { maxCrossings = 1 })
    expect(#res.crossings).toBe(1)
  end)
end)
