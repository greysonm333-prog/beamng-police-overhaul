local B = require("modfile")("lua/ge/extensions/pog/chase/brain.lua")

-- Run the brain with a scripted input function f(t) -> inp fields, for `seconds` at 10 Hz.
local function run(brain, seconds, f, t0)
  local t = t0 or brain.t
  local outs = {}
  for _ = 1, math.floor(seconds * 10 + 0.5) do
    t = t + 0.1
    local inp = f(t) or {}
    inp.t, inp.dt = t, 0.1
    inp.est = inp.est
      or { status = inp.seen and "visual" or "stale", pos = { x = 0, y = 0 }, lastPos = { x = 0, y = 0 } }
    outs[#outs + 1] = B.tick(brain, inp)
  end
  return outs, t
end

local function collect(outs, field)
  local all = {}
  for _, o in ipairs(outs) do
    for _, v in ipairs(o[field] or {}) do all[#all + 1] = v end
  end
  return all
end

local function outcomeOf(outs)
  for _, o in ipairs(outs) do if o.outcome then return o.outcome end end
end

local LIMIT = 20

describe("patrol and traffic stop", function()
  it("starts a stop on a radar hit over the tolerance, not under it", function()
    local b = B.new()
    run(b, 1, function()
      return { seen = true, dist = 80, suspectSpeed = 22, radar = { speed = 22 }, limit = LIMIT }
    end)
    expect(b.state).toBe("patrol")
    local outs = run(b, 0.2, function()
      return { seen = true, dist = 80, suspectSpeed = 30, radar = { speed = 30 }, limit = LIMIT }
    end)
    expect(b.state).toBe("stop")
    expect(collect(outs, "offenses")).toEqual({ "speeding" })
    expect(collect(outs, "radio")[1].key).toBe("radarHit")
  end)

  it("stops a car with no plates once a unit is close enough to notice, once per unit per 5 minutes", function()
    local b = B.new()
    run(b, 1, function() return { seen = true, dist = 60, suspectSpeed = 15, limit = LIMIT, noPlates = true } end)
    expect(b.state).toBe("patrol") -- too far to read a plate
    run(b, 1, function() return { seen = true, dist = 25, suspectSpeed = 15, limit = LIMIT } end)
    expect(b.state).toBe("patrol") -- plates on
    local outs = run(b, 0.2, function()
      return { seen = true, dist = 25, suspectSpeed = 15, limit = LIMIT, noPlates = true }
    end)
    expect(b.state).toBe("stop")
    expect(collect(outs, "offenses")).toEqual({ "noPlates" })
    expect(collect(outs, "radio")[1].key).toBe("noPlates")
    -- driver pulls over, ticket, clear, back on patrol: not stopped again for the same plates at once
    run(b, 6, function() return { seen = true, dist = 20, suspectSpeed = 0, limit = LIMIT, noPlates = true } end)
    expect(b.state).toBe("clear")
    run(b, 30, function() return { seen = true, dist = 20, suspectSpeed = 15, limit = LIMIT, noPlates = true } end)
    expect(b.state).toBe("patrol")
    run(b, 270, function() return { seen = true, dist = 20, suspectSpeed = 15, limit = LIMIT, noPlates = true } end)
    expect(b.state).toBe("stop")
  end)

  it("needs eyes on: a radar reading alone does not start a stop", function()
    local b = B.new()
    run(b, 1, function() return { seen = false, radar = { speed = 40 }, limit = LIMIT } end)
    expect(b.state).toBe("patrol")
  end)

  it("writes a ticket when the driver pulls over", function()
    local b = B.new()
    B.force(b, "stop", 0)
    local outs = run(b, 6, function(t)
      return { seen = true, dist = 20, suspectSpeed = t < 2 and 10 or 0, limit = LIMIT }
    end)
    local o = outcomeOf(outs)
    expect(o.kind).toBe("ticket")
    expect(b.state).toBe("clear")
    expect(outs[1].lights).toBe(2)
  end)

  it("becomes a pursuit when the driver flees", function()
    local b = B.new()
    B.force(b, "stop", 0)
    local outs = run(b, 3, function() return { seen = true, dist = 60, suspectSpeed = LIMIT + 12, limit = LIMIT } end)
    expect(b.state).toBe("pursuit")
    expect(collect(outs, "offenses")).toEqual({ "failToYield" })
  end)

  it("becomes a pursuit when the driver just ignores the lights", function()
    local b = B.new()
    B.force(b, "stop", 0)
    run(b, 13, function() return { seen = true, dist = 30, suspectSpeed = LIMIT, limit = LIMIT } end)
    expect(b.state).toBe("pursuit")
  end)
end)

describe("pursuit", function()
  it("follows with a speed-dependent gap, lights and siren, and books evading after a while", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    local outs = run(b, 21, function() return { seen = true, dist = 40, suspectSpeed = 30, limit = LIMIT } end)
    local last = outs[#outs]
    expect(last.driver.mode).toBe("pursue")
    expect(last.driver.gap).toBeNear(B.DEFAULTS.pursuitGap + B.DEFAULTS.pursuitGapPerSpeed * 30, 1e-9)
    expect(last.lights).toBe(2)
    expect(collect(outs, "offenses")).toEqual({ "evading" })
  end)

  it("arrests a suspect who stops with the unit close, accepts surrender further away", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    local o = outcomeOf(run(b, 6, function() return { seen = true, dist = 8, suspectSpeed = 0, limit = LIMIT } end))
    expect(o.kind).toBe("arrest")
    local b2 = B.new()
    B.force(b2, "pursuit", 0)
    o = outcomeOf(run(b2, 6, function() return { seen = true, dist = 40, suspectSpeed = 0, limit = LIMIT } end))
    expect(o.kind).toBe("surrender")
  end)

  it("reports a forced state change on the next tick, so the chase starts its episode (0.0 s arrest log)", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    local outs = run(b, 0.2, function() return { seen = true, dist = 40, suspectSpeed = 20 } end)
    expect(outs[1].changed).toBe(true)
    expect(outs[1].from).toBe("patrol")
    expect(outs[2].changed).toBeNil()
    expect(outs[2].from).toBeNil()
  end)

  it("takes no one into custody with only a crashed unit beside the suspect (Greyson, 2026-12-11)", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    local wreckOnly = function() return { seen = true, dist = 6, ableDist = math.huge, suspectSpeed = 0 } end
    expect(outcomeOf(run(b, 10, wreckOnly))).toBeNil()
    local able = function() return { seen = true, dist = 6, ableDist = 10, suspectSpeed = 0 } end
    expect(outcomeOf(run(b, 4.9, able))).toBeNil() -- the 5 s start when an able unit is close
    expect(outcomeOf(run(b, 0.2, able)).kind).toBe("arrest")
  end)

  it("counts surrender from the nearest able unit, not the wreck next to the suspect", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    local o = outcomeOf(run(b, 6, function()
      return { seen = true, dist = 6, ableDist = 40, suspectSpeed = 0 }
    end))
    expect(o.kind).toBe("surrender")
  end)

  it("takes nobody into custody who is still shooting; the wait starts when the threat is over", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    local stopped = function(threat)
      return function() return { seen = true, dist = 8, suspectSpeed = 0, limit = LIMIT, threat = threat } end
    end
    expect(outcomeOf(run(b, 8, stopped(true)))).toBeNil()
    expect(outcomeOf(run(b, 4, stopped(false)))).toBeNil() -- the 5 s only begin now
    expect(outcomeOf(run(b, 2, stopped(false))).kind).toBe("arrest")
  end)

  it("drives to the believed position after losing sight, and searches when the track is lost", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    run(b, B.DEFAULTS.lostGraceS + 0.1, function() return { seen = false } end)
    expect(b.state).toBe("lost")
    local outs = run(b, 0.2, function()
      return { seen = false, est = { status = "stale", pos = { x = 50, y = 7 }, lastPos = { x = 40, y = 7 } } }
    end)
    expect(outs[#outs].driver.mode).toBe("goto")
    expect(outs[#outs].driver.pos.x).toBe(50)
    run(b, 0.2, function() return { seen = false, est = { status = "lost", pos = { x = 50, y = 7 } } } end)
    expect(b.state).toBe("search")
  end)

  it("keeps the pursuit through a moment out of sight, shorter than lostGraceS", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    local n = #b.history
    for _ = 1, 5 do -- out of sight for 2 s, then seen for a moment, five times over
      run(b, B.DEFAULTS.lostGraceS - 0.5, function() return { seen = false } end)
      expect(b.state).toBe("pursuit")
      run(b, 0.1, function() return { seen = true, dist = 30, suspectSpeed = 20, limit = LIMIT } end)
    end
    expect(#b.history).toBe(n)
  end)

  it("picks the suspect up again when seen", function()
    local b = B.new()
    B.force(b, "lost", 0)
    local outs = run(b, 0.2, function() return { seen = true, dist = 50, suspectSpeed = 20, limit = LIMIT } end)
    expect(b.state).toBe("pursuit")
    expect(collect(outs, "radio")[1].key).toBe("regained")
  end)

  it("ends with an escape after the search time-out", function()
    local b = B.new()
    B.force(b, "search", 0)
    local o = outcomeOf(run(b, B.DEFAULTS.searchTimeoutS + 1, function() return { seen = false } end))
    expect(o.kind).toBe("escape")
  end)

  it("terminates when the supervisor says so", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    local outs = run(b, 0.1, function()
      return { seen = true, dist = 40, suspectSpeed = 40, limit = LIMIT, verdict = { terminate = true, reason = "r" } }
    end)
    expect(outcomeOf(outs).kind).toBe("terminated")
    expect(collect(outs, "radio")[1].priority).toBe(4)
    expect(b.state).toBe("clear")
  end)
end)

describe("after an outcome", function()
  it("cools down before patrolling again, with lights off", function()
    local b = B.new()
    B.force(b, "clear", 0)
    local outs = run(b, 1, function() return { seen = true, radar = { speed = 40 }, limit = LIMIT } end)
    expect(outs[#outs].lights).toBe(0)
    expect(b.state).toBe("clear")
    run(b, B.DEFAULTS.clearCooldownS, function() return { seen = false } end)
    expect(b.state).toBe("patrol")
  end)

  it("pursues a wanted vehicle on sight", function()
    local b = B.new()
    run(b, 0.1, function() return { seen = true, dist = 60, heatLevel = 2 } end)
    expect(b.state).toBe("pursuit")
  end)
end)

describe("disabled", function()
  it("goes disabled when the driver is stuck, then asks for a respawn and searches", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    local outs = run(b, 0.1, function() return { seen = true, dist = 40, suspectSpeed = 30, driverAbort = "stuck" } end)
    expect(b.state).toBe("disabled")
    expect(collect(outs, "radio")[1].key).toBe("disabled")
    outs = run(b, B.DEFAULTS.disabledRecoverS + 0.2, function() return { seen = false } end)
    local asked = false
    for _, o in ipairs(outs) do if o.respawn then asked = true end end
    expect(asked).toBe(true)
    expect(b.state).toBe("lost")
  end)

  it("ignores a stuck report while patrolling", function()
    local b = B.new()
    run(b, 0.1, function() return { seen = false, driverAbort = "stuck" } end)
    expect(b.state).toBe("patrol")
  end)
end)

describe("history", function()
  it("records why each transition happened", function()
    local b = B.new()
    B.force(b, "pursuit", 0)
    run(b, B.DEFAULTS.lostGraceS + 0.1, function() return { seen = false } end)
    expect(b.history[#b.history].why).toBe("lost sight")
    expect(B.force(b, "nonsense")).toBe(false)
  end)
end)

describe("gunfire", function()
  local FAR = { status = "visual", pos = { x = 300, y = 0 }, lastPos = { x = 300, y = 0 } }

  it("sends a patrol unit that only heard shots hot to the spot, lights and siren on", function()
    local b = B.new()
    run(b, 0.5, function() return { seen = false } end)
    local outs = run(b, 0.1, function() return { seen = false, est = FAR, alert = { saw = false, why = "shots" } } end)
    expect(b.state).toBe("lost")
    expect(outs[1].changed).toBe(true)
    expect(outs[1].driver.mode).toBe("goto")
    expect(outs[1].driver.pos.x).toBe(300)
    expect(outs[1].lights).toBe(2)
    expect(#outs[1].radio).toBe(0) -- the gunfire module makes the calls
    expect(b.history[#b.history].why).toBe("shots")
  end)

  it("goes straight to pursuit when it saw the shooter, also out of a traffic stop", function()
    local b = B.new()
    B.force(b, "stop", 0)
    run(b, 0.1, function()
      return { seen = true, dist = 20, suspectSpeed = 0, limit = LIMIT, alert = { saw = true } }
    end)
    expect(b.state).toBe("pursuit")
  end)

  it("restarts a search at the new position, and leaves a pursuit alone", function()
    local b = B.new()
    B.force(b, "search", 0)
    run(b, 0.1, function() return { seen = false, est = FAR, alert = { saw = false } } end)
    expect(b.state).toBe("lost")
    B.force(b, "pursuit", b.t)
    local n = #b.history
    run(b, 0.1, function()
      return { seen = true, dist = 30, suspectSpeed = 20, limit = LIMIT, alert = { saw = true } }
    end)
    expect(b.state).toBe("pursuit")
    expect(#b.history).toBe(n)
  end)
end)
