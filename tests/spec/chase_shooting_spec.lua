-- pog_chase_shooting: one officer's trigger discipline (the ladder clears him, the marksman aims).
local F = require("modfile")("lua/ge/extensions/pog/chase/shooting.lua")

-- Inputs for a justified shot at 20 m from a stopped car, cleared because of shots; `over` changes fields.
local function inp(t, over)
  local i = { t = t, enabled = true, force = 2, reason = "shots", lastThreatT = 0, sees = true, dist = 20,
    ownSpeed = 0, targetSpeed = 0, lineClear = true, rand = function() return 0 end }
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

describe("police shooting: the ladder decides whether an officer may fire", function()
  it("keeps the gun holstered at rung 0 and holds fire with it drawn at rung 1", function()
    local o = F.newOfficer()
    local _, d = run(o, 0, 3, { force = 0 })
    expect(d.reason).toBe("holstered")
    expect(o.drawnSince).toBeNil()
    local shots
    shots, d = run(o, 3, 3, { force = 1 })
    expect(d.reason).toBe("hold fire")
    expect(#shots).toBe(0)
    expect(o.shots).toBe(0)
  end)

  it("gets on target sooner when the gun was already out", function()
    local cold = F.newOfficer()
    local first = run(cold, 0, 3)[1].t
    expect(first > 0.75).toBe(true)            -- from the holster: 0.8 s (rand 0)
    local ready = F.newOfficer()
    run(ready, 0, 2, { force = 1 })            -- two seconds at "drawn"
    first = run(ready, 2, 3)[1].t
    expect(first - 2 < 0.4).toBe(true)         -- 0.25 s
    expect(first - 2 > 0.2).toBe(true)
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
    expect(shots[1].d.lead).toBe(F.LEAD)
  end)

  it("an officer who may not fire on the move waits until his car has stopped, gun up", function()
    local o = F.newOfficer()
    local _, d = run(o, 0, 2, { ownSpeed = 10 })
    expect(d.reason).toBe("moving")
    local shots = run(o, 2, 0.3) -- stops: already on target, fires at once
    expect(#shots).toBe(1)
  end)

  it("an officer who may (the partner, or action mode) fires from the moving car", function()
    local o = F.newOfficer({ seat = "passenger" })
    expect(o.seat).toBe("passenger")
    local shots = run(o, 0, 3, { mobile = true, ownSpeed = 30, targetSpeed = 30 })
    expect(#shots > 0).toBe(true)
  end)

  it("holds with no position that bears on the suspect, and fires once he has one", function()
    local o = F.newOfficer()
    local shots, d = run(o, 0, 3, { canBear = false })
    expect(#shots).toBe(0)
    expect(d.reason).toBe("no angle")
    expect(F.decide(o, inp(3.1)).fire).toBe(true) -- the gun was up the whole time
  end)

  it("uses the patrol rifle beyond 25 m when the officer has one, out to 150 m", function()
    local o = F.newOfficer({ rifle = true, sidearm = "pistol40" })
    expect(F.weaponFor(o, 10)).toBe("pistol40")
    expect(F.weaponFor(o, 40)).toBe("rifle")
    local shots = run(o, 0, 2, { dist = 120 })
    expect(shots[1].d.weapon).toBe("rifle")
    expect(select(2, run(F.newOfficer(), 0, 1, { dist = 120 })).reason).toBe("too far")
  end)

  it("is switched off as a whole", function()
    expect(select(2, run(F.newOfficer(), 0, 2, { enabled = false })).reason).toBe("off")
  end)

  it("forgets the engagement on reset", function()
    local o = F.newOfficer()
    run(o, 0, 2)
    expect(o.engaged).toBe(true)
    F.reset(o)
    expect(o.engaged).toBe(false)
    expect(o.readyAt).toBeNil()
    expect(o.drawnSince).toBeNil()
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

  it("cleared because of a ram or the heat level, a car driving away is a target", function()
    for _, reason in ipairs({ "ram", "heat" }) do
      local shots = run(F.newOfficer(), 8, 4, { reason = reason, targetSpeed = 20, rangeRate = 18 })
      expect(#shots > 0).toBe(true)
    end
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
    local team = F.fireTeam({ c(1, 30), c(2, 12), c(3, 20), c(4, 40) })
    expect(team[2]).toBe(true)
    expect(team[3]).toBe(true)
    expect(team[1]).toBeNil()
    expect(team[4]).toBeNil()
  end)

  it("skips officers who cannot shoot anyway: no sight, out of range, no angle, still moving", function()
    local team = F.fireTeam({ c(1, 10, { sees = false }), c(2, 60), c(3, 15, { speed = 9 }), c(4, 30), c(5, 35),
      c(6, 5, { canBear = false }) })
    expect(team[4]).toBe(true)
    expect(team[5]).toBe(true)
    expect(team[1] or team[2] or team[3] or team[6]).toBeNil()
    -- an officer who may fire on the move counts while his car drives
    team = F.fireTeam({ c(3, 15, { speed = 9, mobile = true }), c(4, 30), c(5, 35) })
    expect(team[3]).toBe(true)
    expect(team[5]).toBeNil()
  end)

  it("keeps an officer who is already firing on the team when another comes a little closer", function()
    local team = F.fireTeam({ c(1, 20, { engaged = true }), c(2, 22, { engaged = true }), c(3, 18) })
    expect(team[1]).toBe(true)
    expect(team[2]).toBe(true)
    expect(team[3]).toBeNil()
  end)

  it("counts cars, not officers: the partner of a car on the team fires too", function()
    local team = F.fireTeam({ c("a:driver", 20, { group = "a" }), c("a:passenger", 21, { group = "a" }),
      c("b:driver", 25, { group = "b" }), c("c:driver", 30, { group = "c" }),
      c("c:passenger", 22, { group = "c", canBear = false }) })
    expect(team["a:driver"] and team["a:passenger"] and team["b:driver"]).toBe(true)
    expect(team["c:driver"] or team["c:passenger"]).toBeNil()
  end)

  it("takes a size", function()
    local team = F.fireTeam({ c(1, 20), c(2, 22), c(3, 18) }, { size = 1 })
    expect(team[3]).toBe(true)
    expect(team[1] or team[2]).toBeNil()
  end)
end)
