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

describe("police shooting: is the suspect a threat right now", function()
  it("is one for 20 s after the last shot the police perceived, never without one", function()
    expect(F.threat(nil, 100)).toBe(false)
    expect(F.threat(100, 100)).toBe(true)
    expect(F.threat(100, 120)).toBe(true)
    expect(F.threat(100, 120.1)).toBe(false)
  end)
end)

describe("police shooting: fire discipline", function()
  it("does not shoot at a car that is driving away once the shooting has stopped for a few seconds", function()
    local o = F.newOfficer()
    -- it fired 8 s ago and now leaves at 20 m/s, the range opening at 18 m/s: chase it, do not shoot at it
    local shots, last = run(o, 8, 4, { targetSpeed = 20, rangeRate = 18 })
    expect(#shots).toBe(0)
    expect(last.reason).toBe("fleeing")
    -- still shooting while it leaves (a shot within the last moments): the threat is current
    shots = run(F.newOfficer(), 8, 4, { targetSpeed = 20, rangeRate = 18, lastThreatT = "now" })
    expect(#shots > 0).toBe(true)
    -- driving at the officers is no flight
    shots = run(F.newOfficer(), 8, 4, { targetSpeed = 20, rangeRate = -15 })
    expect(#shots > 0).toBe(true)
  end)

  it("reloads after a magazine", function()
    local o = F.newOfficer()
    local shots = run(o, 0, 120)
    expect(#shots > F.MAGAZINE.pistol).toBe(true)
    -- the gap after the last round of the first magazine is the reload, longer than any pause
    local gap = shots[F.MAGAZINE.pistol + 1].t - shots[F.MAGAZINE.pistol].t
    expect(gap >= F.RELOAD_S - 0.11).toBe(true)
    expect(o.reloads).toBe(math.floor(#shots / F.MAGAZINE.pistol))
  end)

  it("an officer who is not on the fire team keeps the gun up and covers", function()
    local o = F.newOfficer()
    local shots, last = run(o, 0, 5, { onTeam = false })
    expect(#shots).toBe(0)
    expect(last.reason).toBe("covering")
    -- called onto the team, the gun is already up: the first round comes without the draw
    local d = F.decide(o, inp(5.1, { onTeam = true }))
    expect(d.fire).toBe(true)
  end)
end)

describe("police shooting: who is on the fire team", function()
  local function c(id, dist, over)
    local e = { id = id, dist = dist, sees = true, speed = 0, range = 45, engaged = false }
    for k, v in pairs(over or {}) do e[k] = v end
    return e
  end

  it("the two nearest officers who could shoot", function()
    local team = F.fireTeam({ c(1, 30), c(2, 12), c(3, 20), c(4, 40) }, { mode = "realistic" })
    expect(team[2]).toBe(true)
    expect(team[3]).toBe(true)
    expect(team[1]).toBeNil()
    expect(team[4]).toBeNil()
  end)

  it("skips officers who cannot shoot anyway: no sight, out of range, still moving", function()
    local team = F.fireTeam({ c(1, 10, { sees = false }), c(2, 60), c(3, 15, { speed = 9 }), c(4, 30), c(5, 35) },
      { mode = "realistic" })
    expect(team[4]).toBe(true)
    expect(team[5]).toBe(true)
    expect(team[1] or team[2] or team[3]).toBeNil()
    -- on the move counts in action mode
    team = F.fireTeam({ c(3, 15, { speed = 9 }), c(4, 30), c(5, 35) }, { mode = "action" })
    expect(team[3]).toBe(true)
    expect(team[5]).toBeNil()
  end)

  it("keeps an officer who is already firing on the team when another comes a little closer", function()
    local team = F.fireTeam({ c(1, 20, { engaged = true }), c(2, 22, { engaged = true }), c(3, 18) },
      { mode = "realistic" })
    expect(team[1]).toBe(true)
    expect(team[2]).toBe(true)
    expect(team[3]).toBeNil()
  end)

  it("takes a size", function()
    local team = F.fireTeam({ c(1, 20), c(2, 22), c(3, 18) }, { mode = "realistic", size = 1 })
    expect(team[3]).toBe(true)
    expect(team[1] or team[2]).toBeNil()
  end)
end)
