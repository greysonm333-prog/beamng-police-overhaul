-- PIT against a car that can be touched (tests/support/sim_contact): does the push turn the car round, and does
-- it stay at the rear quarter instead of running up the car's side? Greyson's in-game run 2026-12-11: "it
-- overshoots a lot ... usually just accelerates and sideswipes me, but not on rear wheel, more on my side, and
-- not enough force". The box contact is not BeamNG's soft body: these runs check the geometry and the speeds
-- of the manoeuvre, not the crash itself.

local C = require("modfile")("lua/vehicle/extensions/pog/driver/control.lua")
local Pit = require("sim_pit")

local MPH = 0.44704
local SPIN = math.rad(60)

describe("PIT against a car it can touch", function()
  for _, mph in ipairs({ 45, 60, 80 }) do
    for _, side in ipairs({ 1, -1 }) do
      it(string.format("spins a counter-steering player at %d mph from the %s", mph, side > 0 and "left" or "right"),
        function()
          local r = Pit.run(C, { speed = mph * MPH, side = side })
          expect(r.aborted).toBe(false)
          expect(r.result).toBe("spun")
          expect(r.turned > SPIN).toBe(true)
        end)
    end
  end

  it("spins him when he brakes as the unit comes alongside", function()
    for _, mph in ipairs({ 45, 70 }) do
      local r = Pit.run(C, { speed = mph * MPH, side = 1, brake = 4 })
      expect(r.result).toBe("spun")
      expect(r.turned > SPIN).toBe(true)
    end
  end)

  it("first touches him behind his rear axle, not on his doors", function()
    for _, mph in ipairs({ 40, 60, 85 }) do
      local r = Pit.run(C, { speed = mph * MPH, side = 1 })
      expect(r.firstAlong < 0).toBe(true)
      expect(r.firstAlong > -1.2).toBe(true) -- on the car, not behind its bumper
    end
  end)

  it("never runs past its place at his rear quarter during the push", function()
    for _, mph in ipairs({ 40, 60, 85 }) do
      for _, brake in ipairs({ 0, 4 }) do
        local r = Pit.run(C, { speed = mph * MPH, side = 1, brake = brake })
        expect(r.contactS > 0.3).toBe(true)
        expect(r.past < 3.0).toBe(true) -- it ran 20-27 m past in his run
      end
    end
  end)

  it("does not spin itself in the push", function()
    for _, mph in ipairs({ 40, 60, 85 }) do
      local r = Pit.run(C, { speed = mph * MPH, side = -1 })
      expect(r.policeSlip < math.rad(25)).toBe(true)
    end
  end)
end)
