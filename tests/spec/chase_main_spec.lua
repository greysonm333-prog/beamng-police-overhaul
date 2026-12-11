-- pog_chase_main against the fake engine with the real pool and drivers: spawning, the radar
-- stop, losing sight, search and escape, stuck recovery, settings. Plumbing only: how the
-- cars actually drive is decided in game.

local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, ctx, chase, pool, drivers, player, emitted

-- Straight east-west road through the origin, a node every 50 m from -600 to 600.
local function road()
  local nodes = {}
  for i = -12, 12 do
    local links = {}
    if i > -12 then links["n" .. (i - 1)] = { drivability = 1, speedLimit = 20 } end
    if i < 12 then links["n" .. (i + 1)] = { drivability = 1, speedLimit = 20 } end
    nodes["n" .. i] = { pos = { x = i * 50, y = 0, z = 0 }, radius = 4, links = links }
  end
  return nodes
end

local function step(seconds, dt)
  dt = dt or 0.1
  for _ = 1, math.floor(seconds / dt + 0.5) do core.scheduler.update(dt) end
end

local function unitId() return chase._state().unit and chase._state().unit.vehId end
local function lua(id) return engine.lua[id] or {} end
local function lastCommand(id)
  local l = lua(id)
  for i = #l, 1, -1 do
    if l[i]:find("pog_driver.command(", 1, true) then return l[i] end
  end
  return ""
end
local function anyLua(id, pattern)
  for _, c in ipairs(lua(id)) do if c:find(pattern, 1, true) then return true end end
  return false
end
local function messages(pattern)
  local n = 0
  for _, m in ipairs(engine.messages) do if m:find(pattern, 1, true) then n = n + 1 end end
  return n
end

-- Put the cop at (x, y) heading +x, and the player `ahead` m in front of it moving at `speed`.
local function stage(ahead, speed)
  local cop = engine.vehicle(unitId())
  cop.pos, cop.dir, cop.vel = { x = 100, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
  local p = engine.vehicle(player)
  p.pos, p.dir, p.vel = { x = 100 + ahead, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = speed, y = 0, z = 0 }
  return cop, p
end

local function start(opts)
  opts = opts or {}
  Fake.uninstall()
  engine = Fake.install({ roadNodes = opts.roadNodes or road() })
  core = Fake.loadCore()
  _G.pog_police_configs = load("lua/ge/extensions/pog/police/configs.lua")
  pool = load("lua/ge/extensions/pog/police/pool.lua")
  drivers = load("lua/ge/extensions/pog/police/drivers.lua")
  _G.pog_police_pool, _G.pog_police_drivers = pool, drivers
  for _, name in ipairs({ "knowledge", "heat", "perception", "radio", "brain", "roads", "predict", "tactics",
    "squad", "command", "gunfire", "lightbar", "profile", "shooting", "witness", "corridor", "racing", "contain",
    "blockade", "pit", "force", "marksman", "firepos", "gunfight", "dismount", "straggler", "ctx", "fleet", "drive",
    "team", "shots", "report", "arrest" }) do
    _G["pog_chase_" .. name] = load("lua/ge/extensions/pog/chase/" .. name .. ".lua")
  end
  chase = load("lua/ge/extensions/pog/chase/main.lua")
  _G.pog_chase_main = chase
  pool.onExtensionLoaded()
  drivers.onExtensionLoaded()
  chase.onExtensionLoaded()
  core.config.set("pool.size", opts.poolSize or 2)
  core.config.set("chase.maxBackups", 0) -- single-unit tests; backup tests turn it on
  core.config.set("chase.raceDriver", false) -- the game's AI drives, as before; the race tests turn it on
  core.config.set("chase.containEnabled", false) -- a stopped car is pulled in behind, as before; see "boxing in"
  for k, v in pairs(opts.config or {}) do core.config.set(k, v) end
  player = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 }, dir = { x = 0, y = 1, z = 0 }, model = "covet" })
  engine.playerId = player
  -- Camera behind the player looking north: the road east and west is out of view.
  engine.camera = { pos = { x = 0, y = -8, z = 2 }, fwd = { x = 0, y = 1, z = 0 }, fov = 65 }
  ctx = Fake.context(core)
  emitted = {}
  for _, name in ipairs({ "chase.stateChanged", "chase.outcome", "chase.radio" }) do
    core.events.on(name, function(p) emitted[#emitted + 1] = { name, p } end)
  end
  pool.pogStart(ctx)
  drivers.pogStart(ctx)
  chase.pogStart(ctx)
  pool.pogLevelReady(ctx)
  chase.pogLevelReady(ctx)
end

local function outcomes()
  local list = {}
  for _, e in ipairs(emitted) do if e[1] == "chase.outcome" then list[#list + 1] = e[2] end end
  return list
end

before_each(function()
  if chase and chase._state().ctx then chase.pogStop(ctx) end -- previous test's chase (no after_each)
end)

describe("spawning", function()
  it("builds the road index, then places one unit on the road out of view and patrols", function()
    start()
    step(3)
    local s = chase.pogStatus()
    expect(s.indexReady).toBe(true)
    expect(s.indexNodes).toBe(25)
    local id = unitId()
    expect(id ~= nil).toBe(true)
    local pos = engine.vehicle(id).pos
    local d = math.sqrt(pos.x ^ 2 + pos.y ^ 2)
    expect(d >= 150 and d <= 300).toBe(true)
    expect(math.abs(pos.y) < 1).toBe(true)
    expect(lastCommand(id)).toContain('mode="aiTraffic"')
    expect(s.spawns).toBe(1)
    expect(pool.counts().active).toBe(1)
  end)

  it("never places a unit in plain view", function()
    start()
    engine.camera.fwd = { x = 1, y = 0, z = 0 } -- looking east down the road
    step(3)
    local id = unitId()
    expect(id ~= nil).toBe(true)
    expect(engine.vehicle(id).pos.x < 0).toBe(true) -- west, behind the camera
  end)

  it("keeps trying while every spot is in view, and says why", function()
    start()
    engine.camera.fov = 360
    step(3)
    expect(unitId()).toBe(nil)
    expect(chase.pogStatus().lastSpawnError).toBe("in view")
  end)

  it("removes the unit when the chase is switched off and brings one back when on", function()
    start()
    step(3)
    expect(unitId() ~= nil).toBe(true)
    core.config.set("chase.enabled", false)
    expect(unitId()).toBe(nil)
    expect(pool.counts().active).toBe(0)
    step(3)
    expect(unitId()).toBe(nil)
    core.config.set("chase.enabled", true)
    step(3)
    expect(unitId() ~= nil).toBe(true)
  end)

  it("sends a pursuing unit that falls far behind back to the pool, out of view, and brings another", function()
    start()
    step(3)
    local first = unitId()
    local cop, p = stage(80, 10)
    step(1)
    chase.offense("failToYield")
    chase.force("pursuit")
    -- (A helicopter's eye, in effect: the unit keeps the suspect in sight however far, so the pursuit holds.)
    local P = _G.pog_chase_perception
    local look = P.look
    P.look = function(eye, dt, ...) local _, r, d = look(eye, dt, ...) eye.seen = true return true, r, d end
    -- The suspect pulls away east at 30 m/s, the unit follows at 10 m/s 800 m behind, west of the camera's view.
    local t = 0
    for _ = 1, 60 do
      t = t + 0.5
      p.pos = { x = 100 + 400 + 30 * t, y = 0, z = 0 }
      p.vel = { x = 30, y = 0, z = 0 }
      if unitId() == first then cop.pos, cop.vel = { x = -300 + 10 * t, y = 0, z = 0 }, { x = 10, y = 0, z = 0 } end
      step(0.5)
      if chase.pogStatus().stragglers > 0 then break end
    end
    P.look = look
    expect(chase.pogStatus().stragglers).toBe(1)
    expect(unitId() ~= first).toBe(true)
  end)

  it("puts the straggler's replacement ahead of the suspect on his road, rolling his way", function()
    local nodes = {}
    for i = -12, 60 do
      local links = {}
      if i > -12 then links["n" .. (i - 1)] = { drivability = 1, speedLimit = 30 } end
      if i < 60 then links["n" .. (i + 1)] = { drivability = 1, speedLimit = 30 } end
      nodes["n" .. i] = { pos = { x = i * 50, y = 0, z = 0 }, radius = 4, links = links }
    end
    start({ roadNodes = nodes })
    step(3)
    local cop, p = stage(80, 10)
    step(1)
    chase.offense("failToYield")
    chase.force("pursuit")
    local P = _G.pog_chase_perception
    local look = P.look
    P.look = function(eye, dt, ...) local _, r, d = look(eye, dt, ...) eye.seen = true return true, r, d end
    local t = 0
    for _ = 1, 60 do
      t = t + 0.5
      p.pos = { x = 180 + 30 * t, y = 0, z = 0 }
      p.vel = { x = 30, y = 0, z = 0 }
      cop.pos, cop.vel = { x = -300 + 10 * t, y = 0, z = 0 }, { x = 10, y = 0, z = 0 }
      step(0.5)
      -- (The pool may hand back the same car id, so the swap is read from the status, not from the id.)
      if chase.pogStatus().placedAhead > 0 then break end
    end
    P.look = look
    local s = chase.pogStatus()
    expect(s.stragglers).toBe(1)
    expect(s.placedAhead).toBe(1)
    local fresh = engine.vehicle(unitId())
    local ahead = fresh.pos.x - p.pos.x
    expect(ahead >= 120 and ahead <= 460).toBeTruthy() -- 7 s of his driving at 30 m/s: ~210 m
    expect(fresh.dir.x > 0.9).toBeTruthy()
  end)

  it("places it around him as before when chase.swapAhead is off", function()
    start({ config = { ["chase.swapAhead"] = false } })
    step(3)
    local _, p = stage(80, 20)
    step(1)
    chase.offense("failToYield")
    chase.force("pursuit")
    p.vel = { x = 20, y = 0, z = 0 }
    chase.spawn()
    step(3)
    expect(chase.pogStatus().placedAhead).toBe(0)
  end)

  it("moves a patrol unit up when it is left far behind", function()
    start({ config = { ["chase.relocateM"] = 200 } })
    step(3)
    local first = unitId()
    engine.vehicle(first).pos = { x = 600, y = 0, z = 0 }
    step(18)
    expect(chase.pogStatus().relocations).toBe(1)
    local pos = engine.vehicle(unitId()).pos
    expect(math.abs(pos.x) <= 300).toBe(true)
  end)
end)

describe("radar stop and pursuit", function()
  it("stops a speeder the radar catches: lights, radio, offense, follow", function()
    start()
    step(3)
    local id = unitId()
    stage(80, 30) -- 67 mph on a 20 m/s (45 mph) road
    step(1)
    local s = chase.pogStatus()
    expect(s.state).toBe("stop")
    expect(s.offenses).toEqual({ "speeding" })
    expect(anyLua(id, "pog_driver.setLights(2)")).toBe(false) -- the officer needs a moment to flick it on
    expect(lastCommand(id)).toContain('mode="aiFollow"')
    expect(lastCommand(id)).toContain("targetId=" .. player)
    step(2.5)
    expect(anyLua(id, "pog_driver.setLights(2)")).toBe(true)
    expect(messages("radar hit")).toBe(1)
    expect(messages("the Covet")).toBe(1)
  end)

  it("pulls over a car with no plates (POG parts kit) when a unit gets close, at legal speed", function()
    start()
    _G.pog_parts_main = { loadout = function() return { kit = true, plate = "none" } end }
    step(3)
    stage(25, 12)
    step(1)
    _G.pog_parts_main = nil
    local s = chase.pogStatus()
    expect(s.state).toBe("stop")
    expect(s.offenses).toEqual({ "no license plates" })
    expect(messages("with no plates")).toBe(1)
  end)

  it("shows police radio messages on screen without any POG item, unless radio toasts are off", function()
    start()
    step(3)
    stage(80, 30) -- speeding: radar stop, radio call
    step(2)
    expect(messages("radar hit")).toBe(1)
    chase.pogStop(ctx)
    start({ config = { ["chase.radioToasts"] = false } })
    step(3)
    stage(80, 30)
    step(2)
    local heard = 0
    for _, e in ipairs(emitted) do if e[1] == "chase.radio" then heard = heard + 1 end end
    expect(heard > 0).toBe(true) -- the radio still runs; only the on-screen message is off
    expect(messages("radar hit")).toBe(0)
  end)

  it("no plates stop: nothing without the parts kit, with plates on, or with chase.noPlateStops off", function()
    start()
    step(3)
    stage(25, 12)
    step(1)
    expect(chase.pogStatus().state).toBe("patrol") -- pog_parts_main absent
    _G.pog_parts_main = { loadout = function() return { plate = "quiet" } end }
    step(1)
    expect(chase.pogStatus().state).toBe("patrol")
    _G.pog_parts_main = { loadout = function() error("not ready") end }
    step(1)
    expect(chase.pogStatus().state).toBe("patrol")
    core.config.set("chase.noPlateStops", false)
    _G.pog_parts_main = { loadout = function() return { plate = "none" } end }
    step(1)
    _G.pog_parts_main = nil
    expect(chase.pogStatus().state).toBe("patrol")
  end)

  it("ignores a driver under the tolerance", function()
    start()
    step(3)
    stage(80, 22) -- 2 m/s over
    step(1)
    expect(chase.pogStatus().state).toBe("patrol")
  end)

  it("writes a ticket when the driver pulls over", function()
    start()
    step(3)
    local _, p = stage(80, 30)
    step(1)
    p.vel = { x = 0, y = 0, z = 0 }
    p.pos = { x = 125, y = 0, z = 0 }
    step(5)
    local o = outcomes()
    expect(#o).toBe(1)
    expect(o[1].kind).toBe("ticket")
    expect(chase.pogStatus().state).toBe("clear")
    expect(engine.files["settings/pog/chase/history.json"].scorecards[1].kind).toBe("ticket")
    local ui = false
    for _, e in ipairs(engine.uiEvents) do if e.name == "PogChaseOutcome" then ui = true end end
    expect(ui).toBe(true)
  end)
end)

describe("arrest", function()
  local function logged(pattern)
    for _, e in ipairs(core.log.recent()) do
      if tostring(e.msg or e.message or e.text or ""):find(pattern, 1, true) then return true end
    end
    return false
  end

  -- A pursuit with the unit 30 m behind the suspect, both at `speed`; then both come to a stop beside each
  -- other, the unit braking at `decel` m/s2 (well beyond brakes: it hit something).
  local function stopBeside(decel)
    start()
    step(3)
    local cop, p = stage(30, 0)
    step(1)
    chase.offense("failToYield")
    chase.force("pursuit")
    local v = 20
    cop.vel, p.vel = { x = v, y = 0, z = 0 }, { x = v, y = 0, z = 0 }
    step(1)
    while v > 0 do
      v = math.max(0, v - decel * 0.1)
      cop.vel, p.vel = { x = v, y = 0, z = 0 }, { x = v, y = 0, z = 0 }
      step(0.1)
    end
    p.pos = { x = cop.pos.x + 8, y = 0, z = 0 }
    return cop, p
  end

  it("a unit that crashed into a pole cannot arrest the suspect stopped beside it (Greyson, 2026-12-11)",
    function()
      stopBeside(90)
      step(8)
      expect(logged("crashed (")).toBe(true)
      expect(#outcomes()).toBe(0)
      expect(chase.pogStatus().state).toBe("pursuit")
    end)

  it("a unit over chase.arrestMaxDamage cannot arrest; with the limit off (0) it can", function()
    local cop = stopBeside(8)
    engine.vehicle(cop.id).damage = 50000
    core.config.set("chase.arrestMaxDamage", 20000)
    step(8)
    expect(#outcomes()).toBe(0)
    core.config.set("chase.arrestMaxDamage", 0)
    step(6)
    expect(#outcomes()).toBe(1)
    expect(logged("(damage 50000)")).toBe(true)
  end)

  it("an able unit arrests, and the forced pursuit's duration is counted from when it was forced", function()
    stopBeside(8)
    step(6)
    expect(logged("crashed (")).toBe(false)
    local o = outcomes()
    expect(#o).toBe(1)
    expect(o[1].kind).toBe("arrest")
    expect(o[1].durationS > 5).toBe(true)
    expect(logged("arrest by ")).toBe(true)
  end)
end)

describe("losing the suspect", function()
  local function pursue()
    start()
    step(3)
    local cop, p = stage(80, 10) -- legal speed: seen, no stop
    step(1)
    chase.offense("failToYield") -- what a real pursuit starts with (level 1)
    chase.force("pursuit")
    p.vel = { x = 25, y = 0, z = 0 }
    step(0.5)
    return cop, p
  end

  it("sees a car with the POG blackout switch on only from closer at night", function()
    start()
    step(3)
    engine.night = true
    stage(100, 10)
    step(1)
    expect(chase._state().unit.eye.seen).toBe(true)
    _G.pog_parts_lights = { effects = function() return { blackout = true } end }
    step(2)
    expect(chase._state().unit.eye.seen).toBe(false)
    expect(chase._state().lastSightReason).toBe("range")
    _G.pog_parts_lights = nil
    engine.night = false
  end)

  it("drives hot to the road node nearest the believed position after losing sight", function()
    local _, p = pursue()
    expect(chase.pogStatus().state).toBe("pursuit")
    engine.walls = { { 150, -20, 150, 20 } } -- wall across the road between them
    p.pos = { x = 300, y = 0, z = 0 }
    p.vel = { x = 0, y = 0, z = 0 }
    step(6.5) -- 4 s of grace; the lost-sight call waits for the routine "still with it" call to finish
    local s = chase.pogStatus()
    expect(s.state).toBe("lost")
    expect(lastCommand(unitId())).toContain('mode="aiGoto"')
    expect(lastCommand(unitId())).toContain("node=")
    expect(lastCommand(unitId())).toContain("speedCap=30")
    expect(messages("lost sight")).toBe(1)
  end)

  it("searches when the track is lost and clears with an escape after the time-out", function()
    local cop, p = pursue()
    engine.walls = { { 150, -20, 150, 20 } }
    p.pos, p.vel = { x = 300, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    cop.vel = { x = 5, y = 0, z = 0 } -- driving (the fake does not move it), so never "stuck"
    chase._state().brain.cfg.searchTimeoutS = 10
    step(30) -- knowledge loses the track after 25 s without a sighting
    expect(chase.pogStatus().state).toBe("search")
    expect(lastCommand(unitId())).toContain("speedCap=16")
    step(11)
    local o = outcomes()
    expect(#o).toBe(1)
    expect(o[1].kind).toBe("escape")
    expect(o[1].offenses[1]).toBe("failure to yield")
    expect(chase.pogStatus().level >= 1).toBe(true) -- the record stays after an escape
  end)

  it("replaces a unit that stops moving and puts it near the last known position", function()
    local _, p = pursue()
    engine.walls = { { 150, -20, 150, 20 } }
    p.pos, p.vel = { x = 300, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    local first = unitId()
    step(9) -- lost, not moving for 8 s: stuck
    expect(chase.pogStatus().state).toBe("disabled")
    step(8)
    local s = chase.pogStatus()
    expect(s.respawns).toBe(1)
    expect(unitId() ~= nil).toBe(true)
    expect(pool.counts().active).toBe(1)
    local pos = engine.vehicle(unitId()).pos
    local d = math.sqrt((pos.x - 300) ^ 2 + pos.y ^ 2)
    expect(d >= 120 and d <= 250).toBe(true)
    expect(first ~= nil).toBe(true)
  end)

  it("takes a unit whose driver aborted out of the pursuit", function()
    pursue()
    core.events.emit("drivers.aborted", { vehId = unitId(), reason = "lateral (error 4.0 m)" })
    step(0.2)
    local s = chase.pogStatus()
    expect(s.state).toBe("disabled")
    expect(s.lastAbortReason).toContain("lateral")
  end)
end)

describe("pro pursuit tactics", function()
  -- Wanted (level 3) and forced into a pursuit with the cop `gap` m behind, both heading +x at `speed`.
  local function chaseFrom(gap, speed, playerHeading, config)
    start({ config = config })
    step(3)
    local cop, p = stage(gap, 10)
    step(1)
    chase.offense("stolen")
    chase.force("pursuit")
    cop.vel = { x = speed, y = 0, z = 0 }
    p.vel = { x = speed * (playerHeading or 1), y = 0, z = 0 }
    p.dir = { x = playerHeading or 1, y = 0, z = 0 }
    return cop, p
  end

  it("goes for the intercept point ahead of an oncoming suspect, driving hot", function()
    chaseFrom(150, 20, -1) -- player at x = 250 coming towards the cop at x = 100
    step(0.6)
    local s = chase.pogStatus()
    expect(s.state).toBe("pursuit")
    expect(s.tactics.mode).toBe("intercept")
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="aiGoto"')
    expect(cmd).toContain('node="n3"') -- x = 150: the first node it reaches before the suspect
    expect(cmd).toContain("hot=true")
    expect(cmd).toContain("aggression=0.75")
  end)

  it("presses the suspect with vanilla chase mode when close", function()
    chaseFrom(20, 15)
    step(0.6)
    expect(chase.pogStatus().tactics.mode).toBe("follow")
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="aiChase"')
    expect(cmd).toContain("aggression=0.75")
  end)

  it("uses follow mode close in when chase.pressMode asks for it", function()
    chaseFrom(20, 15)
    core.config.set("chase.pressMode", "follow")
    step(0.6)
    expect(lastCommand(unitId())).toContain('mode="aiFollow"')
  end)

  -- Our own follow controller is capped at drivers.maxSpeed (25 m/s, 56 mph): behind a suspect that is
  -- faster than that (a highway lane the map's road does not cover counts as off-road) it only falls back.
  it("does not put the capped follow controller behind an off-road suspect that is faster than its cap", function()
    local _, p = chaseFrom(20, 15)
    p.pos = { x = 130, y = 40, z = 0 } -- 36 m off the road
    p.vel = { x = 32, y = 0, z = 0 }
    step(1.0)
    expect(chase.pogStatus().tactics.mode).toBe("trail")
    expect(lastCommand(unitId())).toContain('mode="aiChase"')
  end)

  it("tracks an off-road suspect with our controller and hands over to AI when it gives up", function()
    local _, p = chaseFrom(20, 15)
    p.pos = { x = 130, y = 40, z = 0 } -- 36 m off the road
    step(1.0)
    expect(chase.pogStatus().tactics.mode).toBe("trail")
    expect(lastCommand(unitId())).toContain('mode="follow"')
    step(3)
    expect(messages("suspect is off-road")).toBe(1)
    core.events.emit("drivers.aborted", { vehId = unitId(), reason = "lateral (error 4.0 m)" })
    step(0.3)
    local s = chase.pogStatus()
    expect(s.state).toBe("pursuit")
    expect(lastCommand(unitId())).toContain('mode="aiChase"')
    -- a stuck car is still taken out
    core.events.emit("drivers.aborted", { vehId = unitId(), reason = "stuck (at s 1.0 y 0.0, 0.0 m/s)" })
    step(0.3)
    expect(chase.pogStatus().state).toBe("disabled")
  end)

  it("PITs on a straight road in a serious chase and reads the result from telemetry", function()
    chaseFrom(12, 15)
    step(3.6)
    local s = chase.pogStatus()
    expect(s.tactics.mode).toBe("pit")
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="pit"')
    expect(cmd).toContain('side=')
    step(2)
    expect(messages("attempting a PIT")).toBe(1)
    -- the unit's nose touches the suspect's rear quarter (the suspect at x = 112): the contact is logged
    local cop, pl = engine.vehicle(unitId()), engine.vehicle(player)
    cop.pos = { x = pl.pos.x - 1.5 - 2.5, y = 1.2, z = 0 }
    step(0.2)
    cop.pos = { x = 100, y = 0, z = 0 }
    drivers.onTelemetry(unitId(), { attached = true, mode = "pit", pitPhase = "clear", pitResult = "spun",
      gapError = 0.4, lateralError = -0.2 })
    step(0.3)
    s = chase.pogStatus()
    expect(s.tactics.mode).toBe("follow")
    expect(s.tactics.pitLastResult).toBe("spun")
    expect(lastCommand(unitId())).toContain('mode="aiChase"')
    -- for reading the run afterwards: how it ended, the speeds, where the unit was
    local told = 0
    for _, e in ipairs(core.log.recent()) do
      if e.message:find("PIT ended (spun): unit 34 mph, suspect 34 mph, 0.4 m short of its place along, "
          .. "0.2 m left of it", 1, true) then
        told = told + 1
      end
    end
    expect(told).toBe(1)
    step(3)
    expect(messages("PIT successful")).toBe(1)
    local contact = 0
    for _, e in ipairs(core.log.recent()) do
      if e.message:find("PIT contact: unit 34 mph, suspect 34 mph, nose 0 deg in", 1, true) then
        contact = contact + 1
      end
    end
    expect(contact).toBe(1)
  end)

  it("a lone unit PITs without waiting for backup by default", function()
    start()
    expect(core.config.get("chase.pitNeedsBackup")).toBe(false)
  end)

  it("waits with the PIT until a second unit is close enough to pin the car", function()
    chaseFrom(12, 15, 1, { ["chase.pitNeedsBackup"] = true })
    step(5)
    local s = chase.pogStatus()
    expect(s.tactics.mode).toBe("follow")
    expect(s.tactics.pitAttempts).toBe(0)
    expect(s.pit.allowed).toBe(false)
    expect(s.pit.why).toBe("no backup")
  end)

  it("pushes from the side away from a wall, and not at all between two walls", function()
    chaseFrom(12, 15)
    engine.walls = { { 0, 4, 2000, 4 } } -- along the left edge of the road (the cars head +x)
    step(3.6)
    local s = chase.pogStatus()
    expect(s.tactics.mode).toBe("pit")
    expect(lastCommand(unitId())).toContain('side="right"')
    expect(s.pit.side).toBe("right")
    expect(s.pit.roomLeft).toBeNear(4 - 0.95, 0.3)

    chaseFrom(12, 15)
    engine.walls = { { 0, 4, 2000, 4 }, { 0, -4, 2000, -4 } }
    step(5)
    s = chase.pogStatus()
    expect(s.tactics.mode).toBe("follow")
    expect(s.pit.why).toBe("no room")
  end)

  it("does not PIT with a bystander's car close ahead, and calls a running PIT off for one", function()
    chaseFrom(12, 15) -- the suspect at x = 112: a car 12 m ahead in the next lane is in the way (loose zone)
    local car = engine.addVehicle({ pos = { x = 124, y = -3.5, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    engine.vehicle(car).vel = { x = 15, y = 0, z = 0 }
    engine.traffic[car] = { role = { name = "standard" } }
    step(5)
    local s = chase.pogStatus()
    expect(s.tactics.mode).toBe("follow")
    expect(s.pit.why).toBe("bystanders")
    expect(s.pit.bystanders).toBe(1)

    chaseFrom(12, 15)
    step(3.6)
    expect(chase.pogStatus().tactics.mode).toBe("pit")
    car = engine.addVehicle({ pos = { x = 140, y = -3.5, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    engine.vehicle(car).vel = { x = 15, y = 0, z = 0 }
    engine.traffic[car] = { role = { name = "standard" } }
    step(1)
    expect(chase.pogStatus().tactics.mode).toBe("pit") -- 28 m ahead: the push goes on (strict stopped it)
    car = engine.addVehicle({ pos = { x = 118, y = -3.5, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    engine.vehicle(car).vel = { x = 15, y = 0, z = 0 }
    engine.traffic[car] = { role = { name = "standard" } }
    step(1)
    s = chase.pogStatus()
    expect(s.tactics.mode).toBe("follow")
    expect(s.tactics.pitLastResult).toBe("bystanders")
  end)

  it("PITs past traffic with chase.pitBystanders off", function()
    chaseFrom(12, 15, nil, { ["chase.pitBystanders"] = "off" })
    local car = engine.addVehicle({ pos = { x = 120, y = -3.5, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    engine.vehicle(car).vel = { x = 15, y = 0, z = 0 }
    engine.traffic[car] = { role = { name = "standard" } }
    step(3.6)
    expect(chase.pogStatus().tactics.mode).toBe("pit")
    expect(chase.pogStatus().pit.bystanders).toBe(0)
  end)

  it("boxes the car in at once after a PIT has spun it, while it still slides", function()
    local _, p = chaseFrom(12, 15, 1, { ["chase.containEnabled"] = true })
    step(3.6)
    expect(chase.pogStatus().tactics.mode).toBe("pit")
    p.vel = { x = 7, y = 0, z = 0 }
    step(1)
    expect(chase.pogStatus().contain.active).toBe(false)
    drivers.onTelemetry(unitId(), { attached = true, mode = "pit", pitPhase = "clear", pitResult = "spun" })
    step(0.5)
    local s = chase.pogStatus()
    expect(s.tactics.pitLastResult).toBe("spun")
    expect(s.contain.active).toBe(true)
    step(7) -- the moment passes: a car still doing 7 m/s has driven off
    expect(chase.pogStatus().contain.active).toBe(false)
  end)

  it("never PITs when it is switched off, and ignores telemetry older than the attempt", function()
    start({ config = { ["chase.pitEnabled"] = false } })
    step(3)
    local cop, p = stage(12, 10)
    step(1)
    chase.offense("stolen")
    chase.force("pursuit")
    cop.vel, p.vel = { x = 15, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    step(6)
    expect(chase.pogStatus().tactics.mode).toBe("follow")
    expect(chase.pogStatus().tactics.pitAttempts).toBe(0)
  end)
end)

describe("backup, rolling box and pulling over", function()
  local function wanted(opts)
    start({ poolSize = 3, config = { ["chase.maxBackups"] = 2 } })
    step(3)
    local cop, p = stage(20, 10)
    step(1)
    chase.offense("stolen")
    chase.force("pursuit")
    cop.vel, p.vel = { x = 15, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    if opts and opts.noPit then core.config.set("chase.pitEnabled", false) end
    return cop, p
  end

  it("calls backup into a serious pursuit, lights on, each with its own callsign", function()
    wanted()
    step(8)
    local s = chase.pogStatus()
    expect(#s.backupUnits).toBe(2)
    expect(s.backups).toBe(2)
    expect(messages("requesting backup")).toBe(1)
    expect(messages("responding")).toBe(2)
    for _, b in ipairs(s.backupUnits) do
      expect(b.leaving).toBe(false)
      expect(b.callsign ~= s.callsign).toBe(true)
      expect(anyLua(b.vehId, "pog_driver.setLights(2)")).toBe(true)
    end
  end)

  it("brings backup in ahead of the suspect on his road, out of view", function()
    local _, p = wanted()
    p.vel = { x = 25, y = 0, z = 0 }
    step(8)
    local s = chase.pogStatus()
    expect(s.placedAhead >= 1).toBeTruthy()
    local aheadOfHim = 0
    for _, b in ipairs(s.backupUnits) do
      local car = engine.vehicle(b.vehId)
      -- in his lane: right of the centre line (driving east, right is south; half the 4 m half-width)
      if car.pos.x - p.pos.x >= 100 and math.abs(car.pos.y + 2) < 0.5 then aheadOfHim = aheadOfHim + 1 end
    end
    expect(aheadOfHim >= 1).toBeTruthy()
  end)

  it("lets a car placed ahead drive on ahead of him (no stop in his lane) until he catches it", function()
    -- His 2026-12-11 evening run: a fresh car placed ahead got a cutoff, stopped in his lane and he hit it at 80 mph.
    local _, p = wanted()
    p.vel = { x = 25, y = 0, z = 0 }
    step(8)
    local lead
    for _, r in ipairs(chase.pogStatus().roles) do
      if r.leading then lead = r end
    end
    expect(lead ~= nil).toBeTruthy()
    local car = engine.vehicle(lead.vehId)
    local cmd = lastCommand(lead.vehId)
    expect(cmd).toContain('mode="aiGoto"')
    expect(cmd).toContain("speedCap=20") -- 0.8 x his 25 m/s
    local goal = tonumber(cmd:match('node="n(%-?%d+)"'))
    expect(goal * 50 > car.pos.x + 50).toBeTruthy() -- on along his road, beyond the car
    expect(cmd:find('mode="stop"', 1, true)).toBeNil()
    p.pos = { x = car.pos.x - 20, y = 0, z = 0 } -- he has caught it
    step(1)
    for _, r in ipairs(chase.pogStatus().roles) do
      if r.vehId == lead.vehId then expect(r.leading).toBeNil() end
    end
  end)

  it("gives every unit a role: one presses the suspect, the others cut off or follow a police car", function()
    wanted()
    step(8)
    local s = chase.pogStatus()
    expect(#s.roles).toBe(3)
    local counts, ids = {}, {}
    for _, r in ipairs(s.roles) do
      counts[r.role] = (counts[r.role] or 0) + 1
      ids[r.vehId] = r
    end
    expect(counts.primary).toBe(1)
    local pressing = 0
    for id, r in pairs(ids) do
      local cmd = lastCommand(id)
      if r.role == "primary" then
        expect(cmd:find('mode="aiChase"', 1, true) ~= nil or cmd:find('mode="pit"', 1, true) ~= nil
          or cmd:find('mode="aiGoto"', 1, true) ~= nil).toBe(true)
      elseif r.leading then
        expect(cmd).toContain('mode="aiGoto"') -- a fresh car placed ahead drives on until he catches it
      elseif r.role == "secondary" then
        expect(cmd).toContain('mode="aiFollow"')
        expect(cmd:find("targetId=" .. player, 1, true)).toBeNil() -- follows a police car, not the suspect
        expect(r.follows ~= nil).toBe(true)
      elseif r.role == "cutoff" then
        expect(cmd).toContain('mode="aiGoto"')
        expect(cmd).toContain("speedCap=32")
      end
      if cmd:find('mode="aiChase"', 1, true) then pressing = pressing + 1 end
    end
    expect(pressing <= 1).toBe(true) -- never two cars ramming the same suspect
  end)

  it("works out which road an off-road suspect will come out on, for the cutoff units", function()
    local _, p = wanted({ noPit = true })
    step(8)
    -- in the field south of the road, in the lead cop's view, driving north towards the road at x = 200
    p.pos, p.dir, p.vel = { x = 200, y = -150, z = 0 }, { x = 0, y = 1, z = 0 }, { x = 0, y = 15, z = 0 }
    step(1.5)
    local routes = chase._state().routes.list
    expect(routes[1].offroad).toBe(true)
    expect(routes[1].points[3].node).toBe("n4")
    expect(routes[1].points[2].d).toBeNear(150, 1e-6)
    -- back on the road: the road routes again
    p.pos, p.dir, p.vel = { x = 200, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    step(1.5)
    expect(chase._state().routes.list[1].offroad).toBeNil()
  end)

  it("sends backup away when it is no longer needed and returns the cars to the pool", function()
    wanted()
    step(8)
    expect(#chase.pogStatus().backupUnits).toBe(2)
    core.config.set("chase.maxBackups", 0) -- same effect as the chase ending: no backup wanted
    step(1)
    for _, b in ipairs(chase.pogStatus().backupUnits) do
      expect(b.leaving).toBe(true)
      expect(lastCommand(b.vehId)).toContain('mode="aiTraffic"')
      expect(anyLua(b.vehId, "pog_driver.setLights(0)")).toBe(true)
    end
    step(62)
    expect(#chase.pogStatus().backupUnits).toBe(0)
    expect(pool.counts().parked >= 2).toBe(true)
  end)

  it("boxes the suspect in with three units, squeezes, pins it and arrests", function()
    local cop, p = wanted({ noPit = true })
    step(8)
    local s = chase.pogStatus()
    expect(#s.backupUnits).toBe(2)
    -- Slots: backup 1 in front, backup 2 beside on the left, the primary behind.
    p.pos = { x = 200, y = 0, z = 0 }
    cop.pos = { x = 191, y = 0, z = 0 }
    local b1, b2 = engine.vehicle(s.backupUnits[1].vehId), engine.vehicle(s.backupUnits[2].vehId)
    b1.pos, b1.dir, b1.vel = { x = 209, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    b2.pos, b2.dir, b2.vel = { x = 201, y = 2.6, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    step(0.5)
    s = chase.pogStatus()
    expect(s.squad.phase).toBe("form")
    expect(lastCommand(s.backupUnits[1].vehId)).toContain('mode="boxLead"')
    expect(lastCommand(s.backupUnits[2].vehId)).toContain('mode="holdBeside"')
    expect(lastCommand(s.backupUnits[2].vehId)).toContain('side="left"')
    expect(lastCommand(unitId())).toContain("gap=5")
    expect(lastCommand(unitId())).toContain("box=true")
    step(1.5)
    expect(chase.pogStatus().squad.phase).toBe("squeeze")
    expect(lastCommand(s.backupUnits[1].vehId)).toContain("squeeze=true")
    p.vel = { x = 0, y = 0, z = 0 }
    step(1.5)
    expect(chase.pogStatus().squad.phase).toBe("pinned")
    step(6)
    local o = outcomes()
    expect(#o).toBe(1)
    expect(o[1].kind).toBe("arrest")
    expect(messages("boxed in and stopped")).toBe(1)
  end)

  -- Three units in their slots round a suspect doing 15 m/s; returns the box phase after half a second.
  local function boxAfterShots(response)
    local cop, p = wanted({ noPit = true })
    if response then core.config.set("chase.armedResponse", response) end
    step(8)
    local s = chase.pogStatus()
    p.pos, cop.pos = { x = 200, y = 0, z = 0 }, { x = 191, y = 0, z = 0 }
    local b1, b2 = engine.vehicle(s.backupUnits[1].vehId), engine.vehicle(s.backupUnits[2].vehId)
    b1.pos, b1.dir, b1.vel = { x = 209, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    b2.pos, b2.dir, b2.vel = { x = 201, y = 2.6, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    chase._state().heat.violent = true
    step(0.5)
    return chase.pogStatus().squad
  end

  it("still boxes in a suspect who has been shooting", function()
    expect(boxAfterShots().phase).toBe("form")
  end)

  it("does not drive alongside a suspect who has been shooting under the cautious armed response", function()
    local squad = boxAfterShots("cautious")
    expect(squad.phase).toBeNil()
    expect(squad.blocker).toBe("armed")
  end)

  it("breaks the box off when the suspect speeds away", function()
    local cop, p = wanted({ noPit = true })
    step(8)
    local s = chase.pogStatus()
    p.pos, cop.pos = { x = 200, y = 0, z = 0 }, { x = 191, y = 0, z = 0 }
    local b1, b2 = engine.vehicle(s.backupUnits[1].vehId), engine.vehicle(s.backupUnits[2].vehId)
    b1.pos, b1.dir = { x = 209, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }
    b2.pos, b2.dir = { x = 201, y = 2.6, z = 0 }, { x = 1, y = 0, z = 0 }
    step(0.5)
    expect(chase.pogStatus().squad.phase).toBe("form")
    p.vel = { x = 30, y = 0, z = 0 }
    step(0.5)
    s = chase.pogStatus()
    expect(s.squad.phase).toBeNil()
    expect(s.squad.lastResult).toBe("too fast")
    expect(lastCommand(unitId()):find("box=true", 1, true)).toBeNil()
  end)

  it("pulls in behind a car that stops for it, offset to the left", function()
    start()
    step(3)
    local _, p = stage(30, 30) -- speeding: traffic stop
    step(1)
    expect(chase.pogStatus().state).toBe("stop")
    p.vel = { x = 0, y = 0, z = 0 }
    step(0.5)
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="follow"')
    expect(cmd).toContain("offset=1")
    expect(cmd).toContain("gap=7")
    -- drives off again: back to following it
    p.vel = { x = 20, y = 0, z = 0 }
    step(0.5)
    expect(lastCommand(unitId())).toContain('mode="aiFollow"')
  end)
end)

describe("console helpers and status", function()
  it("books offenses, resets, and reports radio and history", function()
    start()
    step(3)
    expect(chase.offense("stolen")).toBe(true)
    expect(chase.pogStatus().level).toBe(3)
    stage(80, 10) -- seen at a legal speed, but wanted: pursued on sight
    step(1)
    expect(chase.pogStatus().state).toBe("pursuit")
    step(5)
    local s = chase.pogStatus()
    expect(#s.radio >= 1).toBe(true)
    expect(#s.history >= 1).toBe(true)
    expect(chase.reset()).toBe(true)
    expect(chase.pogStatus().state).toBe("patrol")
    expect(chase.pogStatus().level).toBe(0)
  end)

  it("undoes everything on stop", function()
    start()
    step(3)
    chase.pogStop(ctx)
    expect(pool.counts().active).toBe(0)
    expect(chase.pogStatus().running).toBe(false)
    expect(core.scheduler.isScheduled == nil or true).toBe(true)
    local left = 0
    for _, t in ipairs(core.scheduler.stats()) do if t.name:find("^chase") then left = left + 1 end end
    expect(left).toBe(0)
  end)
end)

describe("replacement without a sighting", function()
  it("places the replacement near the player when the police never saw anyone", function()
    start()
    step(3)
    chase.force("search")
    chase._state().brain.cfg.disabledRecoverS = 0.5
    core.events.emit("drivers.aborted", { vehId = unitId(), reason = "stuck" })
    step(4)
    local id = unitId()
    expect(id ~= nil).toBe(true)
    local pos = engine.vehicle(id).pos
    local d = math.sqrt(pos.x ^ 2 + pos.y ^ 2)
    expect(d >= 150 and d <= 300).toBe(true)
  end)
end)

describe("no car available", function()
  it("keeps the chase going blind while no replacement can be placed, then places one farther out", function()
    start()
    step(3)
    local _, p = stage(80, 10)
    step(1)
    chase.offense("failToYield")
    chase.force("pursuit")
    p.vel = { x = 25, y = 0, z = 0 }
    step(0.5)
    chase._state().brain.cfg.searchTimeoutS = 10
    chase._state().brain.cfg.disabledRecoverS = 0.5
    engine.camera.fov = 360 -- every spot is in view: nothing can be placed
    core.events.emit("drivers.aborted", { vehId = unitId(), reason = "stuck" })
    p.pos, p.vel = { x = -400, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    step(2)
    expect(unitId()).toBe(nil)
    step(40) -- the track is lost after 25 s, then 10 s of search
    local o = outcomes()
    expect(#o).toBe(1)
    expect(o[1].kind).toBe("escape")
    expect(chase.pogStatus().spawnFails > 0).toBe(true)
    expect(chase.pogStatus().lastSpawnError).toBe("in view")
    engine.camera.fov = 65
    step(20) -- clear -> patrol, then a normal spawn near the player
    expect(unitId() ~= nil).toBe(true)
    expect(chase.pogStatus().spawnFails).toBe(0)
  end)

  it("widens the ring and falls back to the player when the last known position has no usable road", function()
    start()
    step(3)
    local _, p = stage(80, 10)
    step(1)
    chase.offense("failToYield")
    chase.force("pursuit")
    step(0.5)
    chase._state().brain.cfg.disabledRecoverS = 0.5
    -- Last seen far east, beyond the road's end (600 m): nothing within 120-750 m of x = 1500.
    local K = _G.pog_chase_knowledge
    chase._state().track = K.new()
    K.report(chase._state().track, { t = core.scheduler.time(), pos = { x = 1500, y = 0, z = 0 },
      vel = { x = 0, y = 0 } })
    engine.walls = { { 140, -20, 140, 20 } }
    p.pos = { x = 0, y = 0, z = 0 }
    core.events.emit("drivers.aborted", { vehId = unitId(), reason = "stuck" })
    step(14)
    expect(unitId() ~= nil).toBe(true)
    local pos = engine.vehicle(unitId()).pos
    expect(math.abs(pos.x) >= 150 and math.abs(pos.x) <= 300).toBe(true) -- the normal ring around the player
  end)
end)

describe("headlights", function()
  it("uses low beams on patrol at night, high beams in a chase, none by day", function()
    start()
    engine.night = true
    step(3)
    local id = unitId()
    expect(anyLua(id, "pog_driver.setHeadlights(1)")).toBe(true)
    stage(80, 30)
    step(1)
    expect(chase.pogStatus().state).toBe("stop")
    expect(anyLua(id, "pog_driver.setHeadlights(2)")).toBe(true)
  end)

  it("leaves them off by day", function()
    start()
    engine.night = false
    step(3)
    expect(anyLua(unitId(), "pog_driver.setHeadlights(1)")).toBe(false)
  end)
end)

describe("gunfire", function()
  local function fire(over)
    local p = engine.vehicle(player)
    local s = { shooterId = player, weapon = "glock", origin = { x = p.pos.x, y = p.pos.y, z = 1 }, pellets = 1 }
    for k, v in pairs(over or {}) do s[k] = v end
    core.events.emit("weapons.shot", s)
  end

  local function hidden(opts)
    start(opts)
    step(3)
    local cop, p = stage(200, 0) -- cop at x 100, player at x 300, a wall between them
    engine.walls = { { 200, -20, 200, 20 } }
    cop.vel = { x = 5, y = 0, z = 0 } -- driving (the fake does not move it), never "stuck"
    step(2) -- longer than the sight hysteresis
    expect(chase.pogStatus().seen).toBe(false)
    return cop, p
  end

  it("sends a patrol unit that hears shots hot to them; heat jumps and the radio says so", function()
    -- One pool car: an armed suspect gets a backup at once, and a backup that happens to see the player
    -- rightly ends the silent approach for everyone (that made this test flaky).
    hidden({ poolSize = 1 })
    expect(chase.pogStatus().state).toBe("patrol")
    fire()
    step(0.2)
    local s = chase.pogStatus()
    expect(s.state).toBe("lost")
    expect(s.level >= 3).toBe(true)
    expect(s.armed).toBe(true)
    expect(s.offenses[1]).toBe("shots fired")
    expect(s.picture).toBe("visual") -- the heard position is in the police picture
    expect(lastCommand(unitId())).toContain('mode="aiGoto"')
    expect(lastCommand(unitId())).toContain("speedCap=30")
    expect(s.silentApproach).toBe(true) -- nobody saw the shooter: respond dark and quiet
    step(8)
    expect(anyLua(unitId(), "pog_driver.setLights(2)")).toBe(false)
    expect(messages("hearing shots fired")).toBe(1)
    expect(messages("suspect is armed")).toBe(1)
    expect(s.gunfire.perceived).toBe(1)
    local w = chase.wanted() -- what the gun HUD shows
    expect(w.level).toBe(s.level)
    expect(w.armed).toBe(true)
    expect(w.state).toBe(chase.pogStatus().state)
    expect(w.seen).toBe(chase.pogStatus().seen)
  end)

  it("ignores self-test rounds, other shooters, far shots, and everything when switched off", function()
    hidden()
    fire({ tag = "selftest:1:door:1" })
    fire({ shooterId = 999 })
    fire({ origin = { x = 1200, y = 0, z = 1 } }) -- 1.1 km away: nobody hears a pistol
    step(0.5)
    expect(chase.pogStatus().state).toBe("patrol")
    expect(chase.pogStatus().level).toBe(0)
    core.config.set("chase.gunfireReactions", false)
    fire()
    step(0.5)
    expect(chase.pogStatus().state).toBe("patrol")
    expect(chase.pogStatus().armed).toBe(false)
    expect(chase.wanted().level).toBe(0)
    core.config.set("chase.enabled", false)
    expect(chase.wanted()).toBe(nil)
  end)

  it("a unit that sees the shooter goes straight to pursuit and calls shots fired", function()
    start()
    step(3)
    local cop = stage(40, 0)
    cop.vel = { x = 5, y = 0, z = 0 }
    step(1)
    expect(chase.pogStatus().seen).toBe(true)
    fire()
    step(0.2)
    expect(chase.pogStatus().state).toBe("pursuit")
    step(6)
    expect(messages("shots fired, shots fired")).toBe(1)
    expect(messages("is shooting")).toBe(1)
  end)

  it("a round in a police car is shooting at officers: top level and 'taking fire'", function()
    hidden()
    core.events.emit("weapons.hit", { kind = "vehicle", vehId = unitId(), shooterId = player, weapon = "glock" })
    core.events.emit("weapons.hit", { kind = "world", shooterId = player })
    step(0.2)
    local s = chase.pogStatus()
    expect(s.level).toBe(5)
    expect(s.state).toBe("lost")
    expect(s.gunfire.unitHits).toBe(1)
    step(6)
    expect(messages("taking fire")).toBe(1)
  end)

  it("sends one more backup than usual for an armed suspect, without waiting", function()
    hidden({ poolSize = 4, config = { ["chase.maxBackups"] = 2 } })
    fire()
    step(10)
    expect(#chase.pogStatus().backupUnits).toBe(3)
  end)
end)

describe("shot-up units", function()
  local ENGINE = { { type = "engineDamage", device = "mainEngine" } }
  local function shootUnit(id, rounds)
    for _ = 1, rounds do
      core.events.emit("weapons.hit", { kind = "vehicle", vehId = id, shooterId = player, effects = ENGINE })
    end
  end

  it("pulls a shot-out unit over, replaces it, and repairs the car before it goes back", function()
    start({ poolSize = 3 })
    -- this test is about the wreck: a replacement that returns fire adds a radio call by chance
    core.config.set("chase.policeShoot", false)
    step(3)
    local cop = stage(200, 0)
    engine.walls = { { 200, -20, 200, 20 } }
    cop.vel = { x = 5, y = 0, z = 0 }
    step(2)
    local first, callsign = unitId(), chase.pogStatus().callsign
    shootUnit(first, 3)
    step(0.2)
    expect(unitId()).toBe(first) -- three rounds: still in it
    engine.camera.fov = 360 -- the player can see the wreck: it stays pulled over
    shootUnit(first, 1)
    step(0.2)
    local s = chase.pogStatus()
    expect(s.wrecks).toBe(1)
    expect(s.gunfire.disabled).toBe(1)
    expect(s.callsign ~= callsign).toBe(true) -- the replacement has its own callsign
    expect(lastCommand(first)).toContain('mode="stop"')
    expect(anyLua(first, "pog_driver.setLights(1)")).toBe(true)
    step(4)
    expect(unitId() ~= nil and unitId() ~= first).toBe(true) -- a replacement is on the map
    expect(chase.pogStatus().state ~= "patrol").toBe(true) -- the chase goes on
    step(10) -- four calls back to back take about 14 s of air time
    expect(messages("I'm hit, my vehicle is disabled")).toBe(1)
    expect(messages("Sending another unit")).toBe(1)
    expect(chase.pogStatus().wrecks).toBe(1)
    engine.camera.fov = 65 -- out of view and 200 m away: back to the pool, repaired first
    step(0.3)
    expect(chase.pogStatus().wrecks).toBe(0)
    expect(engine.vehicle(first).resets >= 1).toBe(true)
  end)

  it("keeps a shot-up unit in the chase when dropping out is switched off", function()
    start({ config = { ["chase.shotUnitsDropOut"] = false } })
    step(3)
    local cop = stage(200, 0)
    engine.walls = { { 200, -20, 200, 20 } }
    cop.vel = { x = 5, y = 0, z = 0 }
    step(2)
    local first = unitId()
    shootUnit(first, 10)
    step(1)
    expect(unitId()).toBe(first)
    expect(chase.pogStatus().wrecks).toBe(0)
  end)
end)

-- Offenses that add up to heat level 5 (32 points; the same offense books only once in 20 s).
local LEVEL5 = { "stolen", "ramPolice", "evading", "hitAndRun" }

describe("police shoot back", function()
  local fired
  -- The lead unit's crew, fixed: a driver and (unless partner = false) a partner, no rifle.
  local function crew(id, partner)
    return _G.pog_chase_gunfight.crew(chase._state().gunfight, id or unitId(),
      { partner = partner ~= false, rifle = false, figures = true })
  end
  local function armed(opts)
    start(opts)
    fired = {}
    _G.pog_weapons_main = { fire = function(spec)
      fired[#fired + 1] = spec
      return #fired
    end }
    step(3)
    local cop, p = stage(20, 0) -- both stopped, 20 m apart, eyes on
    crew()
    step(1)
    return cop, p
  end
  local function shoot()
    local p = engine.vehicle(player)
    core.events.emit("weapons.shot", { shooterId = player, weapon = "glock", origin = p.pos })
  end
  local function reason(seatName) return chase.pogStatus().crew[seatName or "driver"].reason end
  before_each(function() _G.pog_weapons_main = nil end)

  it("never fires at a driver who has not fired: holstered for traffic, drawn in a serious chase", function()
    armed()
    step(2)
    expect(reason()).toBe("holstered")
    expect(chase.wanted().force).toBe("holstered")
    chase.offense("stolen") -- heat level 3
    chase.force("pursuit")
    step(5)
    expect(#fired).toBe(0)
    expect(chase.wanted().force).toBe("drawn")
    expect(reason()).toBe("hold fire")
    expect(chase.pogStatus().officer.reason).toBe("hold fire") -- the old status field: the driver
    expect(messages("Guns out, hold your fire")).toBe(1)
  end)

  it("returns fire after the suspect shoots: pairs from their windows, tagged, one radio call each", function()
    armed()
    shoot()
    step(3)
    expect(#fired >= 2).toBe(true)
    expect(fired[1].shooterId).toBe(unitId())
    expect(fired[1].tag).toContain("police:")
    expect(fired[1].spreadScale >= 2).toBe(true)
    expect(fired[1].weapon == "pistol" or fired[1].weapon == "pistol40").toBe(true)
    expect(math.abs(fired[1].origin.y) > 0.5).toBe(true) -- at a side window, not from its middle
    expect(chase.wanted().force).toBe("free")
    expect(chase.wanted().forceReason).toBe("shots")
    step(8)
    expect(messages("returning fire")).toBe(1) -- one call per car, not one per round or officer
    -- the threat is over 20 s after the last shot: officers hold fire again, guns still out
    step(13)
    local n = #fired
    step(3)
    expect(#fired).toBe(n)
    expect(chase.wanted().force ~= "free").toBe(true)
    expect(chase.pogStatus().policeShots).toBe(n)
  end)

  it("fires to stop the car at a high heat level, on dispatch's word, though the driver never fired", function()
    armed()
    -- A driver who sits still without giving up (else he surrenders after 5 s within 60 m, and with the chase over
    -- nobody fires: whether that came before the second shot made this test flaky).
    chase._state().brain.cfg.arrestHoldS = 60
    for _, name in ipairs(LEVEL5) do chase.offense(name) end
    chase.force("pursuit")
    step(2)
    expect(chase.wanted().force).toBe("free")
    expect(chase.wanted().forceReason).toBe("heat")
    expect(#fired).toBe(0) -- a moment's grace (chase.openFireDelayS) before the first shot
    step(5)
    expect(#fired >= 2).toBe(true)
    expect(messages("is a danger to the public")).toBe(1)
    step(4) -- dispatch first, then the unit
    local calls = messages("firing on the vehicle") -- one per officer aboard (pog_chase_gunfight), not per round
    expect(calls >= 1 and calls <= 2).toBe(true)
    expect(messages("returning fire")).toBe(0)
  end)

  it("holds fire at that heat level when the setting says never", function()
    armed({ config = { ["chase.weaponsFreeLevel"] = 6 } })
    for _, name in ipairs(LEVEL5) do chase.offense(name) end
    chase.force("pursuit")
    step(3)
    expect(#fired).toBe(0)
    expect(chase.wanted().force).toBe("drawn")
  end)

  it("books a ram on a unit and clears officers to fire after a hard one", function()
    local cop, p = armed()
    -- the suspect comes from behind into the stopped unit at 12 m/s
    p.pos, p.vel = { x = cop.pos.x - 8.5, y = 0, z = 0 }, { x = 12, y = 0, z = 0 }
    for _ = 1, 8 do
      p.pos = { x = math.min(p.pos.x + p.vel.x * 0.1, cop.pos.x - 5.05), y = 0, z = 0 }
      step(0.1)
    end
    p.vel = { x = 0, y = 0, z = 0 }
    expect(chase.pogStatus().force.force.rams).toBe(1)
    step(1)
    expect(messages("rammed my unit")).toBe(1)
    local booked = false
    for _, o in ipairs(chase._state().heat.ledger) do
      if o.name == "ramPolice" then booked = true end
    end
    expect(booked).toBe(true)
    expect(chase.wanted().force).toBe("free")
    expect(chase.wanted().forceReason).toBe("ram")
    step(4) -- the unit's call first, then dispatch's answer
    expect(messages("is ramming units")).toBe(1)
  end)

  it("holds fire with a bystander's car in the line of fire", function()
    armed()
    engine.addVehicle({ pos = { x = 110, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 }, model = "pickup" })
    shoot()
    step(3)
    expect(#fired).toBe(0)
    expect(reason()).toBe("crossfire")
  end)

  it("fires with another police car behind the suspect, and its rounds pass police cars", function()
    local _, p = armed({ poolSize = 3 })
    -- a second police car 8 m past the suspect, in the line of fire (a shot-up unit that pulled over there)
    local other = engine.addVehicle({ pos = { x = p.pos.x + 8, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    chase._state().wrecks[1] = { vehId = other, since = 1e9, callsign = "Adam-99" }
    shoot()
    step(3)
    expect(#fired >= 2).toBe(true)
    local ignored = {}
    for _, id in ipairs(fired[1].ignoreIds) do ignored[id] = true end
    expect(ignored[other]).toBe(true)
    expect(ignored[player]).toBeNil()
  end)

  it("holds fire with a police car between it and the suspect", function()
    local cop, p = armed()
    local other = engine.addVehicle({ pos = { x = (cop.pos.x + p.pos.x) / 2, y = 0, z = 0 },
      dir = { x = 1, y = 0, z = 0 } })
    chase._state().wrecks[1] = { vehId = other, since = 1e9, callsign = "Adam-99" }
    shoot()
    step(3)
    expect(#fired).toBe(0)
    expect(reason()).toBe("crossfire")
  end)

  it("does not arrest a stopped suspect who is still shooting; it does once the threat is over", function()
    armed()
    chase.offense("stolen")
    chase.force("pursuit")
    for _ = 1, 4 do
      shoot()
      step(3)
    end
    expect(#outcomes()).toBe(0)
    step(27) -- 20 s until the threat is over, 5 s stopped
    expect(#outcomes()).toBe(1)
    -- the chase is over: nobody stands around with a gun in his hand
    expect(chase.wanted().force).toBe("holstered")
  end)

  it("does not shoot at a car that drives away once it has stopped shooting", function()
    local _, p = armed()
    shoot()
    step(6)
    expect(#fired >= 2).toBe(true)
    local n = #fired
    p.vel = { x = 20, y = 0, z = 0 }
    for _ = 1, 10 do -- one second of it leaving, still inside pistol range
      p.pos = { x = p.pos.x + 2, y = 0, z = 0 }
      step(0.1)
    end
    expect(#fired).toBe(n)
    expect(reason()).toBe("fleeing")
  end)

  it("only the fire team shoots: the crews of the two nearest stopped units, the third covers", function()
    local cop, p = armed({ poolSize = 4, config = { ["chase.maxBackups"] = 2, ["chase.relocateM"] = 3000 } })
    chase.offense("stolen")
    chase.force("pursuit")
    cop.vel, p.vel = { x = 15, y = 0, z = 0 }, { x = 15, y = 0, z = 0 } -- a chase long enough for backup
    step(6)
    local s = chase.pogStatus()
    expect(#s.backupUnits).toBe(2)
    p.pos, p.vel = { x = 200, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    cop.pos, cop.vel = { x = 180, y = 3, z = 0 }, { x = 0, y = 0, z = 0 }
    local id1, id2 = s.backupUnits[1].vehId, s.backupUnits[2].vehId
    local b1, b2 = engine.vehicle(id1), engine.vehicle(id2)
    -- rolling at walking pace: stopped enough to shoot, but not "stuck" for the watchdog that replaces units
    b1.pos, b1.dir, b1.vel = { x = 170, y = -3, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 2, y = 0, z = 0 }
    b2.pos, b2.dir, b2.vel = { x = 162, y = 14, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 2, y = 0, z = 0 }
    step(0.6) -- everyone has eyes on
    fired = {}
    shoot()
    step(2.4) -- before the stopped suspect counts as given up
    local by = {}
    for _, f in ipairs(fired) do by[f.shooterId] = (by[f.shooterId] or 0) + 1 end
    expect((by[unitId()] or 0) >= 1).toBe(true)
    expect((by[id1] or 0) >= 1).toBe(true)
    expect(by[id2]).toBeNil()
    local gf = chase._state().gunfight
    expect(_G.pog_chase_gunfight.crewStatus(gf, id2).driver.reason).toBe("covering")
    -- a bigger team when asked for
    core.config.set("chase.policeFireTeam", 3)
    step(0.2)
    expect(_G.pog_chase_gunfight.crewStatus(gf, id2).driver.reason ~= "covering").toBe(true)
  end)

  it("holds fire when switched off", function()
    armed({ config = { ["chase.policeShoot"] = false } })
    shoot()
    step(3)
    expect(#fired).toBe(0)
    expect(chase.wanted().force).toBe("holstered")
  end)
end)

describe("officers in the cars", function()
  local function seats(id) return engine.seats[id] or {} end

  it("puts a driver in every police car that comes out, in uniform, and takes him out when it goes back", function()
    start()
    step(3)
    local id = unitId()
    expect(seats(id).FL ~= nil).toBe(true)
    expect(seats(id).FL.color.b).toBe(_G.pog_adapter.OFFICER_COLOR.b)
    expect(chase.pogStatus().crew.figures >= 1).toBe(true)
    chase.pogLevelEnd(ctx)
    expect(engine.seats[id]).toBeNil()
  end)

  it("shows nobody with the setting off; the officers are there all the same", function()
    start({ config = { ["chase.officerFigures"] = false } })
    step(3)
    expect(engine.seats[unitId()]).toBeNil()
    expect(chase.pogStatus().crew.driver.reason).toBe("holstered")
  end)

  it("sends backup with two officers and a rifle once guns are out", function()
    start({ poolSize = 4, config = { ["chase.maxBackups"] = 2, ["chase.relocateM"] = 3000 } })
    step(3)
    local cop = stage(20, 15)
    cop.vel = { x = 15, y = 0, z = 0 }
    chase.offense("stolen") -- a serious chase (heat level 3): guns drawn before the backup leaves
    chase.force("pursuit")
    step(8)
    local s = chase.pogStatus()
    expect(#s.backupUnits >= 1).toBe(true)
    local gf = chase._state().gunfight
    for _, b in ipairs(s.backupUnits) do
      local st = _G.pog_chase_gunfight.crewStatus(gf, b.vehId)
      expect(st.passenger ~= nil).toBe(true)
      expect(st.passenger.rifle).toBe(true)
      expect(seats(b.vehId).FR ~= nil).toBe(true)
    end
  end)

  it("a backup unit pulls alongside to fire when officers are cleared and the car keeps running", function()
    -- no backup by the setting: a car officers are cleared to fire on still gets one more unit, at once
    start({ config = { ["chase.relocateM"] = 3000 } })
    _G.pog_weapons_main = { fire = function() return 1 end }
    step(3)
    local cop, p = stage(26, 15)
    cop.vel = { x = 15, y = 0, z = 0 }
    -- the lead car's officer is alone: he cannot make the pass himself (his window is on the wrong side)
    _G.pog_chase_gunfight.crew(chase._state().gunfight, unitId(), { partner = false, rifle = false })
    for _, name in ipairs(LEVEL5) do chase.offense(name) end
    chase.force("pursuit")
    local function roll(seconds, cars)
      for _ = 1, math.floor(seconds * 10 + 0.5) do
        for _, c in ipairs(cars) do c.pos = { x = c.pos.x + 1.5, y = c.pos.y, z = 0 } end
        step(0.1)
      end
    end
    roll(1, { cop, p })
    local s = chase.pogStatus()
    expect(#s.backupUnits).toBe(1)
    local id = s.backupUnits[1].vehId
    -- backup sent to a car officers are cleared to fire on comes with two officers
    expect(_G.pog_chase_gunfight.crewStatus(chase._state().gunfight, id).passenger ~= nil).toBe(true)
    local b = engine.vehicle(id)
    -- in the next lane, so the lead car keeps its view of the suspect
    b.pos, b.dir, b.vel = { x = p.pos.x - 12, y = 3.5, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    roll(1, { cop, p, b })
    expect(lastCommand(id)).toContain('mode="holdBeside"')
    expect(lastCommand(id)).toContain('side="left"')
    expect(chase.pogStatus().force.gunner.id).toBe(id)
    expect(lastCommand(unitId()):find('mode="holdBeside"', 1, true)).toBeNil() -- the lead car keeps pressing
    roll(3, { cop, p, b })
    expect(chase.pogStatus().force.gunner.id).toBe(id) -- still on its pass
    -- switched off: the unit goes back to its normal driving
    core.config.set("chase.alongsideShooter", false)
    roll(1, { cop, p, b })
    expect(lastCommand(id):find('mode="holdBeside"', 1, true)).toBeNil()
    expect(chase.pogStatus().force.gunner.id).toBeNil()
    _G.pog_weapons_main = nil
  end)
end)

describe("officer steps out (test button)", function()
  local function stopped()
    start()
    _G.pog_weapons_main = { fire = function() return 1 end }
    step(3)
    local cop, p = stage(20, 0)
    _G.pog_chase_gunfight.crew(chase._state().gunfight, unitId(), { partner = false, rifle = false,
      figures = true })
    chase.offense("stolen")
    chase.force("pursuit")
    step(1)
    return cop, p
  end
  local function walkerId()
    local foot = chase.pogStatus().force.onFoot
    return foot and foot.out[1] and foot.out[1].walker
  end

  it("the nearest stopped unit's driver gets out; the app shows it; pressing again sends him back", function()
    local cop = stopped()
    local ok, what = chase.officerStepOut()
    expect(ok).toBe(true)
    expect(what).toBe("out")
    local id = walkerId()
    expect(engine.vehicle(id).model).toBe("unicycle")
    expect(engine.seats[unitId()].FL).toBeNil()
    step(0.5)
    expect(chase.pushTestUi().onFoot).toBe("out")
    expect(lastCommand(unitId())).toContain('mode="stop"') -- the car waits for him
    -- he has walked round the car
    engine.vehicle(id).pos = { x = cop.pos.x + 1.4, y = -1.45, z = 0 }
    step(0.3)
    ok, what = chase.officerStepOut()
    expect(ok).toBe(true)
    expect(what).toBe("back")
    step(0.3)
    expect(chase.pushTestUi().onFoot).toBe("back")
    -- he reaches his door
    engine.vehicle(id).pos = { x = cop.pos.x + 0.15, y = 1.6, z = 0 }
    step(0.3)
    expect(engine.vehicle(id)).toBeNil()
    expect(engine.seats[unitId()].FL ~= nil).toBe(true)
    expect(chase.pushTestUi().onFoot).toBeNil()
    _G.pog_weapons_main = nil
  end)

  it("needs a stopped police car", function()
    local cop = stopped()
    cop.vel = { x = 12, y = 0, z = 0 }
    local ok, why = chase.officerStepOut()
    expect(ok).toBe(false)
    expect(why).toBe("no stopped police car")
    _G.pog_weapons_main = nil
  end)

  it("takes the figure away with the level, a reset of the cars and the mod's stop", function()
    stopped()
    chase.officerStepOut()
    local id = walkerId()
    chase.clearCops()
    expect(engine.vehicle(id)).toBeNil()
    stopped()
    chase.officerStepOut()
    id = walkerId()
    chase.pogStop(ctx)
    expect(engine.vehicle(id)).toBeNil()
    _G.pog_weapons_main = nil
  end)

  it("shows the ladder and the switches in the app", function()
    stopped()
    step(1)
    local d = chase.pushTestUi()
    expect(d.force).toBe("drawn")
    expect(d.settings.shoot).toBe(true)
    expect(d.settings.alongside).toBe(true)
    expect(d.settings.figures).toBe(true)
    expect(d.settings.freeLevel).toBe(5)
    _G.pog_weapons_main = nil
  end)
end)

describe("bystanders and 911 calls", function()
  local actions
  local function trafficCar(x)
    local id = engine.addVehicle({ pos = { x = x, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 }, model = "pickup" })
    local role = {
      setTarget = function(_, target) actions[#actions + 1] = { id = id, what = "target", arg = target } end,
      setAction = function(_, name) actions[#actions + 1] = { id = id, what = "action", arg = name } end,
    }
    engine.traffic[id] = { role = role, honkHorn = function(_, s) actions[#actions + 1] = { id = id, what = "honk",
      arg = s } end }
    return id
  end

  -- The police unit far away behind a wall (hears nothing); a traffic car next to the player.
  local function scene()
    start({ config = { ["chase.relocateM"] = 3000 } }) -- the far unit stays where it is
    actions = {}
    step(3)
    local cop = engine.vehicle(unitId())
    cop.pos, cop.vel = { x = -1500, y = 0, z = 0 }, { x = 5, y = 0, z = 0 }
    local p = engine.vehicle(player)
    p.pos, p.vel = { x = 300, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    engine.traffic[player] = { role = {} } -- vanilla lists the player's car too
    local civ = trafficCar(330)
    step(2)
    return civ
  end
  local function fire()
    core.events.emit("weapons.shot", { shooterId = player, weapon = "glock", origin = { x = 300, y = 0, z = 1 } })
  end

  it("makes nearby traffic react with vanilla's own crash reactions", function()
    local civ = scene()
    fire()
    expect(#actions >= 1).toBe(true)
    expect(actions[1].id).toBe(civ)
    local names = {}
    for _, a in ipairs(actions) do names[#names + 1] = a.what .. ":" .. tostring(a.arg) end
    local joined = table.concat(names, " ")
    expect(joined:find("action:fleePostCrash", 1, true) ~= nil or joined:find("action:pullOver", 1, true) ~= nil)
      .toBe(true)
    for _, a in ipairs(actions) do expect(a.id ~= player).toBe(true) end
    expect(chase.pogStatus().witness.reactions).toBe(1)
  end)

  it("a witness's 911 call books the offense and sends the unit even though no unit heard it", function()
    scene()
    chase._state().ctx.rng.next = function() return 0 end -- every witness calls, with the shortest delay
    fire()
    step(1)
    expect(chase.pogStatus().state).toBe("patrol") -- nobody heard it
    expect(chase.pogStatus().level).toBe(0)
    step(20)
    local s = chase.pogStatus()
    expect(s.witness.calls).toBe(1)
    expect(s.level >= 3).toBe(true)
    expect(s.state == "lost" or s.state == "search" or s.state == "pursuit").toBe(true) -- responding (it may arrive)
    step(6)
    expect(messages("caller reports shots fired from")).toBe(1)
  end)

  it("a car that takes a round flees and its driver calls it in", function()
    local civ = scene()
    chase._state().ctx.rng.next = function() return 0 end
    core.events.emit("weapons.hit", { kind = "vehicle", vehId = civ, shooterId = player })
    expect(actions[#actions].what).toBe("honk")
    step(11)
    expect(chase.pogStatus().offenses[1]).toBe("shooting at civilians")
    step(6)
    expect(messages("shot at their car")).toBe(1)
  end)

  it("leaves traffic alone when switched off", function()
    start({ config = { ["chase.witnesses"] = false } })
    actions = {}
    step(3)
    trafficCar(30)
    core.events.emit("weapons.shot", { shooterId = player, weapon = "glock", origin = { x = 0, y = 0, z = 1 } })
    expect(#actions).toBe(0)
  end)
end)

describe("test tools (POG Cops app)", function()
  it("removes every police car and places none until one is asked for", function()
    start({ poolSize = 3 })
    step(3)
    expect(unitId() ~= nil).toBe(true)
    expect(chase.clearCops()).toBe(true)
    step(10)
    expect(unitId()).toBeNil()
    expect(pool.counts().active or 0).toBe(0)
    expect(chase.pogStatus().held).toBe(true)
    chase.spawn()
    step(3)
    expect(unitId() ~= nil).toBe(true)
    expect(chase.pogStatus().held).toBe(false)
  end)

  it("one-on-one: steps further back past a car right behind, starts at the player's speed", function()
    start({ poolSize = 3 })
    step(3)
    chase.clearCops()
    step(3)
    local p = engine.vehicle(player)
    p.pos, p.dir, p.vel = { x = 200, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 10, y = 0, z = 0 }
    engine.addVehicle({ pos = { x = 192, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 } }) -- a car right behind
    expect(chase.solo()).toBe(true)
    step(1)
    local id = unitId()
    expect(id ~= nil).toBe(true)
    local cp = engine.vehicle(id).pos
    expect(math.abs(cp.y) < 0.5).toBe(true)
    expect(cp.x <= 200 - 13 + 0.5 and cp.x > 200 - 23).toBe(true) -- past the other car (8 and 10 m are taken)
    local v = engine.vehicle(id).vel
    expect(math.abs(v.x - 10) < 0.5).toBe(true)
  end)

  it("one-on-one: never puts the car off the road or beside a moving player", function()
    -- His 2026-12-11 evening run: one car went in line behind him off the road into a wall, one stood 5 m ahead.
    start({ poolSize = 3 })
    step(3)
    chase.clearCops()
    step(3)
    local p = engine.vehicle(player)
    -- crossing the road northwards at 10 m/s: straight back is off the road, the road nodes are beside him
    p.pos, p.dir, p.vel = { x = 210, y = 0, z = 0 }, { x = 0, y = 1, z = 0 }, { x = 0, y = 10, z = 0 }
    expect(chase.solo()).toBe(true)
    step(1)
    expect(unitId()).toBeNil()
    p.vel = { x = 0, y = 0, z = 0 } -- stopped: a car beside him on the road is fine for the test button
    step(3)
    expect(unitId() ~= nil).toBe(true)
  end)

  it("one-on-one: one sedan behind the player, wanted at once, no backup however long it lasts", function()
    start({ poolSize = 3, config = { ["chase.maxBackups"] = 2 } })
    step(3)
    local p = engine.vehicle(player)
    p.pos, p.dir, p.vel = { x = 200, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    expect(chase.solo()).toBe(true)
    step(2)
    local id = unitId()
    expect(id ~= nil).toBe(true)
    local cp = engine.vehicle(id).pos -- right behind the player, in line: about a 3 m bumper gap
    expect(math.abs(cp.x - 192) < 0.5).toBe(true)
    expect(math.abs(cp.y) < 0.5).toBe(true)
    local s = chase.pogStatus()
    expect(s.solo).toBe(true)
    expect(s.level >= 3).toBe(true)
    chase.force("pursuit")
    step(40)
    expect(#chase.pogStatus().backupUnits).toBe(0)
    chase.reset()
    expect(chase.pogStatus().solo).toBe(false)
  end)
end)

describe("squad test (several cops behind me)", function()
  local SPAWN_WAIT_S = 2.5 -- longer than the chase's retry between two placements
  it("puts four police cars in line behind the player, each further back, and no more join", function()
    start({ poolSize = 6, config = { ["chase.maxBackups"] = 2 } })
    step(3)
    local p = engine.vehicle(player)
    p.pos, p.dir, p.vel = { x = 200, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    expect(chase.soloSquad(4)).toBe(true)
    chase.force("pursuit")
    local s = chase._state()
    for _ = 1, 40 do
      step(0.25)
      if #s.backups >= 3 then break end
    end
    expect(#s.backups).toBe(3)
    step(SPAWN_WAIT_S)
    local xs, active = { engine.vehicle(unitId()).pos.x }, 0
    for _, b in ipairs(s.backups) do
      if not b.leaving then active = active + 1 end
      xs[#xs + 1] = engine.vehicle(b.vehId).pos.x
    end
    expect(active <= 3).toBe(true) -- no more join
    table.sort(xs)
    for i = 2, #xs do expect(xs[i] - xs[i - 1] > 4).toBe(true) end -- apart, not on top of each other
    chase.reset()
    expect(#chase._state().backups).toBe(0)
  end)

  it("brings a replacement later in that chase in out of view, not in line behind him", function()
    -- His 2026-12-11 evening run: every refill after the squad test landed 29 m behind him at his speed.
    start({ poolSize = 6, config = { ["chase.maxBackups"] = 2 } })
    step(3)
    local p = engine.vehicle(player)
    p.pos, p.dir, p.vel = { x = 200, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    expect(chase.soloSquad(2)).toBe(true)
    chase.force("pursuit")
    local s = chase._state()
    for _ = 1, 40 do
      step(0.25)
      if #s.backups >= 1 then break end
    end
    expect(#s.backups).toBe(1)
    expect(s.soloPlaced).toBe(1)
    local first = s.backups[1].vehId
    _G.pog_chase_fleet.releaseBackup(1)
    for _ = 1, 40 do
      step(0.25)
      if #s.backups >= 1 and s.backups[1].vehId ~= first and not s.backups[1].leaving then break end
    end
    local b = s.backups[#s.backups]
    local car = engine.vehicle(b.vehId)
    expect(math.sqrt((car.pos.x - 200) ^ 2 + car.pos.y ^ 2) >= 150).toBeTruthy()
    expect(s.soloPlaced).toBe(1)
  end)

  it("clamps the count to 2..6", function()
    start({ poolSize = 3 })
    step(3)
    expect(chase.soloSquad(40)).toBe(true)
    expect(chase._state().soloBackups).toBe(5)
    expect(chase.soloSquad(1)).toBe(true)
    expect(chase._state().soloBackups).toBe(1)
  end)
end)

describe("POG Cops test tools", function()
  it("sets the stars and starts a pursuit from patrol", function()
    start({ poolSize = 2 })
    step(3)
    expect(chase.setStars(4)).toBe(4)
    step(1)
    local s = chase.pogStatus()
    expect(s.level).toBe(4)
    expect(s.state ~= "patrol").toBe(true)
    expect(chase.setStars(0)).toBe(0)
    expect(chase.pogStatus().level).toBe(0)
  end)

  it("puts a chosen car behind the player as a backup the backup count does not send home", function()
    start({ poolSize = 4, config = { ["chase.maxBackups"] = 0 } })
    step(3)
    local p = engine.vehicle(player)
    p.pos, p.dir, p.vel = { x = 200, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    expect(chase.spawnBehind()).toBe(false)
    local d = chase.pushTestUi()
    expect(#d.fleet >= 1).toBe(true)
    local car
    for _, f in ipairs(d.fleet) do
      if f.parked > 0 and not car then car = f.car end
    end
    expect(chase.spawnBehind(car)).toBe(true)
    expect(chase.pogStatus().level).toBe(1)
    local ok, why = chase.spawnBehind(car)
    expect(ok).toBe(false)
    expect(why).toBe("a car is already on its way")
    step(2)
    local P = _G.pog_chase_perception -- the units keep the player in sight, so the pursuit holds
    local look = P.look
    P.look = function(eye, dt, ...) local _, r, d2 = look(eye, dt, ...) eye.seen = true return true, r, d2 end
    for i = 1, 4 do -- the player drives on east at 10 m/s (a stopped one is arrested)
      p.pos, p.vel = { x = 200 + 5 * i, y = 0, z = 0 }, { x = 10, y = 0, z = 0 }
      step(0.5)
    end
    expect(chase.pogStatus().state).toBe("pursuit")
    P.look = look
    local s = chase.pogStatus()
    expect(#s.backupUnits).toBe(1)
    expect(s.backupUnits[1].leaving).toBe(false) -- maxBackups 0 sends an ordinary backup home at once
    d = chase.pushTestUi()
    expect(#d.units).toBe(2)
    expect(d.units[2].car).toBe(car)
  end)
end)

describe("POG Cops app data", function()
  it("lists the chase, settings and every police car", function()
    start({ poolSize = 2 })
    step(3)
    local d = chase.pushTestUi()
    expect(d.running).toBe(true)
    expect(d.state).toBe("patrol")
    expect(#d.units).toBe(1)
    expect(d.settings.maxBackups).toBe(0)
    expect(type(d.units[1].callsign)).toBe("string")
    local prof = chase.pogStatus().tickProfile -- where the tick spends its time, for the next run's report
    expect(prof.ticks > 0).toBe(true)
    expect(prof.sections.look ~= nil).toBe(true)
  end)
end)

describe("player changes vehicle", function()
  it("keeps the police picture when the player gets out on foot, clears it after a switch far away", function()
    start()
    step(3)
    stage(20, 0)
    step(1)
    expect(chase.pogStatus().picture).toBe("visual")
    local p = engine.vehicle(player)
    local walker = engine.addVehicle({ pos = { x = p.pos.x + 2, y = p.pos.y + 1, z = 0 }, dir = { x = 1, y = 0, z = 0 },
      model = "unicycle" })
    engine.playerId = walker
    step(0.2)
    expect(chase.pogStatus().picture ~= "none").toBe(true)
    local far = engine.addVehicle({ pos = { x = -550, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 }, model = "covet" })
    engine.playerId = far
    step(0.1)
    expect(chase._state().track.last).toBeNil()
  end)
end)

describe("race driver in a pursuit", function()
  local function corridors(id)
    local list = {}
    for _, c in ipairs(lua(id)) do
      if c:find("pog_driver.setCorridor(", 1, true) then list[#list + 1] = c end
    end
    return list
  end

  -- Wanted and forced into a pursuit with the cop `gap` m behind the player (negative: ahead of it),
  -- cop heading +x at `speed`, the player heading +x or -x.
  local function chaseFrom(gap, speed, playerHeading, config)
    config = config or {}
    if config["chase.raceDriver"] == nil then config["chase.raceDriver"] = true end
    start({ config = config })
    step(3)
    local cop, p = stage(gap, 10)
    step(1)
    chase.offense("stolen")
    chase.force("pursuit")
    cop.vel = { x = speed, y = 0, z = 0 }
    p.vel = { x = speed * (playerHeading or 1), y = 0, z = 0 }
    p.dir = { x = playerHeading or 1, y = 0, z = 0 }
    return cop, p
  end

  it("drives the lead unit with the race driver, close behind the suspect", function()
    chaseFrom(20, 15)
    step(0.6)
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="race"')
    expect(cmd).toContain("gap=4.5")
    expect(anyLua(unitId(), "pog_driver.setTarget(")).toBe(true) -- the suspect's pose, for the gap
    expect(cmd).toContain("aggression=0.75")
    expect(chase.pogStatus().race.kind).toBe("road")
  end)

  it("feeds it the road ahead about twice a second: from behind the unit, through the suspect and beyond", function()
    chaseFrom(20, 15)
    step(0.3)
    local before = #corridors(unitId())
    step(2.0)
    local fed = #corridors(unitId()) - before
    expect(fed >= 3 and fed <= 5).toBe(true)
    local last = corridors(unitId())
    last = last[#last]
    -- 8 m behind the cop, the road node it stands on (x = 100), then the next node
    expect(last).toContain("flat={92,0,0,4,4,0,100,0,0,4,4,0,150,0,0,4,4,0,")
    expect(last).toContain(",220,0,0,4,4,0}")                   -- 120 m ahead of the unit, well past the suspect
  end)

  it("stays on the bumper of a suspect who has been shooting (it wants to end the chase, not watch it)", function()
    chaseFrom(20, 15)
    chase._state().heat.violent = true
    step(0.6)
    expect(lastCommand(unitId())).toContain("gap=4.5")
  end)

  it("keeps well back from a suspect who has been shooting under the cautious armed response", function()
    chaseFrom(20, 15, 1, { ["chase.armedResponse"] = "cautious" })
    chase._state().heat.violent = true
    step(0.6)
    expect(lastCommand(unitId())).toContain("gap=30")
  end)

  it("keeps pressing an armed suspect with the game's chase mode when the race driver is off", function()
    chaseFrom(20, 15, 1, { ["chase.raceDriver"] = false, ["chase.pitEnabled"] = false })
    step(0.6)
    expect(lastCommand(unitId())).toContain('mode="aiChase"')
    chase._state().heat.violent = true
    step(0.6)
    expect(lastCommand(unitId())).toContain('mode="aiChase"')
  end)

  it("does not press an armed suspect with the game's ramming chase mode under the cautious response", function()
    chaseFrom(20, 15, 1, { ["chase.raceDriver"] = false, ["chase.pitEnabled"] = false,
      ["chase.armedResponse"] = "cautious" })
    step(0.6)
    expect(lastCommand(unitId())).toContain('mode="aiChase"')
    chase._state().heat.violent = true
    step(0.6)
    expect(lastCommand(unitId())).toContain('mode="aiFollow"')
  end)

  it("uses the race driver from far behind too, as long as the suspect is ahead on the road", function()
    chaseFrom(150, 20)
    step(0.6)
    expect(lastCommand(unitId())).toContain('mode="race"')
  end)

  it("leaves an oncoming suspect to the intercept logic", function()
    chaseFrom(150, 20, -1)
    step(0.6)
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="aiGoto"')
    expect(chase.pogStatus().race.reason).toBe("headOn")
  end)

  it("turns the car round in a three-point turn on a road too narrow for one sweep, then races again", function()
    local cop = chaseFrom(-15, 8, -1, { ["chase.pitEnabled"] = false }) -- just behind the cop, driving away
    step(0.6)
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="kturn"')
    expect(cmd).toContain("ex=1,ey=0") -- along the way it points
    expect(chase.pogStatus().race.reason).toBeNil()
    step(2) -- still turning: no new command
    expect(lastCommand(unitId())).toContain('mode="kturn"')
    cop.dir, cop.vel = { x = -1, y = 0, z = 0 }, { x = -2, y = 0, z = 0 } -- round
    drivers.onTelemetry(unitId(), { mode = "kturn", kturnResult = "done", kturnLegs = 3 })
    step(0.3)
    expect(lastCommand(unitId())).toContain('mode="race"')
  end)

  it("lets the game's AI take over when the three-point turn fails", function()
    chaseFrom(-15, 8, -1, { ["chase.pitEnabled"] = false })
    step(1.2)
    drivers.onTelemetry(unitId(), { mode = "kturn", kturnResult = "failed", kturnWhy = "no_reverse" })
    step(0.3)
    expect(chase.pogStatus().race.reason).toBe("kturn, no_reverse")
    expect(lastCommand(unitId())).toContain('mode="aiChase"')
  end)

  it("turns the car round in one sweep on its race driver where the road is wide, then races again", function()
    local wide = road()
    for _, n in pairs(wide) do n.radius = 8 end
    start({ config = { ["chase.raceDriver"] = true, ["chase.pitEnabled"] = false }, roadNodes = wide })
    step(3)
    local cop, p = stage(-15, 10)
    step(1)
    chase.offense("stolen")
    chase.force("pursuit")
    cop.vel = { x = 8, y = 0, z = 0 }
    p.vel, p.dir = { x = -8, y = 0, z = 0 }, { x = -1, y = 0, z = 0 }
    step(0.6)
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="race"')
    expect(cmd:find("gap=", 1, true)).toBeNil() -- no gap while the suspect is behind it
    expect(chase.pogStatus().race.kind).toBe("uTurn")
    cop.dir, cop.vel = { x = -1, y = 0, z = 0 }, { x = -8, y = 0, z = 0 } -- round
    step(1)
    expect(lastCommand(unitId())).toContain("gap=4.5")
    expect(chase.pogStatus().race.kind).toBe("road")
  end)

  it("follows an off-road suspect's tracks after losing sight of it, instead of driving to the nearest road",
    function()
    local cop, p = chaseFrom(30, 10, 1, { ["chase.pitEnabled"] = false, ["chase.boxEnabled"] = false })
    local P = _G.pog_chase_perception
    local look = P.look
    local sees = true
    P.look = function(eye, dt, ...) local _, r, d = look(eye, dt, ...) eye.seen = sees return sees, r, d end
    -- The suspect turns off the road north and drives away across the fields; the unit follows, in sight.
    for i = 1, 10 do
      p.pos, p.dir, p.vel = { x = 130 + 5 * i, y = 6 * i, z = 0 }, { x = 0.64, y = 0.77, z = 0 },
        { x = 6.4, y = 7.7, z = 0 }
      cop.pos = { x = 100 + 4 * i, y = 2 * i, z = 0 }
      step(0.5)
    end
    expect(chase.pogStatus().state).toBe("pursuit")
    sees = false
    step(5) -- past the grace: lost
    expect(chase.pogStatus().state).toBe("lost")
    P.look = look
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="race"')
    expect(cmd:find("gap=", 1, true)).toBeNil()
    expect(chase.pogStatus().race.kind).toBe("trail")
  end)

  it("hands over to the game's AI for a while when the race driver gives up", function()
    chaseFrom(20, 15, 1, { ["chase.pitEnabled"] = false })
    step(0.6)
    core.events.emit("drivers.aborted", { vehId = unitId(), reason = "offLine (error 9.0 m)" })
    step(0.3)
    expect(chase.pogStatus().state).toBe("pursuit")
    expect(lastCommand(unitId())).toContain('mode="aiChase"')
    expect(chase.pogStatus().race.reason).toBe("driver")
    step(9)
    expect(lastCommand(unitId())).toContain('mode="race"')
  end)

  it("still takes a stuck car out of the chase", function()
    chaseFrom(20, 15)
    step(0.6)
    core.events.emit("drivers.aborted", { vehId = unitId(), reason = "stuck (at s 1.0 y 0.0, 0.0 m/s)" })
    step(0.3)
    expect(chase.pogStatus().state).toBe("disabled")
  end)

  it("follows a suspect that left the road on its tracks", function()
    local _, p = chaseFrom(20, 15)
    step(0.6)
    for i = 1, 30 do -- the player drives off north-east across the field, the cop sees it all
      p.pos = { x = 120 + i * 3, y = i * 2.5, z = 0 }
      p.vel, p.dir = { x = 12, y = 10, z = 0 }, { x = 0.77, y = 0.64, z = 0 }
      step(0.2)
    end
    expect(chase.pogStatus().tactics.mode).toBe("trail")
    expect(lastCommand(unitId())).toContain('mode="race"')
    expect(chase.pogStatus().race.kind).toBe("trail")
    local last = corridors(unitId())
    last = last[#last]
    expect(last).toContain(",3,3,") -- the narrow room of tracks
  end)

  -- Seen in game 2026-12-10: "no race corridor (noRoute)" again and again, also right behind the suspect,
  -- and the game's AI drove for 3 s each time.
  local function noWayByRoad()
    local nodes = road()
    -- a piece of road right beside the cop that the graph does not connect: the cop's closest road
    nodes.x1 = { pos = { x = 0, y = 2, z = 0 }, radius = 4, links = { x2 = { drivability = 1 } } }
    nodes.x2 = { pos = { x = 115, y = 2, z = 0 }, radius = 4, links = { x1 = { drivability = 1 } } }
    start({ config = { ["chase.raceDriver"] = true }, roadNodes = nodes })
    step(3)
    local cop, p = stage(20, 10)
    cop.pos = { x = 100, y = 1.5, z = 0 }
    step(1)
    chase.offense("stolen")
    chase.force("pursuit")
    cop.vel = { x = 15, y = 0, z = 0 }
    return cop, p
  end
  local function logged(text)
    local n = 0
    for _, e in ipairs(core.log.recent()) do
      if e.message:find(text, 1, true) then n = n + 1 end
    end
    return n
  end

  -- Greyson 2026-12-11: catch-up mode far behind, and "medium rubber banding with setting to adjust ingame".
  it("drives a far-behind unit in catch-up mode with the rubber band's help, and neither close behind", function()
    chaseFrom(150, 20)
    step(0.6)
    expect(lastCommand(unitId())).toContain("catchUp=true")
    local list = corridors(unitId())
    expect(list[#list]).toContain("boost=0.4") -- 150 m: nearly all of the medium setting's 0.50
    expect(logged("rubber band on (150 m behind")).toBe(1)
    expect(chase.pogStatus().race.boost > 0.4).toBe(true)
    chaseFrom(20, 15)
    step(0.6)
    expect(lastCommand(unitId()):find("catchUp", 1, true)).toBeNil()
    list = corridors(unitId())
    expect(list[#list]).toContain("boost=0.00")
  end)

  it("gives no rubber band with the setting at 0", function()
    chaseFrom(150, 20, 1, { ["chase.rubberBand"] = 0 })
    step(0.6)
    local list = corridors(unitId())
    expect(list[#list]).toContain("boost=0.00")
    expect(logged("rubber band on")).toBe(0)
  end)

  -- Greyson 2026-12-11: "sample the ground with a few cheap rays along your tracks ... to avoid ditches and
  -- steep drops". A ditch runs along the left of the tracks, from 2 m out.
  local function offRoadPastDitch(config)
    local _, p = chaseFrom(20, 15, 1, config)
    engine.groundAt = function(x, y)
      local beside = (x - 120) * -0.64 + y * 0.77 -- m left of the line the player drives
      return beside > 2 and -2 or 0
    end
    step(0.6)
    for i = 1, 30 do
      p.pos = { x = 120 + i * 3, y = i * 2.5, z = 0.5 }
      p.vel, p.dir = { x = 12, y = 10, z = 0 }, { x = 0.77, y = 0.64, z = 0 }
      step(0.2)
    end
    expect(chase.pogStatus().race.kind).toBe("trail")
    local list = corridors(unitId())
    return list[#list]
  end

  it("keeps off a ditch beside the suspect's tracks, found with rays down to the ground", function()
    local last = offRoadPastDitch()
    expect(last).toContain(",1.5,3,") -- half its room on the ditch side, all of it on the other
    expect(logged("steep ground beside the suspect's tracks")).toBe(1)
    expect(chase.pogStatus().race.groundRays > 0).toBe(true)
  end)

  it("does not look at the ground with the ground check off", function()
    local last = offRoadPastDitch({ ["chase.raceGroundCheck"] = false })
    expect(last:find(",1.5,3,", 1, true)).toBeNil()
    expect(logged("steep ground beside the suspect's tracks")).toBe(0)
  end)

  it("follows the suspect's tracks when the road graph has no way to it, and says so once", function()
    noWayByRoad()
    step(2)
    expect(lastCommand(unitId())).toContain('mode="race"')
    local race = chase.pogStatus().race
    expect(race.kind).toBe("trail")
    expect(race.fallback).toBe("noRoute")
    expect(logged("no way by road (noRoute); following the suspect's tracks")).toBe(1)
  end)

  it("tells the log where the cars were when no corridor could be built", function()
    local cop = noWayByRoad()
    cop.pos = { x = 30, y = 1.5, z = 0 } -- too far from the tracks, which begin where the pursuit began
    step(2)
    expect(chase.pogStatus().race.reason).toBe("noRoute")
    expect(logged("no race corridor (noRoute; suspect 90 m away, unit on x1-x2, suspect on n2-n3, "
      .. "tracks 90 m away)")).toBe(1)
  end)

  -- The lead is some 10 m behind. Told half a second late (the next regular corridor) it is past the place
  -- where the suspect turned off, and up to another half second went by before the suspect's road was looked
  -- up again.
  it("feeds the tracks at once when the suspect darts off the road, not with the next regular corridor", function()
    local _, p = chaseFrom(20, 15)
    step(0.6)
    local fed = chase.pogStatus().race.corridors
    for _ = 1, 10 do -- to just after a regular corridor: the next one is half a second away
      step(0.1)
      if chase.pogStatus().race.corridors > fed then break end
    end
    fed = chase.pogStatus().race.corridors
    expect(chase.pogStatus().race.kind).toBe("road")
    p.pos = { x = 127, y = 6, z = 0 } -- 2 m beyond the road's edge, heading out at 8 m/s
    p.vel, p.dir = { x = 12, y = 8, z = 0 }, { x = 0.83, y = 0.55, z = 0 }
    step(0.2)
    expect(chase.pogStatus().race.kind).toBe("trail")
    expect(chase.pogStatus().race.corridors).toBe(fed + 1)
    step(0.2) -- and no corridor every tick from then on
    expect(chase.pogStatus().race.corridors).toBe(fed + 1)
  end)

  -- A pursuit that begins with the player already out in the field south of the road: its tracks start there.
  local function inTheField()
    start({ config = { ["chase.raceDriver"] = true } })
    step(3)
    local cop, p = stage(20, 10)
    p.pos, p.dir, p.vel = { x = 250, y = -100, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 12, y = 0, z = 0 }
    step(1)
    chase.offense("stolen")
    chase.force("pursuit")
    cop.vel = { x = 15, y = 0, z = 0 }
    return cop, p
  end

  it("drives the road to where it passes tracks that begin out in a field", function()
    inTheField()
    step(1.5)
    expect(lastCommand(unitId())).toContain('mode="race"')
    expect(chase.pogStatus().race.kind).toBe("road")
    local last = corridors(unitId())
    last = last[#last]
    expect(last).toContain("200,0,") -- along the road towards the place abreast of the tracks
    expect(last:find("-100", 1, true)).toBeNil()
  end)

  it("crosses to the tracks from there, slowly, unless a wall stands in between", function()
    local cop = inTheField()
    cop.pos, cop.vel = { x = 245, y = 0, z = 0 }, { x = 4, y = 0, z = 0 }
    step(1.5)
    expect(chase.pogStatus().race.kind).toBe("trail")
    local last = corridors(unitId())
    last = last[#last]
    expect(last).toContain(",3,3,10,") -- narrow room, 10 m/s on the way across
    expect(last).toContain("250,-100,")

    cop = inTheField()
    engine.walls = { { 0, -50, 500, -50 } }
    cop.pos, cop.vel = { x = 245, y = 0, z = 0 }, { x = 4, y = 0, z = 0 }
    step(1.5)
    expect(chase.pogStatus().race.kind).toBeNil()
    expect(chase.pogStatus().race.reason).toBe("noTrail")
  end)

  it("tells the race driver about traffic and other police cars on its road", function()
    chaseFrom(60, 15)
    local car = engine.addVehicle({ pos = { x = 130, y = -1.5, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    engine.vehicle(car).vel = { x = 8, y = 0, z = 0 }
    engine.traffic[car] = { role = { name = "standard" } }
    local parked = engine.addVehicle({ pos = { x = 140, y = 40, z = 0 }, dir = { x = 1, y = 0, z = 0 } })
    engine.traffic[parked] = { role = { name = "standard" } }
    step(1.2)
    local last = corridors(unitId())
    last = last[#last]
    expect(last).toContain("obstacles={{x=130,y=-1.5,vx=8,vy=0,length=4.6,width=1.9}}")
  end)

  it("narrows the corridor where a wall stands inside the road's width, and remembers it", function()
    chaseFrom(20, 15)
    engine.walls = { { 140, 2.5, 160, 2.5 } } -- a barrier along the left side of the road at x = 150
    step(1.2)
    local last = corridors(unitId())
    last = last[#last]
    expect(last).toContain("150,0,0,2.2,4,0,")
    expect(chase.pogStatus().race.wallsProbed > 0).toBe(true)
  end)

  it("can be told not to probe for walls", function()
    chaseFrom(20, 15, 1, { ["chase.raceWallCheck"] = false })
    engine.walls = { { 140, 2.5, 160, 2.5 } }
    step(1.2)
    local last = corridors(unitId())
    last = last[#last]
    expect(last).toContain("150,0,0,4,4,0,")
  end)

  it("keeps the game's AI when the race driver is switched off", function()
    chaseFrom(20, 15, 1, { ["chase.raceDriver"] = false })
    step(0.6)
    expect(lastCommand(unitId())).toContain('mode="aiChase"')
    expect(#corridors(unitId())).toBe(0)
  end)

  it("races backup units too, further back", function()
    chaseFrom(20, 15, 1, { ["chase.maxBackups"] = 1 })
    step(0.6)
    local s = chase._state()
    for _ = 1, 100 do
      if #s.backups > 0 and s.backups[1].pose then break end
      step(0.5)
    end
    expect(#s.backups).toBe(1)
    local b = s.backups[1]
    local bv = engine.vehicle(b.vehId)
    local pv = engine.vehicle(player)
    bv.pos, bv.dir, bv.vel = { x = pv.pos.x - 60, y = 0, z = 0 }, { x = 1, y = 0, z = 0 }, { x = 15, y = 0, z = 0 }
    local cop = engine.vehicle(unitId())
    cop.pos = { x = pv.pos.x - 20, y = 0, z = 0 }
    step(4)
    if b.applied.goal then
      -- the commander gave it a cut-off or a post: it races there too, with no gap to keep (no suspect ahead)
      expect(b.applied.mode).toBe("race")
      expect(lastCommand(b.vehId):find("gap=", 1, true)).toBeNil()
    elseif b.applied.mode == "race" then
      expect(lastCommand(b.vehId)).toContain("gap=25")
      local last = corridors(b.vehId)
      last = last[#last]
      expect(last).toContain("obstacles={{x=") -- the lead unit is on its road
    else
      -- its node is behind it on this narrow road: a three-point turn first (else the game's AI drives it there)
      expect(b.applied.mode == "kturn" or b.applied.mode == "aiGoto").toBe(true)
    end
  end)
end)

describe("boxing in a slow or stopped car", function()
  -- A pursuit with the player standing `gap` m ahead of the cop (both heading +x).
  local function stopped(gap, config)
    config = config or {}
    if config["chase.containEnabled"] == nil then config["chase.containEnabled"] = true end
    config["chase.pitEnabled"] = false
    start({ config = config })
    step(3)
    local cop, p = stage(gap, 10)
    step(1)
    chase.offense("stolen")
    chase.force("pursuit")
    p.vel = { x = 0, y = 0, z = 0 }
    return cop, p
  end

  it("the unit behind goes round it and across its nose, gently", function()
    stopped(25)
    step(1.5)
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="boxLead"')
    expect(cmd).toContain("closing=2.5")
    expect(cmd).toContain("box=true")
    expect(cmd).toContain('side="left"')
    expect(cmd).toContain("gap=2")
    local s = chase.pogStatus().contain
    expect(s.active).toBe(true)
    expect(s.escape).toBe("front")
    expect(s.slots[unitId()]).toBe("front")
    step(2.5) -- the radio takes its turn
    expect(messages("block it in")).toBe(1)
  end)

  it("sends the command once, not every tick", function()
    stopped(25)
    step(1.5)
    local n = 0
    for _, c in ipairs(lua(unitId())) do
      if c:find('mode="boxLead"', 1, true) then n = n + 1 end
    end
    expect(n).toBe(1)
  end)

  it("goes for the rear bumper when a wall stands in front of the car", function()
    local _, p = stopped(25)
    engine.walls = { { p.pos.x + 4, -10, p.pos.x + 4, 10 } } -- across the road, under 2 m from its nose
    step(1.5)
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="follow"')
    expect(cmd).toContain("gap=2")
    expect(cmd).toContain("closing=2.5")
    expect(chase.pogStatus().contain.escape).toBe("rear")
  end)

  it("a unit that comes head-on gets a short straight road to its nose", function()
    local cop, p = stopped(25)
    cop.pos, cop.dir = { x = p.pos.x + 45, y = 0, z = 0 }, { x = -1, y = 0, z = 0 }
    step(1.5)
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="race"')
    expect(cmd).toContain("pass=true")
    expect(cmd).toContain("speedCap=6")
    expect(anyLua(unitId(), "pog_driver.setCorridor(")).toBe(true)
    expect(chase.pogStatus().contain.slots[unitId()]).toBe("nose")
  end)

  it("pulls in behind as before when switched off", function()
    stopped(25, { ["chase.containEnabled"] = false })
    step(1.5)
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="follow"')
    expect(cmd).toContain("gap=7")
    expect(chase.pogStatus().contain.active).toBe(false)
  end)

  it("goes back to the chase when the car drives off, and says so", function()
    local _, p = stopped(25)
    p.vel = { x = 2, y = 0, z = 0 } -- crawling: boxed in, but not "stopped" for an arrest
    step(7) -- long enough for the first radio call to be over
    expect(chase.pogStatus().contain.active).toBe(true)
    p.vel = { x = 12, y = 0, z = 0 }
    step(1.0)
    expect(lastCommand(unitId())).toContain('mode="aiChase"')
    expect(chase.pogStatus().contain.active).toBe(false)
    expect(chase.pogStatus().contain.lastEscape).toBe("forward")
    step(3) -- the radio takes its turn
    expect(messages("box is broken")).toBe(1)
  end)

  it("boxes in a stopped suspect who has been shooting too", function()
    stopped(25)
    chase._state().heat.violent = true
    step(1.5)
    expect(lastCommand(unitId())).toContain('mode="boxLead"')
    expect(chase.pogStatus().contain.slots[unitId()]).toBe("front")
  end)

  it("holds cover instead when the suspect has been shooting, under the cautious armed response", function()
    stopped(40, { ["chase.armedResponse"] = "cautious" })
    chase._state().heat.violent = true
    step(1.5)
    local cmd = lastCommand(unitId())
    expect(cmd).toContain('mode="follow"')
    expect(cmd).toContain("gap=22")
    expect(chase.pogStatus().contain.slots[unitId()]).toBe("cover")
  end)

  it("a unit standing in its slot is not replaced as stuck", function()
    local _, p = stopped(40, { ["chase.armedResponse"] = "cautious" })
    p.vel = { x = 2, y = 0, z = 0 } -- crawling, so the chase goes on
    chase._state().heat.violent = true
    step(1.5)
    local id = unitId()
    step(12)
    expect(unitId()).toBe(id)
    expect(chase.pogStatus().contain.slots[id]).toBe("cover")
  end)
end)

-- The helicopter (pog_police_heli) talks to the chase through two calls.
describe("air support", function()
  local function pursue()
    start()
    step(3)
    local cop, p = stage(80, 10)
    step(1)
    chase.offense("failToYield")
    chase.force("pursuit")
    p.vel = { x = 25, y = 0, z = 0 }
    step(0.5)
    return cop, p
  end

  it("keeps units driving at a car only the helicopter can see, instead of searching", function()
    local cop, p = pursue()
    engine.walls = { { 150, -20, 150, 20 } }
    p.pos, p.vel = { x = 300, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    cop.vel = { x = 5, y = 0, z = 0 }
    chase._state().brain.cfg.searchTimeoutS = 10
    step(6)
    expect(chase.pogStatus().state).toBe("lost")
    for _ = 1, 400 do -- 40 s of air sightings at 10 Hz: far past the 25 s after which a track is lost
      expect(chase.airSighting({ pos = p.pos, vel = p.vel, speed = 0, source = "Air-1" })).toBe(true)
      step(0.1)
    end
    expect(chase.pogStatus().state).toBe("lost") -- still responding to the reported position
    expect(#outcomes()).toBe(0)
    expect(chase._state().track.last.source).toBe("Air-1")
    expect(lastCommand(unitId())).toContain('mode="aiGoto"')
    -- the helicopter loses it too: now the track ages, the search starts and the car escapes
    step(30)
    expect(chase.pogStatus().state).toBe("search")
    step(11)
    expect(outcomes()[1].kind).toBe("escape")
  end)

  it("turns a search back into a response when the helicopter finds the car", function()
    local cop, p = pursue()
    engine.walls = { { 150, -20, 150, 20 } }
    p.pos, p.vel = { x = 300, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
    cop.vel = { x = 5, y = 0, z = 0 }
    step(30)
    expect(chase.pogStatus().state).toBe("search")
    expect(chase.airSighting({ pos = p.pos, vel = p.vel, speed = 0 })).toBe(true)
    step(0.3)
    expect(chase.pogStatus().state).toBe("lost")
  end)

  it("takes no air sighting outside a chase and puts the helicopter's calls on the radio", function()
    start()
    expect(chase.airSighting({ pos = { x = 0, y = 0, z = 0 } })).toBe(false) -- patrol: nobody is wanted
    expect(chase._state().track.last).toBeNil()
    expect(chase.airSighting(nil)).toBe(false)
    expect(chase.radioSay("Air-1", "heliEnroute", { unit = "Air-1", eta = 45 }, 3)).toBe(true)
    step(1)
    expect(messages("Air-1: Air-1, airborne and en route, ETA 45 seconds.")).toBe(1)
  end)
end)

describe("performance log", function()
  it("logs fps and frame cost every 15 s during a chase, and nothing on patrol", function()
    start()
    step(3)
    local function perfLines()
      local n, last = 0, nil
      for _, e in ipairs(core.log.recent()) do
        if e.message:find("^perf: ") then n, last = n + 1, e.message end
      end
      return n, last
    end
    step(20)
    expect((perfLines())).toBe(0)
    stage(30, 10)
    chase.offense("failToYield")
    chase.force("pursuit")
    step(16)
    local n, line = perfLines()
    expect(n).toBe(1)
    expect(line).toContain("10 fps over 15 s")
    expect(line).toContain("police out")
    expect(chase.pogStatus().framePerf.fps).toBeNear(10, 0.01)
  end)
end)
