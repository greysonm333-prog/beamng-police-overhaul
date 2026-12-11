-- pog_chase_command: roles for every unit from the shared picture.
local C = require("modfile")("lua/ge/extensions/pog/chase/command.lua")

local function opt(node, x, reachable)
  return { node = node, x = x, y = 0, reachable = reachable ~= false }
end

local function roleOf(roles, id) return roles[id] and roles[id].role end

describe("pog_chase_command", function()
  describe("pursuit", function()
    it("makes the closest unit primary and the others follow it in a chain when nothing can be cut off", function()
      local cmd = C.new()
      local roles = C.assign(cmd, { t = 0, state = "pursuit",
        units = { { id = 3, dist = 90 }, { id = 1, dist = 20 }, { id = 2, dist = 50 } } })
      expect(roleOf(roles, 1)).toBe("primary")
      expect(roles[2].role).toBe("secondary")
      expect(roles[2].followId).toBe(1)
      expect(roles[3].followId).toBe(2) -- following the car ahead of it, not the suspect
    end)

    it("sends each other unit to a different route it can reach first, spaced apart", function()
      local cmd = C.new()
      local options = {
        [2] = { opt("a1", 300), opt("b1", 200) },
        [3] = { opt("a1", 300), opt("b1", 200), opt("c1", 220) }, -- c1 is 20 m from b1: too close
      }
      local roles = C.assign(cmd, { t = 0, state = "pursuit", options = options,
        units = { { id = 1, dist = 20 }, { id = 2, dist = 150 }, { id = 3, dist = 300 } } })
      expect(roleOf(roles, 1)).toBe("primary")
      expect(roles[2].role).toBe("cutoff")
      expect(roles[2].node).toBe("a1")
      expect(roles[3].role).toBe("cutoff")
      expect(roles[3].node).toBe("b1")
    end)

    it("does not cut off a route it cannot reach in time", function()
      local roles = C.assign(C.new(), { t = 0, state = "pursuit",
        options = { [2] = { opt("a1", 300, false) } },
        units = { { id = 1, dist = 20 }, { id = 2, dist = 150 } } })
      expect(roles[2].role).toBe("secondary")
    end)

    it("keeps a cutoff on its node while it stays valid, and joins the chase once it meets the suspect", function()
      local cmd = C.new()
      local options = { [2] = { opt("a1", 300) } }
      C.assign(cmd, { t = 0, state = "pursuit", options = options,
        units = { { id = 1, dist = 20 }, { id = 2, dist = 150 } } })
      -- the intercept is no longer reachable, but the hold time keeps it for 2 s
      local roles = C.assign(cmd, { t = 1, state = "pursuit", options = { [2] = { opt("a1", 300, false) } },
        units = { { id = 1, dist = 20 }, { id = 2, dist = 140 } } })
      expect(roles[2].role).toBe("cutoff")
      roles = C.assign(cmd, { t = C.DEFAULTS.cutoffHoldS + 1, state = "pursuit",
        options = { [2] = { opt("a1", 300, false) } }, units = { { id = 1, dist = 20 }, { id = 2, dist = 120 } } })
      expect(roles[2].role).toBe("secondary")
      C.assign(cmd, { t = 20, state = "pursuit", options = options,
        units = { { id = 1, dist = 20 }, { id = 2, dist = 150 } } })
      roles = C.assign(cmd, { t = 21, state = "pursuit", options = options,
        units = { { id = 1, dist = 20 }, { id = 2, dist = 30 } } })
      expect(roles[2].role).toBe("secondary")
    end)

    -- In-game run 2026-12-11: 156 role changes in 73 s with five units (cutoff at DR677_15, 16, 17, 19 ... and back
    -- to secondary); every change handed the car to a new route.
    it("keeps a cutoff's node while the route's best node only moves a little up the road", function()
      local cmd = C.new()
      local units = { { id = 1, dist = 20 }, { id = 2, dist = 300 } }
      C.assign(cmd, { t = 0, state = "pursuit", options = { [2] = { opt("a1", 300) } }, units = units })
      local roles, changed
      for i = 1, 20 do -- the suspect drives on: the best node on that route moves 5 m every half second
        roles, changed = C.assign(cmd, { t = i * 0.5, state = "pursuit",
          options = { [2] = { opt("a" .. (i + 1), 300 + 5 * i) } }, units = units })
        expect(roles[2].role).toBe("cutoff")
        expect(roles[2].node).toBe("a1")
        expect(#changed).toBe(0)
      end
      roles = C.assign(cmd, { t = 11, state = "pursuit", options = { [2] = { opt("a30", 600) } }, units = units })
      expect(roles[2].node).toBe("a30") -- far up the road now: a new node on the same route
    end)

    it("does not flip a unit between cutoff and secondary while its intercept comes and goes", function()
      local cmd = C.new()
      local units = { { id = 1, dist = 20 }, { id = 2, dist = 300 } }
      local changes = 0
      for i = 0, 40 do
        local _, changed = C.assign(cmd, { t = i * 0.5, state = "pursuit",
          options = { [2] = { opt("a1", 300, i % 2 == 0) } }, units = units })
        changes = changes + #changed
      end
      expect(changes <= 5).toBe(true) -- it was a change every tick
    end)

    it("keeps the chain of followers when their distances swap back and forth", function()
      local cmd = C.new()
      local first = C.assign(cmd, { t = 0, state = "pursuit",
        units = { { id = 1, dist = 20 }, { id = 2, dist = 50 }, { id = 3, dist = 60 } } })
      expect(first[3].followId).toBe(2)
      for i = 1, 10 do
        local near, far = i % 2 == 0 and 2 or 3, i % 2 == 0 and 3 or 2
        local roles, changed = C.assign(cmd, { t = i * 0.5, state = "pursuit",
          units = { { id = 1, dist = 20 }, { id = near, dist = 50 }, { id = far, dist = 55 } } })
        expect(roles[2].followId).toBe(1)
        expect(roles[3].followId).toBe(2)
        expect(#changed).toBe(0)
      end
    end)

    it("switches primary only when another unit is much closer for a while", function()
      local cmd = C.new()
      C.assign(cmd, { t = 0, state = "pursuit", units = { { id = 1, dist = 70 }, { id = 2, dist = 80 } } })
      local roles = C.assign(cmd, { t = 1, state = "pursuit",
        units = { { id = 1, dist = 70 }, { id = 2, dist = 50 } } })
      expect(roleOf(roles, 1)).toBe("primary") -- closer, but not by enough
      roles = C.assign(cmd, { t = 2, state = "pursuit", units = { { id = 1, dist = 50 }, { id = 2, dist = 20 } } })
      expect(roleOf(roles, 1)).toBe("primary") -- the primary is within 60 m: it stays whoever is closer
      roles = C.assign(cmd, { t = 3, state = "pursuit", units = { { id = 1, dist = 90 }, { id = 2, dist = 30 } } })
      expect(roleOf(roles, 1)).toBe("primary") -- challenge starts
      roles = C.assign(cmd, { t = 6, state = "pursuit", units = { { id = 1, dist = 90 }, { id = 2, dist = 30 } } })
      expect(roleOf(roles, 1)).toBe("primary") -- (in-game run 2026-12-11: the primary changed every 1-3 s)
      roles = C.assign(cmd, { t = 3 + C.DEFAULTS.primarySwitchHoldS, state = "pursuit",
        units = { { id = 1, dist = 90 }, { id = 2, dist = 30 } } })
      expect(roleOf(roles, 2)).toBe("primary")
      expect(roles[1].followId).toBe(2)
      -- a primary that disappears is replaced at once
      roles = C.assign(cmd, { t = 20, state = "pursuit", units = { { id = 1, dist = 80 } } })
      expect(roleOf(roles, 1)).toBe("primary")
    end)
  end)

  -- In-game run 2026-12-11: 20 pursuit/lost flips in 25 minutes, and every one gave every unit a new role twice.
  describe("losing sight for a moment", function()
    local units = { { id = 1, dist = 30 }, { id = 2, dist = 60 }, { id = 3, dist = 90 } }

    it("keeps everyone's pursuit role for the first seconds out of sight", function()
      local cmd = C.new()
      C.assign(cmd, { t = 0, state = "pursuit", units = units })
      local roles, changed = C.assign(cmd, { t = 1, state = "lost", units = units })
      expect(#changed).toBe(0)
      expect(roles[1].role).toBe("primary")
      changed = select(2, C.assign(cmd, { t = 1 + C.DEFAULTS.lostHoldS - 0.1, state = "lost", units = units }))
      expect(#changed).toBe(0)
      roles = C.assign(cmd, { t = 1 + C.DEFAULTS.lostHoldS + 0.1, state = "lost", units = units })
      expect(roles[1].role).toBe("respond")
      expect(roles[3].role).toBe("respond")
    end)

    it("comes back to the same primary and the same chain after a longer loss", function()
      local cmd = C.new()
      C.assign(cmd, { t = 0, state = "pursuit", units = units })
      C.assign(cmd, { t = 1, state = "lost", units = units })
      C.assign(cmd, { t = 20, state = "lost", units = { { id = 1, dist = 80 }, { id = 2, dist = 70 },
        { id = 3, dist = 40 } } })
      local roles = C.assign(cmd, { t = 21, state = "pursuit", units = { { id = 1, dist = 80 }, { id = 2, dist = 70 },
        { id = 3, dist = 40 } } })
      expect(roles[1].role).toBe("primary")
      expect(roles[2].followId).toBe(1)
      expect(roles[3].followId).toBe(2)
    end)
  end)

  describe("lost and search", function()
    it("lost: the closest responds, others cut off routes out", function()
      local roles = C.assign(C.new(), { t = 0, state = "lost", options = { [2] = { opt("a1", 300) } },
        units = { { id = 1, dist = 50 }, { id = 2, dist = 200 }, { id = 3, dist = 250 } } })
      expect(roles[1].role).toBe("respond")
      expect(roles[2].role).toBe("cutoff")
      expect(roles[3].role).toBe("respond")
    end)

    it("search: the closest roams, the others hold different exits, nearest first, and stay posted", function()
      local cmd = C.new()
      local posts = { { node = "x1", x = 500, y = 0 }, { node = "x2", x = -500, y = 0 } }
      local roles, changed = C.assign(cmd, { t = 0, state = "search", posts = posts, units = {
        { id = 1, dist = 30, pos = { x = 0, y = 0 } }, { id = 2, dist = 300, pos = { x = -300, y = 0 } },
        { id = 3, dist = 400, pos = { x = 400, y = 0 } } } })
      expect(roles[1].role).toBe("search")
      expect(roles[2].node).toBe("x2")
      expect(roles[3].node).toBe("x1")
      expect(#changed).toBe(3)
      roles, changed = C.assign(cmd, { t = 1, state = "search", posts = { { node = "x9", x = 0, y = 0 } }, units = {
        { id = 1, dist = 30, pos = { x = 0, y = 0 } }, { id = 2, dist = 10, pos = { x = -300, y = 0 } },
        { id = 3, dist = 400, pos = { x = 400, y = 0 } } } })
      expect(roles[2].node).toBe("x2") -- posted units stay put
      expect(#changed).toBe(0)
    end)

    it("clears everything outside an active chase", function()
      local cmd = C.new()
      C.assign(cmd, { t = 0, state = "pursuit", units = { { id = 1, dist = 20 } } })
      local roles = C.assign(cmd, { t = 1, state = "clear", units = { { id = 1, dist = 20 } } })
      expect(next(roles)).toBeNil()
      expect(#C.status(cmd)).toBe(0)
    end)
  end)
end)
