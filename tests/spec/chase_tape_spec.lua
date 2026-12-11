-- pog_lib/chase_tape: the chase recording format.

local Tape = require("pog_lib/chase_tape")
local json = require("json")

local function pose(x, y, vx)
  return { pos = { x = x, y = y, z = 0 }, dir = { x = 1, y = 0, z = 0 }, vel = { x = vx or 0, y = 0, z = 0 } }
end

local function addFrame(tape, t, px, units, chase)
  local p = pose(px, 0, 20)
  p.thr, p.brk, p.str, p.gear = 0.8, 0, -0.1, 3
  return Tape.frame(tape, t, { player = p, units = units or {}, chase = chase or { state = "pursuit", level = 2 } })
end

local function cop(id, x, role, extra)
  local u = pose(x, 3, 18)
  u.vehId, u.role, u.mode, u.callsign = id, role, "race", "Adam-" .. id
  for k, v in pairs(extra or {}) do u[k] = v end
  return u
end

describe("chase tape: recording", function()
  it("stores rows of numbers and the units in order of first appearance", function()
    local tape = Tape.new({ level = "west_coast_usa", hz = 5 })
    addFrame(tape, 10, 100, { cop(7, 60, "primary") })
    addFrame(tape, 10.2, 104, { cop(7, 64, "primary"), cop(9, 0, "secondary") })
    expect(#tape.frames).toBe(2)
    expect(#tape.units).toBe(2)
    expect(tape.units[1].vehId).toBe(7)
    expect(tape.units[2].key).toBe("u2")
    local row = tape.frames[2].p
    expect(#row).toBe(#Tape.PLAYER_COLS)
    expect(row[1]).toBe(104)
    expect(row[9]).toBe(0.8)  -- throttle
    expect(row[12]).toBe(3)   -- gear
    expect(tape.frames[2].u[2][1]).toBe(2) -- unit index first
    expect(tape.meta.startT).toBe(10)
  end)

  it("keeps discrete values as changes only", function()
    local tape = Tape.new({})
    addFrame(tape, 0, 0, { cop(7, -40, "primary") })
    addFrame(tape, 0.2, 4, { cop(7, -36, "primary") })
    addFrame(tape, 0.4, 8, { cop(7, -32, "cutoff") }, { state = "lost", level = 2 })
    local roles = Tape.changesOf(tape, "role", "u1")
    expect(#roles).toBe(2)
    expect(roles[2].value).toBe("cutoff")
    expect(Tape.valueAt(tape, "chase", "state", 0.3)).toBe("pursuit")
    expect(Tape.valueAt(tape, "chase", "state", 0.4)).toBe("lost")
    expect(Tape.valueAt(tape, "u1", "tactic", 0.4)).toBe(nil)
  end)

  it("rounds to centimetres and turns bad numbers into 0", function()
    local tape = Tape.new({})
    local p = pose(1.23456, 0 / 0, 1 / 0)
    Tape.frame(tape, 0, { player = p })
    expect(tape.frames[1].p[1]).toBe(1.23)
    expect(tape.frames[1].p[2]).toBe(0)
    expect(tape.frames[1].p[6]).toBe(0)
  end)

  it("stops at MAX_FRAMES and counts what it dropped", function()
    local tape = Tape.new({})
    local saved = Tape.MAX_FRAMES
    Tape.MAX_FRAMES = 3
    for i = 1, 5 do addFrame(tape, i, i) end
    Tape.MAX_FRAMES = saved
    expect(#tape.frames).toBe(3)
    expect(tape.meta.dropped).toBe(2)
  end)

  it("notes events and sums the chase up", function()
    local tape = Tape.new({})
    addFrame(tape, 0, 0, { cop(7, -40, "primary") })
    addFrame(tape, 5, 100, { cop(7, 60, "secondary") }, { state = "lost", level = 3 })
    Tape.event(tape, 2, "radio", "Adam-7: in pursuit")
    Tape.finish(tape, 5, { kind = "escape" }, {})
    local s = Tape.summary(tape)
    expect(s.durationS).toBe(5)
    expect(s.roleChanges["Adam-7"]).toBe(2)
    expect(table.concat(s.states, ",")).toBe("pursuit,lost")
    expect(s.outcome).toBe("escape")
    expect(tape.events[1][2]).toBe("radio")
    expect(tape.meta.frames).toBe(2)
  end)
end)

describe("chase tape: playback", function()
  it("interpolates the player and the units between samples", function()
    local tape = Tape.new({})
    addFrame(tape, 0, 0, { cop(7, -40, "primary") })
    addFrame(tape, 1, 20, { cop(7, -20, "primary") })
    local at = Tape.at(tape, 0.25)
    expect(at.player.pos.x).toBe(5)
    expect(at.units[1].pos.x).toBe(-35)
    expect(at.player.dir.x).toBe(1)
    expect(at.player.speed).toBe(20)
    expect(Tape.at(tape, -5).player.pos.x).toBe(0)  -- before the first sample
    expect(Tape.at(tape, 9).player.pos.x).toBe(20)  -- after the last
  end)

  it("takes a unit that is in only one of two samples from the nearer one", function()
    local tape = Tape.new({})
    addFrame(tape, 0, 0, { cop(7, -40, "primary") })
    addFrame(tape, 1, 20, { cop(7, -20, "primary"), cop(9, 100, "cutoff") })
    expect(Tape.at(tape, 0.2).units[2]).toBe(nil)
    expect(Tape.at(tape, 0.8).units[2].pos.x).toBe(100)
    local first, last = Tape.unitSpan(tape, 2)
    expect(first).toBe(1)
    expect(last).toBe(1)
  end)

  it("keeps the road near the path and gives it back as the game's graph", function()
    local list = {}
    for i = 0, 40 do
      list[#list + 1] = { name = "n" .. i, x = i * 100, y = 0, z = 1, radius = 5,
        links = { { to = "n" .. (i + 1), speedLimit = 20, drivability = 1, oneWay = false } } }
    end
    local road = Tape.roadNear(list, { { x = 0, y = 0 }, { x = 500, y = 0 } }, 400)
    expect(#road).toBe(10) -- x = 0 .. 900
    local tape = Tape.new({})
    tape.road = road
    local g = Tape.roadGraph(tape)
    expect(g.n3.pos.x).toBe(300)
    expect(g.n3.radius).toBe(5)
    expect(g.n3.links.n4.speedLimit).toBe(20)
    expect(g.n3.links.n4.oneWay).toBe(false)
  end)
end)

describe("chase tape: files", function()
  it("survives a JSON round trip and validates", function()
    local tape = Tape.new({ level = "west_coast_usa", hz = 5, settings = { ["chase.maxBackups"] = 3 } })
    addFrame(tape, 0, 0, { cop(7, -40, "primary") })
    addFrame(tape, 0.2, 4, { cop(7, -36, "primary") })
    Tape.event(tape, 0.1, "mark", "MARK 1")
    Tape.finish(tape, 0.2, { kind = "arrest", reason = "stopped" }, {})
    local back = json.decode(json.encode(Tape.export(tape)))
    local ok, why = Tape.validate(back)
    expect(why).toBe(nil)
    expect(ok).toBe(true)
    expect(back._byVeh).toBe(nil)
    expect(Tape.at(back, 0.1).units[1].pos.x).toBe(-38)
    expect(back.meta.settings["chase.maxBackups"]).toBe(3)
  end)

  it("refuses what is not a tape", function()
    expect((Tape.validate({ format = "x" }))).toBe(false)
    local tape = Tape.new({})
    addFrame(tape, 1, 0)
    addFrame(tape, 2, 1)
    tape.frames[2].t = 0
    local ok, why = Tape.validate(tape)
    expect(ok).toBe(false)
    expect(why).toContain("back in time")
  end)
end)
