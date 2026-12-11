-- pog_chase_racing.driveTo: units far from the chase (responding, cutting off, posted) drive to a road node with
-- the race driver. Engine glue with stand-ins for the adapter, the corridor builder and the drivers.
local load = require("modfile")
local REAL_CORRIDOR = load("lua/ge/extensions/pog/chase/corridor.lua")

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
      turnTraffic = REAL_CORRIDOR.turnTraffic,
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
  describe("turning round in the road", function()
    local turns
    local BACK = { pos = { x = 0, y = 12, z = 0 }, dir = { x = -1, y = 0 }, speed = 5 }
    local MID = { pos = { x = 8, y = 6, z = 0 }, dir = { x = 0, y = 1 }, speed = 5 }
    local function withUTurn()
      turns = 0
      buildResult = function() return nil, "uTurn" end
      _G.pog_chase_corridor.uTurn = function()
        turns = turns + 1
        return { 0, 0, 0, 2, 2, 0, 10, 0, 0, 2, 2, 5, 10, 12, 0, 2, 2, 5, -20, 12, 0, 2, 2, 0 },
          { kind = "uTurn", length = 60, vEnd = 5, back = { x = -1, y = 0 }, radius = 6.6 }
      end
    end

    it("drives a U-turn on the race driver when the way to the node starts behind it", function()
      withUTurn()
      local rs, u = racing.new(), unit()
      expect(racing.driveTo(rs, u, POSE, env(0))).toBe(true)
      expect(turns).toBe(1)
      expect(#fed).toBe(1)
      expect(commands[1].mode).toBe("race")
    end)

    it("keeps the U-turn until the unit points the way back, without re-planning halfway round", function()
      withUTurn()
      local rs, u = racing.new(), unit()
      racing.driveTo(rs, u, POSE, env(0))
      expect(racing.driveTo(rs, u, MID, env(1))).toBe(true)
      expect(racing.driveTo(rs, u, MID, env(2))).toBe(true)
      expect(built).toBe(1)
      buildResult = function()
        return { 0, 12, 0, 4, 4, 0, -100, 12, 0, 4, 4, 0 }, { kind = "road", length = 100, vEnd = 0 }
      end
      racing.driveTo(rs, u, BACK, env(3))
      expect(built).toBe(2)
      expect(#fed).toBe(2)
    end)

    it("gives a U-turn that takes too long back to normal planning", function()
      withUTurn()
      local rs, u = racing.new(), unit()
      racing.driveTo(rs, u, POSE, env(0))
      racing.driveTo(rs, u, MID, env(racing.U_TURN_MAX_S + 0.1))
      expect(built).toBe(2)
    end)

    -- Greyson's run 2026-12-11: teammates at 30-36 m/s hit units turning round across the road (tape 384, 547).
    describe("looking both ways first", function()
      local cars
      local function withTraffic()
        cars = {}
        _G.pog_adapter.trafficIds = function()
          local ids = {}
          for id in pairs(cars) do ids[#ids + 1] = id end
          return ids
        end
        _G.pog_adapter.pose = function(id)
          local c = cars[id]
          return c and { valid = true, pos = c.pos, dir = c.dir, vel = c.vel } or nil
        end
      end

      it("holds in its lane while a teammate comes up fast, then turns once it has passed", function()
        withUTurn()
        withTraffic()
        -- A teammate 80 m behind at 34 m/s: here in ~2 s.
        cars[12] = { pos = { x = -80, y = 0, z = 0 }, dir = { x = 1, y = 0 }, vel = { x = 34, y = 0, z = 0 } }
        local rs, u = racing.new(), unit()
        local e = env(0, { police = { 12 } })
        expect(racing.driveTo(rs, u, POSE, e)).toBe(true)
        expect(turns).toBe(0)
        expect(commands[#commands].mode).toBe("stop")
        expect(racing.status(rs, u).kind).toBe("waitTurn")
        -- Past it and going away: it turns.
        cars[12] = { pos = { x = 60, y = 0, z = 0 }, dir = { x = 1, y = 0 }, vel = { x = 34, y = 0, z = 0 } }
        expect(racing.driveTo(rs, u, POSE, env(1, { police = { 12 } }))).toBe(true)
        expect(turns).toBe(1)
        expect(commands[#commands].mode).toBe("race")
      end)

      it("does not wait for itself, a parked car or a car going away", function()
        withUTurn()
        withTraffic()
        cars[7] = { pos = { x = 0, y = 0, z = 0 }, dir = { x = 1, y = 0 }, vel = { x = 10, y = 0, z = 0 } }
        cars[20] = { pos = { x = 30, y = 3, z = 0 }, dir = { x = 1, y = 0 }, vel = { x = 0, y = 0, z = 0 } }
        cars[21] = { pos = { x = 60, y = 0, z = 0 }, dir = { x = 1, y = 0 }, vel = { x = 25, y = 0, z = 0 } }
        local rs, u = racing.new(), unit(7)
        expect(racing.driveTo(rs, u, POSE, env(0, { police = { 7 } }))).toBe(true)
        expect(turns).toBe(1)
      end)

      it("looks again only every TURN_WAIT_CHECK_S while it holds", function()
        withUTurn()
        withTraffic()
        cars[12] = { pos = { x = 100, y = -3, z = 0 }, dir = { x = -1, y = 0 }, vel = { x = -30, y = 0, z = 0 } }
        local rs, u = racing.new(), unit()
        racing.driveTo(rs, u, POSE, env(0))
        expect(built).toBe(1)
        racing.driveTo(rs, u, POSE, env(racing.TURN_WAIT_CHECK_S / 2))
        expect(built).toBe(1)
        racing.driveTo(rs, u, POSE, env(racing.TURN_WAIT_CHECK_S + 0.01))
        expect(built).toBe(2)
      end)

      it("turns anyway after TURN_WAIT_MAX_S of traffic", function()
        withUTurn()
        withTraffic()
        cars[12] = { pos = { x = 50, y = -3, z = 0 }, dir = { x = -1, y = 0 }, vel = { x = -20, y = 0, z = 0 } }
        local rs, u = racing.new(), unit()
        racing.driveTo(rs, u, POSE, env(0))
        expect(turns).toBe(0)
        racing.driveTo(rs, u, POSE, env(racing.TURN_WAIT_MAX_S - 1))
        expect(turns).toBe(0)
        racing.driveTo(rs, u, POSE, env(racing.TURN_WAIT_MAX_S + 0.1))
        expect(turns).toBe(1)
      end)

      it("holds a pursuing unit too before it turns round after the suspect", function()
        withUTurn()
        withTraffic()
        cars[12] = { pos = { x = -60, y = 0, z = 0 }, dir = { x = 1, y = 0 }, vel = { x = 30, y = 0, z = 0 } }
        local rs, u = racing.new(), unit()
        local pp = { pos = { x = -200, y = 0, z = 0 }, dir = { x = -1, y = 0 }, vel = { x = -20, y = 0 } }
        local e = env(0, { playerRoad = { n1 = "n1", n2 = "n2", dist = 0 }, police = { 12 } })
        expect(racing.drive(rs, u, POSE, pp, e)).toBe(true)
        expect(turns).toBe(0)
        expect(commands[#commands].mode).toBe("stop")
      end)

      it("gives racers the heading of every car it lists", function()
        withTraffic()
        cars[12] = { pos = { x = 30, y = 0, z = 0 }, dir = { x = 0, y = 1 }, vel = { x = 0, y = 5, z = 0 } }
        local seen
        _G.pog_chase_corridor.obstacles = function(_, list) seen = list return {} end
        local rs, u = racing.new(), unit()
        racing.driveTo(rs, u, POSE, env(0, { police = { 12 } }))
        expect(seen[1].hx).toBe(0)
        expect(seen[1].hy).toBe(1)
      end)
    end)

    it("turns a pursuing unit round without a target or a gap, then takes up the chase again", function()
      withUTurn()
      local rs, u = racing.new(), unit()
      local pp = { pos = { x = -200, y = 0, z = 0 }, dir = { x = -1, y = 0 }, vel = { x = -20, y = 0 } }
      local e = env(0, { playerRoad = { n1 = "n1", n2 = "n2", dist = 0 }, lead = true })
      expect(racing.drive(rs, u, POSE, pp, e)).toBe(true)
      expect(turns).toBe(1)
      expect(commands[1].targetId).toBeNil()
      expect(commands[1].gap).toBeNil()
      e.t = 1
      expect(racing.drive(rs, u, MID, pp, e)).toBe(true)
      expect(built).toBe(1)
      buildResult = function()
        return { 0, 12, 0, 4, 4, 0, -100, 12, 0, 4, 4, 0 }, { kind = "road", length = 100, vEnd = 0 }
      end
      e.t = 2
      expect(racing.drive(rs, u, BACK, pp, e)).toBe(true)
      expect(commands[#commands].targetId).toBe(1)
      expect(commands[#commands].gap).toBe(racing.LEAD_GAP_M)
    end)
  end)
  describe("out of sight (blind)", function()
    it("races to the believed position without a target or a gap, then takes up the chase when seen", function()
      local looked = {}
      _G.pog_adapter.closestRoad = function(pos) looked[#looked + 1] = pos return "n1", "n2" end
      local rs, u = racing.new(), unit()
      local believed = { pos = { x = 300, y = 40, z = 0 }, dir = { x = 1, y = 0 }, vel = { x = 10, y = 0 } }
      local e = env(0, { blind = true, lead = true })
      expect(racing.drive(rs, u, POSE, believed, e)).toBe(true)
      expect(commands[1].goal).toBe("tracks")
      expect(commands[1].targetId).toBeNil()
      expect(commands[1].gap).toBeNil()
      local believedRoad = false -- the believed position's road, looked up at build time
      for _, pos in ipairs(looked) do if pos.x == 300 then believedRoad = true end end
      expect(believedRoad).toBe(true)
      e = env(1, { lead = true, playerRoad = { n1 = "n1", n2 = "n2", dist = 0 } })
      racing.drive(rs, u, POSE, believed, e)
      expect(commands[#commands].targetId).toBe(1)
      expect(commands[#commands].gap).toBe(racing.LEAD_GAP_M)
    end)
  end)

  -- the stand-ins must not leak into the specs that run after this one (one Lua state for all)
  for _, n in ipairs({ "pog_adapter", "pog_chase_roads", "pog_chase_corridor", "pog_police_drivers",
    "pog_core_log" }) do rawset(_G, n, nil) end
end)
