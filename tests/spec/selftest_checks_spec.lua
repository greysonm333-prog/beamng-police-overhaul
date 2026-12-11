-- pog_selftest_checks: shot steps and verdicts of the in-game self-test (pure logic).
local C = require("modfile")("lua/ge/extensions/pog/selftest/checks.lua")

local function v(x, y, z) return { x = x, y = y, z = z } end

local function target(id, extra)
  local t = { id = id, weapon = (id == "radiator" or id == "fuelTank" or id == "engine") and "rifle" or "pistol",
    found = true, from = v(0, -5, 1), to = v(0, -1, 1) }
  for k, val in pairs(extra or {}) do t[k] = val end
  return t
end

local function hit(crossings, effects, speedOut)
  return { kind = "vehicle", crossings = crossings, effects = effects or {}, speedOut = speedOut or 0 }
end

local function stepFor(id, extra, settings)
  for _, s in ipairs(C.shotPlan({ target(id, extra) }, settings or { sideGlassJ = 900, windshieldJ = 2000 })) do
    if s.id == id then return s end
  end
end

describe("selftest checks: shot plan", function()
  it("works out how many rounds a pane needs from the round's energy", function()
    -- 9 mm: 124 gr at 360 m/s is about 520 J
    expect(C.shotsToBreak("pistol", 900)).toBe(2)
    expect(C.shotsToBreak("pistol", 2000)).toBe(4)
    expect(C.shotsToBreak("rifle", 900)).toBe(1)
    expect(C.shotsToBreak("nosuchgun", 900)).toBe(1)
  end)

  it("gives glass its calculated rounds plus spare, components three tries, the door one", function()
    local steps = C.shotPlan({ target("door"), target("sideGlass"), target("windshield"), target("radiator") },
      { sideGlassJ = 900, windshieldJ = 2000 })
    local by = {}
    for _, s in ipairs(steps) do by[s.id] = s end
    expect(by.door.maxShots).toBe(1)
    expect(by.sideGlass.maxShots).toBe(2 + C.EXTRA_SHOTS)
    expect(by.windshield.maxShots).toBe(4 + C.EXTRA_SHOTS)
    expect(by.radiator.maxShots).toBe(C.COMPONENT_SHOTS)
  end)

  it("gives the side window at least the rounds weapons.sideGlassHits says it stands", function()
    local steps = C.shotPlan({ target("sideGlass") }, { sideGlassJ = 900, sideGlassHits = 6 })
    expect(steps[1].maxShots).toBe(6 + C.EXTRA_SHOTS)
    -- a small gun against a high energy budget still gets the larger number
    steps = C.shotPlan({ target("sideGlass") }, { sideGlassJ = 6000, sideGlassHits = 6 })
    expect(steps[1].maxShots).toBe(C.shotsToBreak("pistol", 6000) + C.EXTRA_SHOTS)
  end)

  it("adds a rifle round through the cabin on the side window's line, 4 m further", function()
    local steps = C.shotPlan({ target("sideGlass") }, {})
    expect(#steps).toBe(2)
    local through = steps[2]
    expect(through.id).toBe("through")
    expect(through.weapon).toBe("rifle")
    expect(through.from.y).toBe(-5)
    expect(through.to.y).toBeNear(-1 + C.THROUGH_EXTRA_M, 1e-9)
    expect(through.to.z).toBeNear(1, 1e-9)
  end)

  it("keeps parts without a ray in the plan so they are reported as skipped", function()
    local steps = C.shotPlan({ { id = "light", weapon = "pistol", found = false, reason = "this car has no light" } })
    expect(#steps).toBe(1)
    local r = C.evalShots(steps[1], {}, 0)
    expect(r.status).toBe(C.SKIP)
    expect(r.detail).toContain("no light")
  end)

  it("lists the break groups the car should count: brittle glass and the mounts of lights", function()
    local groups = C.groupsToWatch({
      target("sideGlass", { breakGroup = "doorglass_FR" }),
      target("light", { group = "headlight_R" }),
      target("tire", { wheelId = 0 }),
    })
    expect(groups).toEqual({ "doorglass_FR", "headlight_R" })
    -- a headlight with a lens: its mounting group is still counted (it must not break)
    expect(C.groupsToWatch({ target("light", { group = "headlight_R",
      deformGroup = "headlightglass_R_break" }) })).toEqual({ "headlight_R" })
    -- a trunk light only has a deformGroup: nothing to count
    expect(C.groupsToWatch({ target("light", { group = "tailgatelight_L_break",
      deformGroup = "tailgatelight_L_break" }) })).toEqual({})
  end)
end)

describe("selftest checks: shots", function()
  it("passes the door when steel is the first thing hit", function()
    local step = stepFor("door")
    local r = C.evalShots(step, { hit({ { kind = "steel", result = "penetrate" } }) }, 1)
    expect(r.status).toBe(C.PASS)
    expect(r.detail).toContain("steel:penetrate")
    r = C.evalShots(step, { hit({ { kind = "glass", result = "penetrate" } }) }, 1)
    expect(r.status).toBe(C.FAIL)
    expect(r.detail).toContain("expected steel")
  end)

  it("fails when the car never answers", function()
    local r = C.evalShots(stepFor("door"), {}, 1)
    expect(r.status).toBe(C.FAIL)
    expect(r.detail).toContain("never answered")
  end)

  it("skips a blocked line and says what is in the way", function()
    local step = stepFor("tire")
    step.blocked = "static geometry at 1.2 m"
    local r = C.evalShots(step, {}, 0)
    expect(r.status).toBe(C.SKIP)
    expect(r.detail).toContain("static geometry")
  end)

  it("keeps firing at the side window until it shatters, then passes with the round count", function()
    local step = stepFor("sideGlass")
    local crack = hit({ { kind = "glass", result = "penetrate" } }, { { type = "glassCrack", kind = "glass" } })
    local shatter = hit({ { kind = "glass", result = "penetrate" } }, { { type = "glassShatter", kind = "glass" } })
    expect(C.stepDone(step, { crack })).toBe(false)
    expect(C.stepDone(step, { crack, shatter })).toBe(true)
    local r = C.evalShots(step, { crack, shatter }, 2)
    expect(r.status).toBe(C.PASS)
    expect(r.detail).toContain("after 2 round")
    r = C.evalShots(step, { crack, crack, crack, crack }, 4)
    expect(r.status).toBe(C.FAIL)
  end)

  it("does not take a side-glass shatter for the windshield", function()
    local step = stepFor("windshield")
    local wrong = hit({ { kind = "glass", result = "penetrate" } }, { { type = "glassShatter", kind = "glass" } })
    expect(C.stepDone(step, { wrong })).toBe(false)
    expect(C.evalShots(step, { wrong }, 1).status).toBe(C.FAIL)
  end)

  it("passes tyre, light, radiator, tank and engine on their own effect", function()
    local cases = {
      tire = { type = "puncture", wheelId = 0 },
      light = { type = "deformGroup", kind = "light", group = "headlightglass_R_break" },
      radiator = { type = "deformBeam", kind = "radiator" },
      fuelTank = { type = "breakBeam", kind = "fuelTank" },
      engine = { type = "engineDamage", device = "mainEngine" },
    }
    for id, effect in pairs(cases) do
      local step = stepFor(id)
      local r = C.evalShots(step, { hit({ { kind = "steel", result = "penetrate" } }, { effect }) }, 1)
      expect(r.status).toBe(C.PASS)
    end
    -- a light whose mounts were broken has fallen off: that is no pass (Greyson's first run)
    local r = C.evalShots(stepFor("light"), { hit({}, { { type = "breakGroup", kind = "light" } }) }, 1)
    expect(r.status).toBe(C.FAIL)
  end)

  it("wants the through round to leave the far side", function()
    local steps = C.shotPlan({ target("sideGlass") }, {})
    local through = steps[2]
    local two = { { kind = "glass", result = "penetrate" }, { kind = "glass", result = "penetrate" } }
    expect(C.evalShots(through, { hit(two, {}, 640) }, 1).status).toBe(C.PASS)
    expect(C.evalShots(through, { hit(two, {}, 0) }, 1).status).toBe(C.FAIL)
    expect(C.evalShots(through, { hit({ two[1] }, {}, 800) }, 1).status).toBe(C.FAIL)
  end)
end)

describe("selftest checks: readback", function()
  local pass = { status = C.PASS }
  local PSI = C.PSI

  it("passes a tyre whose pressure fell, fails one that held", function()
    local step = stepFor("tire", { wheelId = 0 })
    local before = { wheels = { { wheelId = 0, gaugePa = 30 * PSI } } }
    local r = C.evalReadback(step, pass, before, { wheels = { { wheelId = 0, gaugePa = 25 * PSI } } })
    expect(r.id).toBe("tire.game")
    expect(r.status).toBe(C.PASS)
    expect(r.detail).toContain("30.0 psi before, 25.0 psi after")
    r = C.evalReadback(step, pass, before, { wheels = { { wheelId = 0, gaugePa = 29.9 * PSI } } })
    expect(r.status).toBe(C.FAIL)
  end)

  it("skips a readback when the shot failed, damage is off, or the car said nothing", function()
    local step = stepFor("tire", { wheelId = 0 })
    local st = { wheels = { { wheelId = 0, gaugePa = 30 * PSI } } }
    expect(C.evalReadback(step, { status = C.FAIL }, st, st).status).toBe(C.SKIP)
    expect(C.evalReadback(step, pass, st, st, false).detail).toContain("applyDamage")
    expect(C.evalReadback(step, pass, nil, st).status).toBe(C.SKIP)
    expect(C.evalReadback(step, pass, { wheels = {} }, { wheels = {} }).detail).toContain("cannot be read")
  end)

  it("counts broken glass beams for the side window", function()
    local step = stepFor("sideGlass", { breakGroup = "doorglass_FR", pane = "doorglass_FR_break" })
    local before = { groups = { { name = "doorglass_FR", beams = 6, broken = 0 } } }
    local r = C.evalReadback(step, pass, before, { groups = { { name = "doorglass_FR", beams = 6, broken = 6 } } })
    expect(r.status).toBe(C.PASS)
    expect(r.detail).toContain("6 of 6 beams")
    r = C.evalReadback(step, pass, before, before)
    expect(r.status).toBe(C.FAIL)
    -- a pane without a glass-only break group has nothing to count
    local bare = stepFor("sideGlass", { pane = "quarterglass_R_break" })
    expect(C.evalReadback(bare, pass, before, before).status).toBe(C.SKIP)
  end)

  it("reads the windshield and trunk lights from the triggered deform groups", function()
    local ws = stepFor("windshield", { pane = "windshield_break" })
    expect(C.evalReadback(ws, pass, { triggered = {} }, { triggered = { "windshield_break" } }).status).toBe(C.PASS)
    expect(C.evalReadback(ws, pass, { triggered = {} }, { triggered = {} }).status).toBe(C.FAIL)
    local light = stepFor("light", { group = "tailgatelight_L_break", deformGroup = "tailgatelight_L_break" })
    expect(C.evalReadback(light, pass, { triggered = {} }, { triggered = { "tailgatelight_L_break" } }).status)
      .toBe(C.PASS)
  end)

  it("passes a light whose lens cracked and fails one whose mounting beams broke", function()
    local light = stepFor("light", { group = "headlight_R", deformGroup = "headlightglass_R_break" })
    local before = { triggered = {}, groups = { { name = "headlight_R", beams = 4, broken = 0 } } }
    local held = { triggered = { "headlightglass_R_break" },
      groups = { { name = "headlight_R", beams = 4, broken = 0 } } }
    local r = C.evalReadback(light, pass, before, held)
    expect(r.status).toBe(C.PASS)
    expect(r.detail).toContain("still on the car")
    local fell = { triggered = { "headlightglass_R_break" },
      groups = { { name = "headlight_R", beams = 4, broken = 3 } } }
    r = C.evalReadback(light, pass, before, fell)
    expect(r.status).toBe(C.FAIL)
    expect(r.detail).toContain("3 of 4")
  end)

  it("has no readback for parts the game gives no number for", function()
    expect(C.evalReadback(stepFor("door"), pass, {}, {})).toBeNil()
    expect(C.evalReadback(stepFor("engine"), pass, {}, {})).toBeNil()
  end)

  it("fails on Lua errors raised in the car during the run", function()
    expect(C.evalErrors({ errors = 2 }, { errors = 2 }).status).toBe(C.PASS)
    local r = C.evalErrors({ errors = 2 }, { errors = 3, lastError = "hit: boom" })
    expect(r.status).toBe(C.FAIL)
    expect(r.detail).toContain("boom")
    expect(C.evalErrors(nil, nil).status).toBe(C.SKIP)
  end)

  it("reports whether the mod's impact sound files played in the car", function()
    local played = C.evalImpactSounds({ impactSounds = 1, soundFailures = 0 }, { impactSounds = 4, soundFailures = 0 },
      true)
    expect(played.id).toBe("car.impactSounds")
    expect(played.status).toBe(C.PASS)
    expect(played.detail).toContain("3 played")
    local failed = C.evalImpactSounds({ impactSounds = 0, soundFailures = 0 }, { impactSounds = 1, soundFailures = 2 },
      true)
    expect(failed.status).toBe(C.FAIL)
    expect(failed.detail).toContain("2")
    expect(C.evalImpactSounds({}, {}, true).status).toBe(C.NOTE)
    expect(C.evalImpactSounds({}, { impactSounds = 3 }, false).status).toBe(C.SKIP)
    expect(C.evalImpactSounds(nil, nil, true).status).toBe(C.SKIP)
  end)
end)

describe("selftest checks: health and totals", function()
  it("passes a healthy mod and names what is wrong otherwise", function()
    local ok = C.evalPreflight({ subsystems = { pog_weapons_main = { loaded = true } }, tasks = {},
      capabilities = { castRayStatic = true }, drawFailures = {}, hasPlayer = true })
    for _, r in ipairs(ok) do expect(r.status).toBe(C.PASS) end
    local bad = C.evalPreflight({
      subsystems = { pog_chase_main = { loaded = true, failure = "boom" }, pog_dragy_main = { loaded = false } },
      tasks = { { name = "weapons.draw", errors = 5 }, { name = "chase.tick", errors = 0, overBudget = 3 } },
      capabilities = { castRayStatic = true, ["map.getMap"] = false },
      drawFailures = { drawSphere = "bad argument" }, hasPlayer = false,
    })
    local by = {}
    for _, r in ipairs(bad) do by[r.id] = r end
    expect(by["mod.subsystems"].status).toBe(C.FAIL)
    expect(by["mod.subsystems"].detail).toContain("pog_chase_main: boom")
    expect(by["mod.subsystems"].detail).toContain("pog_dragy_main")
    expect(by["mod.tasks"].detail).toContain("weapons.draw (5)")
    -- a missing engine function is a note: the adapter guards and falls back
    expect(by["engine.calls"].status).toBe(C.NOTE)
    expect(by["engine.calls"].detail).toContain("map.getMap")
    expect(by["engine.draw"].status).toBe(C.FAIL)
    expect(by["engine.draw"].detail).toContain("drawSphere (bad argument)")
    expect(by["player.car"].status).toBe(C.FAIL)
  end)

  it("mentions over-budget tasks without failing on them", function()
    local res = C.evalPreflight({ subsystems = {}, tasks = { { name = "weapons.draw", errors = 0, overBudget = 7 } },
      hasPlayer = true })
    expect(res[2].status).toBe(C.PASS)
    expect(res[2].detail).toContain("weapons.draw (7)")
  end)

  it("judges the timing numbers against their limits", function()
    local good = C.evalPerf({ stepMaxMs = 0.4, vmMaxMs = 2.1, replyMaxS = 0.03, modelMs = 40, timeouts = 0 })
    expect(good.status).toBe(C.PASS)
    expect(good.detail).toContain("reply 30 ms")
    local bad = C.evalPerf({ stepMaxMs = 5, vmMaxMs = 2, replyMaxS = 0.5, modelMs = 40, timeouts = 2,
      vehicleErrors = 1, lastVehicleError = "trace: x" })
    expect(bad.status).toBe(C.FAIL)
    expect(bad.detail).toContain("stepMaxMs 5.00 ms")
    expect(bad.detail).toContain("replyMaxS 500.00 ms")
    expect(bad.detail).toContain("2 car replies timed out")
    expect(bad.detail).toContain("trace: x")
    expect(C.evalPerf(nil).status).toBe(C.SKIP)
  end)

  it("totals results and formats them for the log", function()
    local results = {
      { id = "door", title = "Door", status = C.PASS, detail = "steel:penetrate" },
      { id = "tire", title = "Tyre", status = C.FAIL, detail = "no puncture" },
      { id = "light", title = "Light", status = C.SKIP, detail = "no light" },
    }
    local s = C.summarize(results)
    expect(s.line).toBe("1 passed, 1 failed, 1 skipped")
    expect(s.ok).toBe(false)
    expect(s.failed).toEqual({ "tire" })
    local lines = C.format(results)
    expect(#lines).toBe(3)
    expect(lines[2]).toContain("FAIL")
    expect(lines[2]).toContain("no puncture")
    expect(C.summarize({ results[1] }).ok).toBe(true)
    local noted = C.summarize({ results[1], { id = "engine.calls", status = C.NOTE } })
    expect(noted.ok).toBe(true)
    expect(noted.line).toBe("1 passed, 0 failed, 0 skipped, 1 note")
  end)

  it("keeps an eyes-only list for what a machine cannot judge", function()
    expect(#C.EYES >= 3).toBeTruthy()
  end)
end)

describe("officers in the police cars", function()
  local function eval(over)
    local inp = { running = true, settingOn = true, gameOption = true, cars = 2, officers = 3, shown = 3 }
    for k, value in pairs(over or {}) do inp[k] = value end
    return C.evalOfficers(inp)
  end

  it("passes when every officer has a figure in his seat", function()
    local r = eval()
    expect(r.id).toBe("police.officers")
    expect(r.status).toBe(C.PASS)
    expect(r.detail).toContain("3 officer(s) seated in 2 car(s)")
  end)

  it("fails when an officer has none, notes a game option that hides them", function()
    local r = eval({ shown = 1 })
    expect(r.status).toBe(C.FAIL)
    expect(r.detail).toContain("2 of 3 officers")
    r = eval({ gameOption = false })
    expect(r.status).toBe(C.NOTE)
    expect(r.detail).toContain("enableSeatOccupants")
    expect(eval({ gameOption = false, shown = 0 }).status).toBe(C.FAIL)
  end)

  it("skips with the setting off, no police car out, or no chase", function()
    expect(eval({ settingOn = false }).status).toBe(C.SKIP)
    expect(eval({ cars = 0, officers = 0, shown = 0 }).status).toBe(C.SKIP)
    expect(eval({ running = false }).status).toBe(C.SKIP)
    expect(C.evalOfficers(nil).status).toBe(C.SKIP)
  end)
end)

describe("cop cars by wanted level", function()
  local function slot(tier, model, config, source, st)
    return { tier = tier, model = model, config = config, source = source or "tiered", state = st or "parked" }
  end

  it("passes when every tier got our own config", function()
    local r = C.evalFleet({ slot("patrol", "etk800", "pog_patrol"), slot("pursuit", "etkc", "pog_kc8x") })
    expect(r.id).toBe("police.fleet")
    expect(r.status).toBe(C.PASS)
    expect(r.detail).toContain("pursuit etkc/pog_kc8x")
  end)

  it("fails on a stand-in or a car that did not spawn", function()
    local r = C.evalFleet({ slot("fast", "bastion", "sport_gt_A", "fallback") })
    expect(r.status).toBe(C.FAIL)
    expect(r.detail).toContain("fast bastion/sport_gt_A (fallback)")
    r = C.evalFleet({ slot("pursuit", "bastion", "pog_battlehawk", "tiered", "failed") })
    expect(r.status).toBe(C.FAIL)
    expect(r.detail).toContain("did not spawn")
  end)

  it("skips an empty pool and an untiered fleet", function()
    expect(C.evalFleet(nil).status).toBe(C.SKIP)
    expect(C.evalFleet({ { model = "fullsize", config = "police", state = "parked" } }).status).toBe(C.SKIP)
  end)
end)

describe("self-test: crash damage readout", function()
  it("passes with a damage number, fails without one, skips with no player car", function()
    local r = C.evalCrashDamage({ hasPlayer = true, damage = 0 })
    expect(r.id).toBe("chase.crashDamage")
    expect(r.status).toBe(C.PASS)
    expect(C.evalCrashDamage({ hasPlayer = true }).status).toBe(C.FAIL)
    expect(C.evalCrashDamage({ hasPlayer = false }).status).toBe(C.SKIP)
  end)
end)

describe("self-test: the gun hand starts at the driver's head", function()
  it("passes when the car told the gun where its driver camera is, fails when it answered without one", function()
    local found = { running = true, eye = { f = 0.1, r = -0.4, u = 1.1, source = "cameras.driver", glassR = 0.7 },
      stats = { eyeRequests = 1, eyeReplies = 1 } }
    local r = C.evalGunEye(found)
    expect(r.status).toBe(C.PASS)
    expect(r.detail).toContain("cameras.driver")
    expect(C.evalGunEye({ running = true, stats = { eyeRequests = 2, eyeReplies = 2 } }).status).toBe(C.FAIL)
    expect(C.evalGunEye({ running = true, stats = { eyeRequests = 0, eyeReplies = 0 } }).status).toBe(C.SKIP)
    expect(C.evalGunEye({ running = true, stats = { eyeRequests = 1, eyeReplies = 0 } }).status).toBe(C.NOTE)
    expect(C.evalGunEye(nil).status).toBe(C.SKIP)
  end)
end)

describe("self-test: third-person cursor aim", function()
  it("passes with a cursor and the camera turn timer, notes a missing cursor, fails without the timer", function()
    local turn = { agoS = 3, by = "relative" }
    local cur = { x = 10, y = 20, w = 1920, h = 1080 }
    expect(C.evalCursorAim({ cursorAim = true, cursor = cur, turn = turn }).status).toBe(C.PASS)
    expect(C.evalCursorAim({ cursorAim = true, cursor = nil, turn = turn }).status).toBe(C.NOTE)
    expect(C.evalCursorAim({ cursorAim = true, cursor = cur, turn = nil }).status).toBe(C.FAIL)
    expect(C.evalCursorAim({ cursorAim = false, cursor = cur, turn = turn }).status).toBe(C.SKIP)
    expect(C.evalCursorAim(nil).status).toBe(C.SKIP)
  end)

  it("reports whether the engine could build the helicopter", function()
    local ok = { model = true, rotor = true, tail = true, light = true, move = true, aim = true, sound = true,
      soundVolume = true }
    expect(C.evalHeli(ok).status).toBe(C.PASS)
    expect(C.evalHeli(ok).id).toBe("heli.engine")
    local noVolume = {}
    for key, value in pairs(ok) do noVolume[key] = value end
    noVolume.soundVolume = false
    expect(C.evalHeli(noVolume).status).toBe(C.NOTE)
    local failed = C.evalHeli({ model = "createObject: nil", sound = true, move = true, aim = true })
    expect(failed.status).toBe(C.FAIL)
    expect(failed.detail).toContain("model: createObject: nil")
    expect(failed.detail).toContain("light not created")
    local with3d = {}
    for key, value in pairs(ok) do with3d[key] = value end
    with3d.emitter, with3d.emitterMove = true, true
    expect(C.evalHeli(with3d).status).toBe(C.PASS)
    expect(C.evalHeli(with3d).detail).toContain("3D rotor sound")
    with3d.emitter = "createObject: nil"
    expect(C.evalHeli(with3d).status).toBe(C.NOTE)
    expect(C.evalHeli(with3d).detail).toContain("heli.rotorSound = chunks")
    expect(C.evalHeli(nil).status).toBe(C.SKIP)
    expect(C.evalHeli({ busy = true }).status).toBe(C.SKIP)
  end)
end)
