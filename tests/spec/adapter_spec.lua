local Fake = require("fake_engine")

local engine, core, adapter
before_each(function()
  Fake.uninstall()
  engine = Fake.install()
  core = Fake.loadCore()
  adapter = core.adapter
end)

describe("adapter without an engine", function()
  it("never raises and returns nil or false", function()
    Fake.uninstall()
    expect(adapter.position(1)).toBeNil()
    expect(adapter.playerVehicleId()).toBeNil()
    expect(adapter.levelName()).toBeNil()
    expect(adapter.teleport(1, { x = 0, y = 0, z = 0 }, { x = 1, y = 0, z = 0 })).toBeNil()
    expect(adapter.setActive(1, true)).toBe(false)
    expect(adapter.closestRoad({ x = 0, y = 0, z = 0 })).toBeNil()
    expect(adapter.castRay({ x = 0, y = 0, z = 0 }, { x = 1, y = 0, z = 0 })).toBeNil()
    expect(adapter.spawnVehicle("fullsize", "police", { x = 0, y = 0, z = 0 }, { x = 1, y = 0, z = 0 })).toBeNil()
    expect(adapter.uiTrigger("x", {})).toBe(false)
    expect(#adapter.vehicleIds()).toBe(0)
    expect(adapter.configList()).toBeNil()
  end)
end)

describe("vehicles", function()
  it("spawns with the visual heading and teleports with the raw heading", function()
    local id = adapter.spawnVehicle("fullsize", "police", { x = 10, y = 0, z = 0 }, { x = 0, y = 1, z = 0 })
    expect(type(id)).toBe("number")
    expect(adapter.direction(id).y).toBeNear(1, 1e-9)
    expect(adapter.teleport(id, { x = 50, y = 5, z = 0 }, { x = 1, y = 0, z = 0 })).toBe("setPosRot")
    local pose = adapter.pose(id)
    expect(pose.pos.x).toBe(50)
    expect(pose.dir.x).toBeNear(1, 1e-9)
  end)

  it("reports the pose with a validity flag for garbage speeds (M0 bug 5)", function()
    local id = engine.addVehicle({})
    engine.garbageVelocityOnce = true
    adapter.teleport(id, { x = 1, y = 1, z = 0 }, { x = 1, y = 0, z = 0 })
    expect(adapter.pose(id).valid).toBe(false)
    expect(adapter.pose(id).valid).toBe(true)
  end)

  it("switches active and hidden state", function()
    local id = engine.addVehicle({})
    expect(adapter.setActive(id, false)).toBe(true)
    expect(adapter.isActive(id)).toBe(false)
    expect(adapter.setHidden(id, true)).toBe(true)
    expect(adapter.isHidden(id)).toBe(true)
  end)

  it("sets velocity through the reference node", function()
    local id = engine.addVehicle({})
    expect(adapter.setVelocity(id, 3, 4, 0)).toBe(true)
    expect(adapter.pose(id).speed).toBeNear(5, 1e-9)
  end)

  it("refuses the spawn box once the car has moved away from it", function()
    local id = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 } })
    local veh = engine.vehicle(id)
    veh.pos = { x = 400, y = 20, z = 0 }
    local d, why = adapter.dimensions(id)
    expect(d).toBe(nil)
    expect(why).toContain("moved")
  end)

  it("reads dimensions from the spawn box", function()
    local id = engine.addVehicle({ dir = { x = 1, y = 0, z = 0 } })
    local d = adapter.dimensions(id)
    expect(d.length).toBeNear(5, 1e-9)
    expect(d.width).toBeNear(2, 1e-9)
    expect(d.front).toBeNear(2.5, 1e-9)
    expect(d.rear).toBeNear(2.5, 1e-9)
  end)

  it("lists vehicles and finds the player", function()
    local a = engine.addVehicle({})
    local b = engine.addVehicle({})
    engine.playerId = b
    expect(adapter.vehicleIds()).toEqual({ a, b })
    expect(adapter.playerVehicleId()).toBe(b)
  end)

  it("reads a car's paint colour for the screen (the engine keeps it linear)", function()
    local id = engine.addVehicle({})
    expect(adapter.vehicleColor(id)).toBeNil()                    -- no colour on the object
    engine.vehicle(id).obj.color = { x = 1, y = 0.2140, z = 0, w = 1 }
    local c = adapter.vehicleColor(id)
    expect(c[1]).toBeNear(1, 1e-6)
    expect(c[2]).toBeNear(0.5, 0.01)                              -- linear 0.214 is sRGB 0.5
    expect(c[3]).toBe(0)
    expect(adapter.vehicleColor(9999)).toBeNil()
  end)

  it("deletes and marks vehicles", function()
    local id = engine.addVehicle({})
    expect(adapter.markIgnoredByTraffic(id)).toBe(true)
    expect(engine.vehicle(id).dyn.ignoreTraffic).toBe("true")
    expect(adapter.deleteVehicle(id)).toBe(true)
    expect(adapter.exists(id)).toBe(false)
    expect(adapter.deleteVehicle(id)).toBe(true)
  end)

  it("reports a spawn failure as nil, error", function()
    engine.failSpawn = true
    local id, err = adapter.spawnVehicle("fullsize", "police", { x = 0, y = 0, z = 0 }, { x = 1, y = 0, z = 0 })
    expect(id).toBeNil()
    expect(err).toContain("spawn failed")
  end)
end)

describe("vehicle Lua", function()
  it("serialises literals safely", function()
    expect(adapter.literal({ b = 1, a = "x\"y", [3] = true })).toBe('{[3]=true,a="x\\"y",b=1}')
    expect(adapter.literal(0 / 0)).toBe("0/0")
    expect(adapter.literal(math.huge)).toBe("math.huge")
    expect(function() adapter.literal(function() end) end).toThrow()
    local chunk = "return " .. adapter.literal({ speed = 12.5, mode = "follow", list = { 1, 2 } })
    local back = loadstring(chunk)()
    expect(back).toEqual({ speed = 12.5, mode = "follow", list = { 1, 2 } })
  end)

  it("repairs a car the vanilla way and says why when it cannot", function()
    local id, veh = engine.addVehicle({ pos = { x = 5, y = 0, z = 0 } })
    veh.pos = { x = 50, y = 0, z = 0 }
    expect(adapter.resetVehicle(id)).toBe(true)
    expect(veh.resets).toBe(1)
    expect(veh.flexResets).toBe(1)
    expect(veh.pos.x).toBe(5) -- back where it spawned: callers place it again
    local ok, why = adapter.resetVehicle(99999)
    expect(ok).toBe(false)
    expect(why).toBe("no vehicle")
    _G.RESET_PHYSICS = nil
    ok, why = adapter.resetVehicle(id)
    expect(ok).toBe(false)
    expect(why).toContain("RESET_PHYSICS")
  end)

  it("guards extension calls in the vehicle VM", function()
    local id = engine.addVehicle({})
    adapter.callVehicleExtension(id, "pog_driver", "command", { mode = "stop" })
    expect(engine.lua[id][1]).toBe('if pog_driver then pog_driver.command({mode="stop"}) end')
  end)
end)

describe("world", function()
  it("converts tables to vec3 for findClosestRoad (M0 bug 1)", function()
    -- Like the game (map.lua findClosestRoad): the two nodes of the closest edge, the distance to it.
    local n1, n2, dist = adapter.closestRoad({ x = 90, y = 3, z = 0 })
    expect(n1).toBe("a")
    expect(n2).toBe("b")
    expect(dist).toBeNear(3, 1e-9)
  end)

  it("finds the ground and reports clear rays as nil", function()
    engine.groundZ = 12
    expect(adapter.groundZ({ x = 0, y = 0, z = 14 })).toBeNear(12, 1e-9)
    expect(adapter.castRay({ x = 0, y = 0, z = 20 }, { x = 10, y = 0, z = 20 })).toBeNil()
  end)

  it("decides first person by the camera mode when the game names one, by position otherwise", function()
    local pos = { x = 0, y = 0, z = 1 }
    engine.camera.inside = false
    engine.camera.name = "driver"
    expect(adapter.firstPersonView(pos)).toBe(true)
    engine.camera.name = "occupant.rear_left"
    expect(adapter.firstPersonView(pos)).toBe(true)
    engine.camera.inside = true
    for _, name in ipairs({ "orbit", "onboard.hood", "chase", "relative", "pog_gapcam", "external" }) do
      engine.camera.name = name
      expect(adapter.firstPersonView(pos)).toBe(false)
    end
    engine.camera.name = nil
    expect(adapter.firstPersonView(pos)).toBe(true)
    engine.camera.inside = false
    expect(adapter.firstPersonView(pos)).toBe(false)
  end)

  it("reads the game's 1 / 0 answer for a camera inside the car (0 is not 'inside')", function()
    local pos = { x = 0, y = 0, z = 1 }
    engine.camera.inside = true
    expect(adapter.cameraInside(pos)).toBe(true)
    engine.camera.inside = false
    expect(adapter.cameraInside(pos)).toBe(false)
    -- a build that answers with booleans is read the same way
    _G.core_camera.isCameraInside = function() return true end
    expect(adapter.cameraInside(pos)).toBe(true)
    _G.core_camera.isCameraInside = function() return false end
    expect(adapter.cameraInside(pos)).toBe(false)
  end)

  it("reads the camera", function()
    expect(adapter.camera().fovDeg).toBe(65)
  end)

  it("reads the mouse cursor in window client pixels, nil when hidden or outside the window", function()
    expect(adapter.cursor()).toBe(nil) -- no cursor reported
    engine.cursor = { x = 960, y = 300 }
    local c = adapter.cursor()
    expect(c.x).toBe(960)
    expect(c.y).toBe(300)
    expect(c.w).toBe(1920)
    expect(c.h).toBe(1080)
    engine.window.ox, engine.window.oy = 100, 50 -- windowed: client area offset on the screen
    c = adapter.cursor()
    expect(c.x).toBe(860)
    expect(c.y).toBe(250)
    engine.cursor = { x = 50, y = 300 }        -- left of the client area
    expect(adapter.cursor()).toBe(nil)
    engine.cursor = { x = -1, y = -1 }         -- the game's "hidden"
    expect(adapter.cursor()).toBe(nil)
    _G.Point2I = nil                           -- no Point2I: origin taken as the screen corner
    engine.cursor = { x = 10, y = 20 }
    expect(adapter.cursor().x).toBe(10)
    _G.scenetree.findObject = function() return nil end
    expect(adapter.cursor()).toBe(nil)
  end)

  it("hides the game's mouse pointer and shows it again only if it hid it", function()
    expect(adapter.cursorHidden(true)).toBe(true)
    expect(engine.cursorVisible).toBe(false)
    expect(adapter.cursorHidden(true)).toBe(true)
    expect(engine.cursorSets).toBe(1) -- no call while it stays hidden
    expect(adapter.cursorHidden(false)).toBe(true)
    expect(engine.cursorVisible).toBe(true)
    engine.cursorVisible = false -- something else hid it (a game menu, the editor): not ours to show
    expect(adapter.cursorHidden(false)).toBe(true)
    expect(engine.cursorVisible).toBe(false)
  end)

  it("hides the pointer again when the game showed it while the mod wants it hidden", function()
    adapter.cursorHidden(true)
    engine.cursorVisible = true -- the game put it back (pause menu closed)
    adapter.cursorHidden(true)
    expect(engine.cursorVisible).toBe(false)
    adapter.cursorHidden(false)
  end)

  it("reads the cursor from imgui while the mod hides the pointer and the window reports -1, -1", function()
    engine.cursor = { x = -1, y = -1 }
    engine.imMouse = { x = 700, y = 400 }
    expect(adapter.cursor()).toBe(nil) -- not hidden by the mod: the game's "hidden" stays nil
    adapter.cursorHidden(true)
    local c = adapter.cursor()
    expect(c.x).toBe(700)
    expect(c.y).toBe(400)
    expect(c.w).toBe(1920)
    engine.imMouse = nil
    expect(adapter.cursor()).toBe(nil)
    adapter.cursorHidden(false)
  end)

  it("reads when and how the player last turned the camera", function()
    engine.cameraTurn = { ms = 120, by = "relative" }
    local t = adapter.cameraTurn()
    expect(math.abs(t.agoS - 0.12) < 1e-9).toBeTruthy()
    expect(t.by).toBe("relative")
    _G.core_camera.timeSinceLastRotation = nil
    expect(adapter.cameraTurn()).toBe(nil)
  end)
end)

describe("vanilla police and traffic", function()
  it("reads and writes pursuit variables as copies", function()
    local vars = adapter.pursuitVars()
    vars.strictness = 99
    expect(engine.policeVars.strictness).toBe(0.5)
    adapter.setPursuitVars({ strictness = 0 })
    expect(engine.policeVars.strictness).toBe(0)
  end)

  it("toggles gameplay_police.enabled", function()
    adapter.setVanillaPoliceEnabled(false)
    expect(adapter.vanillaPoliceEnabled()).toBe(false)
  end)

  it("removes the police traffic provider", function()
    adapter.unregisterTrafficProvider("police")
    expect(engine.trafficProviders.police).toBeNil()
  end)
end)

describe("ui, files, drawing, capabilities", function()
  it("pushes UI events and reads/writes JSON", function()
    adapter.uiTrigger("PogState", { a = 1 })
    expect(engine.uiEvents[1].name).toBe("PogState")
    adapter.writeJson("settings/pog/x.json", { v = 2 })
    expect(adapter.readJson("settings/pog/x.json").v).toBe(2)
  end)

  it("draws solid triangles through utils/debugDraw with a packed colour, depth tested", function()
    engine.draws = {}
    expect(adapter.drawTriSolid({ x = 0, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 0, y = 1, z = 0 },
      { 1, 0, 0, 1 })).toBe(true)
    local d = engine.draws[#engine.draws]
    expect(d[1]).toBe("tri")
    expect(d[5]).toBe(((255 * 256 + 0) * 256 + 0) * 256 + 255)
    expect(d[6]).toBe(true)
  end)

  it("stops calling a draw function after it fails once", function()
    local calls = 0
    _G.debugDrawer.drawSphere = function() calls = calls + 1; error("bad signature") end
    adapter.drawSphere({ x = 0, y = 0, z = 0 }, 1, { 1, 0, 0, 1 })
    adapter.drawSphere({ x = 0, y = 0, z = 0 }, 1, { 1, 0, 0, 1 })
    expect(calls).toBe(1)
    expect(adapter.drawFailures().drawSphere).toContain("bad signature")
  end)

  it("reports capabilities", function()
    local caps = adapter.capabilities()
    expect(caps["map.findClosestRoad"]).toBe(true)
    expect(caps["os.clockhp"]).toBe(false)
  end)
end)

describe("vehicle setup", function()
  it("returns plain copies of the model, parts and tuning vars", function()
    local id, veh = engine.addVehicle({ model = "sunburst2", config = "sport" })
    veh.parts = { engine = "turbo", wheels = "drag" }
    veh.vars = { ["$boost"] = 1.4 }
    local s = adapter.vehicleSetup(id)
    expect(s.model).toBe("sunburst2")
    expect(s.configFile).toBe("vehicles/sunburst2/sport.pc")
    expect(s.parts).toEqual({ engine = "turbo", wheels = "drag" })
    expect(s.vars["$boost"]).toBe(1.4)
    expect(adapter.vehicleSetup(424242)).toBeNil()
  end)

  it("reads the parts tree that loaded cars carry instead of config.parts", function()
    local id, veh = engine.addVehicle({ model = "sunburst2", config = "sport" })
    veh.partsTree = { children = { engine = { id = "engine", chosenPartName = "turbo", children = {
      intake = { id = "intake", chosenPartName = "" } } } } }
    expect(adapter.vehicleSetup(id).parts).toEqual({ engine = "turbo", intake = "" })
    expect(adapter.vehicleParts(id)).toEqual({ engine = "turbo", intake = "" })
    expect(adapter.vehicleParts(424242)).toBeNil()
  end)
end)

describe("officers: seat figures and the walking figure", function()
  it("finds the front seats and tells the driver's from the passenger's", function()
    local id = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    local seats = adapter.frontSeats(id)
    expect(seats.driver).toBe("FL")
    expect(seats.passenger).toBe("FR")
    engine.noSeats[id] = true
    local none, why = adapter.frontSeats(id)
    expect(none).toBeNil()
    expect(why).toBe("no seats in the seat system")
  end)

  it("seats a figure in uniform colour, leaves the game's random alone, and takes it out again", function()
    local id = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    local real = math.random
    expect(adapter.setSeatFigure(id, "FR", true)).toBe(true)
    expect(math.random).toBe(real)
    local c = engine.seats[id].FR.color
    expect(c.r).toBe(adapter.OFFICER_COLOR.r)
    expect(c.g).toBe(adapter.OFFICER_COLOR.g)
    expect(c.b).toBe(adapter.OFFICER_COLOR.b)
    local ok, why = adapter.setSeatFigure(id, "XX", true)
    expect(ok).toBe(false)
    expect(why).toBe("invalidSeat")
    expect(math.random).toBe(real)
    expect(adapter.setSeatFigure(id, "FR", false)).toBe(true)
    expect(engine.seats[id].FR).toBeNil()
    expect(adapter.setSeatFigure(id, "FR", false)).toBe(true) -- already empty is fine
    adapter.setSeatFigure(id, "FL", true)
    adapter.clearSeatFigures(id)
    expect(engine.seats[id]).toBeNil()
  end)

  it("spawns the walking figure the way the game does for the player on foot", function()
    local id = adapter.spawnWalker({ x = 5, y = 6, z = 1 }, { x = 0, y = 1, z = 0 })
    local w = engine.vehicle(id)
    expect(w.model).toBe("unicycle")
    expect(w.config.format).toBe(2)
    expect(w.config.parts.unicycle_meshes).toBe("unicycle_character")
    expect(w.pos.x).toBe(5)
    engine.failSpawn = true
    expect(adapter.spawnWalker({ x = 5, y = 6, z = 1 }, { x = 0, y = 1, z = 0 })).toBeNil()
  end)

  it("reads a game option with the caller's default", function()
    expect(adapter.gameSetting("enableSeatOccupants", true)).toBe(true)
    engine.gameSettings.enableSeatOccupants = false
    expect(adapter.gameSetting("enableSeatOccupants", true)).toBe(false)
    _G.settings = nil
    expect(adapter.gameSetting("enableSeatOccupants", true)).toBeNil()
  end)

  it("answers without the game's seat system", function()
    _G.gameplay_seatOccupants = nil
    expect(adapter.frontSeats(1)).toBeNil()
    expect(adapter.setSeatFigure(1, "FL", true)).toBe(false)
    expect(adapter.clearSeatFigures(1)).toBe(false)
  end)
end)

describe("debug drawing", function()
  it("draws text even when the colour arguments are not tables (a boolean crashed a draw task in game)", function()
    expect(adapter.drawText({ x = 0, y = 0, z = 0 }, "hi", { 1, 1, 1, 1 }, true)).toBeTruthy()
    expect(adapter.drawLine({ x = 0, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, false)).toBeTruthy()
    expect(#engine.draws).toBe(2)
  end)
end)

describe("light bar off from outside", function()
  -- Runs the command the car would get, with stand-ins for the car's electrics and its link to the game.
  local function runInCar(chunk, level)
    local sets, reply = {}, nil
    local f = assert(loadstring(chunk))
    setfenv(f, {
      electrics = { values = { lightbar = level }, set_lightbar_signal = function(n) sets[#sets + 1] = n end },
      obj = { queueGameEngineLua = function(_, s) reply = s end },
    })
    f()
    return sets, reply
  end

  it("switches a lit bar off and reports the level it found", function()
    local id = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 } })
    expect(adapter.lightbarOff(id, "pog_police_pool.onWokeLit")).toBe(true)
    local sets, reply = runInCar(engine.lua[id][1], 2)
    expect(sets).toEqual({ 0 })
    expect(reply).toBe(string.format("pog_police_pool.onWokeLit(%d,2)", id))
  end)

  it("leaves a dark car alone and says nothing", function()
    local id = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 } })
    adapter.lightbarOff(id, "pog_police_pool.onWokeLit")
    local sets, reply = runInCar(engine.lua[id][1], 0)
    expect(#sets).toBe(0)
    expect(reply).toBeNil()
  end)
end)

describe("keyboard for HUD app text boxes", function()
  it("passes the focus to the engine's setCEFTyping and is safe without it", function()
    local calls = {}
    _G.setCEFTyping = function(on) calls[#calls + 1] = on end
    expect(adapter.setTyping(true)).toBe(true)
    expect(adapter.setTyping(false)).toBe(true)
    expect(adapter.setTyping(nil)).toBe(true)
    expect(calls).toEqual({ true, false, false })
    _G.setCEFTyping = nil
    local ok, why = adapter.setTyping(true)
    expect(ok).toBe(false)
    expect(why).toContain("setCEFTyping")
  end)
end)
