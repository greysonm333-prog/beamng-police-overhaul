-- pog_chase_dismount against the fake engine: an officer steps out, walks round his car to cover, fires
-- from there, and takes his seat again. The walking itself (pog_walker) runs in the figure's own VM; here
-- the test moves the figure.

local Fake = require("fake_engine")
local load = require("modfile")

local engine, Gf, Dm, gf, ds, player, cop, fired, t, commands

local function setup()
  Fake.uninstall()
  engine = Fake.install({})
  Fake.loadCore()
  for _, name in ipairs({ "force", "shooting", "marksman", "firepos", "pit", "gunfight", "dismount" }) do
    _G["pog_chase_" .. name] = load("lua/ge/extensions/pog/chase/" .. name .. ".lua")
  end
  Gf, Dm = _G.pog_chase_gunfight, _G.pog_chase_dismount
  fired, commands, t = {}, {}, 0
  _G.pog_weapons_main = { fire = function(spec)
    fired[#fired + 1] = spec
    return #fired
  end }
  -- the police car at (100, 0) heading +x; the suspect stopped off to its left
  cop = engine.addVehicle({ pos = { x = 100, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
  player = engine.addVehicle({ pos = { x = 106, y = 15, z = 0 }, dir = { x = 1, y = 0, z = 0 }, model = "covet" })
  engine.playerId = player
  gf = Gf.new()
  Gf.crew(gf, cop, { partner = true, rifle = false, figures = true })
end

local unitRec
local function env(over)
  local e = { t = t, dt = 0.1, playerId = player, pp = _G.pog_adapter.pose(player), active = true, pursuit = true,
    heatLevel = 2, lead = "Adam-12", dispatch = "Dispatch",
    units = { { u = unitRec, callsign = "Adam-12", pose = _G.pog_adapter.pose(cop), sees = true, primary = true,
      busy = false } },
    settings = { shoot = true, mode = "realistic", accuracy = 1, team = 2, freeLevel = 5, ramForce = true,
      alongside = true },
    command = function(u, cmd)
      commands[#commands + 1] = cmd
      u.applied = { mode = cmd.mode }
      return true
    end,
    rand = function() return 0.5 end }
  for k, v in pairs(over or {}) do e[k] = v end
  return e
end

local function run(seconds, over)
  local out
  for _ = 1, math.floor(seconds / 0.1 + 0.5) do
    t = t + 0.1
    out = Gf.update(gf, env(over))
  end
  return out
end

local function stepOut(seat)
  unitRec = { vehId = cop, applied = { mode = "aiChase" } }
  local ok, what = Gf.toggleDismount(gf, { vehId = cop, pose = _G.pog_adapter.pose(cop), seat = seat,
    target = engine.vehicle(player).pos, t = t })
  ds = gf.dismount
  return ok, what
end

local function walker() return Dm.status(ds).out[1] and Dm.status(ds).out[1].walker end

-- The last order sent to the walking figure, as the Lua chunk queued for its VM.
local function lastOrder(id, fn)
  local l = engine.lua[id] or {}
  for i = #l, 1, -1 do
    if l[i]:find("pog_walker." .. (fn or "order") .. "(", 1, true) then return l[i] end
  end
  return ""
end

describe("dismount: stepping out", function()
  it("puts the walking figure next to the driver's door, empties the seat and sends it round the car", function()
    setup()
    local ok, what = stepOut("driver")
    expect(ok).toBe(true)
    expect(what).toBe("out")
    local id = walker()
    local w = engine.vehicle(id)
    expect(w.model).toBe("unicycle")
    expect(w.config.parts.unicycle_meshes).toBe("unicycle_character")
    -- beside the left door, clear of the body
    expect(w.pos.y > 1.3 and w.pos.y < 1.7).toBe(true)
    expect(math.abs(w.pos.x - 100) < 1).toBe(true)
    expect(engine.seats[cop].FL).toBeNil()
    expect(engine.seats[cop].FR ~= nil).toBe(true)
    -- the suspect is on the left: cover is behind the engine block on the right, the way goes round the nose
    local order = lastOrder(id)
    expect(order).toContain('extensions.load("pog_walker")')
    expect(order).toContain("crouch=true")
    local cover = _G.pog_chase_firepos.cover({ center = { x = 100, y = 0, z = 0 }, dir = { x = 1, y = 0 },
      length = 5, width = 2 }, engine.vehicle(player).pos, "driver")
    expect(cover.side).toBe(1)
    expect(order).toContain(string.format("y=%s", tostring(cover.pos.y)))
    local st = Dm.status(ds)
    expect(st.out[1].phase).toBe("out")
    expect(st.spawned).toBe(1)
    expect(Dm.isOut(ds, cop, "driver")).toBe(true)
  end)

  it("refuses a second time, an officer who is not there and a failed spawn", function()
    setup()
    stepOut("driver")
    local ok, why = Dm.stepOut(ds, gf, cop, "driver", {}, {}, 0)
    expect(ok).toBe(false)
    expect(why).toBe("already out")
    setup()
    Gf.crew(gf, cop, { partner = false })
    ok, why = stepOut("passenger")
    expect(ok).toBe(false)
    expect(why).toBe("no such officer")
    setup()
    engine.failSpawn = true
    ok = stepOut("driver")
    expect(ok).toBe(false)
    expect(engine.seats[cop].FL ~= nil).toBe(true) -- still in his seat
    expect(next(gf.dismount.out)).toBeNil()
  end)
end)

describe("dismount: in cover", function()
  local function inCover()
    setup()
    stepOut("driver")
    local cover = _G.pog_chase_firepos.cover({ center = { x = 100, y = 0, z = 0 }, dir = { x = 1, y = 0 },
      length = 5, width = 2 }, engine.vehicle(player).pos, "driver")
    local w = engine.vehicle(walker())
    w.pos = { x = cover.pos.x + 0.2, y = cover.pos.y, z = 0 }
    return cover
  end

  it("holds his fire on the way and fires over the hood once he is there", function()
    setup()
    stepOut("driver")
    run(3, { lastThreatT = 0.1 })
    for _, f in ipairs(fired) do expect(f.origin.y < -1 and f.origin.x < 101.5).toBe(true) end -- the partner only
    expect(Gf.crewStatus(gf, cop).driver.reason).toBe("no angle")
    inCover()
    run(5, { lastThreatT = t })
    expect(Dm.status(ds).out[1].phase).toBe("cover")
    expect(Gf.crewStatus(gf, cop).driver.last.stance).toBe("cover")
    expect(Gf.crewStatus(gf, cop).driver.shots > 0).toBe(true)
    -- police rounds pass the officer on foot
    local ignored = {}
    for _, id in ipairs(fired[#fired].ignoreIds) do ignored[id] = true end
    expect(ignored[walker()]).toBe(true)
  end)

  it("keeps his car where it is while he is out, and lets it go when he is back", function()
    inCover()
    local out = run(0.3)
    expect(out.contained[cop]).toBe("dismounted")
    expect(commands[1].mode).toBe("stop")
    expect(#commands).toBe(1)
    Dm.clear(ds, gf)
    out = run(0.2)
    expect(out.contained[cop]).toBeNil()
    expect(unitRec.applied.mode).toBe("dismountEnded")
  end)

  it("looks where the suspect goes and moves to the other side when the suspect does", function()
    inCover()
    run(0.5)
    local id = walker()
    engine.vehicle(player).pos = { x = 112, y = 15, z = 0 }
    run(1)
    expect(lastOrder(id, "face")).toContain("x=112")
    -- the suspect drives round to the right side of the police car
    engine.vehicle(player).pos = { x = 106, y = -15, z = 0 }
    run(0.3)
    expect(Dm.status(ds).out[1].phase).toBe("out")
    expect(Gf.onFoot(gf, cop, "driver").ready).toBe(false)
    expect(lastOrder(id)).toContain("y=1.45") -- cover on the left now
  end)

  it("goes back to the car when the suspect drives off, and is seated when he reaches his door", function()
    inCover()
    run(0.5)
    local p = engine.vehicle(player)
    p.pos, p.vel = { x = 160, y = 15, z = 0 }, { x = 15, y = 0, z = 0 }
    run(0.3)
    expect(Dm.status(ds).out[1].phase).toBe("back")
    local id = walker()
    expect(lastOrder(id)).toContain("crouch=false")
    local door = _G.pog_chase_firepos.door({ center = { x = 100, y = 0, z = 0 }, dir = { x = 1, y = 0 },
      length = 5, width = 2 }, "driver")
    engine.vehicle(id).pos = { x = door.pos.x, y = door.pos.y + 0.3, z = 0 }
    run(0.2)
    expect(engine.vehicle(id)).toBeNil() -- the walking figure is gone
    expect(engine.seats[cop].FL ~= nil).toBe(true)
    expect(next(ds.out)).toBeNil()
  end)

  it("is back in his seat at once when the car drives off, the unit leaves or he cannot get there", function()
    inCover()
    run(0.3)
    local id = walker()
    engine.vehicle(cop).vel = { x = 8, y = 0, z = 0 }
    run(0.2)
    expect(engine.vehicle(id)).toBeNil()
    expect(engine.seats[cop].FL ~= nil).toBe(true)

    inCover()
    id = walker()
    Gf.release(gf, cop)
    expect(engine.vehicle(id)).toBeNil()
    expect(next(ds.out)).toBeNil()

    setup()
    stepOut("driver") -- never gets anywhere
    id = walker()
    run(Dm.WALK_TIMEOUT_S + 1)
    expect(engine.vehicle(id)).toBeNil()
    expect(engine.seats[cop].FL ~= nil).toBe(true)
  end)

  it("steps back in on the second press", function()
    inCover()
    run(0.3)
    local ok, what = Gf.toggleDismount(gf, { vehId = cop, seat = "driver", t = t })
    expect(ok).toBe(true)
    expect(what).toBe("back")
    expect(Dm.status(ds).out[1].phase).toBe("back")
    expect(Gf.onFoot(gf, cop, "driver").ready).toBe(false)
  end)

  it("notes what the figure's VM reports", function()
    inCover()
    _G.pog_chase_main = { _state = function() return { gunfight = gf } end }
    Dm.walkerInfo(walker(), "steering by quatFromDir")
    expect(Dm.status(ds).out[1].info).toBe("steering by quatFromDir")
    _G.pog_chase_main = nil
  end)
end)
