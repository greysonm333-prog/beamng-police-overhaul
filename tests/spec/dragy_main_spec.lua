local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, main, ctx, car

local DT = 1 / 60
local ACCEL = 6          -- m/s^2, a 0-60 mph time near 4.5 s
local BRAKE = 12         -- m/s^2

before_each(function()
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  _G.pog_dragy_meter = load("lua/ge/extensions/pog/dragy/meter.lua")
  _G.pog_dragy_store = load("lua/ge/extensions/pog/dragy/store.lua")
  main = load("lua/ge/extensions/pog/dragy/main.lua")
  core.config.defineAll(main.SETTINGS)
  car = engine.addVehicle({ model = "etk800", config = "base", pos = { x = 0, y = 0, z = 0 } })
  engine.playerId = car
  ctx = Fake.context(core)
end)

local function events(name)
  local out = {}
  for _, e in ipairs(engine.uiEvents) do
    if e.name == name then out[#out + 1] = e.data end
  end
  return out
end

-- Advance one frame of the given vehicle with a constant acceleration (m/s^2, along +y).
local function frame(id, accel)
  local v = engine.vehicle(id)
  local speed = math.max(v.vel.y + accel * DT, 0)
  v.pos.y = v.pos.y + (v.vel.y + speed) / 2 * DT
  v.vel.y = speed
  core.scheduler.update(DT)
end

local function stand(id, seconds)
  for _ = 1, math.floor(seconds / DT) do frame(id, 0) end
end

-- A standing launch, accelerate until `untilSpeed` m/s, then brake to a stop.
local function run(id, untilSpeed, accel)
  stand(id, 1.5)
  while engine.vehicle(id).vel.y < untilSpeed do frame(id, accel or ACCEL) end
  while engine.vehicle(id).vel.y > 0 do frame(id, -BRAKE) end
  stand(id, 1)
end

-- Timeslips that contain a given result id.
local function slipsWith(id)
  local out = {}
  for _, s in ipairs(events("PogDragyTimeslip")) do
    for _, r in ipairs(s.rows) do
      if r.id == id then out[#out + 1] = r end
    end
  end
  return out
end

local function findRow(slip, id)
  for _, r in ipairs(slip.rows) do
    if r.id == id then return r end
  end
end

describe("dragy main", function()
  it("times a standing run and pushes a timeslip", function()
    main.pogStart(ctx)
    local finished
    core.events.on("dragy.runFinished", function(e) finished = e end)
    run(car, 50)
    local slips = events("PogDragyTimeslip")
    expect(#slips >= 1).toBe(true)
    local slip = slips[1]
    local row = findRow(slip, "0-60mph")
    expect(row ~= nil).toBe(true)
    expect(row.time).toBe("4.47 s")
    expect(row.pb).toBe(true)
    expect(slip.hasPb).toBe(true)
    expect(slip.unit).toBe("mph")
    expect(findRow(slip, "eighth").trap ~= nil).toBe(true)
    expect(finished.setup.key ~= nil).toBe(true)
    expect(#events("PogDragyLive") > 10).toBe(true)
    expect(events("PogDragyLive")[#events("PogDragyLive")].unit).toBe("mph")
  end)

  it("detects personal bests only when a run is faster", function()
    main.pogStart(ctx)
    run(car, 40)
    engine.vehicle(car).pos.y = 0
    run(car, 40, ACCEL * 0.8) -- slower
    engine.vehicle(car).pos.y = 0
    run(car, 40, ACCEL * 1.25) -- faster
    local rows = slipsWith("0-60mph")
    expect(#rows).toBe(3)
    expect(rows[1].pb).toBe(true)
    expect(rows[2].pb).toBe(false)
    expect(rows[2].best).toBe("4.47 s")
    expect(rows[3].pb).toBe(true)
  end)

  it("stores the history and loads it again", function()
    main.pogStart(ctx)
    run(car, 40)
    local file = engine.files["settings/pog/dragy/history.json"]
    expect(file ~= nil).toBe(true)
    main.pogStop(ctx)
    ctx = Fake.context(core)
    engine.uiEvents = {}
    main.pogStart(ctx)
    main.requestState()
    local bests = events("PogDragyBests")
    expect(#bests[#bests].rows > 0).toBe(true)
  end)

  it("writes the history on the frame after a run, and flushes a pending write on stop", function()
    main.pogStart(ctx)
    stand(car, 1.5)
    local guard = 0
    while #events("PogDragyTimeslip") == 0 and guard < 5000 do
      local v = engine.vehicle(car).vel.y
      frame(car, v < 40 and ACCEL or -BRAKE)
      guard = guard + 1
    end
    expect(#events("PogDragyTimeslip")).toBe(1)
    expect(engine.files["settings/pog/dragy/history.json"]).toBe(nil)
    main.pogStop(ctx)
    expect(engine.files["settings/pog/dragy/history.json"] ~= nil).toBe(true)
  end)

  it("resets when the player switches car", function()
    main.pogStart(ctx)
    stand(car, 1.5)
    for _ = 1, 60 do frame(car, ACCEL) end
    local other = engine.addVehicle({ model = "pickup", pos = { x = 500, y = 0, z = 0 } })
    engine.playerId = other
    frame(other, 0)
    expect(main.pogStatus().vehicleId).toBe(other)
    local live = events("PogDragyLive")
    expect(live[#live].state).toBe("idle")
    expect(#events("PogDragyTimeslip")).toBe(0)
  end)

  it("skips samples with an invalid pose", function()
    main.pogStart(ctx)
    stand(car, 0.1)
    engine.vehicle(car).vel.x = 98633 -- implausible: pose().valid is false
    stand(car, 0.1)
    expect(main.pogStatus().skipped > 0).toBe(true)
    expect(main.pogStatus().meter.rejected).toBe(0)
  end)

  it("applies setting changes", function()
    main.pogStart(ctx)
    stand(car, 0.2)
    core.config.set("dragy.primaryUnit", "kmh")
    stand(car, 0.2)
    local live = events("PogDragyLive")
    expect(live[#live].speedUnit).toBe("km/h")
    core.config.set("dragy.enabled", false)
    expect(events("PogDragyLive")[#events("PogDragyLive")].off).toBe(true)
    expect(core.scheduler.count()).toBe(0)
    core.config.set("dragy.enabled", true)
    expect(core.scheduler.count()).toBe(1)
    core.config.set("dragy.rollout", true)
    run(car, 40)
    local slip = events("PogDragyTimeslip")[1]
    expect(slip.rollout).toBe(true)
    expect(slip.rolloutNote).toContain("rollout")
  end)

  it("clears history", function()
    main.pogStart(ctx)
    run(car, 40)
    expect(main.clearHistory()).toBe(true)
    local bests = events("PogDragyBests")
    expect(#bests[#bests].rows).toBe(0)
  end)

  it("removes everything on stop", function()
    main.pogStart(ctx)
    main.pogStop(ctx)
    expect(core.scheduler.count()).toBe(0)
    expect(core.events.count("config.changed")).toBe(0)
    expect(main.requestState().running).toBe(false)
  end)
end)
