local load = require("modfile")
local sched = load("lua/ge/extensions/pog/core/scheduler.lua")

local logged
local fakeTime = 0
before_each(function()
  sched.clear()
  logged = {}
  fakeTime = 0
  sched.setCostClock(function() return fakeTime end)
  _G.pog_core_log = {
    warn = function(_, fmt, ...) logged[#logged + 1] = "W " .. string.format(fmt, ...) end,
    error = function(_, fmt, ...) logged[#logged + 1] = "E " .. string.format(fmt, ...) end,
  }
end)

local function run(seconds, dt)
  local t = 0
  while t < seconds - 1e-9 do
    sched.update(dt)
    t = t + dt
  end
end

describe("every", function()
  it("runs at the requested rate", function()
    local n = 0
    sched.every("t", 10, function() n = n + 1 end, { phase = 0 })
    run(1, 1 / 100)
    expect(n >= 9 and n <= 11).toBe(true)
  end)

  it("runs at most once per frame and passes the real elapsed time", function()
    local dts = {}
    sched.every("t", 30, function(dt) dts[#dts + 1] = dt end, { phase = 0 })
    sched.update(0.5) -- one long frame: one run, no catch-up burst
    sched.update(0.01)
    sched.update(0.03)
    expect(#dts).toBe(2)
    expect(dts[1]).toBeNear(0.5, 1e-9)
    expect(dts[2]).toBeNear(0.04, 1e-9)
  end)

  it("spreads tasks with the same rate over different frames", function()
    local frames = {}
    for i = 1, 4 do
      sched.every("t" .. i, 1, function() frames[i] = sched.time() end)
    end
    run(2, 0.05)
    expect(frames[1] ~= frames[2] and frames[2] ~= frames[3] and frames[3] ~= frames[4]).toBe(true)
  end)

  it("stops a task that keeps failing", function()
    local h = sched.every("bad", 100, function() error("boom") end, { phase = 0 })
    run(0.2, 0.01)
    expect(sched.isScheduled(h)).toBe(false)
    expect(logged[#logged]).toContain("stopping task 'bad'")
  end)

  it("keeps a task that fails once then recovers", function()
    local calls = 0
    local h = sched.every("flaky", 100, function()
      calls = calls + 1
      if calls == 1 then error("once") end
    end, { phase = 0 })
    run(0.1, 0.01)
    expect(sched.isScheduled(h)).toBe(true)
  end)
end)

describe("after", function()
  it("runs once after the delay", function()
    local n = 0
    sched.after(0.25, function() n = n + 1 end)
    run(0.2, 0.05)
    expect(n).toBe(0)
    run(0.5, 0.05)
    expect(n).toBe(1)
    expect(sched.count()).toBe(0)
  end)

  it("nextFrame runs on the next update, not the current one", function()
    local order = {}
    sched.every("outer", 100, function()
      order[#order + 1] = "outer"
      if #order == 1 then
        sched.nextFrame(function() order[#order + 1] = "inner" end)
      end
    end, { phase = 0 })
    sched.update(0.01)
    expect(order).toEqual({ "outer" })
    sched.update(0.01)
    expect(order[2]).toBe("outer")
    expect(order[3]).toBe("inner")
  end)
end)

describe("cancel and stats", function()
  it("cancels by handle and owner", function()
    local n = 0
    local h = sched.every("a", 100, function() n = n + 1 end, { owner = "x", phase = 0 })
    sched.after(0.01, function() n = n + 100 end, { owner = "x" })
    expect(sched.cancel(h)).toBe(true)
    expect(sched.cancelOwner("x")).toBe(1)
    run(0.1, 0.01)
    expect(n).toBe(0)
  end)

  it("tracks cost and budget overruns, logging rarely", function()
    sched.every("slow", 100, function() fakeTime = fakeTime + 0.003 end, { budgetMs = 1, phase = 0 })
    run(0.1, 0.01)
    local s = sched.stats()[1]
    expect(s.name).toBe("slow")
    expect(s.maxMs).toBeNear(3, 1e-6)
    expect(s.overBudget).toBe(s.calls)
    local warnings = 0
    for _, l in ipairs(logged) do
      if l:sub(1, 1) == "W" then warnings = warnings + 1 end
    end
    expect(warnings).toBe(1)
  end)

  it("ignores negative or NaN dt", function()
    sched.update(-1)
    sched.update(0 / 0)
    expect(sched.time()).toBe(0)
  end)
end)

describe("stats after cancel", function()
  it("does not list a cancelled task even before the next update", function()
    local h = sched.every("gone", 10, function() end)
    sched.cancel(h)
    expect(#sched.stats()).toBe(0)
  end)
end)

describe("frame window (fps and our cost per frame)", function()
  it("counts frames, fps, the worst frame and frames slower than 30 fps", function()
    sched.frameWindow(true)
    for _ = 1, 50 do sched.update(1 / 50) end
    sched.update(0.1) -- one hitch
    local w = sched.frameWindow(true)
    expect(w.frames).toBe(51)
    expect(w.seconds).toBeNear(1.1, 1e-9)
    expect(w.fps).toBeNear(51 / 1.1, 1e-6)
    expect(w.worstMs).toBeNear(100, 1e-6)
    expect(w.slowFrames).toBe(1)
    expect(type(w.memKB)).toBe("number")
  end)

  it("adds up what our tasks cost per frame", function()
    sched.every("costly", 1000, function() fakeTime = fakeTime + 0.002 end, { phase = 0 })
    sched.every("cheap", 1000, function() fakeTime = fakeTime + 0.0005 end, { phase = 0 })
    sched.frameWindow(true)
    for _ = 1, 10 do sched.update(1 / 60) end
    local w = sched.frameWindow(false)
    expect(w.ourAvgMs).toBeNear(2.5, 1e-6)
    expect(w.ourMaxMs).toBeNear(2.5, 1e-6)
  end)

  it("starts a new window on reset", function()
    sched.frameWindow(true)
    sched.update(0.5)
    sched.frameWindow(true)
    sched.update(1 / 60)
    local w = sched.frameWindow(true)
    expect(w.frames).toBe(1)
    expect(w.worstMs).toBeNear(1000 / 60, 1e-6)
  end)

  it("reports an empty window without dividing by zero", function()
    sched.frameWindow(true)
    local w = sched.frameWindow(true)
    expect(w.frames).toBe(0)
    expect(w.fps).toBe(0)
    expect(w.ourAvgMs).toBe(0)
  end)
end)

describe("render tasks", function()
  local S = sched

  it("runs render tasks only from render(), every time, and never from update()", function()
    local n = 0
    local h = S.onRender("test.render", function() n = n + 1 end, { owner = "t" })
    S.update(0.1)
    S.update(5)
    expect(n).toBe(0)
    S.render()
    S.render()
    expect(n).toBe(2)
    expect(S.isScheduled(h)).toBe(true)
  end)

  it("stops a render task on cancel and cancelOwner", function()
    local n = 0
    local h = S.onRender("a", function() n = n + 1 end, { owner = "x" })
    S.onRender("b", function() n = n + 10 end, { owner = "y" })
    S.cancel(h)
    S.render()
    expect(n).toBe(10)
    S.cancelOwner("y")
    S.update(0)
    S.render()
    expect(n).toBe(10)
  end)

  it("drops a render task that keeps failing", function()
    local calls = 0
    S.onRender("bad", function() calls = calls + 1 error("boom") end)
    for _ = 1, S.MAX_CONSECUTIVE_ERRORS + 3 do S.render() end
    expect(calls).toBe(S.MAX_CONSECUTIVE_ERRORS)
  end)
end)
