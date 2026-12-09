-- pog_chase_contain: boxing in a slow or stopped car. Which way will it go, who blocks which end, who
-- pins a side, who holds cover; never a ram.
local Ct = require("modfile")("lua/ge/extensions/pog/chase/contain.lua")

local L, W = 4.6, 1.9      -- the suspect's size
local UL, UW = 4.8, 1.9    -- a police car's size

-- Suspect at the origin heading +x unless told otherwise; `v` = speed along its heading (m/s, - = reversing).
local function suspect(v, heading)
  local h = heading or 0
  local fx, fy = math.cos(h), math.sin(h)
  return { pos = { x = 0, y = 0, z = 0 }, dir = { x = fx, y = fy }, vel = { x = fx * (v or 0), y = fy * (v or 0) },
    length = L, width = W }
end

-- A police car at (along, lateral) in a suspect frame that points +x; heading in degrees relative to it.
local function unit(id, along, lateral, headingDeg, speed)
  local h = math.rad(headingDeg or 0)
  return { id = id, pos = { x = along, y = lateral or 0, z = 0 }, dir = { x = math.cos(h), y = math.sin(h) },
    speed = speed or 5, length = UL, width = UW }
end

local function input(t, s, units, extra)
  local inp = { t = t, dt = 0.1, enabled = true, pursuit = true, seen = true, suspect = s, units = units }
  for k, v in pairs(extra or {}) do inp[k] = v end
  return inp
end

-- Run the plan for `seconds` with fixed inputs (as the chase does at 10 Hz); returns the last plan.
local function settle(ct, s, units, extra, seconds, t0)
  local plan
  local t = t0 or 0
  for _ = 1, math.floor((seconds or 1.5) / 0.1 + 0.5) do
    t = t + 0.1
    plan = Ct.plan(ct, input(t, s, units, extra))
  end
  return plan, t
end

describe("which way a slow car will go", function()
  it("believes what the car is doing: rolling forward or rolling back", function()
    local ct = Ct.new()
    expect(Ct.predict(ct, { t = 0, vAlong = 2.0 }) >= 0.8).toBe(true)
    expect(Ct.predict(ct, { t = 0, vAlong = -1.5 }) <= 0.2).toBe(true)
  end)

  it("leans forward for a car that stands in the open", function()
    local p = Ct.predict(Ct.new(), { t = 0, vAlong = 0 })
    expect(p > 0.5 and p < 0.8).toBe(true)
  end)

  it("knows a wall: no way forward means reverse, no way back means forward", function()
    local ct = Ct.new()
    expect(Ct.predict(ct, { t = 0, vAlong = 0, roomAhead = 1.0 }) <= 0.2).toBe(true)
    expect(Ct.predict(ct, { t = 0, vAlong = 0, roomBehind = 1.5 }) >= 0.8).toBe(true)
    local both = Ct.predict(ct, { t = 0, vAlong = 0, roomAhead = 1.0, roomBehind = 1.0 })
    expect(both).toBeNear(0.5, 0.01)
  end)

  it("expects forward next from a car that has just backed up to make room", function()
    local ct = Ct.new()
    Ct.predict(ct, { t = 0, vAlong = -2.0 })
    local after = Ct.predict(ct, { t = 2, vAlong = 0 })
    local fresh = Ct.predict(Ct.new(), { t = 2, vAlong = 0 })
    expect(after > fresh).toBe(true)
    -- ... but not for ever
    expect(Ct.predict(ct, { t = 30, vAlong = 0 })).toBeNear(fresh, 1e-9)
  end)

  it("expects it to drive away from the police: forward when they are behind, back when they are ahead", function()
    local behind = Ct.predict(Ct.new(), { t = 0, vAlong = 0, unitsBehind = 2, unitsAhead = 0 })
    local ahead = Ct.predict(Ct.new(), { t = 0, vAlong = 0, unitsBehind = 0, unitsAhead = 1 })
    expect(behind > 0.7).toBe(true)
    expect(ahead < 0.5).toBe(true)
  end)
end)

describe("when a car gets boxed in", function()
  it("does not start while the car is fast, nor without a unit near it", function()
    local ct = Ct.new()
    expect(settle(ct, suspect(12), { unit(1, -15) }).active).toBe(false)
    expect(settle(ct, suspect(0), { unit(1, -150) }).active).toBe(false)
    expect(settle(ct, suspect(0), {}).active).toBe(false)
  end)

  it("starts once the car has been slow for a moment, and says so once", function()
    local ct = Ct.new()
    local first = Ct.plan(ct, input(0.1, suspect(1), { unit(1, -15) }))
    expect(first.active).toBe(false) -- a dab on the brakes is not a stop
    local started = false
    local plan
    for i = 2, 12 do
      plan = Ct.plan(ct, input(i * 0.1, suspect(1), { unit(1, -15) }))
      if plan.started then
        expect(started).toBe(false)
        started = true
      end
    end
    expect(started).toBe(true)
    expect(plan.active).toBe(true)
  end)

  it("ends when the car gets away, and remembers which way it went", function()
    local ct = Ct.new()
    local _, t = settle(ct, suspect(0), { unit(1, -15) })
    local plan = Ct.plan(ct, input(t + 0.1, suspect(-7), { unit(1, -15) }))
    expect(plan.active).toBe(false)
    expect(plan.ended).toBe("broke out")
    expect(next(plan.roles)).toBeNil()
    expect(ct.lastEscape).toBe("reverse")
  end)

  it("is off outside a pursuit, when switched off, during a rolling box or a PIT, or with the car unseen", function()
    for _, extra in ipairs({ { pursuit = false }, { enabled = false }, { boxActive = true }, { pitActive = true },
      { seen = false } }) do
      expect(settle(Ct.new(), suspect(0), { unit(1, -15) }, extra).active).toBe(false)
    end
  end)
end)

describe("after a PIT has spun the car", function()
  it("goes for it at once, while it is still sliding", function()
    local units = { unit("a", -12, 0), unit("b", -30, 2) }
    local plan = Ct.plan(Ct.new(), input(0.1, suspect(6), units))
    expect(plan.active).toBe(false)
    plan = Ct.plan(Ct.new(), input(0.1, suspect(6), units, { spun = true }))
    expect(plan.active).toBe(true)
    expect(plan.started).toBe(true)
    expect(plan.roles.a ~= nil).toBe(true)
  end)

  it("does not call a car that still slides broken out, but one that drives off", function()
    local ct = Ct.new()
    local units = { unit("a", -12, 0), unit("b", -30, 2) }
    local plan, t = settle(ct, suspect(7), units, { spun = true }, 1.0)
    expect(plan.active).toBe(true)
    plan = Ct.plan(ct, input(t + 0.1, suspect(11), units, { spun = true }))
    expect(plan.active).toBe(false)
    expect(plan.ended).toBe("broke out")
  end)

  it("goes back to the usual rule once the moment has passed", function()
    local ct = Ct.new()
    local units = { unit("a", -12, 0), unit("b", -30, 2) }
    local plan, t = settle(ct, suspect(7), units, { spun = true }, 1.0)
    expect(plan.active).toBe(true)
    plan = Ct.plan(ct, input(t + 0.1, suspect(7), units))
    expect(plan.ended).toBe("broke out")
    expect(Ct.plan(Ct.new(), input(0.1, suspect(9.5), units, { spun = true })).active).toBe(false)
  end)
end)

describe("who blocks where", function()
  it("one unit behind a car that will go forward: round it and across its nose", function()
    local plan = settle(Ct.new(), suspect(0.5), { unit(1, -20) })
    local r = plan.roles[1]
    expect(plan.escape).toBe("front")
    expect(r.slot).toBe("front")
    expect(r.command).toEqual({ mode = "boxLead", gap = 2, box = true, closing = 2.5, side = "left" })
  end)

  it("passes on the right when a wall is close on the left, and on the side it is already on", function()
    local wall = settle(Ct.new(), suspect(0.5), { unit(1, -20) }, { roomLeft = 1.5 })
    expect(wall.roles[1].command.side).toBe("right")
    local onRight = settle(Ct.new(), suspect(0.5), { unit(1, -20, -2.5) })
    expect(onRight.roles[1].command.side).toBe("right")
  end)

  it("one unit behind a car that can only reverse: straight up to its rear bumper, gently", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, -20) }, { roomAhead = 1.0 })
    expect(plan.escape).toBe("rear")
    expect(plan.roles[1].slot).toBe("rear")
    expect(plan.roles[1].command).toEqual({ mode = "follow", gap = 2, box = true, closing = 2.5 })
  end)

  it("two units: the nearer takes the end the car will go for, the other one the other end", function()
    local plan = settle(Ct.new(), suspect(0.5), { unit(1, -30), unit(2, -16) })
    expect(plan.roles[2].slot).toBe("front")
    expect(plan.roles[1].slot).toBe("rear")
  end)

  it("a third pins the driver's side, a fourth holds cover behind, off to one side", function()
    local plan = settle(Ct.new(), suspect(0.5), { unit(1, -16), unit(2, -24), unit(3, -32), unit(4, -45) })
    expect(plan.roles[1].slot).toBe("front")
    expect(plan.roles[2].slot).toBe("rear")
    expect(plan.roles[3].slot).toBe("left")
    expect(plan.roles[3].command.mode).toBe("holdBeside")
    expect(plan.roles[3].command.side).toBe("left")
    expect(plan.roles[3].command.along).toBeNear(L + 0.3, 1e-9) -- front bumpers level: its door will not open
    expect(plan.roles[4].slot).toBe("cover")
    expect(plan.roles[4].command.mode).toBe("follow")
    expect(plan.roles[4].command.gap).toBe(12)
    expect(math.abs(plan.roles[4].command.offset)).toBe(2.2)
  end)

  it("a fifth pins the other side, more hold cover", function()
    local plan = settle(Ct.new(), suspect(0.5),
      { unit(1, -16), unit(2, -24), unit(3, -32), unit(4, -45), unit(5, -50, 3), unit(6, -58) })
    expect(plan.roles[4].slot).toBe("cover")
    expect(plan.roles[5].slot).toBe("right")
    expect(plan.roles[6].slot).toBe("cover")
    expect(plan.roles[6].command.offset).toBe(-plan.roles[4].command.offset)
  end)

  it("pins the open side when a wall already covers the other one", function()
    local plan = settle(Ct.new(), suspect(0.5), { unit(1, -16), unit(2, -24), unit(3, -32) }, { roomLeft = 0.8 })
    expect(plan.roles[3].slot).toBe("right")
  end)

  it("leaves an end that a wall already blocks", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, -16), unit(2, -24) }, { roomAhead = 1.0 })
    expect(plan.roles[1].slot).toBe("rear")
    expect(plan.roles[2].slot).toBe("left")
  end)

  it("a unit too close behind to pull out takes the rear; the front goes to one with room", function()
    local plan = settle(Ct.new(), suspect(0.5), { unit(1, -8), unit(2, -30) })
    expect(plan.roles[1].slot).toBe("rear")
    expect(plan.roles[2].slot).toBe("front")
    local alone = settle(Ct.new(), suspect(0.5), { unit(1, -8) })
    expect(alone.roles[1].slot).toBe("rear")
  end)

  it("a unit still coming in fast brakes first: no slot until it can stop short of the car", function()
    local fast = settle(Ct.new(), suspect(0), { unit(1, -20, 0, 0, 25) })
    expect(fast.active).toBe(true)
    expect(fast.roles[1]).toBeNil()
    local slowed = settle(Ct.new(), suspect(0), { unit(1, -20, 0, 0, 8) })
    expect(slowed.roles[1].slot).toBe("front")
  end)

  it("works whichever way the car points", function()
    local s = suspect(0.5, math.pi / 2) -- heading +y
    local u = { id = 7, pos = { x = 0, y = -20, z = 0 }, dir = { x = 0, y = 1 }, speed = 5, length = UL, width = UW }
    local plan = settle(Ct.new(), s, { u })
    expect(plan.roles[7].slot).toBe("front")
  end)
end)

describe("units that come from the front or the side", function()
  it("a unit coming head-on stops nose to nose: a short straight road that ends at its bumper", function()
    local plan = settle(Ct.new(), suspect(0.5), { unit(1, 40, 0.5, 180, 12) })
    local r = plan.roles[1]
    expect(r.slot).toBe("nose")
    expect(r.command.mode).toBe("race")
    expect(r.command.pass).toBe(true)
    expect(r.command.speedCap).toBe(6)
    local flat = r.corridor
    expect(#flat % 6).toBe(0)
    expect(#flat >= 18).toBe(true)
    -- starts behind the unit, ends short of the suspect's nose (the car stops 2 m before the end of its road)
    expect(flat[1] > 40).toBe(true)
    local endX, endY = flat[#flat - 5], flat[#flat - 4]
    expect(endX).toBeNear(L / 2 + 0.5, 0.2)
    expect(math.abs(endY) < 0.3).toBe(true)
  end)

  it("once it is close it just stands there", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, 9, 0.2, 180, 1) })
    expect(plan.roles[1].slot).toBe("nose")
    expect(plan.roles[1].command).toEqual({ mode = "stop" })
  end)

  it("a head-on unit that is too fast to stop short of the nose brakes at once", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, 25, 0, 180, 22) })
    expect(plan.roles[1].slot).toBe("nose")
    expect(plan.roles[1].command).toEqual({ mode = "stop" })
  end)

  it("a unit arriving across the car's side stops where it is instead of driving into the door", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, 0, 14, -90, 6) })
    expect(plan.roles[1].slot).toBe("hold")
    expect(plan.roles[1].command).toEqual({ mode = "stop" })
  end)

  it("leaves units that are far off to the side to their own approach", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, -15), unit(2, 5, 45, -90, 10) })
    expect(plan.roles[2]).toBeNil()
  end)

  it("a head-on unit takes the front, so the one behind takes the rear", function()
    local plan = settle(Ct.new(), suspect(0.5), { unit(1, -20), unit(2, 35, 0, 180, 10) })
    expect(plan.roles[2].slot).toBe("nose")
    expect(plan.roles[1].slot).toBe("rear")
  end)
end)

describe("an armed suspect is not pinned while officers stand off (cautious armed response)", function()
  it("is boxed in like any other car when they do not stand off", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, -20), unit(2, -30), unit(3, -40) }, { violent = true })
    local slots = {}
    for id = 1, 3 do slots[plan.roles[id].slot] = true end
    expect(slots.front).toBe(true)
    expect(slots.rear).toBe(true)
  end)

  it("units hold cover well back and apart; nobody goes to the bumpers", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, -20), unit(2, -30), unit(3, -40) }, { standOff = true })
    local offsets = {}
    for id = 1, 3 do
      local r = plan.roles[id]
      expect(r.slot).toBe("cover")
      expect(r.command.mode).toBe("follow")
      expect(r.command.gap).toBe(22)
      offsets[#offsets + 1] = r.command.offset
    end
    table.sort(offsets)
    expect(offsets[1] < 0 and offsets[3] > 0).toBe(true)
  end)

  it("a unit in front of it stops where it is", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, 30, 0, 180, 8) }, { standOff = true })
    expect(plan.roles[1].slot).toBe("hold")
  end)
end)

describe("staying with a plan", function()
  it("does not swap two units' jobs from tick to tick as they move", function()
    local ct = Ct.new()
    local plan, t = settle(ct, suspect(0.5), { unit(1, -30), unit(2, -16) })
    expect(plan.roles[2].slot).toBe("front")
    -- unit 1 catches up beside unit 2: it would now be as cheap for the front, but the jobs stay
    plan = settle(ct, suspect(0.5), { unit(1, -14, 2.5), unit(2, -15) }, nil, 1.0, t)
    expect(plan.roles[2].slot).toBe("front")
    expect(plan.roles[1].slot).toBe("rear")
  end)

  it("a single unit still on its way changes ends when the car changes its mind", function()
    local ct = Ct.new()
    local plan, t = settle(ct, suspect(0.5), { unit(1, -25) })
    expect(plan.roles[1].slot).toBe("front")
    plan = settle(ct, suspect(-1.5), { unit(1, -22) }, nil, 0.5, t)
    expect(plan.escape).toBe("rear")
    expect(plan.roles[1].slot).toBe("rear")
  end)

  it("a unit already across the nose stays there even if the car now wants to reverse", function()
    local ct = Ct.new()
    local inFront = unit(1, L / 2 + 2 + UL / 2, 0.8, -15, 0)
    local plan, t = settle(ct, suspect(0.3), { inFront })
    expect(plan.roles[1].slot).toBe("front")
    plan = settle(ct, suspect(-1.5), { inFront }, nil, 0.5, t)
    expect(plan.roles[1].slot).toBe("front")
  end)
end)

describe("pinned", function()
  it("reports it once: both ends blocked and the car at rest for a moment", function()
    local ct = Ct.new()
    local units = { unit(1, L / 2 + 2 + UL / 2, 0.8, -15, 0), unit(2, -(L / 2 + 2 + UL / 2), 0, 0, 0) }
    local seen, t = 0, 0
    local plan
    for _ = 1, 40 do
      t = t + 0.1
      plan = Ct.plan(ct, input(t, suspect(0), units))
      if plan.pinnedNow then seen = seen + 1 end
    end
    expect(plan.pinned).toBe(true)
    expect(seen).toBe(1)
  end)

  it("a wall counts as a blocked end", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, -(L / 2 + 2 + UL / 2), 0, 0, 0) }, { roomAhead = 0.8 }, 4)
    expect(plan.pinned).toBe(true)
  end)

  it("is not pinned with an end open", function()
    local plan = settle(Ct.new(), suspect(0), { unit(1, -(L / 2 + 2 + UL / 2), 0, 0, 0) }, nil, 4)
    expect(plan.pinned).toBe(false)
  end)
end)

describe("status", function()
  it("lists who has which slot", function()
    local ct = Ct.new()
    settle(ct, suspect(0.5), { unit(1, -30), unit(2, -16) })
    local s = Ct.status(ct)
    expect(s.active).toBe(true)
    expect(s.escape).toBe("front")
    expect(s.slots[2]).toBe("front")
    expect(s.slots[1]).toBe("rear")
    expect(type(s.pForward)).toBe("number")
  end)
end)
