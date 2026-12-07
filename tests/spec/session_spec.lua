local Session = require("modfile")("lua/ge/extensions/pog/spike/session.lua")

local function spikeWith(fn, info)
  return { spikeInfo = info or { description = "test" }, runSpike = fn }
end

describe("lifecycle", function()
  it("finishes with done and keeps checks and records", function()
    local s = Session.new("t", spikeWith(function(ctx)
      ctx.check("one", true)
      ctx.check("two", false, "why")
      ctx.record("speed", 12.5)
      ctx.finish()
    end))
    s:start()
    expect(s.finished).toBe(true)
    expect(s.result.status).toBe("done")
    expect(s.result.records.speed).toBe(12.5)
    expect(s:summary()).toEqual({ passed = 1, failed = 1, total = 2 })
  end)

  it("errors when the spike has no runSpike", function()
    local s = Session.new("t", {})
    expect(s:start()).toBe(false)
    expect(s.result.status).toBe("error")
  end)

  it("turns an error in runSpike into status error", function()
    local s = Session.new("t", spikeWith(function() error("kaboom") end))
    s:start()
    expect(s.result.status).toBe("error")
    expect(s.result.checks[1].name).toBe("uncaught error")
    expect(s.result.checks[1].detail).toContain("kaboom")
  end)

  it("times out", function()
    local s = Session.new("t", spikeWith(function() end), { timeout = 1 })
    s:start()
    s:step(0.6)
    expect(s.finished).toBe(false)
    s:step(0.6)
    expect(s.result.status).toBe("timeout")
  end)

  it("only the first finish counts and unknown statuses become done", function()
    local s = Session.new("t", spikeWith(function(ctx) ctx.finish("weird") ctx.finish("error") end))
    s:start()
    expect(s.result.status).toBe("done")
  end)
end)

describe("timers", function()
  it("after fires once at the right time", function()
    local fired = 0
    local s = Session.new("t", spikeWith(function(ctx) ctx.after(1, function() fired = fired + 1 end) end))
    s:start()
    s:step(0.5)
    expect(fired).toBe(0)
    s:step(0.5)
    expect(fired).toBe(1)
    s:step(5)
    expect(fired).toBe(1)
  end)

  it("every repeats until it returns false", function()
    local count = 0
    local s = Session.new("t", spikeWith(function(ctx)
      ctx.every(1, function()
        count = count + 1
        if count == 3 then return false end
      end)
    end))
    s:start()
    for _ = 1, 10 do s:step(1) end
    expect(count).toBe(3)
  end)

  it("onFrame receives dt and can be cancelled", function()
    local total = 0
    local cancel
    local s = Session.new("t", spikeWith(function(ctx)
      cancel = ctx.onFrame(function(dt) total = total + dt end)
    end))
    s:start()
    s:step(0.25)
    s:step(0.25)
    cancel()
    s:step(0.25)
    expect(total).toBeNear(0.5, 1e-9)
  end)

  it("an error inside a timer ends the session", function()
    local s = Session.new("t", spikeWith(function(ctx) ctx.after(0, function() error("late") end) end))
    s:start()
    s:step(0.1)
    expect(s.result.status).toBe("error")
  end)

  it("callbacks may schedule new timers", function()
    local order = {}
    local s = Session.new("t", spikeWith(function(ctx)
      ctx.after(1, function()
        order[#order + 1] = "a"
        ctx.after(1, function() order[#order + 1] = "b" ctx.finish() end)
      end)
    end))
    s:start()
    s:step(1)
    s:step(1)
    expect(order).toEqual({ "a", "b" })
    expect(s.result.status).toBe("done")
  end)
end)

describe("cleanup", function()
  it("runs onFinish hooks once, on any ending", function()
    local cleaned = 0
    local s = Session.new("t", spikeWith(function(ctx) ctx.onFinish(function() cleaned = cleaned + 1 end) end),
      { timeout = 1 })
    s:start()
    s:step(2)
    s:finish("aborted")
    expect(cleaned).toBe(1)
    expect(s.result.status).toBe("timeout")
  end)

  it("records a failed cleanup check when a hook errors", function()
    local s = Session.new("t", spikeWith(function(ctx) ctx.onFinish(function() error("stuck") end) ctx.finish() end))
    s:start()
    expect(s.result.checks[1].name).toBe("cleanup")
    expect(s.result.status).toBe("done")
  end)
end)

describe("sanitize", function()
  it("keeps plain values and nested tables", function()
    expect(Session.sanitize({ a = 1, b = { "x", true } })).toEqual({ a = 1, b = { "x", true } })
  end)

  it("turns non-finite numbers into strings", function()
    expect(Session.sanitize({ 0 / 0, math.huge, -math.huge })).toEqual({ "NaN", "Infinity", "-Infinity" })
  end)

  it("turns functions into placeholder text and breaks cycles", function()
    local t = { f = function() end }
    t.self = t
    local out = Session.sanitize(t)
    expect(out.f).toContain("<function")
    expect(out.self).toBe("<cycle>")
  end)

  it("converts vector-like userdata", function()
    local ud = newproxy(true)
    getmetatable(ud).__index = { x = 1, y = 2, z = 3 }
    expect(Session.sanitize(ud)).toEqual({ x = 1, y = 2, z = 3 })
  end)

  it("serializableResult is a copy", function()
    local s = Session.new("t", spikeWith(function(ctx) ctx.record("bad", 0 / 0) ctx.finish() end))
    s:start()
    expect(s:serializableResult().records.bad).toBe("NaN")
  end)
end)

describe("live log mirror", function()
  it("passes every log line to onLog as it happens", function()
    local lines = {}
    local s = Session.new("demo", spikeWith(function(ctx)
      ctx.log("hello")
      ctx.warn("careful")
    end), { onLog = function(level, msg) table.insert(lines, { level, msg }) end })
    s:start()
    expect(lines[1]).toEqual({ "I", "[demo 0.0s] start" })
    expect(lines[2]).toEqual({ "I", "[demo 0.0s] hello" })
    expect(lines[3]).toEqual({ "W", "[demo 0.0s] careful" })
  end)
end)
