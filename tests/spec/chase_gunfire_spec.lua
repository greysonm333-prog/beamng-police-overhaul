-- pog_chase_gunfire: which shots the police perceive and what they learn from them.
local G = require("modfile")("lua/ge/extensions/pog/chase/gunfire.lua")

local PLAYER = 7

local function shot(over)
  local s = { shooterId = PLAYER, weapon = "glock", origin = { x = 0, y = 0, z = 1 } }
  for k, v in pairs(over or {}) do s[k] = v end
  return s
end

local function unit(id, x, over)
  local u = { id = id, callsign = "Adam-" .. id, pos = { x = x, y = 0, z = 1 } }
  for k, v in pairs(over or {}) do u[k] = v end
  return u
end

local function keys(r)
  local out = {}
  for _, m in ipairs(r.radio) do out[#out + 1] = m.speaker .. ":" .. m.key end
  return table.concat(out, " ")
end

describe("chase gunfire", function()
  it("counts only the player's own rounds, never the self-test's or the camera bench's", function()
    expect(G.counts(shot(), PLAYER)).toBe(true)
    expect(G.counts(shot({ tag = "selftest:1:door:1" }), PLAYER)).toBe(false)
    expect(G.counts(shot({ tag = "other" }), PLAYER)).toBe(true)
    expect(G.counts({ weapon = "glock" }, PLAYER)).toBe(false) -- camera test bench: no shooter
    expect(G.counts(shot({ shooterId = 99 }), PLAYER)).toBe(false)
    expect(G.counts(shot(), nil)).toBe(false)
  end)

  it("hears louder guns farther, and less with its own siren on", function()
    expect(G.hearRange("glock")).toBe(300)
    expect(G.hearRange("ar15")).toBe(600)
    expect(G.hearRange("sawedoff")).toBe(400)
    expect(G.hearRange("heavy")).toBe(1000)
    expect(G.hearRange("unknown")).toBe(300)
    expect(G.hearRange("ak", true)).toBeNear(360, 1e-9)
  end)

  it("changes nothing when no unit sees or hears the shot", function()
    local gf = G.new()
    expect(G.shot(gf, 1, shot(), { unit(1, 800) })).toBeNil()
    expect(G.shot(gf, 1, shot(), {})).toBeNil()
    expect(G.status(gf).shots).toBe(2)
    expect(G.status(gf).perceived).toBe(0)
  end)

  it("a unit with eyes on knows exactly where, books shots fired and calls it in", function()
    local gf = G.new()
    local r = G.shot(gf, 5, shot(), { unit(1, 2000, { seesShooter = true }), unit(2, 100) })
    expect(r.offenses[1]).toBe("shotsFired")
    expect(r.alert.saw).toBe(true)
    expect(r.alert.confidence).toBe(1)
    expect(r.alert.pos.x).toBe(0)
    expect(r.alert.source).toBe("Adam-1")
    expect(#r.sawBy).toBe(1)
    expect(#r.heardBy).toBe(1)
    expect(keys(r)).toBe("Adam-1:shotsFired Dispatch:armedSuspect")
  end)

  it("a unit that only hears it gets a rough position, worse the farther away it was", function()
    local gf = G.new()
    local r = G.shot(gf, 5, shot(), { unit(1, 280), unit(2, 200) }, { rand = function() return 1 end })
    expect(r.alert.saw).toBe(false)
    expect(r.alert.source).toBe("Adam-2") -- the closest hearer
    local off = math.sqrt(r.alert.pos.x ^ 2 + r.alert.pos.y ^ 2)
    expect(off).toBeNear(0.15 * 200, 1e-6)
    expect(r.alert.confidence).toBeNear(0.15 + 0.45 * (1 - 200 / 300), 1e-9)
    expect(keys(r)).toBe("Adam-2:shotsHeard Dispatch:armedSuspect")
    local close = G.shot(G.new(), 5, shot(), { unit(1, 20) }, { rand = function() return 1 end })
    expect(math.sqrt(close.alert.pos.x ^ 2 + close.alert.pos.y ^ 2)).toBeNear(10, 1e-6) -- minimum error
    expect(close.alert.confidence > r.alert.confidence).toBe(true)
  end)

  it("a siren drowns out a far shot", function()
    local gf = G.new()
    expect(G.shot(gf, 1, shot(), { unit(1, 250, { siren = true }) })).toBeNil()
    expect(G.shot(gf, 1, shot(), { unit(1, 150, { siren = true }) }) ~= nil).toBe(true)
  end)

  it("does not repeat the same call while a burst goes on", function()
    local gf = G.new()
    local units = { unit(1, 50, { seesShooter = true }) }
    expect(#G.shot(gf, 1, shot(), units).radio).toBe(2)
    expect(#G.shot(gf, 1.2, shot(), units).radio).toBe(0)
    expect(keys(G.shot(gf, 14, shot(), units))).toBe("Adam-1:shotsFired")
    expect(keys(G.shot(gf, 62, shot(), units))).toBe("Adam-1:shotsFired Dispatch:armedSuspect")
    expect(G.shot(gf, 63, shot(), units).offenses[1]).toBe("shotsFired") -- the offense is still reported
  end)

  it("a round in a police car is shooting at officers, and that unit knows roughly where from", function()
    local gf = G.new()
    local units = { unit(1, 30), unit(2, 300) }
    local r = G.hit(gf, 3, { kind = "vehicle", vehId = 1, shooterId = PLAYER }, units,
      { shooterPos = { x = 0, y = 0, z = 1 } })
    expect(r.hitUnit).toBe(1)
    expect(r.offenses[1]).toBe("shotsFired")
    expect(r.offenses[2]).toBe("shootingAtPolice")
    expect(r.alert.confidence).toBe(0.5)
    expect(r.alert.saw).toBe(false)
    expect(keys(r)).toBe("Adam-1:takingFire Dispatch:armedSuspect")
    expect(G.status(gf).unitHits).toBe(1)
  end)

  it("ignores hits on the world and on cars that are not police", function()
    local gf = G.new()
    local units = { unit(1, 30) }
    expect(G.hit(gf, 1, { kind = "world", shooterId = PLAYER }, units, {})).toBeNil()
    expect(G.hit(gf, 1, { kind = "vehicle", vehId = 55, shooterId = PLAYER }, units, {})).toBeNil()
    expect(G.status(gf).unitHits).toBe(0)
  end)
end)

describe("chase gunfire: shot-up units", function()
  local ENGINE = { { type = "engineDamage", device = "mainEngine" } }
  local function hitUnit(gf, t, effects, ctx)
    return G.hit(gf, t, { kind = "vehicle", vehId = 1, shooterId = PLAYER, effects = effects }, { unit(1, 30) },
      ctx or {})
  end

  it("scores a round by what it broke", function()
    expect(G.roundDamage(ENGINE)).toBe(40)
    expect(G.roundDamage({ { type = "puncture" } })).toBe(30)
    expect(G.roundDamage({ { type = "deformBeam", kind = "radiator" } })).toBe(30)
    expect(G.roundDamage({ { type = "breakBeam", kind = "fuelTank" } })).toBe(30)
    expect(G.roundDamage({ { type = "glassShatter", kind = "glass" } })).toBe(4)
    expect(G.roundDamage({ { type = "dent" } })).toBe(3)
    expect(G.roundDamage(nil)).toBe(3)
    expect(G.roundDamage({ { type = "glassCrack" }, { type = "engineDamage" } })).toBe(44) -- through glass
  end)

  it("puts a unit out after about four rounds in the engine bay, once", function()
    local gf = G.new()
    for i = 1, 3 do
      local r = hitUnit(gf, i * 20, ENGINE)
      expect(r.disabled).toBeNil()
      expect(r.unitDamage).toBe(40 * i)
    end
    local r = hitUnit(gf, 80, ENGINE)
    expect(r.disabled).toBe(true)
    expect(r.radio[1].key).toBe("unitDown")
    expect(hitUnit(gf, 100, ENGINE).disabled).toBeNil() -- already out
    expect(G.status(gf).disabled).toBe(1)
  end)

  it("never drops a unit for flat tyres alone, and takes many body hits", function()
    local gf = G.new()
    for i = 1, 4 do expect(hitUnit(gf, i, { { type = "puncture" } }).disabled).toBeNil() end
    local body = G.new()
    local hits = 0
    repeat hits = hits + 1 until hitUnit(body, hits, { { type = "dent" } }).disabled
    expect(hits).toBe(50)
  end)

  it("follows the toughness setting and the drop-out switch, and forgets a repaired car", function()
    local gf = G.new()
    for i = 1, 7 do expect(hitUnit(gf, i, ENGINE, { toughness = 2 }).disabled).toBeNil() end
    expect(hitUnit(gf, 8, ENGINE, { toughness = 2 }).disabled).toBe(true)
    local off = G.new()
    for i = 1, 10 do expect(hitUnit(off, i, ENGINE, { dropOut = false }).disabled).toBeNil() end
    G.forgetUnit(off, 1)
    expect(hitUnit(off, 11, ENGINE).unitDamage).toBe(40)
  end)
end)
