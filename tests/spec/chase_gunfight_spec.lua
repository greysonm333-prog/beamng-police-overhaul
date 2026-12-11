-- pog_chase_gunfight against the fake engine: crews and their figures, rams, the ladder on the radio,
-- who fires from where, safe lines, the pass alongside, officers on foot.

local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, Gf, gf, player, cop, fired, said, offenses, commands, t

local function setup()
  Fake.uninstall()
  engine = Fake.install({})
  core = Fake.loadCore()
  for _, name in ipairs({ "force", "shooting", "marksman", "firepos", "pit", "gunfight" }) do
    _G["pog_chase_" .. name] = load("lua/ge/extensions/pog/chase/" .. name .. ".lua")
  end
  Gf = _G.pog_chase_gunfight
  fired, said, offenses, commands, t = {}, {}, {}, {}, 0
  _G.pog_weapons_main = { fire = function(spec)
    fired[#fired + 1] = spec
    return #fired
  end }
  -- the suspect 20 m ahead of the police car, both stopped, heading +x
  player = engine.addVehicle({ pos = { x = 120, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 }, model = "covet" })
  cop = engine.addVehicle({ pos = { x = 100, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
  engine.playerId = player
  gf = Gf.new()
end

local units
local function unit(id, callsign, over)
  local e = { u = { vehId = id, applied = { mode = "raceChase" } }, callsign = callsign, sees = true,
    primary = false, busy = false }
  for k, v in pairs(over or {}) do e[k] = v end
  return e
end

local function env(over)
  for _, e in ipairs(units) do e.pose = _G.pog_adapter.pose(e.u.vehId) end
  local e = { t = t, dt = 0.1, playerId = player, pp = _G.pog_adapter.pose(player), active = true, pursuit = true,
    heatLevel = 2, armed = false, lastThreatT = nil, night = false, targetLit = true, lead = "Adam-12",
    dispatch = "Dispatch", vehicle = "the Covet", units = units, others = {},
    settings = { shoot = true, mode = "realistic", accuracy = 1, team = 2, freeLevel = 5, ramForce = true,
      alongside = true },
    command = function(u, cmd)
      commands[#commands + 1] = { id = u.vehId, cmd = cmd }
      u.applied = { mode = cmd.mode }
      return true
    end,
    say = function(speaker, key, fields, priority)
      said[#said + 1] = { speaker = speaker, key = key, fields = fields, priority = priority }
    end,
    offense = function(name) offenses[#offenses + 1] = name end,
    rand = function() return 0.5 end }
  for k, v in pairs(over or {}) do
    if k == "settings" then
      for sk, sv in pairs(v) do e.settings[sk] = sv end
    else
      e[k] = v
    end
  end
  return e
end

-- Run the gunfight for `seconds`; over may be a table or a function (t) -> table.
local function run(seconds, over)
  local out
  for _ = 1, math.floor(seconds / 0.1 + 0.5) do
    t = t + 0.1
    -- move the cars by their velocity, like the engine
    for _, v in pairs(engine.vehicles) do
      v.pos.x, v.pos.y = v.pos.x + v.vel.x * 0.1, v.pos.y + v.vel.y * 0.1
    end
    out = Gf.update(gf, env(type(over) == "function" and over(t) or over))
  end
  return out
end

local function saidKey(key)
  local n = 0
  for _, s in ipairs(said) do if s.key == key then n = n + 1 end end
  return n
end

local function crewed(opts)
  setup()
  units = { unit(cop, "Adam-12", { primary = true }) }
  local o = { rand = function() return 0.9 end, figures = true, partner = true, rifle = false }
  for k, v in pairs(opts or {}) do o[k] = v end
  return Gf.crew(gf, cop, o)
end

describe("gunfight: crews", function()
  it("every car has a driver; some a partner and a rifle by chance, both once guns are out", function()
    setup()
    local alone = Gf.crew(gf, cop, { rand = function() return 0.9 end })
    expect(alone.driver.officer.seat).toBe("driver")
    expect(alone.passenger).toBeNil()
    expect(alone.driver.officer.rifle).toBeNil()
    local lucky = Gf.crew(gf, cop, { rand = function() return 0.1 end })
    expect(lucky.passenger.officer.seat).toBe("passenger")
    -- the long gun rides with the partner: the driver has the wheel
    expect(lucky.passenger.officer.rifle ~= nil).toBe(true)
    expect(lucky.driver.officer.rifle).toBeNil()
    units = { unit(cop, "Adam-12") }
    run(0.2, { heatLevel = 3 }) -- guns drawn: backup from now on arrives armed
    local backup = engine.addVehicle({ pos = { x = 0, y = 50, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    local armed = Gf.crew(gf, backup, { rand = function() return 0.99 end })
    expect(armed.passenger ~= nil and armed.passenger.officer.rifle ~= nil).toBe(true)
  end)

  it("shows them in the seats in uniform colour and takes them out with the car", function()
    local real = math.random
    local crew = crewed()
    expect(crew.figures.driver).toBe("FL")
    expect(crew.figures.passenger).toBe("FR")
    local navy = _G.pog_adapter.OFFICER_COLOR
    expect(engine.seats[cop].FL.color.r).toBe(navy.r)
    expect(engine.seats[cop].FR.color.b).toBe(navy.b)
    expect(engine.seats[cop].RL).toBeNil()
    expect(math.random).toBe(real) -- the colour trick puts the game's random back
    expect(Gf.crewStatus(gf, cop).figures).toBe(2)
    Gf.release(gf, cop)
    expect(engine.seats[cop]).toBeNil()
    expect(Gf.crewStatus(gf, cop)).toBeNil()
  end)

  it("counts officers and figures for the self-test", function()
    crewed()
    local st = Gf.figureStatus(gf)
    expect(st.cars).toBe(1)
    expect(st.officers).toBe(2)
    expect(st.shown).toBe(2)
    engine.noSeats[player] = true
    Gf.crew(gf, player, { partner = true, figures = true })
    st = Gf.figureStatus(gf)
    expect(st.officers).toBe(4)
    expect(st.shown).toBe(2)
  end)

  it("does not show a partner who is not there, nor anyone with the setting off", function()
    crewed({ partner = false })
    expect(engine.seats[cop].FL ~= nil).toBe(true)
    expect(engine.seats[cop].FR).toBeNil()
    crewed({ figures = false })
    expect(engine.seats[cop]).toBeNil()
  end)

  it("works without figures in a car that has no seats in the game's seat system", function()
    setup()
    engine.noSeats[cop] = true
    local crew = Gf.crew(gf, cop, { rand = function() return 0.1 end, figures = true })
    expect(next(crew.figures)).toBeNil()
    expect(crew.driver ~= nil and crew.passenger ~= nil).toBe(true)
  end)
end)

describe("gunfight: the ladder", function()
  it("stays holstered for traffic offenses: nobody fires, whatever the suspect does short of force", function()
    crewed()
    local out = run(5)
    expect(out.force.name).toBe("holstered")
    expect(#fired).toBe(0)
    expect(Gf.crewStatus(gf, cop).driver.reason).toBe("holstered")
    expect(#said).toBe(0)
  end)

  it("draws in a serious chase, with the lead unit's call, and still holds fire", function()
    crewed()
    local out = run(5, { heatLevel = 3 })
    expect(out.force.name).toBe("drawn")
    expect(#fired).toBe(0)
    expect(Gf.crewStatus(gf, cop).driver.reason).toBe("hold fire")
    expect(saidKey("forceDrawn")).toBe(1)
    expect(said[1].speaker).toBe("Adam-12")
  end)

  it("fires back after shots: both officers from their open doors, tagged, with the aim's spread", function()
    crewed()
    local out = run(3, function(now) return { lastThreatT = 0.1, armed = true, heatLevel = now > 0 and 4 or 4 } end)
    expect(out.force.name).toBe("free")
    expect(out.force.reason).toBe("shots")
    expect(#fired >= 4).toBe(true)
    local left, right = 0, 0
    for _, f in ipairs(fired) do
      expect(f.shooterId).toBe(cop)
      expect(f.tag).toBe("police:Adam-12")
      expect(f.spreadScale >= 1).toBe(true)
      expect(f.weapon == "pistol" or f.weapon == "pistol40").toBe(true)
      expect(f.origin.x).toBeNear(100 + _G.pog_chase_firepos.SEAT_FWD_M, 1e-6)
      if f.origin.y > 0.5 then left = left + 1 elseif f.origin.y < -0.5 then right = right + 1 end
      expect(f.dir.x > 0).toBe(true)
    end
    expect(left > 0 and right > 0).toBe(true) -- the driver's door and the partner's
    expect(saidKey("returningFire")).toBe(2)  -- one call per officer, not one per round
    expect(saidKey("forceFreeRam") + saidKey("forceFreeHeat")).toBe(0) -- shots need no dispatch clearance
    local st = Gf.crewStatus(gf, cop)
    expect(st.driver.shots + st.passenger.shots).toBe(#fired)
    expect(st.driver.last.stance).toBe("door")
    expect(Gf.status(gf).shots).toBe(#fired)
  end)

  -- vehicle Lua sent to a car that contains `text`
  local function luaTo(id, text)
    local n = 0
    for _, chunk in ipairs(engine.lua[id] or {}) do if chunk:find(text, 1, true) then n = n + 1 end end
    return n
  end
  -- run until the first round (or `limit` s); returns the seconds it took, or nil
  local function untilFirstShot(limit, over)
    local t0 = t
    for _ = 1, math.floor(limit / 0.1 + 0.5) do
      run(0.1, over)
      if #fired > 0 then return t - t0 end
    end
    return nil
  end

  it("waits about four seconds after heat clears them before the first shot (3 to 5 s, then the draw)", function()
    for _, r in ipairs({ 0, 0.5, 0.999 }) do
      setup()
      crewed()
      local took = untilFirstShot(12, { heatLevel = 5, rand = function() return r end })
      expect(took ~= nil).toBe(true)
      local wait = 4 + (r * 2 - 1) * Gf.FIRE_DELAY_JITTER_S
      expect(took >= wait).toBe(true)
      expect(took <= wait + 1.0).toBe(true) -- the gun is already out: a quick draw on top
    end
  end)

  it("waits the set number of seconds, and not at all with the setting at 0", function()
    crewed()
    local took = untilFirstShot(15, { heatLevel = 5, settings = { fireDelay = 8 } })
    expect(took >= 8).toBe(true)
    setup()
    crewed()
    took = untilFirstShot(6, { heatLevel = 5, settings = { fireDelay = 0 } })
    expect(took < Gf.WINDOW_ROLL_S + 1.0).toBe(true)
  end)

  it("does not wait when the suspect shot first, and stops waiting when he shoots", function()
    crewed()
    local took = untilFirstShot(6, { lastThreatT = 0.05 })
    expect(took ~= nil and took < Gf.WINDOW_ROLL_S + 1.0).toBe(true)
    setup()
    crewed()
    run(1, { heatLevel = 5 })
    expect(#fired).toBe(0)
    took = untilFirstShot(6, { heatLevel = 5, armed = true, lastThreatT = t })
    expect(took ~= nil and took < 1.5).toBe(true)
  end)

  it("rolls the officer's window down before his first shot, and up again when guns are holstered", function()
    crewed()
    _G.pog_chase_main = { _state = function() return { gunfight = gf } end }
    run(0.1, { lastThreatT = 0.05 })
    expect(luaTo(cop, 'setWindow("driver",true')).toBe(1)
    expect(luaTo(cop, 'setWindow("passenger",true')).toBe(1)
    expect(#fired).toBe(0)
    -- the car answers with the pane's glass: it fades out as the window goes down
    Gf.onWindow({ id = 1, vehId = cop, which = "driver", found = true, open = true, pane = "door_FL_glass",
      meshes = { "door_FL_glass" } })
    run(Gf.WINDOW_ROLL_S / 2, { lastThreatT = 0.05 })
    local half = engine.vehicle(cop).meshAlpha.door_FL_glass
    expect(half > 0.3 and half < 0.7).toBe(true)
    expect(#fired).toBe(0) -- not before it is down
    local took = untilFirstShot(4, { lastThreatT = 0.05 })
    expect(took ~= nil).toBe(true)
    expect(engine.vehicle(cop).meshAlpha.door_FL_glass).toBe(0)
    expect(luaTo(cop, 'setWindow("driver",true')).toBe(1) -- asked once
    -- the threat is long gone and the heat is low: guns away, windows up
    run(_G.pog_chase_force.STEP_DOWN_S * 3 + 25, { lastThreatT = 0.05, active = false, engaged = false })
    expect(engine.vehicle(cop).meshAlpha.door_FL_glass).toBe(1)
    expect(luaTo(cop, 'setWindow("driver",false')).toBe(1)
    _G.pog_chase_main = nil
  end)

  it("puts the glass back when the car goes back to the pool", function()
    crewed()
    _G.pog_chase_main = { _state = function() return { gunfight = gf } end }
    run(0.1, { lastThreatT = 0.05 })
    Gf.onWindow({ id = 2, vehId = cop, which = "passenger", found = true, open = true, meshes = { "glass_R" } })
    Gf.onWindow({ id = 99, vehId = cop, which = "driver", found = true, open = true, meshes = { "other" } })
    run(Gf.WINDOW_ROLL_S + 0.1, { lastThreatT = 0.05 })
    expect(engine.vehicle(cop).meshAlpha.glass_R).toBe(0)
    expect(engine.vehicle(cop).meshAlpha.other).toBeNil() -- an answer to another request is ignored
    Gf.release(gf, cop)
    expect(engine.vehicle(cop).meshAlpha.glass_R).toBe(1)
    expect(luaTo(cop, 'setWindow("passenger",false')).toBe(1)
    _G.pog_chase_main = nil
  end)

  it("tightens the spread while the line is held", function()
    crewed({ partner = false })
    run(8, { lastThreatT = 0.1 })
    expect(#fired >= 4).toBe(true)
    expect(fired[#fired].spreadScale < 0.6 * fired[1].spreadScale).toBe(true)
  end)

  it("opens fire at a high heat level on dispatch's word, and holds again when the reason is gone", function()
    crewed()
    local out = run(2.5, { heatLevel = 5 })
    expect(out.force.reason).toBe("heat")
    expect(saidKey("forceFreeHeat")).toBe(1)
    expect(#fired).toBe(0) -- they give him a moment first
    run(4, { heatLevel = 5 })
    expect(#fired > 0).toBe(true)
    expect(saidKey("openingFire") >= 1).toBe(true)
    expect(saidKey("returningFire")).toBe(0)
    local n = #fired
    out = run(_G.pog_chase_force.STEP_DOWN_S + 1, { heatLevel = 3 })
    expect(out.force.name).toBe("drawn")
    expect(saidKey("forceHold")).toBe(1)
    local after = #fired
    run(3, { heatLevel = 3 })
    expect(#fired).toBe(after)
    expect(after >= n).toBe(true)
  end)

  it("never by heat alone when the level is set to 6, and never with police shooting off", function()
    crewed()
    run(4, { heatLevel = 5, settings = { freeLevel = 6 } })
    expect(#fired).toBe(0)
    crewed()
    local out = run(4, { heatLevel = 5, lastThreatT = 0, settings = { shoot = false } })
    expect(out.force.name).toBe("holstered")
    expect(#fired).toBe(0)
    expect(Gf.crewStatus(gf, cop).driver.reason).toBe("off")
  end)

  it("tells the rest of the mod when the ladder moves", function()
    crewed()
    local got = {}
    core.events.on(Gf.FORCE_EVENT, function(p) got[#got + 1] = p end)
    run(1, { heatLevel = 3 })
    run(1, { heatLevel = 3, lastThreatT = t })
    expect(#got).toBe(2)
    expect(got[1].name).toBe("drawn")
    expect(got[2].name).toBe("free")
    expect(got[2].reason).toBe("shots")
  end)

  it("starts over with a new record", function()
    crewed()
    run(1, { heatLevel = 5 })
    Gf.newRecord(gf)
    expect(Gf.status(gf).force.name).toBe("holstered")
  end)
end)

describe("gunfight: ramming a unit", function()
  local function ramScene(over)
    crewed()
    units = { unit(cop, "Adam-12", over) }
    -- the suspect 3 m behind the stopped unit's tail, driving into it
    local p = engine.vehicle(player)
    p.pos, p.vel = { x = 100 - 5 - 3, y = 0, z = 0 }, { x = 12, y = 0, z = 0 }
  end

  it("books the ram, calls it in and, for a hard one, clears officers to fire", function()
    ramScene()
    local rams = 0
    for _ = 1, 6 do
      local out = run(0.1)
      rams = rams + out.rams
      if out.rams > 0 then engine.vehicle(player).vel = { x = 0, y = 0, z = 0 } end
    end
    expect(rams).toBe(1)
    expect(offenses[1]).toBe("ramPolice")
    expect(#offenses).toBe(1)
    expect(saidKey("rammed")).toBe(1)
    local out = run(0.2)
    expect(out.force.name).toBe("free")
    expect(out.force.reason).toBe("ram")
    expect(saidKey("forceFreeRam")).toBe(1)
  end)

  it("draws but holds fire with the ram setting off", function()
    ramScene()
    local out
    for _ = 1, 6 do
      out = run(0.1, { settings = { ramForce = false } })
      if out.rams > 0 then engine.vehicle(player).vel = { x = 0, y = 0, z = 0 } end
    end
    expect(#offenses).toBe(1)
    out = run(0.5, { settings = { ramForce = false } })
    expect(out.force.name).toBe("drawn")
  end)

  it("does not book contact that is the unit's own doing (a PIT, a box, a blockade)", function()
    ramScene({ expected = true })
    for _ = 1, 6 do run(0.1) end
    expect(#offenses).toBe(0)
    ramScene({ busy = true })
    for _ = 1, 6 do run(0.1) end
    expect(#offenses).toBe(0)
  end)
end)

describe("gunfight: safe lines", function()
  local threat = { lastThreatT = 0.1 }

  it("holds fire with a bystander's car in the line or right behind the suspect", function()
    crewed()
    engine.addVehicle({ pos = { x = 112, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 }, model = "pickup" })
    run(4, threat)
    expect(#fired).toBe(0)
    expect(Gf.crewStatus(gf, cop).driver.reason).toBe("crossfire")
    crewed()
    engine.addVehicle({ pos = { x = 135, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 }, model = "pickup" })
    run(4, threat)
    expect(#fired).toBe(0)
  end)

  it("holds fire with a police car between it and the suspect, fires with one behind the suspect", function()
    crewed()
    local between = engine.addVehicle({ pos = { x = 112, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    run(4, { lastThreatT = 0.1, others = { between } })
    expect(#fired).toBe(0)
    expect(Gf.crewStatus(gf, cop).passenger.reason).toBe("crossfire")
    crewed()
    local behind = engine.addVehicle({ pos = { x = 130, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    run(4, { lastThreatT = 0.1, others = { behind } })
    expect(#fired > 0).toBe(true)
    local ignored = {}
    for _, id in ipairs(fired[1].ignoreIds) do ignored[id] = true end
    expect(ignored[behind] and ignored[cop]).toBe(true) -- police rounds pass police cars
    expect(ignored[player]).toBeNil()
  end)

  it("waits with a bystander beside the line until the aim is tight enough, then fires", function()
    crewed({ partner = false })
    -- a parked car 2 m beside the line, 15 m out: too close for a snap shot, fine for an aimed one
    engine.addVehicle({ pos = { x = 115, y = 3.4, z = 0 }, dir = { x = 1, y = 0, z = 0 }, model = "pickup" })
    run(1.5, threat)
    expect(#fired).toBe(0)
    expect(Gf.crewStatus(gf, cop).driver.reason).toBe("crossfire")
    expect(Gf.crewStatus(gf, cop).driver.settle > 0.2).toBe(true)
    run(5, threat)
    expect(#fired > 0).toBe(true)
  end)

  it("holds fire behind a wall and without eyes on", function()
    crewed()
    engine.walls = { { 110, -20, 110, 20 } }
    run(4, threat)
    expect(#fired).toBe(0)
    crewed()
    units[1].sees = false
    run(4, threat)
    expect(#fired).toBe(0)
    expect(Gf.crewStatus(gf, cop).driver.reason).toBe("no sight")
  end)

  it("lets only the nearest cars' crews fire; the others cover", function()
    crewed()
    local far = engine.addVehicle({ pos = { x = 95, y = 12, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    local mid = engine.addVehicle({ pos = { x = 105, y = -12, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    Gf.crew(gf, far, { partner = false, rifle = false })
    Gf.crew(gf, mid, { partner = false, rifle = false })
    units = { unit(cop, "Adam-12", { primary = true }), unit(far, "Adam-31"), unit(mid, "Adam-22") }
    run(4, threat)
    local by = {}
    for _, f in ipairs(fired) do by[f.shooterId] = (by[f.shooterId] or 0) + 1 end
    expect((by[cop] or 0) > 0 and (by[mid] or 0) > 0).toBe(true)
    expect(by[far]).toBeNil()
    expect(Gf.crewStatus(gf, far).driver.reason).toBe("covering")
    run(3, { lastThreatT = 0.1, settings = { team = 3 } })
    expect(Gf.crewStatus(gf, far).driver.shots > 0).toBe(true)
  end)
end)

describe("gunfight: from a moving car", function()
  local function rolling(mode, side)
    crewed()
    local c, p = engine.vehicle(cop), engine.vehicle(player)
    -- side by side at 15 m/s: the suspect on the unit's right (-y) or left (+y)
    c.pos, c.vel = { x = 100, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    p.pos, p.vel = { x = 101, y = side * 3.6, z = 0 }, { x = 15, y = 0, z = 0 }
    units = { unit(cop, "Adam-12", { primary = true, busy = true }) } -- busy: no pass, just the shooting
    return run(4, { lastThreatT = 0.1, settings = { mode = mode } })
  end

  it("the partner fires from his window; the driver drives", function()
    rolling("realistic", -1)
    expect(#fired > 0).toBe(true)
    for _, f in ipairs(fired) do expect(f.origin.y < -0.5).toBe(true) end
    local st = Gf.crewStatus(gf, cop)
    expect(st.passenger.last.stance).toBe("window")
    expect(st.driver.shots).toBe(0)
    expect(st.driver.reason).toBe("no angle")
  end)

  it("nobody has a shot at a car on the driver's side in realistic mode", function()
    rolling("realistic", 1)
    expect(#fired).toBe(0)
  end)

  it("in action mode the driver fires one-handed to his side, looser than the partner would", function()
    rolling("action", 1)
    expect(#fired > 0).toBe(true)
    local st = Gf.crewStatus(gf, cop)
    expect(st.driver.last.stance).toBe("driving")
    expect(st.passenger.shots).toBe(0)
    local driving = fired[#fired].spreadScale
    rolling("realistic", -1)
    expect(driving > fired[#fired].spreadScale).toBe(true)
  end)
end)

describe("gunfight: the pass alongside", function()
  local backup
  local function chase(over)
    crewed()
    local c, p = engine.vehicle(cop), engine.vehicle(player)
    p.pos, p.vel = { x = 120, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    c.pos, c.vel = { x = 108, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    backup = engine.addVehicle({ pos = { x = 96, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    engine.vehicle(backup).vel = { x = 15, y = 0, z = 0 }
    Gf.crew(gf, backup, { partner = true })
    units = { unit(cop, "Adam-12", { primary = true }), unit(backup, "Adam-22") }
    return run(0.3, over or { heatLevel = 5 })
  end

  it("sends a backup unit with a partner alongside on the suspect's left and keeps it out of the normal driving",
    function()
      local out = chase()
      expect(#commands).toBe(1)
      expect(commands[1].id).toBe(backup)
      expect(commands[1].cmd.mode).toBe("holdBeside")
      expect(commands[1].cmd.side).toBe("left")
      expect(commands[1].cmd.targetId).toBe(player)
      expect(commands[1].cmd.gap).toBe(_G.pog_chase_firepos.GUNNER.gapM)
      expect(out.contained[backup]).toBe("gunner")
      expect(out.contained[cop]).toBeNil()
      expect(saidKey("alongside")).toBe(1)
      out = run(2, { heatLevel = 5 })
      expect(#commands).toBe(1) -- told once
      expect(out.contained[backup]).toBe("gunner")
      expect(Gf.status(gf).gunner.id).toBe(backup)
    end)

  it("the lead car makes the pass itself when it is alone", function()
    chase({ heatLevel = 2 })
    units = { units[1] }
    run(0.3, { heatLevel = 5 })
    expect(commands[1].id).toBe(cop)
  end)

  it("the lead car finishes a pass it has begun when backup turns up", function()
    chase({ heatLevel = 2 })
    local both = units
    units = { both[1] }
    run(0.3, { heatLevel = 5 })
    units = both
    local out = run(0.5, { heatLevel = 5 })
    expect(out.contained[cop]).toBe("gunner")
    expect(#commands).toBe(1)
  end)

  it("makes no pass while officers hold fire, when the suspect is lost, with the setting off or with no room",
    function()
      chase({ heatLevel = 4 })
      expect(#commands).toBe(0)
      chase({ heatLevel = 5, pursuit = false })
      expect(#commands).toBe(0)
      chase({ heatLevel = 5, settings = { alongside = false } })
      expect(#commands).toBe(0)
      -- a wall along the suspect's left
      crewed()
      engine.walls = { { 0, 3, 400, 3 } }
      chase({ heatLevel = 2 })
      engine.walls = { { 0, 3, 400, 3 } }
      run(0.6, { heatLevel = 5 })
      expect(#commands).toBe(0)
    end)

  it("makes no pass into oncoming or parked cars beside the suspect", function()
    chase({ heatLevel = 2 })
    engine.addVehicle({ pos = { x = 150, y = 3.5, z = 0 }, dir = { x = -1, y = 0, z = 0 }, model = "pickup" })
    run(0.6, { heatLevel = 5 })
    expect(#commands).toBe(0)
  end)

  it("hands the unit back when the pass ends", function()
    chase()
    local e = units[2]
    expect(e.u.applied.mode).toBe("holdBeside")
    local out = run(0.2, { heatLevel = 5, settings = { alongside = false } })
    expect(out.contained[backup]).toBeNil()
    expect(e.u.applied.mode).toBe("gunnerEnded")
    expect(Gf.status(gf).gunner.id).toBeNil()
  end)

  it("gives the unit up when its driver was given another job", function()
    chase()
    units[2].u.applied = { mode = "pit" }
    local out = run(0.2, { heatLevel = 5 })
    expect(out.contained[backup]).toBeNil()
    expect(units[2].u.applied.mode).toBe("pit") -- left alone
  end)

  it("starts over with a new chase", function()
    chase()
    Gf.newChase(gf)
    expect(Gf.status(gf).gunner.id).toBeNil()
  end)
end)

describe("gunfight: an officer on foot", function()
  it("leaves his seat, fires from cover behind the car, and takes his seat again", function()
    crewed()
    -- the suspect stopped off to the unit's left
    local p = engine.vehicle(player)
    p.pos = { x = 104, y = 14, z = 0 }
    local walker = engine.addVehicle({ pos = { x = 101, y = -1.6, z = 0 }, dir = { x = 0, y = 1, z = 0 },
      model = "unicycle" })
    expect(Gf.setOnFoot(gf, cop, "driver", walker)).toBe(true)
    expect(engine.seats[cop].FL).toBeNil()
    expect(engine.seats[cop].FR ~= nil).toBe(true)
    run(4, { lastThreatT = 0.1 })
    local fromCover = 0
    for _, f in ipairs(fired) do
      if f.origin.y < -1 and f.origin.x > 100.5 then fromCover = fromCover + 1 end
    end
    expect(fromCover > 0).toBe(true)
    expect(Gf.crewStatus(gf, cop).driver.last.stance).toBe("cover")
    -- the walking figure is nobody's bystander
    expect(Gf.crewStatus(gf, cop).driver.reason ~= "crossfire").toBe(true)
    expect(Gf.setOnFoot(gf, cop, "driver", nil)).toBe(true)
    expect(engine.seats[cop].FL ~= nil).toBe(true)
  end)

  it("refuses an officer who is not there", function()
    crewed({ partner = false })
    local ok, why = Gf.setOnFoot(gf, cop, "passenger", 99)
    expect(ok).toBe(false)
    expect(why).toBe("no such officer")
  end)

  it("holds his fire until he is in position", function()
    crewed({ partner = false })
    engine.vehicle(player).pos = { x = 104, y = 14, z = 0 }
    local walker = engine.addVehicle({ pos = { x = 101, y = 1.6, z = 0 }, dir = { x = 0, y = 1, z = 0 },
      model = "unicycle" })
    Gf.setOnFoot(gf, cop, "driver", walker, { ready = false })
    run(4, { lastThreatT = 0.1 })
    expect(#fired).toBe(0)
    expect(Gf.crewStatus(gf, cop).driver.reason).toBe("no angle")
    Gf.setOnFoot(gf, cop, "driver", walker, { ready = true })
    run(4, { lastThreatT = t })
    expect(#fired > 0).toBe(true)
  end)
end)
