-- pog_lib/selftest_targets: rays the self-test fires at a car, confirmed on the hit model.
local T = require("pog_lib/selftest_targets")
local H = require("pog_lib/vehicle_hits")
local B = require("pog_lib/ballistics")
local D = require("pog_lib/ballistics_data")

local function v(x, y, z) return { x = x, y = y, z = z } end

-- The car faces +x; its right side is y < 0 (as in BeamNG: right = forward x up).
local AXES = { fwd = v(1, 0, 0), right = v(0, -1, 0), up = v(0, 0, 1) }

--- A box-shaped toy car, 4.4 m long, 1.8 m wide, 1.4 m tall, centred on the origin.
-- opts.noLight / opts.mirrorInFront (a panel covering the right door) change it for single tests.
local function toyCar(opts)
  opts = opts or {}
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
  end
  local function tri(a, b, c, extra)
    local t = { cid = 9000 + #tris, id1 = a, id2 = b, id3 = c }
    for k, val in pairs(extra or {}) do t[k] = val end
    tris[#tris + 1] = t
  end
  -- quad in the plane y = y0
  local function side(y0, x0, x1, z0, z1, extra, mat)
    local a, b = node(v(x0, y0, z0), mat), node(v(x1, y0, z0), mat)
    local c, d = node(v(x1, y0, z1), mat), node(v(x0, y0, z1), mat)
    tri(a, b, c, extra)
    tri(a, c, d, extra)
    return { a, b, c, d }
  end
  -- sills and roof corners so the car's box is 4.4 x 1.8 x 1.4 m
  side(-0.9, -2.2, 2.2, 0, 0.05)
  side(0.9, -2.2, 2.2, 0, 0.05)
  side(-0.9, -2.2, -2.0, 1.3, 1.4)
  side(0.9, 2.0, 2.2, 1.3, 1.4)
  -- doors (both sides) and the windows above them: door metal covers the opening, the glass is brittle beams
  side(-0.9, -0.6, 0.6, 0.35, 0.8)
  side(0.9, -0.6, 0.6, 0.35, 0.8)
  local win = side(-0.85, -0.5, 0.5, 0.85, 1.3)
  for _, pr in ipairs({ { win[1], win[3] }, { win[2], win[4] } }) do
    beam(pr[1], pr[2], { breakGroup = "doorglass_FR", deformGroup = "doorglass_FR_break" })
  end
  local winL = side(0.85, -0.5, 0.5, 0.85, 1.3)
  for _, pr in ipairs({ { winL[1], winL[3] }, { winL[2], winL[4] } }) do
    beam(pr[1], pr[2], { breakGroup = "doorglass_FL", deformGroup = "doorglass_FL_break" })
  end
  -- sloped windshield: glass centre node, unbreakable beams to the frame
  local c1, c2 = node(v(1.4, -0.7, 0.85)), node(v(1.4, 0.7, 0.85))
  local c3, c4 = node(v(1.0, 0.7, 1.3)), node(v(1.0, -0.7, 1.3))
  local wc = node(v(1.2, 0, 1.075), 5)
  for _, k in ipairs({ c1, c2, c3, c4 }) do beam(wc, k, { deformGroup = "windshield_break" }) end
  for _, t in ipairs({ { c1, c2, wc }, { c2, c3, wc }, { c3, c4, wc }, { c4, c1, wc } }) do tri(t[1], t[2], t[3]) end
  -- front right tyre sidewall
  side(-0.92, 1.2, 1.8, 0.05, 0.6, { pressureGroup = "wheel_FR" })
  -- headlight (mounting breakGroup and, unless opts.noLens, a lens deformGroup), radiator, engine, fuel tank
  if not opts.noLight then
    beam(node(v(2.15, -0.6, 0.6)), node(v(2.15, -0.5, 0.65)), { breakGroup = "headlight_R",
      deformGroup = (not opts.noLens) and "headlightglass_R_break" or nil })
  end
  if opts.mirrorInFront then
    -- a plastic panel right in front of the right door, closer than the standoff: every ray at that
    -- door meets it first
    side(-1.5, -0.7, 0.7, 0.2, 0.9, nil, 3)
  end
  beam(node(v(1.9, -0.3, 0.5)), node(v(1.9, 0.3, 0.5)), { deformGroup = "radiator_damage" })
  local e1, e2 = node(v(1.3, -0.05, 0.45)), node(v(1.3, 0.05, 0.55))
  beam(node(v(-1.5, -0.2, 0.4)), node(v(-1.5, 0.2, 0.4)), { name = "fueltank_break" })
  local src = {
    nodes = nodes, beams = beams, triangles = tris, wheels = { [0] = { pressureGroup = "wheel_FR" } },
    engines = { { name = "mainEngine", blockNodes = { nodes[e1].cid, nodes[e2].cid } } },
    storages = { { name = "mainTank", triggerBeams = { "fueltank_break" } } },
  }
  return H.build(src), function(cid) return pos[cid] end
end

local function byId(targets)
  local out = {}
  for _, t in ipairs(targets) do out[t.id] = t end
  return out
end

--- Fire the target's ray for real (fresh glass) and return the trace.
local function fire(model, posOf, t)
  local w = D.weapon(t.weapon)
  local dir = B.norm(B.sub(t.to, t.from))
  return H.trace(model, posOf, { origin = t.from, dir = dir, length = B.len(B.sub(t.to, t.from)) + T.OVERSHOOT_M },
    { mass = w.mass, diameter = w.diameter }, w.speed, { rand = B.rng(7), glassDamage = {}, smallDents = true })
end

describe("selftest targets", function()
  it("finds a confirmed ray for every part of a complete car", function()
    local model, posOf = toyCar()
    local targets = T.pick(model, posOf, AXES)
    expect(#targets).toBe(#T.TARGETS)
    for i, t in ipairs(targets) do
      expect(t.id).toBe(T.TARGETS[i].id)
      expect(t.found).toBe(true)
      expect(B.len(B.sub(t.to, t.from))).toBeNear(T.STANDOFF_M, 1e-6)
    end
  end)

  it("gives rays that reach the named part when fired", function()
    local model, posOf = toyCar()
    local t = byId(T.pick(model, posOf, AXES))
    expect(fire(model, posOf, t.door).crossings[1].kind).toBe("steel")
    expect(fire(model, posOf, t.sideGlass).crossings[1].kind).toBe("glass")
    expect(fire(model, posOf, t.windshield).crossings[1].kind).toBe("windshield")
    expect(fire(model, posOf, t.tire).crossings[1].kind).toBe("tire")
    for _, id in ipairs({ "light", "radiator", "fuelTank", "engine" }) do
      local seen = false
      for _, c in ipairs(fire(model, posOf, t[id]).crossings) do
        if c.kind == id then seen = true end
      end
      expect(seen).toBe(true)
    end
  end)

  it("starts side shots level with the part, on the side it faces", function()
    local model, posOf = toyCar()
    local t = byId(T.pick(model, posOf, AXES))
    expect(t.door.from.z).toBeNear(t.door.to.z, 1e-6)
    expect(math.abs(t.door.from.y) > 4).toBeTruthy()
    expect(t.tire.from.y < -4).toBeTruthy()               -- the tyre is on the right (y < 0)
    expect(t.windshield.from.x > t.windshield.to.x).toBeTruthy() -- from in front
    expect(t.windshield.from.z > t.windshield.to.z).toBeTruthy() -- and above
  end)

  it("names what the readback needs: pane, break group, wheel, light group", function()
    local model, posOf = toyCar()
    local t = byId(T.pick(model, posOf, AXES))
    expect(t.sideGlass.pane ~= nil).toBeTruthy()
    expect(t.sideGlass.breakGroup == "doorglass_FR" or t.sideGlass.breakGroup == "doorglass_FL").toBeTruthy()
    expect(t.windshield.pane).toBe("windshield_break")
    expect(t.tire.wheelId).toBe(0)
    expect(t.light.group).toBe("headlight_R")
    expect(t.light.deformGroup).toBe("headlightglass_R_break")
    expect(t.engine.device).toBe("mainEngine")
  end)

  it("reports a part the car does not have, with a reason", function()
    local model, posOf = toyCar({ noLight = true })
    local t = byId(T.pick(model, posOf, AXES))
    expect(t.light.found).toBe(false)
    expect(t.light.reason).toContain("no light")
    expect(t.door.found).toBe(true)
  end)

  it("skips a light that has no lens to crack (rounds no longer break lights off)", function()
    local model, posOf = toyCar({ noLens = true })
    local t = byId(T.pick(model, posOf, AXES))
    expect(t.light.found).toBe(false)
    expect(t.light.reason).toContain("lens")
  end)

  it("moves to the other side when something stands in front of a panel", function()
    local model, posOf = toyCar({ mirrorInFront = true })
    local t = byId(T.pick(model, posOf, AXES))
    expect(t.door.found).toBe(true)
    expect(t.door.from.y > 0).toBeTruthy() -- the left door: the right one is covered
    expect(fire(model, posOf, t.door).crossings[1].kind).toBe("steel")
  end)

  it("does not damage the model while confirming rays", function()
    local model, posOf = toyCar()
    T.pick(model, posOf, AXES)
    local t = byId(T.pick(model, posOf, AXES))
    -- a first real pistol round still only marks the window (no damage carried over from dry traces)
    local res = fire(model, posOf, t.sideGlass)
    expect(res.crossings[1].glassDamage).toBeNear(1 / H.SIDE_GLASS_MIN_HITS, 1e-9)
    expect(#res.effects).toBe(0)
  end)

  it("answers for a car without collision triangles", function()
    local model = H.build({ nodes = {}, beams = {}, triangles = {} })
    local targets = T.pick(model, function() return nil end, AXES)
    expect(#targets).toBe(#T.TARGETS)
    expect(targets[1].found).toBe(false)
    expect(targets[1].reason).toContain("no collision triangles")
  end)

  it("limits the dry traces per part", function()
    local model, posOf = toyCar({ mirrorInFront = true })
    for _, t in ipairs(T.pick(model, posOf, AXES)) do
      expect(t.tries <= T.MAX_TRIES).toBeTruthy()
    end
  end)
end)
