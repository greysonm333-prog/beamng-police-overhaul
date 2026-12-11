-- pog_chase_racing.driveTo: units far from the chase (responding, cutting off, posted) drive to a road node with
-- the race driver. Engine glue with stand-ins for the adapter, the corridor builder and the drivers.
local load = require("modfile")

local racing, built, fed, commands, buildResult
local NODE = { name = "n9", x = 500, y = 0 }

local function unit(id)
  local u = { vehId = id or 7, applied = {} }
  return u
end

local function env(t, extra)
  local e = { t = t, index = { byName = { n9 = NODE } }, node = "n9", playerId = 1, police = {},
    aggression = 1, command = function(u, cmd)
      commands[#commands + 1] = cmd
      u.applied = { mode = cmd.mode, goal = cmd.goal, gap = cmd.gap, targetId = cmd.targetId }
      return true
    end }
  for k, v in pairs(extra or {}) do e[k] = v end
  return e
end

local POSE = { pos = { x = 0, y = 0, z = 0 }, dir = { x = 1, y = 0 }, speed = 10 }

describe("driveTo", function()
  before_each(function()
    built, fed, commands = 0, {}, {}
    buildResult = function()
      return { 0, 0, 0, 4, 4, 0, 100, 0, 0, 4, 4, 0, 200, 0, 0, 4, 4, 40 }, { kind = "road", length = 200, vEnd = 0 }
    end
    rawset(_G, "pog_adapter", {
      closestRoad = function() return "n1", "n2" end,
      trafficIds = function() return {} end,
      pose = function() return nil end,
    })
    rawset(_G, "pog_chase_roads", { offRoadDistance = function() return 0 end })
    rawset(_G, "pog_chase_corridor", {
      build = function() built = built + 1 return buildResult() end,
      obstacles = function() return {} end,
    })
    rawset(_G, "pog_police_drivers", {
      setCorridor = function(id, flat) fed[#fed + 1] = { id = id, flat = flat } return true end,
      telemetry = function() return nil end,
    })
    rawset(_G, "pog_police_pool", nil)
    rawset(_G, "pog_core_log", { info = function() end, warn = function() end })
    racing = load("lua/ge/extensions/pog/chase/racing.lua")
  end)

  it("puts the unit in race mode without a gap or a target and feeds it the corridor to the node", function()
    local rs, u = racing.new(), unit()
    expect(racing.driveTo(rs, u, POSE, env(0))).toBe(true)
    expect(commands[1].mode).toBe("race")
    expect(commands[1].gap).toBeNil()       -- a gap with no target would stop the car
    expect(commands[1].targetId).toBeNil()
    expect(commands[1].goal).toBe("n9")
    expect(#fed).toBe(1)
  end)

  it("caps the corridor's speeds at the response speed", function()
    local rs, u = racing.new(), unit()
    racing.driveTo(rs, u, POSE, env(0, { speedCap = 30 }))
    local flat = fed[1].flat
    expect(flat[6]).toBe(30)
    expect(flat[18]).toBe(30)
  end)

  it("re-plans every feed period, not every tick", function()
    local rs, u = racing.new(), unit()
    for i = 0, 9 do racing.driveTo(rs, u, POSE, env(i * 0.1)) end
    expect(built).toBe(2) -- at 0 and at 0.5 s
    expect(#commands).toBe(1)
  end)

  it("hands the unit to the game's AI for a while when there is no way by road", function()
    buildResult = function() return nil, "noRoute" end
    local rs, u = racing.new(), unit()
    expect(racing.driveTo(rs, u, POSE, env(0))).toBe(false)
    expect(racing.driveTo(rs, u, POSE, env(1))).toBe(false)
    expect(built).toBe(1)
  end)

  it("waits at the node once it is there", function()
    buildResult = function() return nil, "short" end
    local rs, u = racing.new(), unit()
    local there = { pos = { x = 490, y = 3, z = 0 }, dir = { x = 1, y = 0 }, speed = 0 }
    expect(racing.driveTo(rs, u, there, env(0))).toBe(true)
    expect(commands[#commands].mode).toBe("stop")
    expect(racing.driveTo(rs, u, there, env(5))).toBe(true)
    expect(built).toBe(1)
  end)

  it("builds at most BUILDS_PER_TICK corridors in one tick for units that already have one", function()
    local rs = racing.new()
    local units = {}
    for i = 1, 5 do units[i] = unit(i) racing.driveTo(rs, units[i], POSE, env(0)) end
    built = 0
    for i = 1, 5 do racing.driveTo(rs, units[i], POSE, env(1)) end
    expect(built).toBe(racing.BUILDS_PER_TICK)
    for i = 1, 5 do racing.driveTo(rs, units[i], POSE, env(1.1)) end
    expect(built).toBe(2 * racing.BUILDS_PER_TICK)
  end)
  -- the stand-ins must not leak into the specs that run after this one (one Lua state for all)
  for _, n in ipairs({ "pog_adapter", "pog_chase_roads", "pog_chase_corridor", "pog_police_drivers",
    "pog_core_log" }) do rawset(_G, n, nil) end
end)
