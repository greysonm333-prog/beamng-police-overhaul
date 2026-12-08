-- pog_chase_shooting: when an officer may shoot back (use-of-force rules) and how well.
local F = require("modfile")("lua/ge/extensions/pog/chase/shooting.lua")

local STILL = { x = 0, y = 0, z = 0 }

-- Inputs for a justified shot at 20 m from a stopped car; `over` changes fields.
local function inp(t, over)
  local i = { t = t, dt = 0.1, enabled = true, mode = "realistic", lastThreatT = 0, sees = true, dist = 20,
    ownVel = STILL, targetSpeed = 0, lineClear = true, accuracy = 1, rand = function() return 0 end }
  for k, v in pairs(over or {}) do i[k] = v end
  return i
end

-- Run decisions at 10 Hz from t0 for `seconds`; returns the shots and the last decision.
local function run(o, t0, seconds, over)
  local shots, last = {}, nil
  for k = 1, math.floor(seconds * 10 + 0.5) do
    local t = t0 + k * 0.1
    local i = inp(t, over)
    if i.lastThreatT == "now" then i.lastThreatT = t end
    last = F.decide(o, i)
    if last.fire then shots[#shots + 1] = { t = t, d = last } end
  end
  return shots, last
end

describe("police shooting: use-of-force rules", function()
  it("never fires without a current threat: no shot perceived, or the last one too long ago", function()
    local o = F.newOfficer()
    local _, d = run(o, 0, 2, { lastThreatT = false })
    expect(d.reason).toBe("no threat")
    _, d = run(o, 30, 2, { lastThreatT = 0 }) -- 30 s after the last perceived shot
    expect(d.reason).toBe("no threat")
    expect(o.shots).toBe(0)
  end)

  it("holds without eyes on, out of range, or with someone in the line of fire", function()
    local o = F.newOfficer()
    expect(select(2, run(o, 0, 1, { sees = false })).reason).toBe("no sight")
    expect(select(2, run(o, 0, 1, { dist = 60 })).reason).toBe("too far")
    expect(select(2, run(o, 0, 1, { lineClear = false })).reason).toBe("crossfire")
    expect(o.shots).toBe(0)
  end)

  it("draws first, then fires controlled pairs with a pause between them", function()
    local o = F.newOfficer()
    local shots = run(o, 0, 5)
    expect(shots[1].t > 0.75).toBe(true) -- reaction time 0.8 s (rand 0)
    expect(shots[2].t - shots[1].t).toBeNear(0.3, 0.051)
    expect(shots[3].t - shots[2].t).toBeNear(1.2, 0.051)
    expect(#shots).toBe(6)
    expect(shots[1].d.weapon).toBe("pistol")
    expect(shots[1].d.spreadScale).toBeNear(2.0, 1e-9) -- stressed officer, still target
  end)

  it("in realistic mode only fires from a (nearly) stopped car, and keeps the gun up meanwhile", function()
    local o = F.newOfficer()
    local _, d = run(o, 0, 2, { ownVel = { x = 10, y = 0, z = 0 } })
    expect(d.reason).toBe("moving")
    local shots = run(o, 2, 0.3) -- stops: already drawn, fires at once
    expect(#shots).toBe(1)
  end)

  it("in action mode also fires on the move, with the car's motion opening the spread", function()
    local o = F.newOfficer()
    local shots = run(o, 0, 3, { mode = "action", ownVel = { x = 30, y = 0, z = 0 }, targetSpeed = 30 })
    expect(#shots > 0).toBe(true)
    local s = shots[#shots].d.spreadScale
    -- 2 (stress) x (1 + 1.5 x 30/40) moving x (1 + 1.5) target = 10.6, capped at 8
    expect(s).toBe(8)
  end)

  it("uses the patrol rifle beyond 25 m when the car has one, out to 150 m", function()
    local o = F.newOfficer({ rifle = true, sidearm = "pistol40" })
    expect(F.weaponFor(o, 10)).toBe("pistol40")
    expect(F.weaponFor(o, 40)).toBe("rifle")
    local shots = run(o, 0, 2, { dist = 120 })
    expect(shots[1].d.weapon).toBe("rifle")
    expect(select(2, run(F.newOfficer(), 0, 1, { dist = 120 })).reason).toBe("too far")
  end)

  it("shoots better with the accuracy setting, and is switched off as a whole", function()
    local o = F.newOfficer()
    local shots = run(o, 0, 2, { accuracy = 2 })
    expect(shots[1].d.spreadScale).toBeNear(1.0, 1e-9)
    expect(select(2, run(F.newOfficer(), 0, 2, { enabled = false })).reason).toBe("off")
  end)

  it("forgets the engagement on reset", function()
    local o = F.newOfficer()
    run(o, 0, 2)
    expect(o.engaged).toBe(true)
    F.reset(o)
    expect(o.engaged).toBe(false)
    expect(o.readyAt).toBeNil()
  end)
end)
