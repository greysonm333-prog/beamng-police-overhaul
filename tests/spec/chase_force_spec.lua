-- pog_chase_force: the use-of-force ladder (holstered, drawn, free), rams, and what backup carries.
local Fo = require("modfile")("lua/ge/extensions/pog/chase/force.lua")

-- A car seen from above, heading +x unless `dir` says otherwise.
local function car(x, y, vx, vy, over)
  local c = { pos = { x = x, y = y }, vel = { x = vx or 0, y = vy or 0 }, dir = { x = 1, y = 0 }, length = 4.6,
    width = 1.9 }
  for k, v in pairs(over or {}) do c[k] = v end
  return c
end

local function step(fs, t, over)
  local inp = { t = t, enabled = true, active = true, heatLevel = 0, armed = false, threat = false }
  for k, v in pairs(over or {}) do inp[k] = v end
  return Fo.update(fs, inp)
end

describe("force ladder: rungs", function()
  it("stays holstered for traffic offenses and an ordinary chase", function()
    local fs = Fo.new()
    for lvl = 0, 2 do
      local f = step(fs, lvl, { heatLevel = lvl })
      expect(f.level).toBe(Fo.HOLSTERED)
      expect(f.name).toBe("holstered")
      expect(f.changed).toBe(false)
    end
  end)

  it("draws at heat level 3, for a suspect on record as armed, and after any ram", function()
    local fs = Fo.new()
    local f = step(fs, 0, { heatLevel = 3 })
    expect(f.level).toBe(Fo.DRAWN)
    expect(f.changed).toBe(true)
    expect(f.radio).toBe("forceDrawn")
    expect(step(Fo.new(), 0, { armed = true }).level).toBe(Fo.DRAWN)
    -- with no chase on (the record of an earlier one) nobody draws; at a stop of such a car they do
    expect(step(Fo.new(), 0, { heatLevel = 3, active = false }).level).toBe(Fo.HOLSTERED)
    expect(step(Fo.new(), 0, { armed = true, active = false }).level).toBe(Fo.HOLSTERED)
    expect(step(Fo.new(), 0, { armed = true, active = false, engaged = true }).level).toBe(Fo.DRAWN)
    expect(step(Fo.new(), 0, { heatLevel = 3, active = false, engaged = true }).level).toBe(Fo.DRAWN)
  end)

  it("clears officers to fire while the police perceive shots, and steps down a few seconds after", function()
    local fs = Fo.new()
    local f = step(fs, 0, { threat = true, armed = true })
    expect(f.level).toBe(Fo.FREE)
    expect(f.reason).toBe("shots")
    expect(f.radio).toBeNil() -- the units' own calls say it
    f = step(fs, 1, { armed = true })
    expect(f.level).toBe(Fo.FREE) -- not the same instant
    f = step(fs, 3.1, { armed = true })
    expect(f.level).toBe(Fo.DRAWN)
    expect(f.changed).toBe(true)
    expect(f.radio).toBe("forceHold")
    expect(f.reason).toBeNil()
  end)

  it("clears officers to fire at the heat level of the setting, in a live chase only", function()
    local fs = Fo.new()
    expect(step(fs, 0, { heatLevel = 4 }).level).toBe(Fo.DRAWN)
    local f = step(fs, 1, { heatLevel = 5 })
    expect(f.level).toBe(Fo.FREE)
    expect(f.reason).toBe("heat")
    expect(f.radio).toBe("forceFreeHeat")
    expect(step(Fo.new(), 0, { heatLevel = 5, active = false }).level).toBe(Fo.HOLSTERED)
    expect(step(Fo.new(), 0, { heatLevel = 4, freeLevel = 4 }).level).toBe(Fo.FREE)
    expect(step(Fo.new(), 0, { heatLevel = 5, freeLevel = Fo.NEVER_LEVEL }).level).toBe(Fo.DRAWN)
  end)

  it("does nothing while officers may not shoot at all", function()
    local fs = Fo.new()
    local f = step(fs, 0, { enabled = false, threat = true, heatLevel = 5, armed = true })
    expect(f.level).toBe(Fo.HOLSTERED)
    expect(Fo.loadout(fs, function() return 0.99 end).partner).toBe(false)
  end)

  it("resets with the record", function()
    local fs = Fo.new()
    step(fs, 0, { threat = true })
    Fo.reset(fs)
    expect(fs.level).toBe(0)
    expect(step(fs, 10).level).toBe(Fo.HOLSTERED)
    expect(Fo.status(fs).name).toBe("holstered")
  end)
end)

describe("force ladder: the chase is over", function()
  it("holsters at once when the suspect surrenders or is arrested (no hold-over while the guns come down)", function()
    local fs = Fo.new()
    expect(step(fs, 0, { heatLevel = 5 }).level).toBe(Fo.FREE)
    local f = step(fs, 0.5, { heatLevel = 5, active = false, engaged = false })
    expect(f.level).toBe(Fo.HOLSTERED)
    expect(f.radio).toBe(Fo.RADIO.hold)
  end)

  it("keeps the hold-over while the chase goes on", function()
    local fs = Fo.new()
    step(fs, 0, { heatLevel = 5 })
    expect(step(fs, 1, { heatLevel = 0 }).level).toBe(Fo.FREE)
  end)
end)

describe("force ladder: rams", function()
  local function rams(fs, t, suspect, units)
    return Fo.rams(fs, { t = t, dt = 0.1, suspect = suspect, units = units })
  end

  it("measures the room between two bodies", function()
    expect(Fo.bodyGap(car(0, 0), car(10, 0))).toBeNear(10 - 4.6, 1e-9)       -- nose to tail
    expect(Fo.bodyGap(car(0, 0), car(0, 3))).toBeNear(3 - 1.9, 1e-9)         -- side by side
    expect(Fo.bodyGap(car(0, 0), car(2, 0.5))).toBe(0)                        -- overlapping
    -- a car across the other's nose
    expect(Fo.bodyGap(car(0, 0), car(5, 0, 0, 0, { dir = { x = 0, y = 1 } }))).toBeNear(5 - 2.3 - 0.95, 1e-9)
  end)

  it("books the suspect driving into a stopped unit, hard above 20 mph", function()
    local fs = Fo.new()
    -- the suspect comes at a unit parked across the road at 12 m/s
    local unit = { id = 7, pos = { x = 20, y = 0 }, vel = { x = 0, y = 0 }, dir = { x = 0, y = 1 }, length = 5,
      width = 2 }
    local hit
    for i = 0, 20 do
      local x = 4 + i * 1.2
      local list = rams(fs, i * 0.1, car(x, 0, 12, 0), { unit })
      if #list > 0 then hit = list[1] break end
    end
    expect(hit ~= nil).toBe(true)
    expect(hit.id).toBe(7)
    expect(hit.speed).toBeNear(12, 0.01)
    expect(hit.hard).toBe(true)
    expect(Fo.status(fs).rams).toBe(1)
  end)

  it("judges the impact by the speed just before it", function()
    local fs = Fo.new()
    local unit = { id = 7, pos = { x = 20, y = 0 }, vel = { x = 0, y = 0 }, dir = { x = 1, y = 0 }, length = 5,
      width = 2 }
    rams(fs, 0, car(13, 0, 10, 0), { unit })                     -- 2.2 m apart, closing at 10 m/s
    local list = rams(fs, 0.1, car(15.1, 0, 1, 0), { unit })     -- touching, the impact took the speed off
    expect(#list).toBe(1)
    expect(list[1].speed).toBeNear(10, 1e-9)
  end)

  it("does not blame the suspect for a unit that drives into it, or for a police manoeuvre", function()
    local fs = Fo.new()
    -- a unit rear-ends the suspect: both move +x, the unit faster
    local behind = { id = 1, pos = { x = -4.9, y = 0 }, vel = { x = 25, y = 0 }, dir = { x = 1, y = 0 }, length = 5,
      width = 2 }
    expect(#rams(fs, 0, car(0, 0, 20, 0), { behind })).toBe(0)
    -- a PIT: the unit steers into the suspect's side
    local beside = { id = 2, pos = { x = 0, y = 2.0 }, vel = { x = 20, y = -4 }, dir = { x = 1, y = 0 }, length = 5,
      width = 2 }
    expect(#rams(fs, 1, car(0, 0, 20, 0), { beside })).toBe(0)
    -- the suspect swerves into a unit that is boxing it in: contact is the unit's job
    beside.vel, beside.expected = { x = 20, y = 0 }, true
    expect(#rams(fs, 2, car(0, 0, 20, 5), { beside })).toBe(0)
    -- the same swerve into a unit that is just driving beside it is a ram
    beside.expected = false
    local list = rams(fs, 3, car(0, 0, 20, 5), { beside })
    expect(#list).toBe(1)
    expect(list[1].hard).toBe(false)
  end)

  -- Greyson 2026-12-11: "even if the cop crashes into me, it counts it as a ram and jumps my wanted level up".
  it("does not blame the suspect for a unit that pulls out across its path", function()
    local fs = Fo.new()
    -- the unit crosses the road 6 m ahead at 8 m/s; the suspect at 25 m/s cannot stop
    local unit = { id = 3, pos = { x = 6, y = -1 }, vel = { x = 0, y = 8 }, dir = { x = 0, y = 1 }, length = 5,
      width = 2 }
    local n = 0
    for i = 0, 3 do
      unit.pos = { x = 6, y = -1 + 0.8 * i }
      n = n + #rams(fs, i * 0.1, car(-1 + 2.5 * i, 0, 25, 0), { unit })
    end
    expect(n).toBe(0)
  end)

  it("does not blame the suspect for a unit that drives head-on into it", function()
    local fs = Fo.new()
    local unit = { id = 4, pos = { x = 9, y = 0 }, vel = { x = -12, y = 0 }, dir = { x = -1, y = 0 }, length = 5,
      width = 2 }
    local n = 0
    for i = 0, 4 do
      unit.pos = { x = 9 - 1.2 * i, y = 0 }
      n = n + #rams(fs, i * 0.1, car(1.2 * i, 0, 12, 0), { unit })
    end
    expect(n).toBe(0)
  end)

  it("still books the suspect swerving into a unit that drives straight beside it", function()
    local fs = Fo.new()
    local beside = { id = 5, pos = { x = 0.5, y = 2.0 }, vel = { x = 20, y = 0 }, dir = { x = 1, y = 0 }, length = 5,
      width = 2 }
    expect(#rams(fs, 0, car(0, 0, 20, 6), { beside })).toBe(1)
  end)

  it("ignores rubbing below 7 mph and counts one long scrape once", function()
    local fs = Fo.new()
    local beside = { id = 2, pos = { x = 0, y = 2.0 }, vel = { x = 20, y = 0 }, dir = { x = 1, y = 0 }, length = 5,
      width = 2 }
    expect(#rams(fs, 0, car(0, 0, 20, 2), { beside })).toBe(0)
    local n = 0
    for i = 1, 20 do n = n + #rams(fs, i * 0.1, car(0, 0, 20, 5), { beside }) end
    expect(n).toBe(1)
    n = n + #rams(fs, 3.2, car(0, 0, 20, 5), { beside })
    expect(n).toBe(2)
  end)

  it("one hard ram clears officers to fire for a while; it takes two light ones", function()
    local fs = Fo.new()
    fs.rams[1], fs.rammed = { t = 0, hard = true }, 1
    local f = step(fs, 0.1)
    expect(f.level).toBe(Fo.FREE)
    expect(f.reason).toBe("ram")
    expect(f.radio).toBe("forceFreeRam")
    expect(step(fs, 24).level).toBe(Fo.FREE)
    expect(step(fs, 29).level).toBe(Fo.DRAWN) -- 25 s after the ram plus the step-down time: guns stay out
    local light = Fo.new()
    light.rams[1], light.rammed = { t = 0, hard = false }, 1
    expect(step(light, 0.1).level).toBe(Fo.DRAWN)
    light.rams[2], light.rammed = { t = 30, hard = false }, 2
    expect(step(light, 30.1).level).toBe(Fo.FREE)
    -- two light rams more than a minute apart do not add up
    local slow = Fo.new()
    slow.rams[1], slow.rams[2], slow.rammed = { t = 0, hard = false }, { t = 70, hard = false }, 2
    expect(step(slow, 70.1).level).toBe(Fo.DRAWN)
    -- the setting chase.forceOnRam off: a ram draws the guns, it does not clear them
    local off = Fo.new()
    off.rams[1], off.rammed = { t = 0, hard = true }, 1
    expect(step(off, 0.1, { ramForce = false }).level).toBe(Fo.DRAWN)
  end)
end)

describe("force ladder: what a unit carries", function()
  it("is a matter of chance before anyone has drawn", function()
    local fs = Fo.new()
    local kit = Fo.loadout(fs, function() return 0 end)
    expect(kit.partner).toBe(true)
    expect(kit.rifle).toBe(true)
    kit = Fo.loadout(fs, function() return 0.99 end)
    expect(kit.partner).toBe(false)
    expect(kit.rifle).toBe(false)
  end)

  it("backup arrives armed once guns are out: two officers and a rifle, for the rest of the record", function()
    local fs = Fo.new()
    step(fs, 0, { heatLevel = 3 })
    local kit = Fo.loadout(fs, function() return 0.99 end)
    expect(kit.partner).toBe(true)
    expect(kit.rifle).toBe(true)
    step(fs, 1, { heatLevel = 3, active = false }) -- the chase paused: holstered again
    expect(fs.level).toBe(Fo.HOLSTERED)
    expect(Fo.loadout(fs, function() return 0.99 end).partner).toBe(true)
  end)
end)
