local Fake = require("fake_engine")
local load = require("modfile")

local engine, core, pool, ctx, emitted

local function frames(n)
  for _ = 1, n or 1 do core.scheduler.update(1 / 60) end
end

local function setup(size, opts)
  opts = opts or {}
  Fake.uninstall()
  engine = Fake.install({ roadNodes = opts.roadNodes })
  core = Fake.loadCore()
  _G.pog_police_configs = load("lua/ge/extensions/pog/police/configs.lua")
  pool = load("lua/ge/extensions/pog/police/pool.lua")
  _G.pog_police_pool = pool
  pool.onExtensionLoaded()
  core.config.set("pool.size", size or 3)
  ctx = Fake.context(core)
  emitted = {}
  for _, name in ipairs({ "pool.ready", "pool.materialized", "pool.dematerialized" }) do
    core.events.on(name, function(p) table.insert(emitted, { name, p }) end)
  end
  engine.playerId = engine.addVehicle({ pos = { x = 0, y = 0, z = 0 } })
  pool.pogStart(ctx)
  pool.pogLevelReady(ctx)
end

describe("building", function()
  it("spawns one car per frame, parks them hidden and inactive, then reports ready", function()
    setup(3)
    frames(1)
    expect(engine.spawnCalls).toBe(1)
    frames(5)
    expect(engine.spawnCalls).toBe(3)
    local s = pool.pogStatus()
    expect(s.counts.parked).toBe(3)
    for _, slot in ipairs(s.slots) do
      local veh = engine.vehicle(slot.vehId)
      expect(veh.active).toBe(false)
      expect(veh.hidden).toBe(true)
      expect(veh.dyn.ignoreTraffic).toBe("true")
    end
    expect(emitted[#emitted][1]).toBe("pool.ready")
    expect(emitted[#emitted][2]).toEqual({ size = 3, built = 3, failed = 0 })
  end)

  it("parks at the road node farthest from the player", function()
    setup(1)
    frames(3)
    expect(pool.pogStatus().park.x).toBe(100)
  end)

  it("mixes stock police models", function()
    setup(2)
    frames(4)
    local s = pool.pogStatus().slots
    expect(s[1].model).toBe("fullsize")
    expect(s[2].model).toBe("sunburst2")
  end)

  it("records failed spawns without stopping", function()
    setup(2)
    engine.failSpawn = true
    frames(4)
    local s = pool.pogStatus()
    expect(s.failedSpawns).toBe(2)
    expect(s.slots[1].error).toContain("spawn failed")
  end)

  it("does nothing for size 0", function()
    setup(0)
    frames(3)
    expect(engine.spawnCalls).toBe(0)
  end)
end)

describe("materialize", function()
  local dir = { x = 0, y = 1, z = 0 }
  before_each(function()
    setup(2)
    frames(4)
  end)

  it("activates before teleporting, so the move sticks, then unhides and pushes the car", function()
    local slot = pool.materialize({ x = 40, y = 40, z = 0 }, dir, 20)
    expect(slot).toBe(1)
    local id = pool.pogStatus().slots[1].vehId
    expect(engine.vehicle(id).hidden).toBe(true) -- still hidden until verified
    frames(1)
    local veh = engine.vehicle(id)
    expect(veh.hidden).toBe(false)
    expect(veh.active).toBe(true)
    expect(veh.pos.x).toBe(40)
    expect(veh.pos.z).toBeNear(0.3, 1e-9)
    expect(veh.vel.y).toBeNear(20, 1e-9)
    expect(emitted[#emitted][1]).toBe("pool.materialized")
    expect(pool.pogStatus().worstPlacementErrorM).toBeNear(0, 1e-9)
  end)

  it("refuses a spot with no ground or a vehicle in the way", function()
    engine.groundZ = -100
    local slot, why = pool.materialize({ x = 40, y = 40, z = 0 }, dir, 0)
    expect(slot).toBeNil()
    expect(why).toContain("ground")
    engine.groundZ = 0
    slot, why = pool.materialize({ x = 1, y = 1, z = 0 }, dir, 0)
    expect(slot).toBeNil()
    expect(why).toContain("in the way")
  end)

  it("parks the car again when it does not land where asked", function()
    local id = pool.pogStatus().slots[1].vehId
    local veh = engine.vehicle(id)
    veh.obj.setPosRot = function() end -- teleports never take effect
    local slot = pool.materialize({ x = 40, y = 40, z = 0 }, dir, 0)
    expect(slot).toBe(1)
    frames(9) -- the retries, then the frames a parked car stays awake
    expect(pool.pogStatus().slots[slot].state).toBe("parked")
    expect(veh.active).toBe(false)
  end)

  it("runs out of parked cars", function()
    pool.materialize({ x = 40, y = 40, z = 0 }, dir, 0)
    pool.materialize({ x = 80, y = 80, z = 0 }, dir, 0)
    local slot, why = pool.materialize({ x = 120, y = 120, z = 0 }, dir, 0)
    expect(slot).toBeNil()
    expect(why).toBe("no parked car")
  end)

  it("dematerializes back to the parking spot, hidden and inactive", function()
    pool.materialize({ x = 40, y = 40, z = 0 }, dir, 10)
    frames(1)
    local id = pool.pogStatus().slots[1].vehId
    expect(pool.isPoolVehicle(id)).toBe(true)
    expect(pool.dematerialize(id)).toBe(true)
    local veh = engine.vehicle(id)
    expect(veh.hidden).toBe(true)
    expect(veh.pos.x).toBe(100)
    frames(3)
    expect(veh.active).toBe(false)
    expect(veh.pos.x).toBe(100)
    expect(emitted[#emitted][1]).toBe("pool.dematerialized")
    expect(pool.dematerialize(id)).toBe(false)
  end)

  local function toldToGoDark(id)
    for _, chunk in ipairs(engine.lua[id] or {}) do
      if chunk:find("set_lightbar_signal(0)", 1, true) then return true end
    end
    return false
  end

  it("keeps a returning car awake until it has switched its light bar and siren off", function()
    pool.materialize({ x = 40, y = 40, z = 0 }, dir, 10)
    frames(1)
    local id = pool.pogStatus().slots[1].vehId
    engine.lua[id] = {}
    pool.dematerialize(id)
    local veh = engine.vehicle(id)
    -- a sleeping car runs no Lua: told while awake, asleep only frames later
    expect(toldToGoDark(id)).toBe(true)
    expect(veh.hidden).toBe(true)
    expect(veh.active).toBe(true)
    expect(pool.pogStatus().slots[1].state).toBe("parked")
    frames(1)
    expect(veh.active).toBe(true)
    frames(2)
    expect(veh.active).toBe(false)
  end)

  it("does not put a car to sleep that was taken out again right away", function()
    setup(1)
    frames(3)
    pool.materialize({ x = 40, y = 40, z = 0 }, dir, 10)
    frames(1)
    local id = pool.pogStatus().slots[1].vehId
    pool.dematerialize(id)
    expect(pool.materialize({ x = 60, y = 60, z = 0 }, dir, 10)).toBe(1)
    frames(4)
    local veh = engine.vehicle(id)
    expect(veh.active).toBe(true)
    expect(veh.hidden).toBe(false)
    expect(veh.pos.x).toBe(60)
  end)

  it("tells a car coming out of the pool to go dark before it is shown, and counts one that was lit", function()
    local slot = pool.materialize({ x = 40, y = 40, z = 0 }, dir, 10)
    local id = pool.pogStatus().slots[slot].vehId
    expect(engine.vehicle(id).hidden).toBe(true)
    expect(toldToGoDark(id)).toBe(true)
    expect(pool.pogStatus().wokeLit).toBe(0)
    pool.onWokeLit(id, 2) -- the car's reply: its siren was still on
    expect(pool.pogStatus().wokeLit).toBe(1)
  end)
end)

describe("cleanup", function()
  it("deletes every pool car on stop and adopts orphans from a Lua reload", function()
    setup(2)
    frames(4)
    local saved = pool.onSerialize()
    expect(#saved.ids).toBe(2)
    pool.pogStop(ctx)
    expect(engine.count()).toBe(1) -- only the player
    local orphan = engine.addVehicle({})
    pool.onDeserialized({ ids = { orphan } })
    pool.pogStart(ctx)
    expect(engine.vehicle(orphan)).toBeNil()
  end)
end)

describe("road graph not loaded at level ready", function()
  local function setupLateGraph()
    local nodes = {
      a = { pos = { x = 0, y = 0, z = 0 }, radius = 4, links = { b = {} } },
      b = { pos = { x = 400, y = 0, z = 0 }, radius = 4, links = { a = {} } },
    }
    setup(1, { roadNodes = {} })
    return nodes
  end

  it("waits for the graph, then parks on it", function()
    local nodes = setupLateGraph()
    frames(30)
    expect(engine.spawnCalls).toBe(0)
    engine.roadNodes = nodes
    for _ = 1, 40 do frames(1) end
    expect(engine.spawnCalls).toBe(1)
    local veh = engine.vehicle(pool.pogStatus().slots[1].vehId)
    expect(veh.pos.x > 300).toBe(true)
  end)

  it("builds next to the player after the wait runs out", function()
    setupLateGraph()
    for _ = 1, 60 * 21 do frames(1) end
    expect(engine.spawnCalls).toBe(1)
  end)

  it("stops waiting when the level ends", function()
    setupLateGraph()
    pool.pogLevelEnd(ctx)
    for _ = 1, 60 * 21 do frames(1) end
    expect(engine.spawnCalls).toBe(0)
  end)
end)
