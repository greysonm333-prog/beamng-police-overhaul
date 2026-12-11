local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, drivers, ctx, cop, player

local function lua(id) return engine.lua[id] or {} end
local function last(id) local l = lua(id); return l[#l] or "" end
local function count(id, pattern)
  local n = 0
  for _, c in ipairs(lua(id)) do if c:find(pattern, 1, true) then n = n + 1 end end
  return n
end

before_each(function()
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  drivers = load("lua/ge/extensions/pog/police/drivers.lua")
  _G.pog_police_drivers = drivers
  drivers.onExtensionLoaded()
  ctx = Fake.context(core)
  cop = engine.addVehicle({ pos = { x = 0, y = -30, z = 0 } })
  player = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 } })
  engine.playerId = player
  drivers.pogStart(ctx)
end)

describe("attach and command", function()
  it("loads pog_driver in the car and configures it with its size and settings", function()
    expect(drivers.attach(cop)).toBe(true)
    expect(lua(cop)[1]).toBe('extensions.load("pog_driver")')
    expect(lua(cop)[2]).toContain("pog_driver.configure(")
    expect(lua(cop)[2]).toContain("lateralGap=0.5")
    expect(lua(cop)[2]).toContain("width=2")
  end)

  it("uses the size the pool measured at spawn for pool cars", function()
    _G.pog_police_pool = { dimsOf = function(id)
      return id == cop and { length = 5.25, width = 2.25, height = 1.5, front = 3.5, rear = 1.7 } or nil
    end }
    engine.vehicle(cop).pos = { x = 300, y = 300, z = 0 } -- parked far from where it spawned
    expect(drivers.attach(cop)).toBe(true)
    expect(lua(cop)[2]).toContain("front=3.5")
    expect(lua(cop)[2]).toContain("width=2.25")
    _G.pog_police_pool = nil
  end)

  it("validates commands", function()
    expect(drivers.command(cop, { mode = "fly" })).toBe(false)
    expect(select(2, drivers.command(cop, { mode = "follow" }))).toContain("targetId")
    expect(drivers.command(cop, { mode = "holdBeside", targetId = player, side = "up" })).toBe(false)
    expect(drivers.command(cop, { mode = "follow", targetId = player, gap = 0 / 0 })).toBe(false)
    expect(drivers.command(cop, { mode = "aiTraffic" })).toBe(true)
    expect(last(cop)).toContain('mode="aiTraffic"')
  end)

  it("attaches on demand, forwards the command and sends the target pose at once", function()
    local changes = {}
    core.events.on("drivers.modeChanged", function(p) changes[#changes + 1] = p.mode end)
    expect(drivers.command(cop, { mode = "follow", targetId = player, gap = 12 })).toBe(true)
    expect(count(cop, 'mode="follow"')).toBe(1)
    expect(last(cop)).toContain("pog_driver.setTarget(")
    expect(changes).toEqual({ "follow" })
  end)
end)

describe("vanilla AI modes and the light bar", function()
  it("sends aiGoto with its road node and refuses one without", function()
    expect(drivers.command(cop, { mode = "aiGoto" })).toBe(false)
    expect(drivers.command(cop, { mode = "aiGoto", node = "" })).toBe(false)
    expect(drivers.command(cop, { mode = "aiGoto", node = "wcusa_1234", speedCap = 20 })).toBe(true)
    expect(last(cop)).toContain('node="wcusa_1234"')
    expect(last(cop)).toContain("speedCap=20")
  end)

  it("sends aiFollow with the target id and needs an existing target", function()
    expect(drivers.command(cop, { mode = "aiFollow" })).toBe(false)
    expect(drivers.command(cop, { mode = "aiFollow", targetId = 99999 })).toBe(false)
    expect(drivers.command(cop, { mode = "aiFollow", targetId = player })).toBe(true)
    expect(last(cop)).toContain('mode="aiFollow"')
    expect(last(cop)).toContain("targetId=" .. player)
    expect(count(cop, "setTarget(")).toBe(0) -- vanilla AI reads the target itself
  end)

  it("switches the light bar of attached cars only, with valid levels", function()
    expect(drivers.setLights(cop, 2)).toBe(false) -- not attached yet
    drivers.attach(cop)
    expect(drivers.setLights(cop, 3)).toBe(false)
    expect(drivers.setLights(cop, 2)).toBe(true)
    expect(last(cop)).toContain("pog_driver.setLights(2)")
  end)
end)

describe("engine errors from the car", function()
  it("logs each new error a car reports, once", function()
    drivers.attach(cop)
    drivers.onTelemetry(cop, { lastError = "lightbar" })
    drivers.onTelemetry(cop, { lastError = "lightbar" })
    local warned = 0
    for _, e in ipairs(core.log.recent()) do
      if e.message:find("engine error: lightbar", 1, true) then warned = warned + 1 end
    end
    expect(warned).toBe(1)
  end)
end)

describe("pose feed", function()
  it("feeds the target about poseHz times a second, with rear and front from the live box", function()
    drivers.command(cop, { mode = "follow", targetId = player })
    local before = count(cop, "setTarget")
    for _ = 1, 60 do core.scheduler.update(1 / 60) end
    local fed = count(cop, "setTarget") - before
    expect(fed >= 28 and fed <= 31).toBe(true)
    local chunk = last(cop)
    expect(chunk).toContain("rearY=-2.5")
    expect(chunk).toContain("frontY=2.5")
  end)

  it("skips implausible target readings (M0 bug 5)", function()
    drivers.command(cop, { mode = "follow", targetId = player })
    engine.garbageVelocityOnce = true
    core.adapter.teleport(player, { x = 0, y = 5, z = 0 }, { x = 0, y = 1, z = 0 })
    local before = count(cop, "setTarget")
    core.scheduler.update(0.04)
    expect(count(cop, "setTarget")).toBe(before)
    expect(drivers.pogStatus().units[cop].skippedPoses).toBe(1)
  end)

  it("estimates the target yaw rate", function()
    drivers.command(cop, { mode = "follow", targetId = player })
    local unit = drivers._state().units[cop]
    for i = 1, 30 do
      local h = math.pi / 2 + 0.2 * i / 30
      engine.vehicle(player).dir = { x = math.cos(h), y = math.sin(h), z = 0 }
      core.scheduler.update(1 / 30)
    end
    expect(unit.yawRate).toBeNear(0.2, 0.03)
  end)

  it("sends nothing for modes without a target", function()
    drivers.command(cop, { mode = "stop" })
    local before = count(cop, "setTarget")
    for _ = 1, 30 do core.scheduler.update(1 / 60) end
    expect(count(cop, "setTarget")).toBe(before)
  end)
end)

describe("safety and telemetry", function()
  it("stops a car whose target disappears", function()
    local aborts = {}
    core.events.on("drivers.aborted", function(p) aborts[#aborts + 1] = p.reason end)
    drivers.command(cop, { mode = "follow", targetId = player })
    engine.vehicles[player] = nil
    core.scheduler.update(0.6)
    expect(last(cop)).toContain('mode="stop"')
    expect(aborts).toEqual({ "targetGone" })
    expect(drivers.pogStatus().units[cop].aborted).toBe(true)
  end)

  it("stores telemetry for the overlay and reports a vehicle-side abort once", function()
    local aborts = 0
    core.events.on("drivers.aborted", function() aborts = aborts + 1 end)
    drivers.command(cop, { mode = "follow", targetId = player })
    drivers.onTelemetry(cop, { mode = "follow", gapError = 0.1, lateralError = -0.02, speed = 12 })
    local u = drivers.pogStatus().units[cop]
    expect(u.gapError).toBe(0.1)
    expect(u.telemetryAge).toBe(0)
    drivers.onTelemetry(cop, { aborted = true, abortReason = "lateralError" })
    drivers.onTelemetry(cop, { aborted = true, abortReason = "lateralError" })
    expect(aborts).toBe(1)
    expect(drivers.pogStatus().units[cop].abortReason).toBe("lateralError")
    drivers.onTelemetry(424242, { mode = "x" }) -- unknown car: ignored
  end)
end)

describe("pool events and cleanup", function()
  it("attaches on pool.materialized and releases on pool.dematerialized", function()
    core.events.emit("pool.materialized", { slot = 1, vehId = cop })
    expect(drivers.isAttached(cop)).toBe(true)
    core.events.emit("pool.dematerialized", { slot = 1, vehId = cop })
    expect(drivers.isAttached(cop)).toBe(false)
    expect(last(cop)).toContain("pog_driver.release(")
  end)

  it("reconfigures cars when a driver setting changes", function()
    drivers.command(cop, { mode = "follow", targetId = player })
    core.config.set("drivers.lateralGap", 1.0)
    expect(count(cop, "lateralGap=1")).toBe(1)
    expect(last(cop)).toContain('mode="follow"')
  end)

  it("releases every car and unsubscribes on stop", function()
    drivers.command(cop, { mode = "follow", targetId = player })
    drivers.pogStop(ctx)
    expect(last(cop)).toContain("release")
    expect(core.scheduler.count()).toBe(0)
    expect(core.events.count("pool.materialized")).toBe(0)
    expect(drivers.attach(cop)).toBe(false)
  end)
end)

describe("abort detail", function()
  it("logs the vehicle's error numbers with a lateral abort", function()
    local lines = {}
    core.log.setSink(function(_, _, msg) lines[#lines + 1] = msg end)
    drivers.command(cop, { mode = "follow", targetId = player })
    drivers.onTelemetry(cop, { mode = "stop", aborted = true, abortReason = "lateral", abortErr = 4.3,
      abortS = -14.2, abortY = 3.1, abortHeadingDeg = -12, abortSpeed = 9.5, abortTrail = true })
    local found
    for _, m in ipairs(lines) do
      if m:find("stopped: lateral", 1, true) then found = m end
    end
    expect(found).toContain("error 4.3 m at s -14.2 y 3.1, heading -12 deg, 9.5 m/s, trail")
  end)
end)

describe("stuck report", function()
  it("logs where a stuck car is", function()
    local lines = {}
    core.log.setSink(function(_, _, msg) lines[#lines + 1] = msg end)
    drivers.command(cop, { mode = "follow", targetId = player })
    drivers.onTelemetry(cop, { mode = "stop", aborted = true, abortReason = "stuck", abortErr = 0,
      abortS = -30, abortY = 0.2, abortSpeed = 0.1 })
    local found
    for _, m in ipairs(lines) do
      if m:find("stopped: stuck", 1, true) then found = m end
    end
    expect(found).toContain("stuck (at s -30.0 y 0.2, 0.1 m/s)")
  end)
end)

describe("race mode", function()
  local FLAT = { 0, -30, 0, 3.5, 3.5, 0, 0, 20.123456, 0, 3.5, 3.5, 22.5 }

  it("tells the car its race speed cap", function()
    drivers.attach(cop)
    expect(lua(cop)[2]).toContain("raceMaxSpeed=80")
  end)

  it("passes a closing speed on to the car and refuses one that is not a number", function()
    expect(drivers.command(cop, { mode = "follow", targetId = player, gap = 2, box = true, closing = 2.5 })).toBe(true)
    expect(count(cop, "closing=2.5")).toBe(1) -- in the command chunk
    local ok, why = drivers.command(cop, { mode = "follow", targetId = player, closing = "slow" })
    expect(ok).toBe(false)
    expect(why).toContain("closing")
  end)

  it("commands race without a target, with gap, pass and aggression", function()
    expect(drivers.command(cop, { mode = "race", gap = 9, pass = true, aggression = 0.8 })).toBe(true)
    expect(last(cop)).toContain('mode="race"')
    expect(last(cop)).toContain("pass=true")
    expect(last(cop)).toContain("gap=9")
    for _ = 1, 12 do core.scheduler.update(1 / 60) end
    expect(count(cop, "pog_driver.setTarget(")).toBe(0)
  end)

  it("feeds the suspect's pose when race is given one, and needs it to exist", function()
    expect(drivers.command(cop, { mode = "race", targetId = 424242 })).toBe(false)
    expect(drivers.command(cop, { mode = "race", targetId = player, gap = 9 })).toBe(true)
    expect(last(cop)).toContain("pog_driver.setTarget(")
    for _ = 1, 60 do core.scheduler.update(1 / 60) end
    expect(count(cop, "pog_driver.setTarget(") > 20).toBe(true)
  end)

  it("stops a racing car whose suspect disappears", function()
    drivers.command(cop, { mode = "race", targetId = player })
    engine.vehicles[player] = nil
    core.scheduler.update(0.6)
    expect(drivers.pogStatus().units[cop].abortReason).toBe("targetGone")
  end)

  it("sends a corridor to a racing car, compactly and numbered", function()
    drivers.command(cop, { mode = "race" })
    expect(drivers.setCorridor(cop, FLAT, { vEnd = 12, obstacles = { { x = 5, y = 60, vx = 0, vy = 3, length = 4.5,
      width = 1.8 } } })).toBe(true)
    local chunk = last(cop)
    expect(chunk).toContain("if pog_driver then pog_driver.setCorridor({seq=1,vEnd=12.0,boost=0.00,"
      .. "flat={0,-30,0,3.5,3.5,0,")
    expect(chunk).toContain("20.12,0,3.5,3.5,22.5}")
    expect(chunk).toContain("obstacles={{x=5,y=60,vx=0,vy=3,length=4.5,width=1.8}}")
    expect(assert(loadstring("pog_driver = nil " .. chunk))).toBeTruthy()
    drivers.setCorridor(cop, FLAT)
    expect(last(cop)).toContain("seq=2,vEnd=0.0,")
    expect(drivers.pogStatus().units[cop].corridors).toBe(2)
  end)

  it("refuses a corridor for a car that is not racing, or a malformed one", function()
    expect(drivers.setCorridor(cop, FLAT)).toBe(false)
    drivers.command(cop, { mode = "follow", targetId = player })
    expect(select(2, drivers.setCorridor(cop, FLAT))).toContain("not racing")
    drivers.command(cop, { mode = "race" })
    expect(drivers.setCorridor(cop, { 1, 2, 3 })).toBe(false)
    expect(drivers.setCorridor(cop, { 0, 0, 0, 3, 3, 0, 0 / 0, 10, 0, 3, 3, 0 })).toBe(false)
    expect(drivers.setCorridor(cop, "road")).toBe(false)
    expect(count(cop, "setCorridor")).toBe(0)
  end)

  it("drops obstacles it cannot read and keeps at most eight", function()
    drivers.command(cop, { mode = "race" })
    local obstacles = { { x = 0 / 0, y = 1 }, "car" }
    for i = 1, 12 do obstacles[#obstacles + 1] = { x = i, y = 0 } end
    drivers.setCorridor(cop, FLAT, { obstacles = obstacles })
    local _, n = last(cop):gsub("{x=", "")
    expect(n).toBe(8)
  end)

  it("shows the race state the car reports", function()
    drivers.command(cop, { mode = "race" })
    drivers.onTelemetry(cop, { mode = "race", raceState = "drive", gap = 14.5, grip = 0.9, gripScale = 0.8,
      remaining = 180, corridorSeq = 3, stale = false })
    local u = drivers.pogStatus().units[cop]
    expect(u.raceState).toBe("drive")
    expect(u.gap).toBe(14.5)
    expect(u.gripScale).toBe(0.8)
    expect(u.remaining).toBe(180)
  end)
end)
