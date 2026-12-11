-- pog_chase_racing.pace: the log line that says why a unit is dropping back from the suspect.
local Fake = require("fake_engine")
local load = require("modfile")

local racing
before_each(function()
  Fake.uninstall()
  Fake.install()
  Fake.loadCore()
  racing = load("lua/ge/extensions/pog/chase/racing.lua")
end)

describe("pace", function()
  local function unit(mode)
    return { vehId = 7, applied = { mode = mode }, race = {} }
  end

  it("says nothing while the unit holds its distance", function()
    local u = unit("race")
    for t = 0, 30, 0.5 do
      expect(racing.pace(u, t, 20 + (t % 2), 30, 30, nil)).toBeNil()
    end
  end)

  it("reports a unit that loses ground, with what is driving it and what the driver asks for", function()
    local u = unit("race")
    u.race.kind = "road"
    local line
    for t = 0, 12, 0.5 do
      line = racing.pace(u, t, 20 + 8 * t, 35, 43, { throttle = 0.93, speedCmd = 40, gripScale = 0.8 }) or line
    end
    expect(line).toContain("unit 7 dropping back")
    expect(line).toContain("78 mph, suspect 96 mph")
    expect(line).toContain("race driver on a road corridor")
    expect(line).toContain("throttle 0.93")
    expect(line).toContain("wants 89 mph")
  end)

  it("names the game's AI and why the race driver is off", function()
    local u = unit("aiChase")
    u.race.reason, u.race.offUntil = "uTurn", 100
    local line
    for t = 0, 12, 0.5 do line = racing.pace(u, t, 20 + 8 * t, 20, 28, nil) or line end
    expect(line).toContain("the game's AI (aiChase; no race corridor: uTurn)")
  end)

  it("at most one line every few seconds, and none for a unit that is near", function()
    local u = unit("follow")
    local n = 0
    for t = 0, 12, 0.1 do
      if racing.pace(u, t, 20 + 8 * t, 20, 28, nil) then n = n + 1 end
    end
    expect(n <= 4).toBe(true)
    u = unit("follow")
    for t = 0, 3, 0.1 do
      expect(racing.pace(u, t, 5 + 8 * t, 20, 28, nil)).toBeNil() -- under 40 m: nothing to explain yet
    end
  end)
end)
