-- pog_lib/news_crew: the TV news helicopter comes at high heat, films, and goes when the story is over.
local NC = require("pog_lib/news_crew")

local function wanted(level, state) return { level = level, state = state or "pursuit" } end

-- Run from t0 to t1 in steps of dt with a fixed input; returns all events and the last output.
local function run(crew, t0, t1, inp, dt)
  dt = dt or 0.1
  local all, last = {}, nil
  local t = t0
  while t < t1 - 1e-9 do
    t = t + dt
    local i = {}
    for k, v in pairs(inp) do i[k] = v end
    i.t = t
    last = NC.tick(crew, i)
    for _, e in ipairs(last.events) do all[#all + 1] = e end
  end
  return all, last
end

local function kinds(events, kind)
  local n = 0
  for _, e in ipairs(events) do if e.kind == kind then n = n + 1 end end
  return n
end

local HOME = { x = 0, y = 0, z = 0 }

describe("news crew", function()
  it("stays away below five stars and for a short spell at five", function()
    local crew = NC.new(nil, function() return 0.5 end)
    run(crew, 0, 60, { wanted = wanted(4), playerPos = HOME })
    expect(crew.phase).toBe("idle")
    run(crew, 60, 60 + NC.DEFAULTS.holdS - 1, { wanted = wanted(5), playerPos = HOME })
    expect(crew.phase).toBe("idle")
  end)

  it("comes after the heat has held, later than the police unit, and films from on scene", function()
    local crew = NC.new(nil, function() return 0.5 end)
    local events = run(crew, 0, NC.DEFAULTS.holdS + 0.5, { wanted = wanted(5), playerPos = HOME })
    expect(crew.phase).toBe("waiting")
    expect(#events).toBe(0) -- nothing on the police radio: nobody dispatched it
    expect(crew.eta >= NC.DEFAULTS.etaMinS and crew.eta <= NC.DEFAULTS.etaMaxS).toBe(true)
    events = run(crew, NC.DEFAULTS.holdS + 0.5, crew.spawnT + 0.1, { wanted = wanted(5), playerPos = HOME })
    expect(kinds(events, "spawn")).toBe(1)
    expect(crew.phase).toBe("inbound")
    local _, last = run(crew, crew.spawnT + 0.1, crew.spawnT + 1, { wanted = wanted(5), playerPos = HOME,
      heliPos = { x = 900, y = 0, z = 300 }, spawned = true })
    expect(last.fly).toBe("follow")
    events = run(crew, crew.spawnT + 1, crew.spawnT + 1.2, { wanted = wanted(4, "lost"), playerPos = HOME,
      heliPos = { x = 300, y = 0, z = 300 }, spawned = true })
    expect(crew.phase).toBe("filming")
    expect(events[1].key).toBe("newsOverhead")
  end)

  it("stays through a short gap, leaves when the chase is over, and comes to the next big chase", function()
    local crew = NC.new(nil, function() return 0 end)
    run(crew, 0, NC.DEFAULTS.holdS + 0.5, { wanted = wanted(5), playerPos = HOME })
    run(crew, NC.DEFAULTS.holdS + 0.5, crew.spawnT + 2, { wanted = wanted(5), playerPos = HOME,
      heliPos = { x = 100, y = 0, z = 300 }, spawned = true })
    expect(crew.phase).toBe("filming")
    local t = crew.spawnT + 2
    run(crew, t, t + 4, { wanted = wanted(0, "patrol"), playerPos = HOME, spawned = true,
      heliPos = { x = 100, y = 0, z = 300 } })
    expect(crew.phase).toBe("filming")
    local _, last = run(crew, t + 4, t + 4 + NC.DEFAULTS.endGraceS, { wanted = wanted(0, "clear"),
      playerPos = HOME, spawned = true, heliPos = { x = 100, y = 0, z = 300 } })
    expect(crew.phase).toBe("leaving")
    expect(last.fly).toBe("leave")
    local events = run(crew, t + 20, t + 21, { wanted = wanted(0, "clear"), spawned = true, outOfView = true })
    expect(kinds(events, "despawn")).toBe(1)
    expect(crew.phase).toBe("idle")
    -- a new chase at high heat brings it again
    run(crew, t + 21, t + 22 + NC.DEFAULTS.holdS, { wanted = wanted(5), playerPos = HOME })
    expect(crew.phase).toBe("waiting")
  end)

  it("is called off before it appears when the chase ends", function()
    local crew = NC.new(nil, function() return 1 end)
    run(crew, 0, NC.DEFAULTS.holdS + 0.5, { wanted = wanted(5), playerPos = HOME })
    expect(crew.phase).toBe("waiting")
    local events = run(crew, 20, 20 + NC.DEFAULTS.endGraceS + 0.5, { wanted = wanted(0, "clear"), playerPos = HOME })
    expect(crew.phase).toBe("idle")
    expect(#events).toBe(0)
  end)
end)
