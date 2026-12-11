-- Whole-mod smoke test: boots pog_core_main with every real subsystem against the fake
-- engine, the way the game's extension manager would load them, then exercises the
-- M1 flows end to end and switches the mod off. Plumbing only; not a substitute for the
-- in-game run sheet.

local Fake = require("fake_engine")
local modfile = require("modfile")

local engine

local function pathOf(name)
  return "lua/ge/extensions/" .. name:gsub("_", "/") .. ".lua"
end

-- Minimal extension manager: load dependencies first, call onExtensionLoaded once.
local function loadExtension(name)
  if rawget(_G, name) then return end
  local m = modfile(pathOf(name))
  for _, dep in ipairs(m.dependencies or {}) do loadExtension(dep) end
  _G[name] = m
  if type(m.onExtensionLoaded) == "function" then m.onExtensionLoaded() end
end

local NAMES = { "pog_core_main", "pog_core_probe", "pog_core_log", "pog_core_events", "pog_core_config",
  "pog_core_scheduler", "pog_core_rng", "pog_adapter", "pog_police_configs", "pog_police_vanilla",
  "pog_police_pool", "pog_police_drivers", "pog_police_heli", "pog_police_aircraft",
  "pog_police_news", "pog_dragy_main", "pog_dragy_meter", "pog_dragy_store",
  "pog_ui_panel", "pog_debug_overlay", "pog_ui_devtools", "pog_chase_main", "pog_chase_knowledge", "pog_chase_heat",
  "pog_chase_perception", "pog_chase_radio", "pog_chase_brain", "pog_chase_roads", "pog_chase_predict",
  "pog_chase_tactics", "pog_chase_squad",
  "pog_chase_command", "pog_chase_gunfire", "pog_chase_lightbar", "pog_chase_profile",
  "pog_chase_shooting", "pog_chase_witness", "pog_chase_ctx", "pog_chase_fleet", "pog_chase_drive", "pog_chase_team",
  "pog_chase_shots", "pog_chase_report",
  "pog_weapons_main", "pog_weapons_holes", "pog_weapons_audio", "pog_parts_main", "pog_parts_kit", "pog_parts_mount",
  "pog_parts_plates", "pog_parts_lights",
  "pog_parts_tires" }
local function boot()
  Fake.uninstall()
  for _, n in ipairs(NAMES) do _G[n] = nil end -- other specs leave stubs behind
  engine = Fake.install()
  engine.playerId = engine.addVehicle({ model = "pickup", config = "base", pos = { x = 0, y = 0, z = 0 } })
  local policeCar = engine.addVehicle({})
  engine.traffic[policeCar] = { roleName = "police" }
  engine.trafficState = "on"
  _G.extensions.load = loadExtension
  loadExtension("pog_core_main")
  _G.pog_core_log.setSink(function() end)
  return policeCar
end

local function frames(n)
  for _ = 1, n do _G.pog_core_main.onUpdate(1 / 60) end
end

describe("whole mod (fake engine)", function()
  it("boots every subsystem, builds the pool, drives a unit, and switches off cleanly", function()
    local trafficCop = boot()
    frames(30)
    local main = _G.pog_core_main
    local status = main.status()
    for name, s in pairs(status.subsystems) do
      expect(s.loaded and true or name).toBe(true)
      expect(s.failure).toBeNil()
    end
    expect(status.subsystems.pog_chase_main.loaded).toBe(true)
    -- Vanilla police off, traffic police removed.
    expect(engine.police.enabled).toBe(false)
    expect(engine.vehicle(trafficCop)).toBeNil()
    -- Pool built (9 by default: patrol, 3-star and 4-5 star cars) and parked.
    local pool = _G.pog_police_pool
    expect(pool.counts().parked).toBe(9)
    -- Materialize one and have it follow the player.
    local slot = pool.materialize({ x = 40, y = 40, z = 0 }, { x = 0, y = 1, z = 0 }, 0)
    frames(2)
    local cop = pool.pogStatus().slots[slot].vehId
    expect(_G.pog_police_drivers.isAttached(cop)).toBe(true)
    expect(_G.pog_police_drivers.command(cop, { mode = "follow", targetId = engine.playerId })).toBe(true)
    frames(10)
    -- Debug overlay draws it.
    main.setDebugOverlay(true)
    frames(2)
    expect(#engine.draws > 0).toBe(true)
    -- Status report is written.
    expect(main.dumpStatus()).toBe(true)
    -- Off: vanilla restored, our cars gone, nothing scheduled except main's own UI push.
    main.setEnabled(false)
    expect(engine.police.enabled).toBe(true)
    expect(engine.count()).toBe(1)
    for _, t in ipairs(_G.pog_core_scheduler.stats()) do
      expect(t.owner).toBe("main")
    end
    -- The control panel still answers while off.
    _G.pog_ui_panel.request()
    local sawPanel = false
    for _, e in ipairs(engine.uiEvents) do if e.name == "PogPanel" then sawPanel = true end end
    expect(sawPanel).toBe(true)
    -- And back on.
    main.setEnabled(true)
    frames(10)
    expect(engine.police.enabled).toBe(false)
    expect(pool.counts().parked).toBe(9)
  end)

  it("fires the bullet system at a car and hands the round to that car's VM", function()
    boot()
    frames(30)
    engine.camera = { pos = { x = 0, y = -30, z = 0.8 }, fwd = { x = 0, y = 1, z = 0 }, fov = 65 }
    _G.pog_core_config.set("weapons.debug", true)
    local target = engine.playerId
    engine.lua[target] = {}
    engine.playerId = nil -- shooting from the camera, not from the player's own car
    frames(60) -- vehicle list refresh
    expect(_G.pog_weapons_main.fireFromCamera()).toBeTruthy()
    frames(10)
    local queued = table.concat(engine.lua[target] or {}, "\n")
    expect(queued).toContain("pog_ballistics.hit(")
    local st = _G.pog_core_main.status().subsystems.pog_weapons_main
    expect(st.failure).toBeNil()
    _G.pog_core_main.setEnabled(false)
    frames(5)
    expect(_G.pog_weapons_main.pogStatus().running).toBe(false)
  end)
end)
