local H = require("modfile")("lua/ge/extensions/pog/chase/heat.lua")

describe("heat", function()
  it("turns offenses into levels and books repeats only after a while", function()
    local h = H.new()
    expect(H.level(h)).toBe(0)
    expect(H.offense(h, "speeding", 0)).toBe(true)
    expect(H.level(h)).toBe(1)
    expect(H.offense(h, "speeding", 5)).toBe(false)
    expect(H.offense(h, "failToYield", 6)).toBe(true)
    expect(H.level(h)).toBe(2)
    H.offense(h, "evading", 30)
    expect(H.level(h)).toBe(3)
    expect(H.offense(h, "nonsense", 31)).toBe(false)
    expect(H.offenseLabels(h)).toEqual({ "speeding", "failure to yield", "evading police" })
  end)

  it("sets the level exactly for tests, up or down, and books it in the ledger", function()
    local h = H.new()
    expect(H.setLevel(h, 4, 1)).toBe(4)
    expect(h.points).toBe(H.LEVELS[4])
    expect(h.ledger[#h.ledger].label).toBe("test: set to level 4")
    expect(H.setLevel(h, 2, 2)).toBe(2)
    expect(H.setLevel(h, 0, 3)).toBe(0)
    expect(H.setLevel(h, 9, 4)).toBe(5)
    local n = #h.ledger
    expect(H.setLevel(h, 5, 5)).toBe(5)
    expect(#h.ledger).toBe(n) -- no change, no entry
  end)

  it("scores risk from speed over the limit, near misses and wrong way", function()
    local h = H.new()
    expect(H.riskSample(h, 0, { speed = 20, limit = 25 })).toBe(0)
    expect(H.riskSample(h, 0, { speed = 25 + H.SPEED_RISK_FULL, limit = 25 })).toBeNear(0.6, 1e-9)
    expect(H.riskSample(h, 1, { speed = 0, limit = 25, nearMiss = true })).toBeNear(H.NEAR_MISS_RISK, 1e-9)
    expect(H.riskSample(h, 2, { speed = 0, limit = 25 })).toBeNear(H.NEAR_MISS_RISK, 1e-9) -- still counts
    expect(H.riskSample(h, 10, { speed = 0, limit = 25 })).toBe(0)
    expect(H.riskSample(h, 10, { speed = 100, limit = 0, wrongWay = true, nearMiss = true, traffic = 1 })).toBe(1)
  end)

  it("smooths risk over time", function()
    local h = H.new()
    H.observeRisk(h, 0, { speed = 0, limit = 25 })
    local r = H.observeRisk(h, H.RISK_SMOOTHING_S, { speed = 25 + H.SPEED_RISK_FULL, limit = 25 })
    expect(r).toBeNear(0.6 * (1 - math.exp(-1)), 1e-9)
  end)

  -- Greyson 2026-12-11: "supervisor calls off low-level chases that get too risky. remove this or make it much more
  -- lenient". Only a level 1-2 chase that stays reckless (speed, near misses, wrong way) for 15 s is called off.
  it("calls off a low-level chase only when it stays extremely dangerous for three checks in a row", function()
    local h = H.new()
    H.offense(h, "speeding", 0)
    H.offense(h, "failToYield", 0) -- level 2
    for t = 0, 60, 0.5 do
      H.observeRisk(h, t, { speed = 60, limit = 20, nearMiss = true, wrongWay = true })
    end
    expect(H.supervisor(h, 60)).toBeNil() -- first call starts the clock
    expect(H.supervisor(h, 63)).toBeNil()
    expect(H.supervisor(h, 65).terminate).toBe(false) -- first strike
    expect(H.supervisor(h, 70).terminate).toBe(false) -- second
    local v = H.supervisor(h, 75)
    expect(v.terminate).toBe(true)
    expect(v.level).toBe(2)
    expect(v.reason).toContain("level 2")
  end)

  it("lets a low-level chase run flat out through traffic as long as there are no near misses or wrong way", function()
    local h = H.new()
    H.offense(h, "speeding", 0)
    H.offense(h, "failToYield", 0)
    for t = 0, 120, 0.5 do
      H.observeRisk(h, t, { speed = 70, limit = 15, traffic = 1 })
    end
    H.supervisor(h, 60)
    for t = 65, 120, 5 do expect(H.supervisor(h, t).terminate).toBe(false) end
  end)

  it("starts the count again when the chase calms down between checks", function()
    local h = H.new()
    H.offense(h, "speeding", 0)
    H.supervisor(h, 0)
    local function risky(t0, t1, wild)
      for t = t0, t1, 0.5 do
        H.observeRisk(h, t, { speed = wild and 60 or 20, limit = 20, nearMiss = wild, wrongWay = wild })
      end
    end
    risky(0, 30, true)
    expect(H.supervisor(h, 30).terminate).toBe(false)
    expect(H.supervisor(h, 35).terminate).toBe(false)
    risky(35, 60, false)
    expect(H.supervisor(h, 60).terminate).toBe(false)
    risky(60, 90, true)
    expect(H.supervisor(h, 90).terminate).toBe(false) -- a first strike again
  end)

  it("never calls off a chase at level 3 or more, nor when the call-off is switched off", function()
    local h = H.new()
    H.offense(h, "stolen", 0) -- level 3
    for t = 0, 60, 0.5 do
      H.observeRisk(h, t, { speed = 90, limit = 10, nearMiss = true, wrongWay = true, traffic = 1 })
    end
    H.supervisor(h, 0)
    for t = 5, 60, 5 do expect(H.supervisor(h, t).terminate).toBe(false) end
    local low = H.new()
    H.offense(low, "speeding", 0)
    for t = 0, 60, 0.5 do
      H.observeRisk(low, t, { speed = 90, limit = 10, nearMiss = true, wrongWay = true, traffic = 1 })
    end
    H.supervisor(low, 0, false)
    for t = 5, 60, 5 do expect(H.supervisor(low, t, false).terminate).toBe(false) end
  end)

  it("lets a serious chase continue at the same risk", function()
    local h = H.new()
    H.offense(h, "stolen", 0)
    H.offense(h, "ramPolice", 0)
    H.offense(h, "evading", 0)
    H.offense(h, "failToYield", 0) -- 30 points: level 5
    for t = 0, 60, 0.5 do
      H.observeRisk(h, t, { speed = 60, limit = 20, nearMiss = true, wrongWay = true })
    end
    H.supervisor(h, 60)
    expect(H.supervisor(h, 65).terminate).toBe(false)
  end)

  it("never calls off the pursuit of an armed suspect, and keeps that through new episodes", function()
    local h = H.new()
    H.offense(h, "speeding", 0)
    expect(h.violent).toBe(false)
    H.offense(h, "shotsFired", 0)
    expect(h.violent).toBe(true)
    expect(H.level(h)).toBe(3) -- 13 points
    H.offense(h, "shootingAtPolice", 0)
    expect(H.level(h)).toBe(5)
    for t = 0, 60, 0.5 do
      H.observeRisk(h, t, { speed = 90, limit = 10, nearMiss = true, wrongWay = true, traffic = 1 })
    end
    H.supervisor(h, 60)
    local v = H.supervisor(h, 65)
    expect(v.terminate).toBe(false)
    expect(v.violent).toBe(true)
    H.newEpisode(h)
    expect(h.violent).toBe(true)
    expect(H.offenseLabels(h)[2]).toBe("shots fired")
  end)

  it("has officers stand off from an armed suspect only under the cautious response", function()
    local h = H.new()
    expect(H.standsOff(h, "cautious")).toBe(false)
    H.offense(h, "shotsFired", 0)
    expect(H.standsOff(h, "cautious")).toBe(true)
    expect(H.standsOff(h, "aggressive")).toBe(false)
    expect(H.standsOff(h, nil)).toBe(false)
  end)

  it("starts a new episode with the record kept", function()
    local h = H.new()
    H.offense(h, "evading", 0)
    H.observeRisk(h, 0, { speed = 60, limit = 20 })
    H.newEpisode(h)
    expect(h.risk).toBe(0)
    expect(H.level(h) > 0).toBe(true)
  end)
end)
