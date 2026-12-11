local H = require("pog_lib/vehicle_hits")
local D = require("pog_lib/ballistics_data")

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
  -- vanilla-style rear door window (as in the game's roamer): the door's own metal triangles cover the
  -- opening; the glass is only brittle beams between those nodes (breakGroup + "<pane>_break" deformGroup)
  local w = quad(-0.85, 8.0, 9.0, 1.05, 1.5)
  for _, pr in ipairs({ { w[1], w[3] }, { w[2], w[4] }, { w[1], w[2] } }) do
    beam(pr[1], pr[2], { breakGroup = "doorglass_RR", deformGroup = "doorglass_RR_break",
      deformSwitches = { [21] = { mesh = "toy_doorglass_RR", deformGroup = "doorglass_RR_break",
        dmgMat = "toy_glass_dmg" } } })
  end
  -- ETK 800-style front door (in-game run 3): door structure beams also carry the window's deformGroup
  -- but no glass breakGroup; only the brittle glass beams may define the pane
  local skin = quad(-0.85, 14.0, 15.0, 0, 1)
  local fw = quad(-0.85, 14.0, 15.0, 1.05, 1.5)
  for _, pr in ipairs({ { fw[1], fw[3] }, { fw[2], fw[4] } }) do
    beam(pr[1], pr[2], { breakGroup = "doorglass_FL", deformGroup = "doorglass_FL_break" })
  end
  for _, pr in ipairs({ { skin[1], fw[1] }, { skin[2], fw[2] }, { skin[1], skin[3] }, { skin[3], fw[4] } }) do
    beam(pr[1], pr[2], { deformGroup = "doorglass_FL_break" })
  end
  -- a small window whose glass beams have no breakGroup at all: the pane falls back to those beams
  local qw = quad(-0.85, 17.0, 18.0, 1.05, 1.5)
  beam(qw[1], qw[3], { deformGroup = "quarterglass_R_break" })
  beam(qw[2], qw[4], { deformGroup = "quarterglass_R_break" })
  -- tailgate light (roamer facelift, ETK 800 trunk): no beams of its own, the tailgate's beams carry
  -- its deformGroup and the lens flexbody switches material when they deform
  local tg = quad(-0.85, 20.0, 20.3, 0.8, 1.0)
  beam(tg[1], tg[3], { deformGroup = "tailgatelight_L_break" })
  beam(tg[2], tg[4], { deformGroup = "tailgatelight_L_break" })
  -- vanilla-style windshield: one glass-material centre node, beams to the frame (deformGroup only,
  -- unbreakable), triangles fan around the centre; a roof triangle shares two frame nodes
  local c1, c2 = node(v(11, -0.85, 1.05)), node(v(12, -0.85, 1.05))
  local c3, c4 = node(v(12, -0.85, 1.5)), node(v(11, -0.85, 1.5))
  local wi = node(v(11.5, -0.85, 1.275), 5)
  for _, k in ipairs({ c1, c2, c3, c4 }) do
    beam(wi, k, { deformGroup = "windshield_break", deformSwitches = {
      [11] = { mesh = "toy_windshield", deformGroup = "windshield_break", dmgMat = "toy_windshield_dmg" },
      [12] = { mesh = "glass_invisible", deformGroup = "windshield_break", dmgMat = "glass_mirror" } } })
  end
  for _, t in ipairs({ { c1, c2, wi }, { c2, c3, wi }, { c3, c4, wi }, { c4, c1, wi } }) do
    tris[#tris + 1] = { cid = 9000 + #tris, id1 = t[1], id2 = t[2], id3 = t[3] }
  end
  local roof = node(v(11.5, -0.85, 1.9))
  tris[#tris + 1] = { cid = 9000 + #tris, id1 = c3, id2 = c4, id3 = roof }
  -- a window with a collision triangle on each face (2 cm apart), as vanilla side glass has: one round
  -- crosses it twice (in-game self-test 2026-12-11: "glass:penetrate, glass:penetrate" per round)
  quad(-0.86, 23.0, 24.0, 1.05, 1.5, { breakGroup = "doorglass_RL" })
  quad(-0.84, 23.0, 24.0, 1.05, 1.5, { breakGroup = "doorglass_RL" })
  -- the rear window as vanilla names it (etkc/etk800/bastion: breakGroup "backlight"), also two-faced
  quad(-0.86, 26.0, 27.0, 1.05, 1.5, { breakGroup = "backlight" })
  quad(-0.84, 26.0, 27.0, 1.05, 1.5, { breakGroup = "backlight" })
  -- wheel 0's rim face: its nodes are held by wheel beams (wheelID), its triangles are in no pressure group
  local rq = quad(-0.95, 30.0, 30.6, 0, 0.6)
  for _, pr in ipairs({ { rq[1], rq[2] }, { rq[2], rq[3] }, { rq[3], rq[4] }, { rq[4], rq[1] }, { rq[1], rq[3] } }) do
    beam(pr[1], pr[2], { wheelID = 0 })
  end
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
    expect(model.counts.steel).toBe(9) -- door skins, the roof triangle by the windshield, ETK door, tailgate
    -- breakGroup window, vanilla door window, ETK door window, quarter, two-faced door window, backlight
    expect(model.counts.glass).toBe(16)
    expect(model.counts.windshield).toBe(6)
    expect(model.counts.plastic).toBe(2)
    expect(model.counts.tire).toBe(4) -- the sidewall and the rim face (2 triangles each)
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
    expect(res.crossings[1].rim).toBeNil()
  end)

  it("marks a hit on a wheel's rim (no pressure group) as rim, for its own sound", function()
    local res = trace(model, posOf, v(30.3, -2, 0.3), v(0, 1, 0), 1.5)
    expect(res.crossings[1].kind).toBe("tire")
    expect(res.crossings[1].rim).toBe(true)
  end)

  it("only marks a side window with the first round, spiderwebs it with the second", function()
    local dmg = {}
    for i = 1, 1 do
      local r = trace(model, posOf, v(i * 0.1 - 0.3, -2, 1.3), v(0, 1, 0), 1.5, { glassDamage = dmg })
      expect(r.crossings[1].kind).toBe("glass")
      expect(#effectsOf(r, "glassCrack")).toBe(0)
      expect(#effectsOf(r, "glassShatter")).toBe(0)
      expect(#r.holes).toBe(1) -- the bullet hole in the glass
    end
    local r2 = trace(model, posOf, v(0, -2, 1.3), v(0, 1, 0), 1.5, { glassDamage = dmg })
    expect(#effectsOf(r2, "glassCrack")).toBe(1)
    expect(#effectsOf(r2, "glassShatter")).toBe(0)
  end)

  it("breaks a side window with the third round, pistol or rifle, and leaves an open frame", function()
    for _, id in ipairs({ "pistol", "rifle" }) do
      local w = D.weapon(id)
      local dmg = {}
      local broke = nil
      for i = 1, 6 do
        local r = H.trace(model, posOf, { origin = v(i * 0.1 - 0.4, -2, 1.3), dir = v(0, 1, 0), length = 1.5 },
          w, w.speed, { rand = rand0, glassDamage = dmg })
        local sh = effectsOf(r, "glassShatter")
        if #sh > 0 and not broke then
          broke = i
          expect(sh[1].group).toBe("door_FL_glass")
          expect(sh[1].kind).toBe("glass")
          expect(#r.holes).toBe(0)
        end
      end
      expect(broke).toBe(3)
      -- the window is gone: the next round flies through the opening
      local after = trace(model, posOf, v(0.2, -2, 1.3), v(0, 1, 0), 1.5, { glassDamage = dmg })
      expect(#after.crossings).toBe(0)
    end
  end)

  local function roundsToBreak(x, id)
    local w = D.weapon(id or "pistol")
    local dmg = {}
    for i = 1, 20 do
      local r = H.trace(model, posOf, { origin = v(x, -2, 1.3), dir = v(0, 1, 0), length = 1.5 }, w, w.speed,
        { rand = rand0, glassDamage = dmg })
      if #effectsOf(r, "glassShatter") > 0 then return i, r end
    end
    return nil
  end

  it("counts a round through both faces of a window as one hit (Greyson 2026-12-11: broke on the 3rd of 6)", function()
    local n = roundsToBreak(23.5)
    expect(n).toBe(H.SIDE_GLASS_MIN_HITS)
  end)

  it("takes the vanilla rear window (\"backlight\") for glass, not a lamp, and it stands 4 rounds", function()
    expect(H.groupKind("backlight")).toBe("glass")
    expect(H.groupKind("backlight_break")).toBe("glass")
    expect(H.groupKind("taillight_L")).toBe("light")
    local n, r = roundsToBreak(26.5)
    expect(n).toBe(4)
    expect(H.REAR_GLASS_MIN_HITS > H.SIDE_GLASS_MIN_HITS).toBeTruthy()
    expect(effectsOf(r, "glassShatter")[1].kind).toBe("glass")
    expect(roundsToBreak(26.5, "rifle")).toBe(4)
  end)

  it("takes the number of rounds a side window stands from sideGlassMinHits", function()
    local rifle = D.weapon("rifle")
    local function shotsToBreak(minHits)
      local dmg = {}
      for i = 1, 40 do
        local r = H.trace(model, posOf, { origin = v(0, -2, 1.3), dir = v(0, 1, 0), length = 1.5 }, rifle,
          rifle.speed, { rand = rand0, glassDamage = dmg, sideGlassMinHits = minHits, sideGlassShatterJ = 900 })
        if #effectsOf(r, "glassShatter") > 0 then return i end
      end
      return nil
    end
    expect(shotsToBreak(1)).toBe(1) -- the old rule: a rifle round shatters tempered glass at once
    expect(shotsToBreak(3)).toBe(3)
    expect(shotsToBreak(12)).toBe(12)
  end)

  it("finds vanilla door glass from its beams although the triangles are plain door metal", function()
    local dmg = { doorglass_RR_break = 0.9 }
    local r = trace(model, posOf, v(8.6, -2, 1.3), v(0, 1, 0), 1.5, { glassDamage = dmg })
    expect(r.crossings[1].kind).toBe("glass")
    local sh = effectsOf(r, "glassShatter")[1]
    expect(sh.pane).toBe("doorglass_RR_break")
    -- vanilla breaking through the glass-only breakGroup (shards on the frame, glass particles); never a
    -- list of beams (run 3: the pane's beam list once held door structure beams)
    expect(sh.breakGroup).toBe("doorglass_RR")
    expect(sh.beams).toBe(nil)
    expect(sh.meshes).toBe(nil)
    expect(model.glass.doorglass_RR_break.kind).toBe("glass")
    expect(model.glass.doorglass_RR_break.meshes[1]).toBe("toy_doorglass_RR")
  end)

  it("takes the windshield's cracked material as the side glass spiderweb", function()
    expect(model.spiderMat).toBe("toy_windshield_dmg")
    local r = trace(model, posOf, v(8.5, -2, 1.3), v(0, 1, 0), 1.5, { glassDamage = { doorglass_RR_break = 0.4 } })
    local cr = effectsOf(r, "glassCrack")[1]
    expect(cr.spiderMat).toBe("toy_windshield_dmg")
    expect(cr.mscs[1]).toBe(21)
  end)

  it("never puts the side glass spiderweb on a windshield (it cracks its own way)", function()
    local r = trace(model, posOf, v(11.3, -2, 1.2), v(0, 1, 0), 1.5, { glassDamage = {} })
    local cr = effectsOf(r, "glassCrack")[1]
    expect(cr.kind).toBe("windshield")
    expect(cr.spiderMat).toBe(nil)
  end)

  it("shatters an ETK-style window only through its glass breakGroup", function()
    local dmg = { doorglass_FL_break = 0.9 }
    local r = trace(model, posOf, v(14.5, -2, 1.3), v(0, 1, 0), 1.5, { glassDamage = dmg })
    local sh = effectsOf(r, "glassShatter")[1]
    expect(sh.breakGroup).toBe("doorglass_FL")
    expect(#effectsOf(r, "breakGroup")).toBe(0)
    expect(#effectsOf(r, "breakBeam")).toBe(0)
  end)

  it("shatters a window without a glass breakGroup by material only", function()
    local r = trace(model, posOf, v(17.5, -2, 1.3), v(0, 1, 0), 1.5, { glassDamage = { quarterglass_R_break = 0.9 } })
    local sh = effectsOf(r, "glassShatter")[1]
    expect(sh.pane).toBe("quarterglass_R_break")
    expect(sh.breakGroup).toBe(nil)
  end)

  it("spiderwebs vanilla side glass once it is about half way to breaking", function()
    local r = trace(model, posOf, v(8.5, -2, 1.3), v(0, 1, 0), 1.5, { glassDamage = { doorglass_RR_break = 0.4 } })
    local cr = effectsOf(r, "glassCrack")[1]
    expect(cr.pane).toBe("doorglass_RR_break")
    expect(#effectsOf(r, "glassShatter")).toBe(0)
  end)

  it("keeps a door whose structure beams share the window's deform group as steel", function()
    local door = trace(model, posOf, v(14.5, -2, 0.5), v(0, 1, 0), 1.5)
    expect(door.crossings[1].kind).toBe("steel")
    local win = trace(model, posOf, v(14.5, -2, 1.3), v(0, 1, 0), 1.5)
    expect(win.crossings[1].kind).toBe("glass")
    expect(model.glass.doorglass_FL_break.brittle).toBe(true)
  end)

  it("falls back to a small window's own beams when they carry no breakGroup", function()
    local r = trace(model, posOf, v(17.5, -2, 1.3), v(0, 1, 0), 1.5)
    expect(r.crossings[1].kind).toBe("glass")
    expect(model.glass.quarterglass_R_break.brittle).toBe(false)
  end)

  it("does not trust a fallback pane with more nodes than PANE_MAX_NODES", function()
    local keep = H.PANE_MAX_NODES
    H.PANE_MAX_NODES = 3
    local car, pos = toyCar()
    local m = H.build(car)
    H.PANE_MAX_NODES = keep
    local r = trace(m, pos, v(17.5, -2, 1.3), v(0, 1, 0), 1.5)
    expect(r.crossings[1].kind).toBe("steel")
    expect(m.glass.quarterglass_R_break.used).toBe(false)
  end)

  it("breaks a tailgate light that only has a deform group on the tailgate beams", function()
    local r = trace(model, posOf, v(20.15, -2, 0.9), v(0, 1, 0), 1.5)
    expect(r.crossings[1].kind).toBe("light")
    local e = effectsOf(r, "deformGroup")[1]
    expect(e.group).toBe("tailgatelight_L_break")
    expect(e.kind).toBe("light")
  end)

  it("cracks a vanilla windshield fully only after about four pistol rounds and keeps it in place", function()
    local dmg = {}
    local shattered = 0
    for i = 1, 4 do
      local r = trace(model, posOf, v(11.3 + i * 0.05, -2, 1.2), v(0, 1, 0), 1.5, { glassDamage = dmg })
      expect(r.crossings[1].kind).toBe("windshield")
      expect(#r.holes).toBe(1) -- laminated glass keeps every hole
      local sh = effectsOf(r, "glassShatter")
      if #sh > 0 then
        shattered = i
        expect(sh[1].pane).toBe("windshield_break")
        expect(sh[1].beams).toBe(nil) -- no beams broken: the pane stays, only its look changes
      end
    end
    expect(shattered).toBe(4)
  end)

  it("lets rounds through a rolled-down window", function()
    local r = trace(model, posOf, v(8.5, -2, 1.3), v(0, 1, 0), 1.5,
      { glassDamage = {}, openPanes = { doorglass_RR_break = true } })
    expect(#r.crossings).toBe(0)
  end)

  it("keeps the roof triangle next to the windshield as steel", function()
    local r = trace(model, posOf, v(11.5, -2, 1.7), v(0, 1, 0), 1.5)
    expect(r.crossings[1].kind).toBe("steel")
  end)

  it("treats headlight lens deform groups as lights, not windows", function()
    expect(H.groupKind("headlightglass_L_break")).toBe("light")
    expect(H.groupKind("doorglass_FR_break")).toBe("glass")
    expect(H.groupKind("windshield_break")).toBe("windshield")
  end)

  it("small dents kick the hit nodes by an energy-based speed instead of the tiny bullet momentum", function()
    local r = trace(model, posOf, v(0, -2, 0.5), v(0, 1, 0), 1.5, { smallDents = true })
    local dent = effectsOf(r, "dent")[1]
    expect(dent.kick.y > 5).toBeTruthy()
    expect(dent.impulse).toBe(nil)
    expect(H.smallDentKick(500)).toBeNear(H.SMALL_DENT_KICK, 1e-9)
    expect(H.smallDentKick(1e9)).toBe(H.SMALL_DENT_MAX_KICK)
    expect(H.smallDentKick(0)).toBe(0)
  end)

  it("skips broken triangles", function()
    local res = trace(model, posOf, v(0, -2, 1.3), v(0, 1, 0), 1.5, { isTriBroken = function() return true end })
    expect(#res.crossings).toBe(0)
    expect(res.exit.speed).toBe(round9.speed)
  end)

  it("breaks the fuel tank trigger beam, hits the radiator and leaves a light's mounts alone", function()
    local fuel = trace(model, posOf, v(-1.5, -2, 0.4), v(0, 1, 0), 3)
    local fb = effectsOf(fuel, "breakBeam")
    expect(#fb).toBe(1)
    expect(fb[1].storage).toBe("mainTank")
    local light = trace(model, posOf, v(6, -2, 0.7), v(0, 1, 0), 3)
    expect(light.crossings[1].kind).toBe("light")
    expect(#effectsOf(light, "breakGroup")).toBe(0)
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

-- Bruckell Bastion (Battlehawk) rear right door, node positions from the game's bastion_doors_R.jbeam (0.40.6):
-- the brittle glass beams join d21/d23/d25/d26/d27 only, while every window triangle also uses d22 or d24
-- (in-game run 4: the rear windows never broke).
local function bastionRearDoor()
  local P = {
    d15r = v(-0.91, 0.24, 0.276), d16r = v(-0.93, 0.67, 0.275), d17r = v(-0.92, 1.11, 0.276),
    d18r = v(-0.915, 0.245, 0.64), d19r = v(-0.95, 0.74, 0.67), d20r = v(-0.965, 1.25, 0.69),
    d21r = v(-0.83, 0.265, 1.01), d22r = v(-0.83, 0.75, 1.045), d23r = v(-0.91, 1.29, 1.02),
    d25r = v(-0.755, 1.24, 1.165), d24r = v(-0.71, 0.285, 1.255), d26r = v(-0.627, 0.31, 1.40),
    d27r = v(-0.635, 0.995, 1.37),
  }
  local nodes, pos, n = {}, {}, 0
  for _, name in ipairs({ "d15r", "d16r", "d17r", "d18r", "d19r", "d20r", "d21r", "d22r", "d23r", "d24r", "d25r",
      "d26r", "d27r" }) do
    n = n + 1
    nodes[name] = { cid = n, name = name, nodeMaterial = 2, pos = P[name] }
    pos[n] = P[name]
  end
  local glassBeam = { deformGroup = "doorglass_RR_break", breakGroup = "doorglass_RR",
    deformSwitches = { [7] = { mesh = "bastion_doorglass_RR", deformGroup = "doorglass_RR_break",
      dmgMat = "bastion_glass_dmg" } } }
  local beams = {}
  for i, pair in ipairs({ { "d25r", "d26r" }, { "d21r", "d27r" }, { "d23r", "d27r" }, { "d21r", "d26r" } }) do
    local b = { cid = 100 + i, id1 = pair[1], id2 = pair[2] }
    for k, val in pairs(glassBeam) do b[k] = val end
    beams[#beams + 1] = b
  end
  local tris = {}
  for i, t in ipairs({ { "d15r", "d18r", "d19r" }, { "d16r", "d15r", "d19r" }, { "d17r", "d16r", "d19r" },
      { "d20r", "d17r", "d19r" }, { "d18r", "d21r", "d19r" }, { "d22r", "d19r", "d21r" }, { "d19r", "d22r", "d23r" },
      { "d20r", "d19r", "d23r" }, { "d25r", "d23r", "d22r" }, { "d21r", "d24r", "d22r" }, { "d25r", "d22r", "d27r" },
      { "d26r", "d27r", "d22r" }, { "d24r", "d26r", "d22r" } }) do
    tris[#tris + 1] = { cid = 200 + i, id1 = t[1], id2 = t[2], id3 = t[3] }
  end
  return H.build({ nodes = nodes, beams = beams, triangles = tris }), function(cid) return pos[cid] end
end

describe("vehicle hits: glass beams that skip frame nodes (Bastion rear door)", function()
  it("counts every window triangle as the pane's glass and the door below as steel", function()
    local model = bastionRearDoor()
    local glass, steel = 0, 0
    for _, t in ipairs(model.tris) do
      if t.kind == "glass" then
        glass = glass + 1
        expect(t.pane).toBe("doorglass_RR_break")
      elseif t.kind == "steel" then
        steel = steel + 1
      end
    end
    expect(glass).toBe(5)
    expect(steel).toBe(8)
  end)

  it("cracks and then breaks the rear quarter part of the window the vanilla way", function()
    local model, posOf = bastionRearDoor()
    local dmg = { doorglass_RR_break = 0.4 }
    local first = trace(model, posOf, v(-2, 1.15, 1.17), v(1, 0, 0), 2, { glassDamage = dmg })
    expect(first.crossings[1].kind).toBe("glass")
    expect(#effectsOf(first, "glassCrack")).toBe(1)
    dmg.doorglass_RR_break = 0.9
    local second = trace(model, posOf, v(-2, 1.12, 1.18), v(1, 0, 0), 2, { glassDamage = dmg })
    local sh = effectsOf(second, "glassShatter")[1]
    expect(sh and sh.breakGroup).toBe("doorglass_RR")
  end)

  it("still treats the lower door skin as steel", function()
    local model, posOf = bastionRearDoor()
    local r = trace(model, posOf, v(-2, 0.7, 0.5), v(1, 0, 0), 2)
    expect(r.crossings[1].kind).toBe("steel")
  end)
end)

-- Parts that must stay on the car (Greyson's first run, 2026-12-09: one bullet dropped mirrors, headlights
-- and taillights). Layout as in the game's roamer_headlights.jbeam / roamer_mirrors.jbeam / roamer_glass.jbeam
-- (0.40.6): a headlight's mounting beams carry breakGroup "headlight_L", its lens beams deformGroup
-- "headlightglass_L_break"; mirror beams breakGroup "mirror_L"; brittle door glass beams run from the door's
-- belt-line nodes to the window frame nodes.
local function partsCar()
  local nodes, beams, tris, pos = {}, {}, {}, {}
  local function node(p)
    local key = #nodes + 1
    nodes[key] = { cid = key + 200, nodeMaterial = 2 }
    pos[key + 200] = p
    return key
  end
  local function beam(k1, k2, extra)
    local b = { cid = 6000 + #beams, id1 = k1, id2 = k2 }
    for k, val in pairs(extra or {}) do b[k] = val end
    beams[#beams + 1] = b
  end
  local function tri(a, b, c, extra)
    local t = { cid = 9500 + #tris, id1 = a, id2 = b, id3 = c }
    for k, val in pairs(extra or {}) do t[k] = val end
    tris[#tris + 1] = t
  end
  local cid = function(key) return nodes[key].cid end
  -- headlight: two lamp nodes on a body node, a fender triangle over all three
  local h1, h2, body = node(v(6, -0.6, 0.7)), node(v(6, -0.5, 0.7)), node(v(6, -0.55, 0.5))
  beam(h1, h2, { deformGroup = "headlightglass_L_break" })
  beam(h1, body, { breakGroup = "headlight_L", deformGroup = "headlightglass_L_break" })
  beam(h2, body, { breakGroup = "headlight_L" })
  tri(h1, h2, body)
  -- taillight support: mounting beams only, no lens group
  local s1, s2 = node(v(-6, -0.6, 0.7)), node(v(-6, -0.5, 0.7))
  beam(s1, s2, { breakGroup = "taillight_R_supportBeams" })
  -- mirror: a small plate on the door, its beams and triangles in breakGroup "mirror_L"
  local m1, m2 = node(v(9, -1.0, 1.0)), node(v(9.2, -1.0, 1.0))
  local m3, m4 = node(v(9.2, -1.0, 1.2)), node(v(9, -1.0, 1.2))
  beam(m1, m3, { breakGroup = "mirror_L" })
  beam(m2, m4, { breakGroup = "mirror_L" })
  tri(m1, m2, m3, { breakGroup = "mirror_L" })
  tri(m1, m3, m4, { breakGroup = "mirror_L" })
  -- door: skin a-b-c-d (c, d on the belt line), window frame g1, g2 above, brittle glass beams between them
  local a, b = node(v(12, -0.9, 0)), node(v(13, -0.9, 0))
  local c, d = node(v(13, -0.9, 1)), node(v(12, -0.9, 1))
  local g1, g2 = node(v(12, -0.9, 1.5)), node(v(13, -0.9, 1.5))
  tri(a, b, c)
  tri(a, c, d)
  tri(d, c, g2)
  tri(d, g2, g1)
  for _, pr in ipairs({ { d, g1 }, { c, g2 }, { d, g2 }, { g1, g2 } }) do
    beam(pr[1], pr[2], { breakGroup = "doorglass_FL", deformGroup = "doorglass_FL_break" })
  end
  local model = H.build({ nodes = nodes, beams = beams, triangles = tris })
  return model, function(id) return pos[id] end, { beltLine = { [cid(c)] = true, [cid(d)] = true } }
end

describe("vehicle hits: parts stay on the car", function()
  local model, posOf, ids = partsCar()

  local function mechanical(res)
    local n = 0
    for _, e in ipairs(res.effects) do
      if e.type ~= "dent" then n = n + 1 end
    end
    return n
  end

  it("cracks a headlight's lens and leaves its mounting beams alone", function()
    local r = trace(model, posOf, v(6, -2, 0.65), v(0, 1, 0), 3)
    expect(r.crossings[1].kind).toBe("light")
    expect(#effectsOf(r, "breakGroup")).toBe(0)
    local lens = effectsOf(r, "deformGroup")
    expect(#lens).toBe(1)
    expect(lens[1].group).toBe("headlightglass_L_break")
    expect(lens[1].kind).toBe("light")
  end)

  it("tells the self-test which lens belongs to a light's mounting group", function()
    local comp
    for _, c in ipairs(model.components) do
      if c.group == "headlight_L" then comp = c end
    end
    expect(comp.deformGroup).toBe("headlightglass_L_break")
    expect(model.lens.headlight_L).toBe("headlightglass_L_break")
    expect(model.lens.taillight_R_supportBeams).toBe(nil)
  end)

  it("does nothing mechanical to a light part that has no lens group", function()
    local r = trace(model, posOf, v(-6, -2, 0.7), v(0, 1, 0), 3)
    expect(r.crossings[1].kind).toBe("light")
    expect(mechanical(r)).toBe(0)
  end)

  it("puts a hole in a mirror without breaking it off", function()
    local r = trace(model, posOf, v(9.1, -2, 1.08), v(0, 1, 0), 3)
    expect(r.crossings[1].kind).toBe("mirror")
    expect(mechanical(r)).toBe(0)
    expect(r.holes[1].kind).toBe("mirror")
  end)

  it("never asks for a break group of a light or a mirror, whatever is hit", function()
    for _, x in ipairs({ 6, -6, 9.05, 9.1, 9.15, 12.5 }) do
      for _, z in ipairs({ 0.5, 0.65, 0.7, 1.05, 1.1, 1.15 }) do
        local r = trace(model, posOf, v(x, -2, z), v(0, 1, 0), 3)
        for _, e in ipairs(effectsOf(r, "breakGroup")) do
          expect(e.kind == "light" or e.kind == "mirror").toBe(false)
        end
      end
    end
  end)

  it("keeps the dent push off nodes that hold brittle window glass", function()
    local r = trace(model, posOf, v(12.6, -2, 0.5), v(0, 1, 0), 1.5, { smallDents = true })
    expect(r.crossings[1].kind).toBe("steel")
    local dent = effectsOf(r, "dent")[1]
    local pushed = 0
    for i, cid in ipairs(dent.nodes) do
      if ids.beltLine[cid] then
        expect(dent.weights[i]).toBe(0)
      elseif dent.weights[i] > 0 then
        pushed = pushed + 1
      end
    end
    expect(pushed > 0).toBeTruthy()
  end)

  it("makes no dent where every node holds a light", function()
    local r = trace(model, posOf, v(4, -0.55, 0.63), v(1, 0, 0), 3, { smallDents = true })
    local steel = false
    for _, c in ipairs(r.crossings) do steel = steel or c.kind == "steel" end
    expect(steel).toBe(true)
    expect(#effectsOf(r, "dent")).toBe(0)
  end)
end)

-- A police car's roof: a lightbar and a trunk antenna bolted on with breakable mounts (bastion_police.jbeam:
-- lightbar_* nodes on roof nodes rf1l/rf2l/rf1 through beams with breakGroup "lightbar_break", beamStrength
-- 12000 N; antenna nodes on trunk nodes through breakGroup "antenna_trunk", 3200 N). The pieces' own shell
-- nodes are tied to the mount nodes by plain beams, so they are not on any breakGroup beam themselves.
local function policeRoof()
  local nodes, beams, tris, pos = {}, {}, {}, {}
  local function node(p)
    local key = #nodes + 1
    nodes[key] = { cid = key + 300, nodeMaterial = 3 }
    pos[key + 300] = p
    return key
  end
  local function beam(k1, k2, extra)
    local b = { cid = 7000 + #beams, id1 = k1, id2 = k2, beamStrength = 12000 }
    for k, val in pairs(extra or {}) do b[k] = val end
    beams[#beams + 1] = b
  end
  local function tri(a, b, c)
    tris[#tris + 1] = { cid = 9800 + #tris, id1 = a, id2 = b, id3 = c }
  end
  -- roof panel (body), x 0..2, y -0.6..0.6, z 1.4
  local r1, r2, r3, r4 = node(v(0, -0.6, 1.4)), node(v(2, -0.6, 1.4)), node(v(2, 0.6, 1.4)), node(v(0, 0.6, 1.4))
  local r5 = node(v(1, 0, 1.4))
  for _, pr in ipairs({ { r1, r2 }, { r2, r3 }, { r3, r4 }, { r4, r1 }, { r1, r5 }, { r3, r5 } }) do
    beam(pr[1], pr[2], { beamStrength = math.huge })
  end
  tri(r1, r2, r5)
  tri(r2, r3, r5)
  -- lightbar: mount nodes on the roof, a shell above them held by plain beams
  local mounts = { node(v(0.9, -0.5, 1.45)), node(v(1.1, -0.5, 1.45)), node(v(1.1, 0.5, 1.45)),
    node(v(0.9, 0.5, 1.45)) }
  for _, m in ipairs(mounts) do
    for _, r in ipairs({ r1, r2, r3, r4 }) do
      beam(m, r, { breakGroup = "lightbar_break", deformGroup = { "lightbar_R", "lightbar_L", "lightbar_M",
        "lightbar_break" } })
    end
  end
  local t1, t2, t3 = node(v(0.9, -0.5, 1.6)), node(v(1.1, -0.5, 1.6)), node(v(1.0, 0.5, 1.6))
  for _, t in ipairs({ t1, t2, t3 }) do
    for _, m in ipairs(mounts) do beam(t, m) end
  end
  tri(t1, t2, t3)
  -- trunk antenna: two foot nodes on the trunk (breakGroup "antenna_trunk"), a mast node on the feet
  local k1, k2 = node(v(-1, -0.3, 1.0)), node(v(-1, 0.3, 1.0))
  beam(k1, k2, { beamStrength = math.huge })
  -- the rest of the body: trunk, pillars and sills tie roof and trunk into one piece, the car's largest
  local prev = r1
  for i = 1, 8 do
    local b = node(v(-0.2 * i, -0.8, 0.5))
    beam(prev, b, { beamStrength = math.huge })
    prev = b
  end
  beam(prev, k1, { beamStrength = math.huge })
  local f1, f2 = node(v(-1.05, -0.05, 1.02)), node(v(-0.95, 0.05, 1.02))
  for _, f in ipairs({ f1, f2 }) do
    beam(f, k1, { breakGroup = "antenna_trunk", beamStrength = 3200 })
    beam(f, k2, { breakGroup = "antenna_trunk", beamStrength = 3200 })
  end
  local mast = node(v(-1.0, 0.0, 1.5))
  beam(mast, f1)
  beam(mast, f2)
  tri(f1, f2, mast)
  local model = H.build({ nodes = nodes, beams = beams, triangles = tris })
  local cid = function(key) return nodes[key].cid end
  return model, function(id) return pos[id] end, { shell = { cid(t1), cid(t2), cid(t3), cid(mast) },
    roof = { cid(r5) } }
end

describe("vehicle hits: police lightbars and small bolt-on parts stay on", function()
  local model, posOf, ids = policeRoof()

  it("never pushes any node of a lightbar, its shell included, so it cannot be knocked off the roof", function()
    -- Greyson 2026-12-10: police lightbars "physically drop and tumble off the roof" when shot
    for _, c in ipairs(ids.shell) do expect(model.fragile[c]).toBe(true) end
    local r = trace(model, posOf, v(1.0, -0.2, 2.5), v(0, 0, -1), 0.95, { smallDents = true })
    local shell = false
    for _, c in ipairs(r.crossings) do shell = shell or c.kind == "plastic" end
    expect(shell).toBe(true)
    expect(#effectsOf(r, "dent")).toBe(0)
    expect(#effectsOf(r, "breakGroup")).toBe(0)
  end)

  it("never pushes a small part such as a trunk antenna that hangs on its own breakable mount", function()
    local r = trace(model, posOf, v(-1.0, -2, 1.2), v(0, 1, 0), 3, { smallDents = true })
    expect(r.crossings[1].kind).toBe("plastic")
    expect(#effectsOf(r, "dent")).toBe(0)
  end)

  it("still dents the roof panel itself", function()
    for _, c in ipairs(ids.roof) do expect(model.fragile[c]).toBeFalsy() end
    local r = trace(model, posOf, v(1.6, -0.1, 2.5), v(0, 0, -1), 1.5, { smallDents = true })
    expect(r.crossings[1].kind).toBe("plastic")
    expect(#effectsOf(r, "dent")).toBe(1)
  end)
end)
