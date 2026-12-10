-- pog_lib/car_lights and the vehicle extension pog_lights: blackout, strobes, dazzle.
-- luacheck: globals material props
local L = require("pog_lib/car_lights")
local load = require("modfile")

local function v(x, y) return { x = x, y = y, z = 0 } end

-- Keys a typical car's light materials and props read (vanilla roamer/utv jbeam names).
local CAR_KEYS = { "lowhighbeam_filament", "brakelight_filament", "lowhighBrakeSignal_L_filament",
  "lowhighBrakeSignal_R_filament", "reverselight_filament", "highbeam_filament", "running", "ignitionLevel",
  "brakelights", "brakelight_signal_L", "reverse", "rpm", "steering", "utv_drl", "pog_strobe_L", "pog_strobe_R",
  "pog_strobe_C" }

describe("car lights: light keys", function()
  it("knows outside lights, filaments, daytime running lights and our emitters, not engine values", function()
    for _, k in ipairs({ "lowbeam", "brakelights", "brakelight_filament", "lowhighBrakeSignal_R_filament",
        "running", "ignitionLevel", "utv_drl", "pog_strobe_C" }) do
      expect(L.isLightKey(k)).toBe(true)
    end
    for _, k in ipairs({ "rpm", "steering", "brake", "throttle", "wheelspeed", 5 }) do
      expect(L.isLightKey(k)).toBe(false)
    end
  end)

  it("reads the side from the name", function()
    expect(L.side("brakeSignal_L_filament")).toBe("L")
    expect(L.side("signal_R")).toBe("R")
    expect(L.side("brakelight_filament")).toBeNil()
  end)
end)

describe("car lights: blackout", function()
  it("zeroes every light key the car reads, filaments and DRL sources included, and leaves the rest", function()
    local out = L.overrides(CAR_KEYS, { stale = 1 }, { blackout = true, strobe = "rear" })
    expect(out.stale).toBeNil()
    expect(out.brakelight_filament).toBe(0)
    expect(out.lowhighBrakeSignal_L_filament).toBe(0)
    expect(out.lowhighbeam_filament).toBe(0)
    expect(out.running).toBe(0)
    expect(out.ignitionLevel).toBe(0)
    expect(out.utv_drl).toBe(0)
    expect(out.pog_strobe_C).toBe(0)
    expect(out.rpm).toBeNil()
    expect(out.steering).toBeNil()
  end)

  it("overrides nothing when off", function()
    expect(L.overrides(CAR_KEYS, {}, {})).toBeNil()
  end)
end)

describe("car lights: strobes", function()
  it("flashes the left side three times, then the right side", function()
    local seen, last = {}, nil
    for i = 0, 1000 do
      local p = L.phase(i * 0.001)
      if p and p ~= last then seen[#seen + 1] = p end
      last = p
    end
    expect(table.concat(seen, "", 1, 6)).toBe("LLLRRR")
  end)

  it("flashes brake filaments on their side and white emitters and reverse on the other", function()
    local out = L.overrides(CAR_KEYS, {}, { strobe = "rear", t = 0.01 }) -- left phase
    expect(out.lowhighBrakeSignal_L_filament).toBe(1)
    expect(out.lowhighBrakeSignal_R_filament).toBe(0)
    expect(out.brakelight_filament).toBe(1)
    expect(out.pog_strobe_R).toBe(1)
    expect(out.pog_strobe_L).toBe(0)
    expect(out.pog_strobe_C).toBe(1)
    expect(out.reverselight_filament).toBe(1)
    expect(out.highbeam_filament).toBeNil()
    expect(out.running).toBeNil()
    local all = L.overrides(CAR_KEYS, {}, { strobe = "all", t = 0.01 })
    expect(all.highbeam_filament).toBe(1)
    local gap = L.overrides(CAR_KEYS, {}, { strobe = "rear", t = 0.05 }) -- between flashes
    expect(gap.brakelight_filament).toBe(0)
    expect(gap.pog_strobe_C).toBe(0)
  end)

  it("ignores unknown modes", function()
    expect(L.overrides(CAR_KEYS, {}, { strobe = "disco", t = 0.01 })).toBeNil()
  end)
end)

describe("car lights: dazzle", function()
  local me = { pos = v(0, 0), dir = v(0, 1) }

  it("bothers a police driver close behind who looks at you, mildly", function()
    local d = L.dazzle(me, { pos = v(0, -20), dir = v(0, 1) }, "rear")
    expect(d > 0).toBe(true)
    expect(d <= L.DAZZLE_MAX).toBe(true)
    expect(L.dazzle(me, { pos = v(0, -10), dir = v(0, 1) }, "rear") > d).toBe(true)
  end)

  it("has no effect far away, off to the side, facing away, or with strobes off", function()
    expect(L.dazzle(me, { pos = v(0, -200), dir = v(0, 1) }, "rear")).toBe(0)
    expect(L.dazzle(me, { pos = v(30, 0), dir = v(-1, 0) }, "rear")).toBe(0)
    expect(L.dazzle(me, { pos = v(0, -20), dir = v(0, -1) }, "rear")).toBe(0)
    expect(L.dazzle(me, { pos = v(0, -20), dir = v(0, 1) }, nil)).toBe(0)
  end)

  it("reaches units ahead only with the all-round strobes", function()
    local ahead = { pos = v(0, 30), dir = v(0, -1) }
    expect(L.dazzle(me, ahead, "rear")).toBe(0)
    expect(L.dazzle(me, ahead, "all") > 0).toBe(true)
  end)
end)

describe("vehicle extension pog_lights", function()
  local ext, seenByMaterial, seenByProps
  before_each(function()
    if ext then ext.onExtensionUnloaded() end
    _G.electrics = { values = { lowbeam = 1, brakelight_filament = 1, running = 1, brake = 1, rpm = 900 } }
    _G.v = { data = { _materials = { triggerList = { "brakelight_filament", "running" } },
      props = { [0] = { func = "pog_strobe_L" }, { func = "steering" } } } }
    _G.material = { updateGFX = function()
      local e = electrics.values
      seenByMaterial = { brakelight_filament = e.brakelight_filament, running = e.running, rpm = e.rpm }
    end }
    _G.props = { updateGFX = function()
      local e = electrics.values
      seenByProps = { pog_strobe_L = e.pog_strobe_L, steering = e.steering }
    end }
    seenByMaterial, seenByProps = nil, nil
    ext = load("lua/vehicle/extensions/pog/lights.lua")
  end)
  it("does nothing until told", function()
    ext.updateGFX(0.016)
    material.updateGFX()
    expect(seenByMaterial.brakelight_filament).toBe(1)
    expect(electrics.values.lowbeam).toBe(1)
  end)

  it("shows the blackout to the lights only, never to the real electrics", function()
    ext.set({ blackout = true, strobe = "rear" })
    ext.updateGFX(0.016)
    material.updateGFX()
    props.updateGFX()
    expect(seenByMaterial.brakelight_filament).toBe(0)
    expect(seenByMaterial.running).toBe(0)
    expect(seenByMaterial.rpm).toBe(900)
    expect(seenByProps.pog_strobe_L).toBe(0)
    expect(electrics.values.running).toBe(1)        -- engine still sees itself running
    expect(electrics.values.brakelight_filament).toBe(1)
    expect(ext.state().strobe).toBe("rear")
  end)

  it("re-wraps props after a reset puts its own updateGFX back", function()
    ext.set({ blackout = true })
    ext.updateGFX(0.016)
    props.updateGFX = function() seenByProps = { pog_strobe_L = electrics.values.pog_strobe_L } end
    ext.updateGFX(0.016)
    props.updateGFX()
    expect(seenByProps.pog_strobe_L).toBe(0)
  end)

  it("runs the strobe pattern, lights the white emitters and stops when cleared", function()
    ext.set({ strobe = "rear" })
    ext.updateGFX(0.01) -- left flash
    material.updateGFX()
    props.updateGFX()
    expect(seenByMaterial.brakelight_filament).toBe(1)
    expect(seenByMaterial.running).toBe(1)          -- strobes leave the DRLs alone
    expect(seenByProps.pog_strobe_L).toBe(0)        -- white crossed with red: right side white
    ext.updateGFX(0.29) -- t = 0.30 s: right side, first flash
    props.updateGFX()
    expect(seenByProps.pog_strobe_L).toBe(1)
    ext.set({})
    ext.updateGFX(0.01)
    material.updateGFX()
    expect(seenByMaterial.brakelight_filament).toBe(1)
    expect(seenByMaterial.running).toBe(1)
  end)

  it("puts vanilla updateGFX back on unload", function()
    local f = material.updateGFX
    ext.updateGFX(0.01)
    expect(material.updateGFX ~= f).toBe(true)
    ext.onExtensionUnloaded()
    expect(material.updateGFX).toBe(f)
  end)
end)
