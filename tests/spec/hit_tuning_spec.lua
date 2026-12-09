-- pog_lib/hit_tuning: softer damage rules for the car the player drives when someone else shoots it.
local T = require("pog_lib/hit_tuning")

local function types(effects)
  local out = {}
  for i, e in ipairs(effects) do out[i] = e.type .. (e.kind and (":" .. e.kind) or "") end
  return out
end

describe("hit_tuning", function()
  it("leaves the effects alone without a profile and with the full profile", function()
    local effects = { { type = "breakBeam", beamCid = 7, kind = "fuelTank", storage = "mainTank" },
      { type = "engineDamage", device = "mainEngine", joules = 1000 } }
    expect(T.temper(effects, nil, {})).toBe(effects)
    expect(T.temper(effects, "full", {})).toBe(effects)
    expect(T.temper(effects, "no such profile", {})).toBe(effects)
  end)

  it("makes a tyre hit a slow leak that takes longer than on other cars", function()
    local out = T.temper({ { type = "puncture", wheelId = 2, diameter = 0.009 } }, "normal", {})
    expect(#out).toBe(1)
    expect(out[1].type).toBe("puncture")
    expect(out[1].wheelId).toBe(2)
    expect(out[1].leak).toBe("slow")
    expect(out[1].tauScale).toBe(T.PROFILES.normal.tireTauScale)
    expect(T.PROFILES.normal.tireTauScale >= 2).toBeTruthy()
    expect(T.PROFILES.light.tireTauScale > T.PROFILES.normal.tireTauScale).toBeTruthy()
  end)

  it("does not change the caller's effect tables", function()
    local e = { type = "puncture", wheelId = 2, diameter = 0.009 }
    T.temper({ e }, "normal", {})
    expect(e.leak).toBeNil()
    expect(e.tauScale).toBeNil()
  end)

  it("spares the radiator on the first hit and lets it leak on the second", function()
    local counters = {}
    local hit = { type = "deformBeam", beamCid = 11, kind = "radiator" }
    local first = T.temper({ hit }, "normal", counters)
    expect(types(first)).toEqual({ "spared:radiator" })
    expect(first[1].hits).toBe(1)
    expect(first[1].needed).toBe(2)
    local second = T.temper({ hit }, "normal", counters)
    expect(types(second)).toEqual({ "deformBeam:radiator" })
    expect(second[1].beamCid).toBe(11)
    -- once it leaks, later hits are passed on as they are
    expect(types(T.temper({ hit }, "normal", counters))).toEqual({ "deformBeam:radiator" })
  end)

  it("counts the radiator, the oil pan and the oil cooler separately", function()
    local counters = {}
    T.temper({ { type = "deformBeam", beamCid = 1, kind = "radiator" } }, "normal", counters)
    local out = T.temper({ { type = "deformBeam", beamCid = 2, kind = "oilPan" } }, "normal", counters)
    expect(types(out)).toEqual({ "spared:oilPan" })
  end)

  it("scales the damage an engine hit does", function()
    local out = T.temper({ { type = "engineDamage", device = "mainEngine", joules = 1000 } }, "normal", {})
    expect(out[1].type).toBe("engineDamage")
    expect(out[1].device).toBe("mainEngine")
    expect(out[1].joules).toBe(1000)
    expect(out[1].scale).toBe(T.PROFILES.normal.engineScale)
    expect(T.PROFILES.normal.engineScale < 0.5).toBeTruthy()
  end)

  it("turns a broken fuel tank into a slow leak that grows with each hole up to a cap", function()
    local counters = {}
    local hit = { type = "breakBeam", beamCid = 7, kind = "fuelTank", storage = "mainTank" }
    local p = T.PROFILES.normal
    local one = T.temper({ hit }, "normal", counters)
    expect(types(one)).toEqual({ "fuelLeak:fuelTank" })
    expect(one[1].storage).toBe("mainTank")
    expect(one[1].holes).toBe(1)
    expect(one[1].drainS).toBe(p.fuelDrainS)
    expect(p.fuelDrainS >= 300).toBeTruthy()      -- at least five minutes of fuel left after one hole
    local last
    for _ = 1, 10 do last = T.temper({ hit }, "normal", counters) end
    expect(last[1].holes).toBe(p.fuelMaxHoles)
    expect(last[1].drainS).toBeNear(p.fuelDrainS / p.fuelMaxHoles, 1e-9)
  end)

  it("keeps a tank without a known storage whole until enough hits, then breaks it the vanilla way", function()
    local counters = {}
    local hit = { type = "breakGroup", group = "fueltank_break", kind = "fuelTank" }
    local n = T.PROFILES.normal.fuelBreakHits
    for i = 1, n - 1 do
      local out = T.temper({ hit }, "normal", counters)
      expect(types(out)).toEqual({ "spared:fuelTank" })
      expect(out[1].hits).toBe(i)
    end
    expect(types(T.temper({ hit }, "normal", counters))).toEqual({ "breakGroup:fuelTank" })
  end)

  it("passes glass, lights, mirrors and dents through unchanged", function()
    local effects = {
      { type = "glassShatter", kind = "glass", pane = "door_FL", group = "door_FL" },
      { type = "glassCrack", kind = "windshield", pane = "ws", group = "ws", damage = 0.4 },
      { type = "deformGroup", group = "headlight_L", kind = "light" },
      { type = "breakGroup", group = "mirror_L", kind = "mirror" },
      { type = "dent", nodes = { 1, 2, 3 }, weights = { 0.3, 0.3, 0.4 }, kick = { x = 1, y = 0, z = 0 } },
    }
    local out = T.temper(effects, "normal", {})
    expect(#out).toBe(#effects)
    for i, e in ipairs(effects) do expect(out[i]).toBe(e) end
  end)

  it("two hits never stop the car: no pair of hits makes a fast leak or a dead engine", function()
    -- every pair of the damaging hit kinds a police round can cause, on a fresh car
    local hits = {
      { type = "puncture", wheelId = 0, diameter = 0.009 },
      { type = "deformBeam", beamCid = 1, kind = "radiator" },
      { type = "deformBeam", beamCid = 2, kind = "oilPan" },
      { type = "breakBeam", beamCid = 3, kind = "fuelTank", storage = "mainTank" },
      { type = "engineDamage", device = "mainEngine", joules = 1800 },
    }
    for _, a in ipairs(hits) do
      for _, b in ipairs(hits) do
        local counters = {}
        local out = {}
        for _, e in ipairs(T.temper({ a }, "normal", counters)) do out[#out + 1] = e end
        for _, e in ipairs(T.temper({ b }, "normal", counters)) do out[#out + 1] = e end
        local engineJ = 0
        for _, e in ipairs(out) do
          expect(e.type == "breakBeam" or e.type == "breakGroup").toBe(false)   -- no instant fuel dump
          if e.type == "puncture" then expect(e.leak).toBe("slow") end
          if e.type == "fuelLeak" then expect(e.drainS >= 150).toBeTruthy() end
          if e.type == "engineDamage" then
            engineJ = engineJ + math.min(T.ENGINE_HIT_MAX_J, e.joules) * (e.scale or 1)
          end
        end
        expect(engineJ <= T.ENGINE_DEAD_J / 2).toBeTruthy()
      end
    end
  end)

  it("forgets the hits when the car is repaired", function()
    local counters = {}
    T.temper({ { type = "deformBeam", beamCid = 1, kind = "radiator" } }, "normal", counters)
    T.reset(counters)
    local out = T.temper({ { type = "deformBeam", beamCid = 1, kind = "radiator" } }, "normal", counters)
    expect(types(out)).toEqual({ "spared:radiator" })
  end)

  it("says which profile a hit gets: only someone else's round on the player's car is softened", function()
    expect(T.profileFor(5, 5, 9, "normal")).toBe("normal")     -- player's car 5 hit by car 9
    expect(T.profileFor(5, 5, nil, "light")).toBe("light")     -- shooter unknown (test fire)
    expect(T.profileFor(5, 5, 5, "normal")).toBeNil()          -- the player shot their own car
    expect(T.profileFor(8, 5, 5, "normal")).toBeNil()          -- another car: full damage
    expect(T.profileFor(5, nil, 9, "normal")).toBeNil()        -- no player car
    expect(T.profileFor(5, 5, 9, "full")).toBeNil()
  end)

  it("words what was hit for the driver, worst first, without repeats", function()
    local lines = T.describe({
      { type = "dent" }, { type = "puncture", wheelId = 1, leak = "slow" },
      { type = "spared", kind = "radiator", hits = 1, needed = 2 },
      { type = "fuelLeak", kind = "fuelTank", holes = 1, drainS = 420 },
      { type = "puncture", wheelId = 2, leak = "slow" },
      { type = "deformBeam", kind = "radiator" }, { type = "deformBeam", kind = "oilPan" },
      { type = "engineDamage", joules = 300 },
    })
    expect(lines).toEqual({ "Fuel tank hit: leaking", "Radiator hit: losing coolant", "Oil pan hit: losing oil",
      "Engine hit", "Tire hit: losing air" })
    expect(T.describe({ { type = "dent" }, { type = "glassCrack", kind = "glass" } })).toEqual({})
    expect(T.describe({ { type = "spared", kind = "radiator", hits = 1, needed = 2 } })).toEqual({})
  end)
end)
