local load = require("modfile")
local events = load("lua/ge/extensions/pog/core/events.lua")

local errors
before_each(function()
  events.clear()
  errors = {}
  _G.pog_core_log = { error = function(_, fmt, ...) errors[#errors + 1] = string.format(fmt, ...) end }
end)

describe("events", function()
  it("delivers payloads in subscription order", function()
    local seen = {}
    events.on("a", function(p) seen[#seen + 1] = "1:" .. p end)
    events.on("a", function(p) seen[#seen + 1] = "2:" .. p end)
    expect(events.emit("a", "x")).toBe(2)
    expect(seen).toEqual({ "1:x", "2:x" })
  end)

  it("returns 0 for an event nobody listens to", function()
    expect(events.emit("nobody", 1)).toBe(0)
  end)

  it("unsubscribes by token and by owner", function()
    local n = 0
    local t = events.on("a", function() n = n + 1 end, "pool")
    events.on("a", function() n = n + 10 end, "pool")
    events.on("a", function() n = n + 100 end, "drivers")
    expect(events.off(t)).toBe(true)
    expect(events.off(t)).toBe(false)
    expect(events.offOwner("pool")).toBe(1)
    events.emit("a")
    expect(n).toBe(100)
  end)

  it("delivers once() handlers a single time", function()
    local n = 0
    events.once("a", function() n = n + 1 end)
    events.emit("a"); events.emit("a")
    expect(n).toBe(1)
    expect(events.count("a")).toBe(0)
  end)

  it("isolates a failing handler and logs it", function()
    local reached = false
    events.on("a", function() error("bad handler") end, "pool")
    events.on("a", function() reached = true end)
    expect(events.emit("a")).toBe(2)
    expect(reached).toBe(true)
    expect(#errors).toBe(1)
    expect(errors[1]).toContain("bad handler")
    expect(events.stats().a.errors).toBe(1)
  end)

  it("applies subscriptions made during an emit from the next emit", function()
    local late = 0
    events.on("a", function()
      events.on("a", function() late = late + 1 end)
    end)
    events.emit("a")
    expect(late).toBe(0)
    events.emit("a")
    expect(late).toBe(1)
  end)

  it("skips a handler removed by an earlier handler in the same emit", function()
    local second = false
    local token
    events.on("a", function() events.off(token) end)
    token = events.on("a", function() second = true end)
    events.emit("a")
    expect(second).toBe(false)
  end)

  it("rejects bad arguments", function()
    expect(function() events.on("", function() end) end).toThrow()
    expect(function() events.on("a", "nope") end).toThrow()
  end)
end)
