-- pog_chase_squad: backup dispatch and the rolling box.
local S = require("modfile")("lua/ge/extensions/pog/chase/squad.lua")

-- Three units around a 15 m/s suspect: A behind, B behind-left, C further back. Not formed yet.
local function units(over)
  local list = {
    { id = 1, along = -15, lateral = 0, dist = 15 },
    { id = 2, along = -25, lateral = 3, dist = 25 },
    { id = 3, along = -40, lateral = 0, dist = 40 },
  }
  for id, u in pairs(over or {}) do
    for k, v in pairs(u) do list[id][k] = v end
  end
  return list
end

-- The box slots filled: 1 lead, 2 side (left), 3 rear.
local FORMED = { [1] = { along = 8, lateral = 0.2, dist = 8 }, [2] = { along = 1, lateral = 2.6, dist = 3 },
  [3] = { along = -9, lateral = -0.3, dist = 9 } }

local function inp(over)
  local base = { t = 0, dt = 0.1, enabled = true, heatLevel = 2, pursuitAge = 20, suspectSpeed = 15,
    suspectOffroad = false, straightAhead = true, pitActive = false, units = units() }
  for k, v in pairs(over or {}) do base[k] = v end
  return base
end

describe("rolling box and an armed suspect", function()
  it("is not set up while officers stand off from an armed suspect, and is broken off when that starts", function()
    local sq = S.new()
    expect(S.box(sq, inp({ standOff = true })).phase).toBeNil()
    expect(S.status(sq).blocker).toBe("armed")
    sq = S.new()
    expect(S.box(sq, inp()).phase).toBe("form")
    local box = S.box(sq, inp({ t = 1, standOff = true }))
    expect(box.phase).toBeNil()
    expect(box.ended).toBe("armed")
  end)

  it("is set up around a suspect who has been shooting when officers do not stand off", function()
    expect(S.box(S.new(), inp({ violent = true })).phase).toBe("form")
  end)
end)

describe("pog_chase_squad", function()
  describe("backup dispatch", function()
    it("calls backup for a serious pursuit, keeps it through lost and search, none otherwise", function()
      local sq = S.new()
      expect(S.backupsWanted(sq, { state = "pursuit", heatLevel = 1, pursuitAge = 10 })).toBe(0)
      expect(S.backupsWanted(sq, { state = "pursuit", heatLevel = 2, pursuitAge = 10 })).toBe(2)
      expect(S.backupsWanted(sq, { state = "pursuit", heatLevel = 1, pursuitAge = 31 })).toBe(2)
      expect(S.backupsWanted(sq, { state = "search", heatLevel = 3 })).toBe(2)
      expect(S.backupsWanted(sq, { state = "stop", heatLevel = 3 })).toBe(0)
      expect(S.backupsWanted(sq, { state = "clear", heatLevel = 3 })).toBe(0)
      expect(S.backupsWanted(sq, { state = "pursuit", heatLevel = 3, maxBackups = 1 })).toBe(1)
      -- an armed suspect: at once, one more than the cap, but still only in an active chase
      expect(S.backupsWanted(sq, { state = "pursuit", heatLevel = 0, pursuitAge = 0, violent = true })).toBe(3)
      expect(S.backupsWanted(sq, { state = "lost", maxBackups = 1, violent = true })).toBe(2)
      expect(S.backupsWanted(sq, { state = "patrol", heatLevel = 5, violent = true })).toBe(0)
    end)
  end)

  describe("rolling box", function()
    it("assigns lead, side and rear by position", function()
      local sq = S.new()
      local b = S.box(sq, inp())
      expect(b.started).toBe(true)
      expect(b.phase).toBe("form")
      expect(b.roles[1].role).toBe("lead")
      expect(b.roles[2].role).toBe("side")
      expect(b.roles[2].side).toBe("left")
      expect(b.roles[3].role).toBe("rear")
      expect(S.roleOf(sq, 3).role).toBe("rear")
    end)

    it("waits for every slot, squeezes, and pins a suspect that stops", function()
      local sq = S.new()
      S.box(sq, inp())
      local b = S.box(sq, inp({ t = 1, units = units({ [1] = FORMED[1], [2] = FORMED[2] }) }))
      expect(b.phase).toBe("form") -- rear not in its slot yet
      local t = 1
      for _ = 1, 9 do
        t = t + 0.1
        b = S.box(sq, inp({ t = t, units = units(FORMED) }))
      end
      expect(b.phase).toBe("form") -- 0.9 s held
      b = S.box(sq, inp({ t = t + 0.1, units = units(FORMED) }))
      expect(b.phase).toBe("squeeze")
      expect(b.changed).toBe(true)
      t = t + 0.1
      for _ = 1, 10 do
        t = t + 0.1
        b = S.box(sq, inp({ t = t, suspectSpeed = 0.5, units = units(FORMED) }))
      end
      expect(b.phase).toBe("pinned")
      expect(S.status(sq).phase).toBe("pinned")
    end)

    it("does not start when it would not be safe or possible", function()
      local blocked = {
        { enabled = false }, { heatLevel = 1, pursuitAge = 10 }, { suspectSpeed = 2 }, { suspectSpeed = 25 },
        { suspectOffroad = true }, { straightAhead = false }, { pitActive = true },
        { units = units({ [3] = { dist = 80 } }) }, { units = { { id = 1, along = -5, lateral = 0, dist = 5 } } },
      }
      for _, over in ipairs(blocked) do
        local sq = S.new()
        expect(S.box(sq, inp(over)).phase).toBeNil()
      end
      expect(S.box(S.new(), inp({ heatLevel = 0, pursuitAge = 50 })).phase).toBe("form")
    end)

    it("breaks off on danger, a lost unit, timeouts or a break-out, then cools down", function()
      local cases = {
        { over = { suspectSpeed = 30 }, why = "too fast" },
        { over = { suspectOffroad = true }, why = "off-road" },
        { over = { units = units({ [3] = { id = 9 } }) }, why = "unit lost" },
        { over = { enabled = false }, why = "disabled" },
        { over = { driverAbort = true }, why = "driver abort" },
        { over = { t = 31 }, why = "form timeout" },
      }
      for _, case in ipairs(cases) do
        local sq = S.new()
        S.box(sq, inp())
        local x = inp(case.over)
        x.t = x.t ~= 0 and x.t or 1
        local b = S.box(sq, x)
        expect(b.ended).toBe(case.why)
        expect(b.phase).toBeNil()
        expect(sq.lastResult).toBe(case.why)
      end
      -- pinned, then the suspect drives off
      local sq = S.new()
      S.box(sq, inp())
      sq.box.phase = "pinned"
      expect(S.box(sq, inp({ t = 2, suspectSpeed = 6, units = units(FORMED) })).ended).toBe("broke out")
      -- cooldown, then a second and last attempt
      expect(S.box(sq, inp({ t = 20 })).phase).toBeNil()
      expect(S.status(sq).blocker).toBe("cooldown")
      expect(S.box(sq, inp({ t = 33 })).started).toBe(true)
      S.box(sq, inp({ t = 34, suspectSpeed = 30 }))
      expect(S.box(sq, inp({ t = 80 })).phase).toBeNil()
      expect(S.status(sq).blocker).toBe("attempts used")
    end)

    it("gives up a squeeze that never stops the suspect", function()
      local sq = S.new()
      S.box(sq, inp())
      sq.box.phase, sq.box.since = "squeeze", 0
      expect(S.box(sq, inp({ t = 46, units = units(FORMED) })).ended).toBe("squeeze timeout")
    end)

    it("reset forgets the pursuit", function()
      local sq = S.new({ maxBackups = 3 })
      S.box(sq, inp())
      S.reset(sq)
      expect(sq.box).toBeNil()
      expect(sq.attempts).toBe(0)
      expect(S.backupsWanted(sq, { state = "pursuit", heatLevel = 3 })).toBe(3)
    end)
  end)
end)
