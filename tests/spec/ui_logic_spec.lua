local logic = require("modfile")("lua/ge/extensions/pog/spike/ui/logic.lua")

describe("speed helpers", function()
  it("computes speed from velocity components", function()
    expect(logic.speedFromVelocity(3, 4, 0)).toBeNear(5)
    expect(logic.speedFromVelocity(0, 0, -2)).toBeNear(2)
  end)

  it("treats missing or non-numeric components as zero", function()
    expect(logic.speedFromVelocity(nil, 4, "x")).toBeNear(4)
    expect(logic.speedFromVelocity()).toBe(0)
  end)

  it("converts m/s to km/h and mph", function()
    expect(logic.mpsToKmh(10)).toBeNear(36)
    expect(logic.mpsToMph(26.8224)).toBeNear(60, 1e-6)
    expect(logic.mpsToKmh(nil)).toBe(0)
  end)
end)

describe("buildPacket", function()
  it("builds a JSON-friendly packet with rounded values", function()
    local p = logic.buildPacket({
      seq = 7, t = 1.23456, remaining = 43.76, speedMps = 26.8224,
      state = "running", pingsReceived = 5, lastRttMs = 33.333,
    })
    expect(p).toEqual({
      v = logic.PACKET_VERSION, seq = 7, t = 1.23, remaining = 43.8, state = "running",
      speedOk = true, speedMps = 26.822, speedKmh = 96.6, speedMph = 60,
      pingsReceived = 5, lastRttMs = 33.3,
    })
  end)

  it("marks unknown speed and never sends nil numbers", function()
    local p = logic.buildPacket({ seq = 1 })
    expect(p.speedOk).toBe(false)
    expect(p.speedKmh).toBe(0)
    expect(p.lastRttMs).toBe(-1)
    expect(p.remaining).toBe(0)
    expect(p.state).toBe("running")
  end)

  it("clamps negative remaining time to zero", function()
    expect(logic.buildPacket({ remaining = -0.4 }).remaining).toBe(0)
  end)
end)

describe("kindName", function()
  it("names known kinds and flags unknown ones", function()
    expect(logic.kindName(logic.APP_KIND.vueBridge)).toBe("vueBridge")
    expect(logic.kindName(logic.APP_KIND.angular)).toBe("angular")
    expect(logic.kindName(99)).toBe("unknown(99)")
  end)
end)

describe("summarize", function()
  it("returns only a zero count for no data", function()
    expect(logic.summarize({})).toEqual({ count = 0 })
    expect(logic.summarize(nil)).toEqual({ count = 0 })
  end)

  it("computes nearest-rank percentiles, mean and stddev", function()
    local values = {}
    for i = 1, 20 do values[i] = i end
    local s = logic.summarize(values)
    expect(s.count).toBe(20)
    expect(s.min).toBe(1)
    expect(s.max).toBe(20)
    expect(s.mean).toBe(10.5)
    expect(s.p50).toBe(10)
    expect(s.p95).toBe(19)
    expect(s.stddev).toBeNear(5.8, 0.05)
  end)

  it("ignores non-numbers and handles a single value", function()
    local s = logic.summarize({ 12.34, "x" })
    expect(s.count).toBe(1)
    expect(s.p95).toBe(12.3)
    expect(s.stddev).toBe(0)
  end)
end)

describe("tracker", function()
  local K = logic.APP_KIND
  local t

  before_each(function()
    t = logic.newTracker({ history = 3 })
  end)

  it("measures the round trip of a matched ping in ms", function()
    t:markSent(1, 10.0)
    expect(t:onPing(K.vueBridge, 1, 10.05)).toBeNear(50, 1e-6)
    expect(t.lastRttMs).toBeNear(50, 1e-6)
    expect(t:pingsFor(K.vueBridge)).toBe(1)
  end)

  it("counts both apps answering one packet, but not one app answering twice", function()
    t:markSent(1, 0)
    expect(t:onPing(K.vueBridge, 1, 0.02)).toBeNear(20, 1e-6)
    expect(t:onPing(K.angular, 1, 0.04)).toBeNear(40, 1e-6)
    expect(t:onPing(K.angular, 1, 0.05)).toBeNil()
    expect(t.duplicates).toBe(1)
    expect(t:rttFor(K.vueBridge).mean).toBe(20)
    expect(t:rttFor(K.angular).mean).toBe(40)
    local r = t:report()
    expect(r.matched).toBe(2)
    expect(r.pings).toBe(3)
    expect(r.pingsByApp).toEqual({ vueBridge = 1, angular = 2 })
    expect(r.rttMsByApp.angular.count).toBe(1)
  end)

  it("ignores pings for unknown or forgotten packets", function()
    for seq = 1, 5 do t:markSent(seq, seq) end
    expect(t:onPing(K.angular, 1, 6)).toBeNil() -- forgotten (history 3)
    expect(t:onPing(K.angular, 42, 6)).toBeNil() -- never sent
    expect(t.unknownSeq).toBe(2)
    expect(t:onPing(K.angular, 5, 5.1)).toBeNear(100, 1e-6)
    expect(t.packetsSent).toBe(5)
  end)

  it("never reports a negative round trip", function()
    t:markSent(1, 5)
    expect(t:onPing(K.vueBridge, 1, 4)).toBe(0)
  end)

  it("computes the answer ratio from the app's first answered packet", function()
    t = logic.newTracker()
    for seq = 1, 10 do t:markSent(seq, seq) end
    expect(t:answerRatio(K.vueBridge, 10)).toBeNil()
    -- App opened at packet 6 and answered 6, 7, 9, 10 (lost 8).
    for _, seq in ipairs({ 6, 7, 9, 10 }) do t:onPing(K.vueBridge, seq, seq + 0.01) end
    expect(t:answerRatio(K.vueBridge, 10)).toBeNear(0.8, 1e-9)
    expect(t:answerRatio(K.vueBridge, 5)).toBeNil()
  end)
end)

describe("poll stats", function()
  local K = logic.APP_KIND

  it("accepts only plausible reported round trips", function()
    expect(logic.sanitizeReportedRtt(12.5)).toBe(12.5)
    expect(logic.sanitizeReportedRtt("8")).toBe(8)
    expect(logic.sanitizeReportedRtt(-1)).toBeNil()
    expect(logic.sanitizeReportedRtt(0 / 0)).toBeNil()
    expect(logic.sanitizeReportedRtt(logic.MAX_REPORTED_RTT_MS + 1)).toBeNil()
    expect(logic.sanitizeReportedRtt(nil)).toBeNil()
    expect(logic.sanitizeReportedRtt("x")).toBeNil()
  end)

  it("counts polls per app and keeps only valid round trips", function()
    local p = logic.newPollStats()
    expect(p:onPoll(K.vueBridge, 1, -1)).toBeNil() -- first poll has no previous round trip
    expect(p:onPoll(K.vueBridge, 2, 20)).toBe(20)
    expect(p:onPoll(K.vueBridge, 3, 40)).toBe(40)
    p:onPoll(K.angular, 7, "junk")
    expect(p:pollsFor(K.vueBridge)).toBe(3)
    expect(p:repliesFor(K.vueBridge)).toBe(2)
    expect(p:repliesFor(K.angular)).toBe(0)
    expect(p:pollsFor(K.vueWindow)).toBe(0)
    local r = p:report()
    expect(r.polls).toBe(4)
    expect(r.byApp.vueBridge.polls).toBe(3)
    expect(r.byApp.vueBridge.appCounter).toBe(3)
    expect(r.byApp.vueBridge.rttMs.mean).toBe(30)
    expect(r.byApp.angular.rttMs).toEqual({ count = 0 })
    expect(r.byApp.angular.appCounter).toBe(7)
  end)
end)
