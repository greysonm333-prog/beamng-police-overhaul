local P = require("pog_lib/perf_log")

describe("perf log", function()
  it("averages frames since the last take and resets", function()
    local rec = P.new()
    expect(P.takeFrames(rec)).toBeNil()
    P.addFrame(rec, 1 / 60)
    P.addFrame(rec, 1 / 30)
    P.addFrame(rec, -1)
    local f = P.takeFrames(rec)
    expect(f.frames).toBe(2)
    expect(f.fps).toBeNear(40, 1e-6)
    expect(f.worstMs).toBeNear(1000 / 30, 1e-6)
    expect(P.takeFrames(rec)).toBeNil()
  end)

  it("keeps at most max samples", function()
    local rec = P.new({ max = 3 })
    for i = 1, 5 do P.add(rec, { t = i }) end
    expect(#rec.samples).toBe(3)
    expect(rec.samples[1].t).toBe(3)
  end)

  it("finds a frame-rate drop, memory growth and more cars over a long chase", function()
    local rec = P.new()
    for i = 0, 24 do
      P.add(rec, { t = i * 5, fps = 70 - i * 1.5, luaMB = 300 + i * 1, vehicles = 20 + math.floor(i / 4) })
    end
    local tr = P.trend(rec)
    expect(tr.durationS).toBe(120)
    expect(tr.fpsStart).toBeNear(68.5, 1e-6)
    expect(tr.fpsNow).toBeNear(35.5, 1e-6)
    expect(tr.luaMBPerMin).toBeNear(12, 1e-6)
    local hints = P.suspects(tr, { wrecks = 3, top = { { name = "chase.tick", avgMs = 2.5 } } })
    expect(#hints).toBe(5)
    expect(hints[1]).toContain("frame rate down 48%")
    expect(hints[2]).toContain("12 MB per minute")
    expect(hints[3]).toContain("5 more cars")
    expect(hints[4]).toContain("3 shot-out")
    expect(hints[5]).toContain("chase.tick costs 2.5 ms")
  end)

  it("stays quiet on a short or steady recording", function()
    local rec = P.new()
    P.add(rec, { t = 0, fps = 60, luaMB = 300 })
    expect(P.trend(rec)).toBeNil()
    P.add(rec, { t = 10, fps = 30, luaMB = 400 })
    expect(#P.suspects(P.trend(rec), {})).toBe(0) -- under 30 s
    expect(#P.suspects(nil, nil)).toBe(0)
  end)

  it("writes one readable log line", function()
    local line = P.line({ fps = 58.4, avgMs = 17.1, worstMs = 31, luaMB = 412.24, vehicles = 34, traffic = 28,
      police = 4, wrecks = 1, chase = "pursuit", level = 4, backups = 2, heli = "onStation", bullets = 0, holes = 12,
      top = { { name = "chase.tick", avgMs = 1.2 } } })
    expect(line).toBe("fps 58 (17.1 / 31.0 ms) | lua 412.2 MB | cars 34 (traffic 28, police 4, wrecks 1) | " ..
      "chase pursuit lvl 4 backups 2 | heli onStation | bullets 0 holes 12 | top chase.tick 1.20")
    expect(P.line({})).toBe("fps - (- / - ms) | lua - MB | cars - (traffic -, police -, wrecks -)")
  end)
end)
