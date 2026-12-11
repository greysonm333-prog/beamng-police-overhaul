-- pog_lib/heli_crew: launch at heat 4, ETA, arrival, relay, loudspeaker, cover, fuel, going home.
local C = require("pog_lib/heli_crew")

local function seq(values)
  local i = 0
  return function()
    i = i % #values + 1
    return values[i]
  end
end

local function wanted(level, state, armed) return { level = level, state = state or "pursuit", armed = armed } end

local function player(x, y, vx, vy)
  return { pos = { x = x or 0, y = y or 0, z = 0 }, vel = { x = vx or 0, y = vy or 25 }, dir = "northbound",
    mph = 55 }
end

local function kinds(out, kind)
  local list = {}
  for _, e in ipairs(out.events) do
    if e.kind == kind then list[#list + 1] = e end
  end
  return list
end

-- Run the crew from t0 to t1 in steps of dt with a fixed input; returns all events.
local function run(crew, t0, t1, inp, dt)
  dt = dt or 0.1
  local all, last = {}, nil
  local t = t0
  while t < t1 - 1e-9 do
    t = t + dt
    local i = {}
    for k, v in pairs(inp) do i[k] = v end
    i.t, i.dt = t, dt
    last = C.tick(crew, i)
    for _, e in ipairs(last.events) do all[#all + 1] = e end
  end
  return all, last, t
end

local function onStationCrew(opts)
  local crew = C.new(opts, seq({ 0.5 }))
  C.tick(crew, { t = 0, dt = 0.1, wanted = wanted(4), player = player() })
  run(crew, 0, crew.spawnT + 0.1, { wanted = wanted(4), player = player() })
  run(crew, crew.spawnT + 0.1, crew.spawnT + 0.3, { wanted = wanted(4), player = player(), sees = true,
    heliPos = { x = 100, y = 0, z = 100 }, spawned = true })
  return crew
end

describe("heli crew", function()
  it("stays home below heat 4 and outside a chase", function()
    local crew = C.new(nil, seq({ 0.5 }))
    local out = C.tick(crew, { t = 1, dt = 0.1, wanted = wanted(3), player = player() })
    expect(crew.phase).toBe("idle")
    expect(#out.events).toBe(0)
    C.tick(crew, { t = 2, dt = 0.1, wanted = wanted(5, "patrol"), player = player() })
    expect(crew.phase).toBe("idle")
  end)

  it("launches at heat 4 with an ETA under a minute and appears before it arrives", function()
    local crew = C.new(nil, seq({ 0.99 }))
    local out = C.tick(crew, { t = 10, dt = 0.1, wanted = wanted(4), player = player() })
    expect(crew.phase).toBe("launched")
    expect(crew.eta < 60).toBe(true)
    local radio = kinds(out, "radio")
    expect(radio[1].key).toBe("heliLaunch")
    expect(radio[2].key).toBe("heliEnroute")
    expect(radio[2].fields.eta % 5).toBe(0)
    local events = run(crew, 10, crew.spawnT + 0.05, { wanted = wanted(4), player = player() })
    expect(events[#events].kind).toBe("spawn")
    expect(crew.phase).toBe("inbound")
    expect(crew.spawnT - 10).toBeNear(crew.eta - C.DEFAULTS.approachS, 1e-9)
  end)

  it("reports on scene with eyes on and relays the car to the ground units", function()
    local crew = onStationCrew()
    expect(crew.phase).toBe("onStation")
    expect(crew.track).toBe("tracking")
    local events, last = run(crew, 100, 140, { wanted = wanted(4), player = player(), sees = true,
      heliPos = { x = 100, y = 0, z = 100 }, spawned = true })
    expect(last.relay).toBe(true)
    expect(last.fly).toBe("follow")
    local relays = 0
    for _, e in ipairs(events) do
      if e.kind == "radio" and e.key == "heliRelay" then relays = relays + 1 end
    end
    expect(relays >= 2 and relays <= 4).toBe(true) -- every 12-18 s
  end)

  it("uses the loudspeaker rarely, never the same line twice in a row, only in range", function()
    local crew = onStationCrew()
    local rand = seq({ 0.1, 0.9, 0.4, 0.7 })
    crew.rand = rand
    local events = run(crew, 100, 400, { wanted = wanted(4), player = player(), sees = true,
      heliPos = { x = 100, y = 0, z = 100 }, spawned = true }, 0.25)
    local calls = {}
    for _, e in ipairs(events) do
      if e.kind == "megaphone" then calls[#calls + 1] = e.line end
    end
    expect(#calls >= 5 and #calls <= 11).toBe(true) -- 300 s at one call per 30-50 s
    for i = 2, #calls do expect(calls[i] ~= calls[i - 1]).toBe(true) end
    for _, line in ipairs(calls) do expect(C.LINES[line] ~= nil).toBe(true) end
    local far = run(crew, 400, 600, { wanted = wanted(4), player = player(), sees = true,
      heliPos = { x = 900, y = 0, z = 100 }, spawned = true }, 0.25)
    for _, e in ipairs(far) do expect(e.kind ~= "megaphone").toBe(true) end
  end)

  it("tells a stopped driver to stay in the car", function()
    local crew = onStationCrew({ megaphoneFirstMinS = 0, megaphoneFirstMaxS = 0 })
    local stopped = player(0, 0, 0, 0)
    local events = run(crew, 100, 160, { wanted = wanted(4, "stop"), player = stopped, sees = true,
      heliPos = { x = 100, y = 0, z = 100 }, spawned = true })
    local seen = 0
    for _, e in ipairs(events) do
      if e.kind == "megaphone" then
        seen = seen + 1
        local ok = e.line == "stayInCar" or e.line == "handsOut" or e.line == "engineOff"
        expect(ok).toBe(true)
      end
    end
    expect(seen >= 1).toBe(true)
  end)

  it("keeps relaying through a short gap, calls lost visual after the grace time", function()
    local crew = onStationCrew()
    local base = { wanted = wanted(4), player = player(), heliPos = { x = 100, y = 0, z = 100 }, spawned = true }
    local _, last = run(crew, 100, 102, base) -- 2 s hidden
    expect(last.relay).toBe(true)
    local events
    events, last = run(crew, 102, 104, base)
    expect(last.relay).toBe(false)
    expect(crew.track).toBe("searching")
    expect(events[1].key).toBe("heliLostVisual")
    expect(last.fly).toBe("orbit")
  end)

  it("re-spots the car near the last sighting while searching", function()
    local crew = onStationCrew()
    local base = { wanted = wanted(4), player = player(), heliPos = { x = 100, y = 0, z = 100 }, spawned = true }
    run(crew, 100, 110, base)
    expect(crew.track).toBe("searching")
    local close = { wanted = wanted(4), player = player(80, 40), sees = true, heliPos = base.heliPos, spawned = true }
    local events = run(crew, 110, 110.1, close)
    expect(crew.track).toBe("tracking")
    expect(events[1].key).toBe("heliReacquired")
  end)

  it("does not fill the radio when buildings keep cutting its view", function()
    local crew = onStationCrew()
    local hidden = { wanted = wanted(4), player = player(), heliPos = { x = 100, y = 0, z = 100 }, spawned = true }
    local seen = { wanted = wanted(4), player = player(), sees = true, heliPos = hidden.heliPos, spawned = true }
    local lost, back, t = 0, 0, 100
    for _ = 1, 6 do -- six buildings in 36 s: hidden 4 s, seen 2 s
      for _, phase in ipairs({ { hidden, 4 }, { seen, 2 } }) do
        local events
        events, _, t = run(crew, t, t + phase[2], phase[1])
        for _, e in ipairs(events) do
          if e.key == "heliLostVisual" then lost = lost + 1 end
          if e.key == "heliReacquired" then back = back + 1 end
        end
      end
    end
    expect(lost).toBe(2) -- at most one call per 20 s
    expect(back).toBe(2)
    expect(crew.track).toBe("tracking")
  end)

  it("loses a car hidden past loseAfterS and finds it again only where it sweeps or by a ground unit", function()
    local crew = onStationCrew()
    local base = { wanted = wanted(4), player = player(), heliPos = { x = 100, y = 0, z = 100 }, spawned = true }
    local events = run(crew, 100, 130, base)
    expect(crew.track).toBe("lost")
    expect(events[#events].key).toBe("heliLost")
    -- the car comes out 400 m away while the sweep is still close in: not found
    run(crew, 130, 131, { wanted = wanted(4), player = player(400, 0), sees = true, heliPos = base.heliPos,
      spawned = true })
    expect(crew.track).toBe("lost")
    -- a ground unit sees it: the crew is talked back on
    run(crew, 131, 131.1, { wanted = wanted(4), player = player(400, 0), sees = false, groundSees = true,
      heliPos = base.heliPos, spawned = true })
    expect(crew.track).toBe("tracking")
  end)

  it("never loses the car when cover does not break its sight", function()
    local crew = onStationCrew({ coverBreaksSight = false })
    local _, last = run(crew, 100, 200, { wanted = wanted(4), player = player(), sees = false,
      heliPos = { x = 100, y = 0, z = 100 }, spawned = true })
    expect(crew.track).toBe("tracking")
    expect(last.relay).toBe(true)
  end)

  it("goes home on low fuel and does not come back in the same chase", function()
    local crew = onStationCrew({ fuelS = 60 })
    local base = { wanted = wanted(4), player = player(), sees = true, heliPos = { x = 100, y = 0, z = 100 },
      spawned = true }
    local events = run(crew, 100, 170, base)
    local bingo = false
    for _, e in ipairs(events) do bingo = bingo or e.key == "heliBingo" end
    expect(bingo).toBe(true)
    expect(crew.phase).toBe("leaving")
    events = run(crew, 170, 171, { wanted = wanted(4), player = player(), spawned = true, outOfView = true })
    expect(events[#events].kind).toBe("despawn")
    run(crew, 171, 200, { wanted = wanted(5), player = player(), spawned = false })
    expect(crew.phase).toBe("idle")
    -- chase ends, a new one starts: it launches again
    run(crew, 200, 200 + C.DEFAULTS.endGraceS + 0.5, { wanted = wanted(0, "patrol"), player = player() })
    run(crew, 207, 208, { wanted = wanted(4), player = player() })
    expect(crew.phase).toBe("launched")
  end)

  it("keeps coming while the lead car is disabled and through a short gap in the chase", function()
    local crew = C.new(nil, seq({ 0.5 }))
    C.tick(crew, { t = 0, dt = 0.1, wanted = wanted(4), player = player() })
    run(crew, 0, 5, { wanted = wanted(4, "disabled"), player = player() })
    expect(crew.phase).toBe("launched")
    local events = run(crew, 5, 9, { wanted = wanted(4, "patrol"), player = player() })
    expect(crew.phase).toBe("launched")
    for _, e in ipairs(events) do expect(e.key == "heliCancel").toBe(false) end
    -- no new launch either: the same helicopter keeps its ETA
    run(crew, 9, crew.spawnT + 0.1, { wanted = wanted(4), player = player() })
    expect(crew.phase).toBe("inbound")
  end)

  it("is called off before take-off when the chase ends, and goes home after it", function()
    local crew = C.new(nil, seq({ 0.5 }))
    C.tick(crew, { t = 0, dt = 0.1, wanted = wanted(4), player = player() })
    C.tick(crew, { t = 3, dt = 0.1, wanted = wanted(0, "clear"), player = player() })
    expect(crew.phase).toBe("launched") -- a moment without a chase (test buttons, new lead car) is not the end
    local out = C.tick(crew, { t = 7, dt = 0.1, wanted = wanted(0, "clear"), player = player() })
    expect(crew.phase).toBe("idle")
    expect(out.events[1].key).toBe("heliCancel")
    crew = onStationCrew()
    out = C.tick(crew, { t = 200, dt = 0.1, wanted = wanted(0, "clear"), player = player(), spawned = true,
      heliPos = { x = 100, y = 0, z = 100 } })
    expect(crew.phase).toBe("leaving")
    expect(out.events[1].key).toBe("heliClear")
    out = C.tick(crew, { t = 200 + C.DEFAULTS.leaveTimeoutS + 1, dt = 0.1, wanted = wanted(0, "clear"),
      player = player(), spawned = true })
    expect(out.events[1].kind).toBe("despawn")
  end)
end)
