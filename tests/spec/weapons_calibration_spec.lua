-- Calibration of the penetration model against widely reported real-world results (Box o' Truth style car
-- tests, MythBusters "bulletproof car", FBI vehicle-door protocols). These lock the tuning: if a material or
-- round change breaks one, the change made the model less realistic. Head-on hits (90 degrees), no ricochet.
package.path = "./mod/lua/common/?.lua;" .. package.path
local B = require("pog_lib/ballistics")
local D = require("pog_lib/ballistics_data")

local DOOR = { "steel", "steel" }                       -- outer skin + inner panel
local BOTH_DOORS = { "steel", "steel", "steel", "steel" }

-- Fly a weapon's round through layers; returns layers passed and the exit speed (0 if stopped).
local function through(weaponId, layers)
  local w = D.weapon(weaponId)
  local v = w.speed
  for i, name in ipairs(layers) do
    local r = B.impact(w, v, 90, D.material(name), { rand = function() return 0.5 end, noRicochet = true })
    if r.kind ~= "penetrate" then return i - 1, 0 end
    v = r.speedOut
  end
  return #layers, v
end

describe("penetration calibration", function()
  it("lets every duty round through one car door", function()
    for _, id in ipairs({ "pistol", "pistol40", "rifle", "slug", "marksman" }) do
      expect(select(1, through(id, DOOR))).toBe(2)
    end
  end)

  it("lets buckshot pellets through at most one door", function()
    local passed = through("shotgun", BOTH_DOORS)
    expect(passed < 4).toBeTruthy()
    expect(passed >= 1).toBeTruthy()
  end)

  it("stops the .40 in the far door, while 9 mm FMJ barely exits", function()
    expect(select(1, through("pistol40", BOTH_DOORS)) < 4).toBeTruthy()
    local passed, speed = through("pistol", BOTH_DOORS)
    expect(passed).toBe(4)
    expect(speed < 150).toBeTruthy()
  end)

  it("sends rifle rounds and slugs through both doors with most of their speed", function()
    for _, id in ipairs({ "rifle", "marksman", "slug" }) do
      local passed, speed = through(id, BOTH_DOORS)
      expect(passed).toBe(4)
      expect(speed > D.weapon(id).speed * 0.8).toBeTruthy()
    end
  end)

  it("stops everything but the .50 in an engine block", function()
    for _, id in ipairs({ "pistol", "pistol40", "rifle", "shotgun", "slug", "marksman" }) do
      expect(select(1, through(id, { "engine" }))).toBe(0)
    end
    expect(select(1, through("heavy", { "engine" }))).toBe(1)
  end)

  it("slows pistol rounds noticeably in a windshield but lets them through", function()
    local passed, speed = through("pistol", { "windshield" })
    expect(passed).toBe(1)
    expect(speed < D.weapon("pistol").speed * 0.8).toBeTruthy()
  end)

  it("stops pistol rounds in a wheel rim but not rifle rounds", function()
    expect(select(1, through("pistol", { "rubber", "wheel" }))).toBe(1)
    expect(select(1, through("rifle", { "rubber", "wheel" }))).toBe(2)
  end)
end)
