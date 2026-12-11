-- pog_lib/gun_mech: the guns' handling sounds (reloads, pump, dry fire, spent cases), real recordings.
local GM = require("pog_lib/gun_mech")
local Data = require("pog_lib/gun_mech_data")
local D = require("pog_lib/ballistics_data")

local function events(steps)
  local out = {}
  for i, s in ipairs(steps) do out[i] = s.event end
  return table.concat(out, ",")
end

describe("gun_mech", function()
  it("has a recorded set for every weapon, with a file on disk for every event", function()
    for _, id in ipairs(D.GUN_ORDER) do
      expect(GM.setOf(id) ~= nil).toBeTruthy()
    end
    for set, lens in pairs(Data.LENGTH) do
      for event, len in pairs(lens) do
        local file, l = GM.file(set, event)
        expect(file).toBe("/art/sound/pog/mech_" .. set .. "_" .. event .. ".ogg")
        expect(l).toBe(len)
        expect(len > 0.05 and len < 1.7).toBeTruthy()
        local f = io.open("mod" .. file, "rb")
        expect(f).toBeTruthy()
        if f then
          expect(f:read(4)).toBe("OggS")
          f:close()
        end
      end
      expect(GM.file(set, "dry") ~= nil).toBeTruthy() -- every gun clicks on an empty chamber
    end
    expect(GM.file("no such set", "dry")).toBeNil()
    expect(GM.setOf("no such gun")).toBeNil()
  end)

  it("knows how each gun works", function()
    expect(GM.kind(GM.setOf("glock"))).toBe("magazine")
    expect(GM.kind(GM.setOf("ar15"))).toBe("magazine")
    expect(GM.kind(GM.setOf("shotgun"))).toBe("pump")
    expect(GM.kind(GM.setOf("revolver"))).toBe("revolver")
    expect(GM.kind(GM.setOf("sawedoff"))).toBe("break")
    expect(GM.kind(GM.setOf("heavy"))).toBe("single")
  end)

  it("swaps magazines on a reload and racks the slide only after the gun ran dry", function()
    local set = GM.setOf("glock")
    expect(events(GM.reloadSteps(set, 1.2, 5, false))).toBe("out,insert")
    local steps = GM.reloadSteps(set, 1.2, 15, true)
    expect(events(steps)).toBe("out,insert,rack")
    for _, s in ipairs(steps) do expect(s.t >= 0 and s.t <= 1.2).toBeTruthy() end
    expect(steps[1].t < steps[2].t and steps[2].t < steps[3].t).toBeTruthy()
  end)

  it("loads a pump shotgun shell by shell and pumps it when it was empty", function()
    local set = GM.setOf("shotgun")
    expect(events(GM.reloadSteps(set, 2, 2, false))).toBe("load,load")
    expect(events(GM.reloadSteps(set, 2, 6, true))).toBe("load,load,load,load,load,load,pump")
    expect(#GM.reloadSteps(set, 2, 40, false)).toBe(GM.MAX_LOADS)
    local event, delay = GM.afterShot(set)
    expect(event).toBe("pump")
    expect(delay).toBe(GM.PUMP_AFTER_SHOT_S)
    expect(GM.afterShot(GM.setOf("glock"))).toBeNil()
  end)

  it("opens, loads and closes a revolver and a break-open shotgun", function()
    expect(events(GM.reloadSteps(GM.setOf("revolver"), 2.2, 5, true))).toBe("open,load,load,load,load,load,close")
    expect(events(GM.reloadSteps(GM.setOf("sawedoff"), 1.5, 2, true))).toBe("open,load,load,close")
  end)

  it("racks the gun when it is drawn", function()
    expect(GM.drawEvent(GM.setOf("glock"))).toBe("rack")
    expect(GM.drawEvent(GM.setOf("shotgun"))).toBe("pump")
    expect(GM.drawEvent(GM.setOf("revolver"))).toBe("close")
  end)

  it("drops the right spent case after a shot, none from a revolver until it is reloaded", function()
    expect(GM.caseAfterShot("glock")).toBe("brass_small")
    expect(GM.caseAfterShot("ak")).toBe("brass_large")
    expect(GM.caseAfterShot("shotgun")).toBe("shell")
    expect(GM.caseAfterShot("revolver")).toBeNil()
    expect(GM.caseAfterShot("no such gun")).toBeNil()
    local n, case = GM.casesOnReload("revolver", 3)
    expect(n).toBe(3)
    expect(case).toBe("brass_small")
    expect(GM.casesOnReload("revolver", 99)).toBe(D.weapon("revolver").magazine)
    expect(GM.casesOnReload("glock", 5)).toBe(0)
  end)
end)
