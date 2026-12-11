-- pog_chase_straggler: units left far behind go back to the pool.
local St = require("modfile")("lua/ge/extensions/pog/chase/straggler.lua")

-- Feed `id` from t0 to t1 every 0.5 s with distance f(t); returns the time it was released, or nil.
local function run(tr, id, t0, t1, f, hidden)
  for i = 0, math.floor((t1 - t0) / 0.5 + 0.5) do
    local t = t0 + i * 0.5
    if St.update(tr, id, t, f(t), hidden == nil and true or hidden(t)) then return t end
  end
  return nil
end

describe("chase straggler", function()
  it("sends back a unit far behind that keeps losing ground, after the window plus the wait", function()
    local tr = St.new()
    local t = run(tr, 1, 0, 60, function(s) return 400 + 5 * s end)
    expect(t ~= nil).toBe(true)
    expect(math.abs(t - (St.WINDOW_S + St.AFTER_S)) < 0.6).toBe(true)
  end)

  it("keeps a far unit that is closing in, and any unit inside the minimum distance", function()
    local tr = St.new()
    expect(run(tr, 1, 0, 120, function(s) return 900 - 3 * s end)).toBe(nil) -- 30 m closer per 10 s
    expect(run(tr, 2, 0, 120, function(s) return 300 + 0.4 * s end)).toBe(nil) -- never past 350 m
  end)

  it("counts a unit that holds the same gap far behind as losing", function()
    local tr = St.new()
    expect(run(tr, 1, 0, 60, function() return 500 end) ~= nil).toBe(true)
  end)

  it("waits until the player cannot see the car", function()
    local tr = St.new()
    local t = run(tr, 1, 0, 80, function(s) return 400 + 5 * s end, function(s) return s >= 40 end)
    expect(t).toBe(40)
  end)

  it("starts the wait over when the unit closes in again", function()
    local tr = St.new()
    expect(run(tr, 1, 0, 18, function(s) return 400 + 5 * s end)).toBe(nil)
    expect(St.losingFor(tr, 1, 18) ~= nil).toBe(true)
    -- closes in at 6 m/s: recognised within a few seconds, before the wait runs out
    expect(run(tr, 1, 18.5, 30, function(s) return 490 - 6 * (s - 18) end)).toBe(nil)
    expect(St.losingFor(tr, 1, 30)).toBe(nil)
  end)

  it("forgets a unit, so it starts from scratch", function()
    local tr = St.new()
    run(tr, 1, 0, 20, function(s) return 400 + 5 * s end)
    St.forget(tr, 1)
    expect(St.losingFor(tr, 1, 20)).toBe(nil)
    expect(St.update(tr, 1, 21, 600, true)).toBe(false)
  end)
end)
