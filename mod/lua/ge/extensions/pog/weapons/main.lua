-- pog_weapons_main: GE side of the bullet system (R&D module, not wired to the police yet).
--
-- Rounds are real projectiles: each frame they move with gravity and air drag
-- (pog_lib/ballistics), and the path they swept is tested against
--   * the static world: castRayStatic (cheap), refined with castRay for the surface normal;
--     the round ricochets or stops (pog_lib/ballistics.impact with a world material);
--   * cars: oriented bounding boxes (broad phase). A round that enters a box is handed to
--     that car's VM (pog_ballistics.hit), which traces it through the collision triangles,
--     applies the damage, and replies through onVehicleResult with the crossings, the holes
--     and where (and how fast) the round left the car. The round waits for that reply
--     (usually the next frame), then flies on or stops.
-- Holes on walls and roads are drawn every frame as decals (pog_weapons_holes). Cars get no drawn
-- holes (removed 2026-12-10: triangles on the physics mesh floated off the paint, landed on the wrong
-- panel and cost frame time); the car VM still reports where rounds went in.
--
-- Firing (console, UI app PogWeapons, or input actions in core/input/actions/pog_weapons.json):
--   pog_weapons_main.fire({ origin = {x,y,z}, dir = {x,y,z}, weapon = "pistol", shooterId = id })
--   pog_weapons_main.fireFromCamera()          -- along the camera view
--   pog_weapons_main.fireAtMouse()             -- from the camera to what is under the mouse
--   pog_weapons_main.fireFromVehicle(shooterId, targetId)
--   pog_weapons_main.startTurret(shooterId, targetId, seconds)   -- automatic test fire
--   pog_weapons_main.triggerDown("camera") / triggerUp()          -- hold to fire (auto weapons)
-- Events: weapons.shot {shotId, weapon, shooterId, pellets}, weapons.hit {kind = "vehicle" |
-- "world", vehId, crossings, pos, result}.
--
-- Settings live under "weapons.*" (see M.SETTINGS). Everything is off the frame until the
-- first shot: the step task runs only while rounds are in flight, the draw task only while
-- there are holes or the debug view is on.

local B = require("pog_lib/ballistics")
local D = require("pog_lib/ballistics_data")
local Tune = require("pog_lib/hit_tuning")
local FX = require("pog_lib/impact_fx")
local IS = require("pog_lib/impact_sound")
local Tracers = require("pog_lib/tracers")
local Squad = require("pog_lib/firing_squad")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_weapons_holes" }

M.UI_EVENT = "PogWeapons"
M.VEHICLE_EXTENSION = "pog_ballistics"
-- The mod's own gunshot and impact recordings are always used (the switches back to the old placeholder sounds,
-- weapons.gunSoundFiles and weapons.impactSoundFiles, were removed 2026-12-11 with Greyson's OK). A sound with no
-- recording, or one the game cannot load, still falls back to the game's event.
local USE_SOUND_FILES = true

M.SETTINGS = {
  ["weapons.weapon"] = { type = "enum", values = D.WEAPON_ORDER, default = "pistol",
    description = "Weapon used by the test fire commands and key bindings." },
  ["weapons.applyDamage"] = { type = "boolean", default = true,
    description = "Hits damage cars (tyres, glass, lights, fuel tank, radiator, engine, dents)." },
  ["weapons.dentScale"] = { type = "number", default = 1, min = 0, max = 200,
    description = "Dent strength multiplier (small dents: x their size; off: x the real bullet push)." },
  ["weapons.penetrationScale"] = { type = "number", default = 1, min = 0.1, max = 10,
    description = "Above 1 rounds go through more material, below 1 less." },
  ["weapons.tireLeak"] = { type = "enum", values = { "slow", "instant" }, default = "slow",
    description = "A tyre hit leaks down over ~25 s per 9 mm hole (slow) or goes flat at once." },
  ["weapons.tireLeakScale"] = { type = "number", default = 1, min = 0.05, max = 20,
    description = "Multiplier on the slow-leak time." },
  ["weapons.sideGlassJ"] = { type = "number", default = require("pog_lib/vehicle_hits").SIDE_GLASS_SHATTER_J,
    min = 50, max = 20000,
    description = "Total round energy (J) a side/rear window takes before it breaks. No single round "
      .. "counts for more than one of the weapons.sideGlassHits hits." },
  ["weapons.sideGlassHits"] = { type = "number", default = require("pog_lib/vehicle_hits").SIDE_GLASS_MIN_HITS,
    min = 1, max = 50,
    description = "Rounds a side window stands at least, whatever the gun (holes first, spiderweb "
      .. "about half way, then it breaks). 1 = a rifle round breaks it at once, as before." },
  ["weapons.rearGlassHits"] = { type = "number", default = require("pog_lib/vehicle_hits").REAR_GLASS_MIN_HITS,
    min = 1, max = 50,
    description = "Rounds the rear window stands at least, whatever the gun (tougher than a side window)." },
  ["weapons.windshieldJ"] = { type = "number", default = 2000, min = 100, max = 50000,
    description = "Total round energy (J) until a laminated windshield cracks all over (~4 pistol hits, "
      .. "2 rifle hits). It never falls out." },
  ["weapons.smallDents"] = { type = "boolean", default = true,
    description = "Small dents (~1-2 cm per hit) on body panels. Off = only the real bullet push "
      .. "(no visible dents)." },
  ["weapons.policeDamage"] = { type = "enum", values = Tune.PROFILE_ORDER, default = "normal",
    description = "How hard other people's rounds hit the car you drive. normal: tyres leak slowly, a fuel "
      .. "tank hit is a slow leak, radiator and oil pan take one hit before they leak, the engine takes about "
      .. "three times the hits. light: even more forgiving. full: the same damage police cars take." },
  ["weapons.playerHitMessages"] = { type = "boolean", default = true,
    description = "Short on-screen line when a round damages something that matters on your car "
      .. "(tyre, fuel tank, radiator, oil pan, engine)." },
  -- "Firing squad" test (POG Weapons app, Fire tab; M.firingSquad)
  ["weapons.squadSide"] = { type = "enum", values = Squad.SIDES, default = "left",
    description = "Firing squad: which side of your car the shooters stand on (around = all around it)." },
  ["weapons.squadWeapon"] = { type = "enum", values = D.WEAPON_ORDER, default = "rifle",
    description = "Firing squad: the gun every shooter uses." },
  ["weapons.squadRounds"] = { type = "integer", default = 40, min = 1, max = 500,
    description = "Firing squad: rounds fired in all." },
  ["weapons.squadRate"] = { type = "integer", default = 0, min = 0, max = Squad.MAX_RPM,
    description = "Firing squad: rounds per minute for the whole squad (0 = the gun's own rate)." },
  ["weapons.squadSpreadDeg"] = { type = "number", default = 2, min = 0, max = 30,
    description = "Firing squad: extra spread in degrees on top of random aim points over the car "
      .. "(0 = every round goes where it is aimed)." },
  ["weapons.squadDistanceM"] = { type = "number", default = 15, min = 2, max = 200,
    description = "Firing squad: metres from your car's body to the shooters." },
  ["weapons.squadShooters"] = { type = "integer", default = 5, min = 1, max = 12,
    description = "Firing squad: shooters standing in a line (2.5 m apart), taking turns." },
  ["weapons.maxBullets"] = { type = "integer", default = 64, min = 1, max = 512,
    description = "Rounds in flight at once; the oldest is dropped beyond this." },
  ["weapons.maxRange"] = { type = "number", default = 600, min = 50, max = 5000,
    description = "Rounds are dropped after this distance, m (shots into the sky stop being simulated here)." },
  ["weapons.holes"] = { type = "boolean", default = true, description = "Draw bullet holes on walls and roads." },
  ["weapons.maxWorldHoles"] = { type = "integer", default = 150, min = 0, max = 2000,
    description = "Bullet holes kept on walls and roads." },
  ["weapons.holeDrawDistance"] = { type = "number", default = 70, min = 5, max = 500,
    description = "Holes further than this from the camera are not drawn, m." },
  ["weapons.worldFx"] = { type = "boolean", default = true,
    description = "Dust puffs where rounds hit walls and roads, sparks off hard surfaces and ricochets." },
  ["weapons.carImpactFx"] = { type = "boolean", default = true,
    description = "Paint chips, sparks and glass bits fly off where a round hits a car." },
  ["weapons.tracers"] = { type = "boolean", default = true,
    description = "Glowing tracer streak on every round, yours and the police's (off = realistic: only every "
      .. "4th round of rifle tracer ammo glows)." },
  ["weapons.shotSound"] = { type = "boolean", default = true,
    description = "Gunshot sound at the shooter's car." },
  ["weapons.shotVolume"] = { type = "number", default = 1.5, min = 0, max = 3,
    description = "Gunshot sound volume." },
  ["weapons.recoilBloom"] = { type = "boolean", default = true,
    description = "Rapid fire opens the spread (recoil); it recovers within a fraction of a second." },
  ["weapons.impactSounds"] = { type = "boolean", default = true,
    description = "Impact and ricochet sounds, quieter with distance." },
  ["weapons.nearMissSounds"] = { type = "boolean", default = true,
    description = "Supersonic crack when a round passes close to the camera." },
  ["weapons.fxVolume"] = { type = "number", default = 1, min = 0, max = 3,
    description = "Volume of impact, ricochet and near-miss sounds." },
  ["weapons.debug"] = { type = "boolean", default = false,
    description = "3D debug view: trajectories, hit markers with numbers, tested car boxes." },
  ["weapons.debugTrails"] = { type = "integer", default = 24, min = 1, max = 200,
    description = "How many recent trajectories the debug view keeps." },
  ["weapons.vehicleMargin"] = { type = "number", default = 0.25, min = 0, max = 2,
    description = "Car bounding boxes are inflated by this for the broad phase, m." },
}

local OWNER = "weapons"
local STEP_HZ = 240               -- scheduler runs at most once per frame, i.e. every frame
local STEP_BUDGET_MS = 1.0
local DRAW_BUDGET_MS = 0.8
-- Effect triangles (tracers first, then sparks, then debris) drawn in one frame at most. Greyson's 2026-12-11 log:
-- weapons.draw went over budget thousands of times in shooting bursts (peaks 4-14 ms); debris alone can be 320
-- bits x 2 triangles. Past this a frame draws no more effect triangles.
local FX_TRI_BUDGET = 240
local SLOW_DRAW_MS = 3            -- a frame this slow is logged with the time of each part
local SLOW_DRAW_LOG_GAP_S = 10    -- at most one such line this often
local UI_HZ = 4
local VEHICLE_LIST_HZ = 2
local MIN_SPEED = 25              -- m/s; slower rounds are spent
local MAX_LIFE = 6                -- s
local VEHICLE_REPLY_TIMEOUT = 0.5 -- s (real time) before a car that did not answer counts as a miss
local IGNORE_AFTER_EXIT = 0.08    -- s a round ignores the car it just left
local MUZZLE_OFFSET = 0.6         -- m in front of the camera / outside the shooter's box
local GROUND_NORMAL_Z = 0.7       -- normal.z above this counts as road/ground
local SURFACE_PROBE = 0.25        -- m either side of a castRayStatic hit for the normal ray
local HIT_LOG = 30
local TRACER_EVERY = 4            -- every Nth round of tracer ammo glows (belts / mags mix ball and tracer)
local RATE_SLACK = 0.9            -- a shot may come this fraction of the weapon's cycle time after the last
local FX_SECONDS = 0.35
local FX_POOL_PER_KIND = 6       -- emitters per kind at most (busy ones are not interrupted)
local FX_PREWARM = 3              -- emitters per kind created hidden at level load
local FX_FAILURES_TO_DISABLE = 3
local FX_PARK_POS = { x = 0, y = 0, z = -1000 } -- where hidden pool emitters wait
-- Only dust uses a particle emitter. BNGP_1 "sparks" looked like small fire in game and stayed lit, so
-- sparks are drawn (drawSparks): small glowing slivers that fly, fall and fade, depth tested so they never
-- show through walls (the run-8 "yellow lines in random spots" were undepth-tested debug lines).
local FX_EMITTERS = { dust = "BNGP_4" }
-- s; the report is rewritten this often while there are new hits (30 until 2026-12-11: Greyson's perf log showed
-- the task's average cost per run climbing in long chases; it runs this rarely, but a write is a small hitch)
local REPORT_AUTOSAVE_S = 120
local REPORT_HITS = 15            -- hits kept in the report (the newest; the hit log keeps HIT_LOG)
local REPORT_CARS = 8             -- car hit models kept in the report
local REPORT_SLOW_MS = 5          -- a write this slow is logged (at most every REPORT_SLOW_LOG_S)
local REPORT_SLOW_LOG_S = 300
local SPARK_LIFE = { 0.14, 0.3 }  -- s, how long one spark lives (random in this range)
local SPARK_COUNT = { ricochet = 7, hard = 3 } -- sparks per ricochet, per round stopped by steel/concrete
local SPARK_SPEED = { 5, 14 }     -- m/s, launch speed
local SPARK_SPREAD = 0.6          -- how far sparks fan out around the reflected direction (unit-vector mix)
local SPARK_GRAVITY = 9.81        -- m/s2
local SPARK_TRAIL_S = 0.018       -- s of flight one sliver shows (its length = speed x this)
local SPARK_WIDTH_M = 0.006       -- half-width at the head
local SPARK_DRAW_M = 120          -- sparks further than this from the camera are not made
local SPARKS_MAX = 60             -- spark bursts kept at most
local SPARK_COLOURS = { { 1, 0.96, 0.8, 1 }, { 1, 0.72, 0.3, 0.95 }, { 0.9, 0.35, 0.12, 0.8 } } -- by age
local SURFACE_SNAP_M = 0.5        -- surface probe hit further than this from the round's hit is ignored
local HARD_SURFACES = { concrete = true } -- rounds stopped by these throw a few sparks too
local SPEED_OF_SOUND = 343        -- m/s; faster rounds make a crack when they pass close by
local NEAR_MISS_RADIUS = 4        -- m from the camera
local NEAR_MISS_CAR_M = 2.5       -- m from the player's car (or walker) box: "a round misses you close by"
                                  -- (Greyson 2026-12-11; in orbit the camera is metres away from the car)
local NEAR_MISS_MIN_TRAVEL = 12   -- m; the player's own rounds start at the camera and are not near misses
local NEAR_MISS_VOLUME = 0.9
local NEAR_MISS_PITCH = 2.2
local IMPACT_VOLUME = 0.6
local IMPACT_REF_DISTANCE = 6     -- m; full volume inside this
local IMPACT_MAX_DISTANCE = 150   -- m; silent beyond this
local IMPACT_PITCH = { ricochet = 1.9, stop = 0.75 }
local SOUND_MIN_GAP = 0.03        -- s between impact sounds (nine buckshot pellets make one sound)
local WORLD_DECAL_DEPTH = 0.5     -- m
local VEHICLE_ERRORS_LOGGED = 5
local PLAYER_HIT = { messageS = 4, repeatS = 5 } -- s a hit line stays up; s before the same line shows again
-- Test volley at the player's car (M.policeTest): from this far off its left side, this high above its
-- centre, spread over this share of its length and height.
-- Debris off car hits (pog_lib/impact_fx): bits alive at most, and no bursts further than this from the camera.
local DEBRIS = { max = 160, drawM = 80 }
local POLICE_TEST = { rounds = 10, weapon = "rifle", distanceM = 15, heightM = 0.4, alongShare = 0.8,
  upShare = 0.5, tag = "policeTest" }

local state = {
  frame = { tris = 0 }, -- this draw frame: effect triangles drawn, ms per part
  ctx = nil, bullets = {}, pending = {}, nextId = 0, nextShot = 0, seedBase = 1,
  stepTask = nil, drawTask = nil, uiTask = nil, vehicleTask = nil, triggerTask = nil, turrets = {},
  vehicles = {}, holes = nil, trails = {}, hits = {}, carInfo = {}, fx = {}, sparks = {}, fxFailed = false,
  stats = nil, realTime = 0,
}

local function adapter() return rawget(_G, "pog_adapter") end
-- pog_weapons_audio (far shots late, ringing ears, world sound placement), nil while it is not running
local function audioMod()
  local m = rawget(_G, "pog_weapons_audio")
  return m and m.isRunning and m.isRunning() and m or nil
end
local function duck()
  local au = audioMod()
  return au and au.duck() or 1
end
local function holesMod() return rawget(_G, "pog_weapons_holes") end
local function cfg(key) return state.ctx.config.get(key) end

local function newStats()
  return {
    shots = 0, rounds = 0, vehicleHits = 0, worldHits = 0, ricochets = 0, penetrations = 0, stops = 0,
    expired = 0, dropped = 0, timeouts = 0, nearMisses = 0, sounds = 0, soundFailures = 0, vehicleErrors = 0,
    lastVehicleError = nil,
    stepMs = 0, stepMaxMs = 0, drawMs = 0, drawMaxMs = 0, vmMs = 0, vmMaxMs = 0, modelMs = 0,
    replyFrames = 0, replyMaxS = 0, decalFailures = 0, fxSpawned = 0, fxCreated = 0, fxSkipped = 0, fxFailures = 0,
    lastFxError = nil,
  }
end

local function emit(name, payload)
  state.ctx.events.emit(name, payload)
end

local function logHit(entry)
  entry.t = state.realTime
  state.reportDirty = true
  table.insert(state.hits, 1, entry)
  while #state.hits > HIT_LOG do table.remove(state.hits) end
  emit("weapons.hit", entry)
end

-- Tasks ----------------------------------------------------------------------------------------------

local ensureDrawTask

-- A task the scheduler stopped after repeated errors is no longer scheduled: start a fresh one then.
local function alive(handle)
  return handle ~= nil and state.ctx.scheduler.isScheduled(handle)
end

local function ensureStepTask()
  if state.ctx and not alive(state.stepTask) then
    state.stepTask = state.ctx.scheduler.every("weapons.step", STEP_HZ, M.step,
      { owner = OWNER, budgetMs = STEP_BUDGET_MS })
  end
end

local function stopStepTaskIfIdle()
  if state.stepTask and #state.bullets == 0 and next(state.pending) == nil and #state.fx == 0 then
    state.ctx.scheduler.cancel(state.stepTask)
    state.stepTask = nil
  end
end

-- Vehicles (broad phase) -----------------------------------------------------------------------------

local function refreshVehicles()
  local a = adapter()
  local list = {}
  for _, id in ipairs(a.vehicleIds()) do
    if a.isActive(id) ~= false and a.isHidden(id) ~= true then list[#list + 1] = id end
  end
  state.vehicles = list
  state.playerId = a.playerVehicleId()
end

local function boxesThisFrame()
  local a = adapter()
  local boxes = {}
  for _, id in ipairs(state.vehicles) do
    local box = a.objectBox(id)
    if box then
      local h = box.half
      box.radius = math.sqrt(h[1] * h[1] + h[2] * h[2] + h[3] * h[3])
      box.id = id
      boxes[#boxes + 1] = box
    end
  end
  return boxes
end

-- Firing ---------------------------------------------------------------------------------------------

local function rand()
  return state.ctx.rng:next()
end

local function addTrail(b)
  if not cfg("weapons.debug") then return end
  b.trail = { { x = b.pos.x, y = b.pos.y, z = b.pos.z, s = B.len(b.vel) } }
  table.insert(state.trails, b.trail)
  local keep = cfg("weapons.debugTrails")
  while #state.trails > keep do table.remove(state.trails, 1) end
end

--- Fire one shot (one round, or several pellets for buckshot).
-- spec = { origin, dir, weapon (id, default setting), shooterId, spreadDeg (override), speedScale,
--          hitOwnCar (the round can hit the shooter's car: player gun from inside the cabin),
--          rateLimit (refuse a shot sooner than the weapon cycles: "cycling"),
--          interior (the camera is inside the shooter's car: the muffled cabin version of the gunshot),
--          sealed (with interior: every window of that car is up, the blast is trapped: louder in the ears),
--          outsideMix (0..1: inside/outside gunshot cross-fade, overrides interior),
--          ignoreIds (cars the round passes as if they were not there: police rounds and police cars) }
-- Returns the shot id, or nil and an error.
function M.fire(spec)
  if not state.ctx then return nil, "weapons not running" end
  local w = D.weapon(spec.weapon or cfg("weapons.weapon"))
  if not w then return nil, "unknown weapon " .. tostring(spec.weapon) end
  local dir = spec.dir and B.norm(spec.dir)
  if not spec.origin or not dir then return nil, "origin and dir needed" end
  -- no gun fires faster than it cycles, however fast the key repeats (run 4: a held key spammed the .50)
  local now = state.ctx.scheduler.time()
  local rateKey = tostring(spec.shooterId or "camera") .. ":" .. w.id
  local last = state.lastShotAt[rateKey]
  if spec.rateLimit and last and now - last < RATE_SLACK * 60 / (w.rpm or 60) then return nil, "cycling" end
  state.lastShotAt[rateKey] = now
  state.nextShot = state.nextShot + 1
  local spreadDeg = spec.spreadDeg
  if not spreadDeg then
    spreadDeg = w.spreadDeg
    if cfg("weapons.recoilBloom") and w.bloom then
      -- per shooter (the camera counts as one shooter) and per weapon
      local key = tostring(spec.shooterId or "camera") .. ":" .. w.id
      local st = state.bloom[key] or { heat = 0, t = now }
      spreadDeg, st.heat = B.bloomShot(w.spreadDeg, st.heat, now - st.t, w.bloom)
      st.t = now
      state.bloom[key] = st
    end
    -- the shooter's unsteadiness (a moving, bouncing car: pog_lib/gun_steadiness) widens the whole group
    spreadDeg = spreadDeg * (spec.spreadScale or 1)
  end
  state.lastSpreadDeg = spreadDeg
  local aim = B.spread(dir, spreadDeg, rand)
  local k = B.dragK(w)
  local speed = w.speed * (spec.speedScale or 1)
  for p = 1, w.pellets do
    local d = aim
    if w.pellets > 1 then d = B.spread(aim, w.pelletSpreadDeg or 0.8, rand) end
    state.nextId = state.nextId + 1
    local b = {
      id = state.nextId, shot = state.nextShot, weapon = w.id, mass = w.mass, diameter = w.diameter, k = k,
      pos = { x = spec.origin.x, y = spec.origin.y, z = spec.origin.z }, vel = B.scale(d, speed),
      travelled = 0, age = 0, shooterId = spec.shooterId, ignore = {}, tag = spec.tag,
      tracer = w.tracer and (state.nextShot % TRACER_EVERY == 1 or TRACER_EVERY <= 1) or false,
      origin = { x = spec.origin.x, y = spec.origin.y, z = spec.origin.z }, -- where the tracer streak may start
      seed = state.seedBase + state.nextId * 7919 + p,
    }
    -- the player's gun fires from inside its own car: that car stays in play (own glass breaks, a door blocks)
    if spec.shooterId and not spec.hitOwnCar then b.ignore[spec.shooterId] = math.huge end
    for _, id in ipairs(spec.ignoreIds or {}) do b.ignore[id] = math.huge end
    state.bullets[#state.bullets + 1] = b
    addTrail(b)
    state.stats.rounds = state.stats.rounds + 1
  end
  local cap = cfg("weapons.maxBullets")
  while #state.bullets > cap do
    table.remove(state.bullets, 1)
    state.stats.dropped = state.stats.dropped + 1
  end
  state.stats.shots = state.stats.shots + 1
  -- loudness before this shot's own blast reaches the ears (pog_weapons_audio doses them on weapons.shot)
  local au = audioMod()
  local gain = au and au.duck() or 1
  emit("weapons.shot", { shotId = state.nextShot, weapon = w.id, shooterId = spec.shooterId, pellets = w.pellets,
    origin = spec.origin, tag = spec.tag, interior = spec.interior == true, sealed = spec.sealed })
  if spec.shooterId and cfg("weapons.shotSound") then
    local vol = cfg("weapons.shotVolume")
    local cabVol = au and au.cabinVolume() or vol
    if vol > 0 or cabVol > 0 then
      -- heard late when the camera is far from the shooter (sound at 343 m/s)
      local delay = au and au.delayFrom(spec.origin) or 0
      adapter().callVehicleExtensionEnsure(spec.shooterId, "pog_ballistics", "shot", D.SOUNDS.shot, vol * gain,
        D.SHOT_PITCH[w.id] or 1, w.id, spec.interior == true, USE_SOUND_FILES, spec.outsideMix,
        { x = spec.origin.x, y = spec.origin.y, z = spec.origin.z }, -- muzzle: the sound plays at the nearest corner
        cabVol * gain, delay)
    end
  end
  ensureStepTask()
  ensureDrawTask() -- tracers
  return state.nextShot
end

--- Spread (degrees) the next shot of this shooter and weapon would have: the base spread opened by recoil
-- bloom that is still recovering. For the crosshair gap.
function M.currentSpread(shooterId, weaponId)
  local w = D.weapon(weaponId)
  if not w or not state.ctx then return 0 end
  if not (cfg("weapons.recoilBloom") and w.bloom) then return w.spreadDeg or 0 end
  local st = state.bloom[tostring(shooterId or "camera") .. ":" .. w.id]
  if not st then return w.spreadDeg or 0 end
  local h = st.heat * math.exp(-math.max(0, state.ctx.scheduler.time() - st.t) / w.bloom.recoverS)
  return (w.spreadDeg or 0) * (1 + h * w.bloom.maxFactor)
end

function M.fireFromCamera(weapon)
  local cam = adapter().camera()
  if not cam then return nil, "no camera" end
  local origin = B.add(cam.pos, B.scale(cam.fwd, MUZZLE_OFFSET))
  return M.fire({ origin = origin, dir = cam.fwd, weapon = weapon, shooterId = adapter().playerVehicleId() })
end

function M.fireAtMouse(weapon)
  local cam = adapter().camera()
  if not cam then return nil, "no camera" end
  local hit = adapter().mouseHit()
  local dir = hit and hit.pos and B.norm(B.sub(hit.pos, cam.pos)) or cam.fwd
  local origin = B.add(cam.pos, B.scale(dir, MUZZLE_OFFSET))
  return M.fire({ origin = origin, dir = dir, weapon = weapon, shooterId = adapter().playerVehicleId() })
end

--- From the shooter car's roof edge toward the target car's box centre (or a point).
-- opts (optional): { spreadScale, tag, ignoreIds } passed on to M.fire (police officers use them).
function M.fireFromVehicle(shooterId, target, weapon, opts)
  local a = adapter()
  local sbox = a.objectBox(shooterId)
  if not sbox then return nil, "no shooter box" end
  local aimPoint
  if type(target) == "table" then
    aimPoint = target
  else
    local tbox = a.objectBox(target)
    if not tbox then return nil, "no target box" end
    aimPoint = tbox.center
  end
  local from = B.add(sbox.center, { x = 0, y = 0, z = 0.35 })
  local dir = B.norm(B.sub(aimPoint, from))
  if not dir then return nil, "target too close" end
  local tIn, tOut = B.rayBox(from, dir, 50, sbox, 0)
  local origin = B.add(from, B.scale(dir, (tOut or tIn or 0) + MUZZLE_OFFSET * 0.5))
  return M.fire({ origin = origin, dir = dir, weapon = weapon, shooterId = shooterId,
    spreadScale = opts and opts.spreadScale, tag = opts and opts.tag, ignoreIds = opts and opts.ignoreIds })
end

local function interval(weapon)
  local w = D.weapon(weapon or cfg("weapons.weapon"))
  return 60 / ((w and w.rpm) or 60), w
end

--- Test volley: police rounds at the car the player drives, from 15 m off its left side, spread over the
-- body, one after another at the weapon's rate. No police car is needed (so no gunshot sound either); the
-- rounds get the softer player-car damage rules like any round that is not the player's own.
-- opts = { rounds = 10, weapon = "rifle" }. Returns the number of rounds queued, or nil and a reason.
function M.policeTest(opts)
  if not state.ctx then return nil, "weapons not running" end
  opts = opts or {}
  local a = adapter()
  local player = a.playerVehicleId()
  if not player then return nil, "no player car" end
  local weapon = opts.weapon or POLICE_TEST.weapon
  local gap, w = interval(weapon)
  if not w then return nil, "unknown weapon " .. tostring(weapon) end
  local rounds = math.max(1, math.floor(opts.rounds or POLICE_TEST.rounds))
  local function one()
    local box, fwd = a.objectBox(player), a.direction(player)
    local left = fwd and B.norm({ x = -fwd.y, y = fwd.x, z = 0 })
    if not (state.ctx and box and left) then return end
    local along, up = 0, 0
    for i = 1, 3 do
      along = along + box.half[i] * math.abs(B.dot(box.axes[i], fwd))
      up = up + box.half[i] * math.abs(box.axes[i].z)
    end
    local origin = B.add(box.center, B.add(B.scale(left, POLICE_TEST.distanceM + box.half[1] + box.half[2]),
      { x = 0, y = 0, z = POLICE_TEST.heightM }))
    local aim = B.add(box.center, B.add(B.scale(fwd, (rand() * 2 - 1) * along * POLICE_TEST.alongShare),
      { x = 0, y = 0, z = (rand() * 2 - 1) * up * POLICE_TEST.upShare }))
    M.fire({ origin = origin, dir = B.sub(aim, origin), weapon = weapon, tag = POLICE_TEST.tag })
  end
  for i = 0, rounds - 1 do
    state.ctx.scheduler.after(i * gap, one, { owner = OWNER })
  end
  return rounds
end

-- A squad shooter's gunshot at the shooter (no car to play it from): a recorded outside variant of the gun, scaled
-- by distance to the camera like the impact sounds (the GE channel may not place it in 3D, see adapter).
local SQUAD_SOUND = { refM = 25, maxM = 1500 }
local function squadShotSound(weapon, pos)
  if not cfg("weapons.shotSound") then return end
  local cam = adapter().camera()
  local d = cam and cam.pos and B.len(B.sub(pos, cam.pos)) or SQUAD_SOUND.refM
  local vol = cfg("weapons.shotVolume") * B.falloff(d, SQUAD_SOUND.refM, SQUAD_SOUND.maxM)
  if vol < 0.02 then return end
  local GS = require("pog_lib/gun_sound")
  local n = GS.variants(weapon, false)
  local file = n > 0 and GS.file(weapon, false, GS.pickVariant(n, rand())) or nil
  local pitch = file and GS.pitch(rand()) or D.SHOT_PITCH[weapon] or 1
  file = file or D.SOUNDS.shot
  local ok, err
  local au = audioMod()
  if au then -- late when far, placed as weapons.worldSound says, quieter while the ears ring
    ok, err = au.playWorld(file, pos, cfg("weapons.shotVolume"), vol / cfg("weapons.shotVolume"), pitch)
  else
    ok, err = adapter().playSoundAt(file, pos, vol, pitch)
  end
  local s = state.stats
  if ok then s.sounds = s.sounds + 1 else
    s.soundFailures = s.soundFailures + 1
    s.lastSoundError = err
  end
end

--- "Firing squad" test (Greyson 2026-12-10): many rounds at the car the player drives from a line of shooters on
-- one side (front / back / left / right) or all around it, see pog_lib/firing_squad. Options default to the
-- weapons.squad* settings (POG Weapons app, Fire tab): { side, weapon, rounds, rpm (0 = the gun's rate),
-- spreadDeg, distanceM, shooters }. Each shot plays the gun's recorded outside gunshot at its shooter
-- (squadShotSound); rounds get the softer damage rules for rounds that are not the player's own.
-- Returns the rounds queued, or nil and a reason.
function M.firingSquad(opts)
  if not state.ctx then return nil, "weapons not running" end
  opts = opts or {}
  local a = adapter()
  local player = a.playerVehicleId()
  if not player then return nil, "no player car" end
  local o = {
    side = opts.side or cfg("weapons.squadSide"), weapon = opts.weapon or cfg("weapons.squadWeapon"),
    rounds = math.max(1, math.floor(opts.rounds or cfg("weapons.squadRounds"))),
    rpm = opts.rpm or cfg("weapons.squadRate"), spreadDeg = opts.spreadDeg or cfg("weapons.squadSpreadDeg"),
    distanceM = opts.distanceM or cfg("weapons.squadDistanceM"),
    shooters = opts.shooters or cfg("weapons.squadShooters"),
  }
  local w = D.weapon(o.weapon)
  if not w then return nil, "unknown weapon " .. tostring(o.weapon) end
  M.stopSquad()
  local gap = Squad.gap(o.rpm, w.rpm)
  local volley = Squad.volley(o, rand)
  local tasks = {}
  state.squadTasks = tasks
  for i = 1, o.rounds do
    tasks[i] = state.ctx.scheduler.after((i - 1) * gap, function()
      local box, fwd = a.objectBox(player), a.direction(player)
      if not (state.ctx and box and fwd) then return end
      local sh = Squad.shot(i, o, volley, { center = box.center, axes = box.axes, half = box.half, fwd = fwd }, rand)
      M.fire({ origin = sh.origin, dir = B.sub(sh.aim, sh.origin), weapon = o.weapon, spreadDeg = o.spreadDeg,
        tag = "firingSquad" })
      squadShotSound(o.weapon, sh.origin)
    end, { owner = OWNER })
  end
  return o.rounds
end

--- Stop a firing squad: rounds not fired yet are called off (rounds in the air fly on).
function M.stopSquad()
  if not state.ctx then return false end
  for _, t in ipairs(state.squadTasks or {}) do state.ctx.scheduler.cancel(t) end
  state.squadTasks = nil
  return true
end

--- Hold-to-fire: fires at once, then repeats at the weapon's rate while it is automatic.
-- mode = "camera" (default) or "mouse".
function M.triggerDown(mode)
  if not state.ctx then return false end
  -- the player's fire keys use the gun (ammo, reloads, line of fire); run 4 fired through this test path
  local gun = rawget(_G, "pog_weapons_gun")
  if gun and gun.isRunning and gun.isRunning() then return gun.triggerDown({ draw = true, mode = mode }) end
  if state.triggerHeld then return true end -- key repeat while held
  state.triggerHeld = true
  local fireFn = mode == "mouse" and M.fireAtMouse or M.fireFromCamera
  fireFn()
  local dt, w = interval()
  if w and w.auto and not state.triggerTask then
    state.triggerTask = state.ctx.scheduler.every("weapons.trigger", 1 / dt, function() fireFn() end,
      { owner = OWNER })
  end
  return true
end

function M.triggerUp()
  local gun = rawget(_G, "pog_weapons_gun")
  if gun and gun.isRunning and gun.isRunning() then gun.triggerUp() end
  state.triggerHeld = false
  if state.triggerTask and state.ctx then
    state.ctx.scheduler.cancel(state.triggerTask)
  end
  state.triggerTask = nil
end

--- Automatic test fire from one car at another for `seconds` at the weapon's rate.
function M.startTurret(shooterId, targetId, seconds, weapon)
  if not state.ctx then return nil, "weapons not running" end
  local dt = interval(weapon)
  local key = tostring(shooterId)
  M.stopTurret(shooterId)
  local stopAt = state.realTime + (seconds or 3)
  state.turrets[key] = state.ctx.scheduler.every("weapons.turret." .. key, 1 / dt, function()
    if state.realTime >= stopAt then
      M.stopTurret(shooterId)
      return
    end
    M.fireFromVehicle(shooterId, targetId, weapon)
  end, { owner = OWNER })
  return true
end

function M.stopTurret(shooterId)
  local key = tostring(shooterId)
  if state.turrets[key] and state.ctx then
    state.ctx.scheduler.cancel(state.turrets[key])
  end
  state.turrets[key] = nil
end

-- World impacts --------------------------------------------------------------------------------------

local function worldMaterial(normal)
  if normal and normal.z > GROUND_NORMAL_Z then return "asphalt" end
  return "concrete"
end

local function fxFailed(err)
  state.stats.fxFailures = state.stats.fxFailures + 1
  state.stats.lastFxError = err
  if state.stats.fxFailures >= FX_FAILURES_TO_DISABLE then
    state.fxFailed = true -- stop trying this session; the debug panel shows why
    state.ctx.log.warn(OWNER, "world particle effects disabled: %s", tostring(err))
  end
end

-- World FX use a small pool of emitters per kind, created hidden at level load and then only moved and
-- shown: creating an emitter per hit cost 3-40 ms frame spikes in the first in-game run.
local function createFx(kind, pos, hidden)
  local a = adapter()
  local handle, err = a.spawnEmitter(FX_EMITTERS[kind] or FX_EMITTERS.dust, pos)
  if not handle then
    fxFailed(err)
    return nil
  end
  state.fxAll[#state.fxAll + 1] = handle
  state.fxCount[kind] = (state.fxCount[kind] or 0) + 1
  state.stats.fxCreated = state.stats.fxCreated + 1
  if hidden then
    a.setEmitterActive(handle, false)
    a.moveEmitter(handle, FX_PARK_POS)
    a.setEmitterHidden(handle, true)
  else
    a.setEmitterActive(handle, true)
  end
  return handle
end

local function prewarmFx()
  if not cfg("weapons.worldFx") or state.fxFailed then return end
  for kind in pairs(FX_EMITTERS) do
    while (state.fxCount[kind] or 0) < FX_PREWARM and not state.fxFailed do
      local h = createFx(kind, FX_PARK_POS, true)
      if not h then break end
      local pool = state.fxPool[kind] or {}
      state.fxPool[kind] = pool
      pool[#pool + 1] = h
    end
  end
end

local function spawnFx(kind, pos)
  if not cfg("weapons.worldFx") or state.fxFailed then return end
  local a = adapter()
  local pool = state.fxPool[kind] or {}
  state.fxPool[kind] = pool
  local handle = table.remove(pool)
  if handle then
    local okM, errM = a.moveEmitter(handle, pos)
    a.setEmitterActive(handle, true)
    local okH, errH = a.setEmitterHidden(handle, false)
    if not (okM and okH) then
      fxFailed(errM or errH)
      return
    end
  elseif (state.fxCount[kind] or 0) < FX_POOL_PER_KIND then
    handle = createFx(kind, pos, false)
    if not handle then return end
  else
    state.stats.fxSkipped = state.stats.fxSkipped + 1 -- every emitter of this kind is busy
    return
  end
  state.fx[#state.fx + 1] = { handle = handle, kind = kind, untilT = state.realTime + FX_SECONDS }
  state.stats.fxSpawned = state.stats.fxSpawned + 1
end

local function updateFx()
  local a = adapter()
  for i = #state.fx, 1, -1 do
    local f = state.fx[i]
    if state.realTime >= f.untilT then
      -- stop it AND park it underground: hiding alone kept it emitting where it last fired (in-game run 2)
      a.setEmitterActive(f.handle, false)
      a.moveEmitter(f.handle, FX_PARK_POS)
      a.setEmitterHidden(f.handle, true)
      local pool = state.fxPool[f.kind]
      pool[#pool + 1] = f.handle
      table.remove(state.fx, i)
    end
  end
end

-- Sparks: n glowing slivers launched along dir (fanned out, lifted off the surface by the normal).
local function addSparks(pos, dir, normal, n)
  if not cfg("weapons.worldFx") then return end
  local cam = adapter().camera()
  if cam and cam.pos and B.len(B.sub(pos, cam.pos)) > SPARK_DRAW_M then return end
  local now = state.ctx.scheduler.time()
  local sparks = {}
  for i = 1, n do
    local j = { x = (rand() - 0.5) * 2, y = (rand() - 0.5) * 2, z = (rand() - 0.5) * 2 }
    local d = B.norm(B.add(B.add(dir, B.scale(j, SPARK_SPREAD)), B.scale(normal, 0.25))) or dir
    local speed = SPARK_SPEED[1] + rand() * (SPARK_SPEED[2] - SPARK_SPEED[1])
    sparks[i] = { pos = B.add(pos, B.scale(normal, 0.01)), vel = B.scale(d, speed), born = now,
      life = SPARK_LIFE[1] + rand() * (SPARK_LIFE[2] - SPARK_LIFE[1]) }
  end
  if #state.sparks >= SPARKS_MAX then table.remove(state.sparks, 1) end
  state.sparks[#state.sparks + 1] = { sparks = sparks, at = now, untilT = now + SPARK_LIFE[2] }
  state.stats.sparks = (state.stats.sparks or 0) + 1
  ensureDrawTask()
end

-- Returns true if the round goes on (ricochet), false if it stopped.
local function playSound(event, volume, pitch)
  if volume < 0.02 then return end
  local ok, err = adapter().playSound2D(event, volume, pitch)
  local s = state.stats
  if ok then
    s.sounds = s.sounds + 1
  else
    s.soundFailures = s.soundFailures + 1
    s.lastSoundError = err
  end
end

-- One of the mod's own impact sounds (pog_lib/impact_sound), played by the player's car at the volume the
-- caller worked out from the distance. False when it cannot be (no player car), so the caller falls back to a
-- placeholder event.
local function ownSound(name, volume, pitch)
  if not state.playerId then return false end
  local a = adapter()
  local inside = state.camPos ~= nil and a.firstPersonView(state.camPos)
  local ok = a.callVehicleExtensionEnsure(state.playerId, M.VEHICLE_EXTENSION, "impactSound", name,
    volume * duck(), pitch or 1, inside)
  if not ok then return false end
  state.stats.sounds = state.stats.sounds + 1
  return true
end

-- A round hitting the world: the mod's impact file at the point of impact (Greyson 2026-12-10: "impact noises
-- should originate from point of impact"; it used to play at the player's car), the game's event there without one.
local function impactSound(pos, result, energyJ)
  if not cfg("weapons.impactSounds") or not state.camPos then return end
  if state.realTime - (state.lastImpactSound or -1) < SOUND_MIN_GAP then return end
  local d = B.len(B.sub(pos, state.camPos))
  local name = IS.forWorldHit(result, energyJ)
  local vol = cfg("weapons.fxVolume") * IMPACT_VOLUME * B.falloff(d, IMPACT_REF_DISTANCE, IMPACT_MAX_DISTANCE)
    * IS.nearGain(name, d)
  if vol < 0.02 then return end
  state.lastImpactSound = state.realTime
  local n = IS.variants(name)
  local file, own, pitch
  if n > 0 then
    file, own, pitch = IS.file(name, 1 + math.floor(rand() * n)), IS.volume(name), 1 + (rand() * 2 - 1) * 0.06
  else
    file, own = result == "ricochet" and D.SOUNDS.ricochet or D.SOUNDS.impactWorld, 1
    pitch = IMPACT_PITCH[result] or IMPACT_PITCH.stop
  end
  local ok, err
  local au = audioMod()
  if au then -- late when far (a far rifle's hit before its bang), placed as weapons.worldSound says
    local near = cfg("weapons.fxVolume") * IMPACT_VOLUME * own
    ok, err = au.playWorld(file, pos, near, vol * own / near, pitch)
  else
    ok, err = adapter().playSoundAt(file, pos, vol * own, pitch)
  end
  local s = state.stats
  if ok then s.sounds = s.sounds + 1 else
    s.soundFailures = s.soundFailures + 1
    s.lastSoundError = err
  end
end

-- A supersonic round passing within NEAR_MISS_RADIUS of the camera, or NEAR_MISS_CAR_M of the player's own car
-- (myBox), cracks once. Never the player's own rounds.
local function nearMiss(b, p0, p1, speed, myBox)
  if b.nearMissDone or not state.camPos or speed < SPEED_OF_SOUND or b.travelled < NEAR_MISS_MIN_TRAVEL
    or (b.shooterId ~= nil and b.shooterId == state.playerId) then
    return
  end
  local d = B.segmentPointDistance(p0, p1, state.camPos)
  if d > NEAR_MISS_RADIUS and myBox then
    local dir, len = B.norm(B.sub(p1, p0))
    if dir and B.rayBox(p0, dir, len, myBox, NEAR_MISS_CAR_M) then d = NEAR_MISS_RADIUS * 0.5 end
  end
  if d > NEAR_MISS_RADIUS then return end
  b.nearMissDone = true
  state.stats.nearMisses = state.stats.nearMisses + 1
  if cfg("weapons.nearMissSounds") then
    local closeness = 1 - d / NEAR_MISS_RADIUS * 0.6
    local vol = cfg("weapons.fxVolume") * NEAR_MISS_VOLUME * closeness
    if not ownSound("snap", vol) then playSound(D.SOUNDS.crack, vol, NEAR_MISS_PITCH) end
  end
end

-- A round that glows (tracers on, or tracer ammo) leaves its last streak glowing for a moment where it ended.
local function tracerEnded(b, endPos)
  if not (b.tracer or cfg("weapons.tracers")) or not b.origin then return end
  local speed = B.len(b.vel)
  local dir = B.norm(b.vel)
  if not dir or speed <= 0 then return end
  state.tracers:ended(b.origin, endPos or b.pos, dir, speed, state.ctx.scheduler.time())
  ensureDrawTask()
end

local function hitWorld(b, hitPos, dir, speed)
  local a = adapter()
  local probeFrom = B.sub(hitPos, B.scale(dir, SURFACE_PROBE))
  local probeTo = B.add(hitPos, B.scale(dir, SURFACE_PROBE))
  local surf = a.castRaySurface(probeFrom, probeTo, true)
  local normal = surf and surf.normal and B.norm(surf.normal) or B.scale(dir, -1)
  local pos = hitPos
  if surf and surf.pos and B.len(B.sub(surf.pos, hitPos)) <= SURFACE_SNAP_M then pos = surf.pos end
  if B.dot(normal, dir) > 0 then normal = B.scale(normal, -1) end
  local matName = worldMaterial(normal)
  local grazing = B.grazingDeg(dir, normal)
  local res = B.impact(b, speed, grazing, D.material(matName), { rand = rand })
  local s = state.stats
  s.worldHits = s.worldHits + 1
  if cfg("weapons.holes") then
    state.holes:addWorld({ pos = pos, normal = normal, kind = matName, diameter = b.diameter, roll = rand() * 6.283 })
    ensureDrawTask()
  end
  if res.kind == "ricochet" then
    addSparks(pos, B.reflect(dir, normal), normal, SPARK_COUNT.ricochet)
  else
    spawnFx("dust", pos)
    if HARD_SURFACES[matName] then addSparks(pos, normal, normal, SPARK_COUNT.hard) end
  end
  local okW, w = pcall(D.weapon, b.weapon) -- muzzle energy picks the ricochet (rifle howl / pistol ping)
  impactSound(pos, res.kind, B.energy(b.mass, okW and w and w.speed or speed))
  logHit({ kind = "world", material = matName, result = res.kind, pos = pos, normal = normal, weapon = b.weapon,
    speedIn = speed, speedOut = res.speedOut, grazing = grazing, bullet = b.id, shooterId = b.shooterId,
    tag = b.tag })
  if b.trail then b.trail[#b.trail + 1] = { x = pos.x, y = pos.y, z = pos.z, s = speed, hit = res.kind } end
  if res.kind == "ricochet" and res.speedOut > MIN_SPEED then
    s.ricochets = s.ricochets + 1
    local nd = B.jitter(B.reflect(dir, normal), res.deflectDeg, rand)
    tracerEnded(b, pos) -- the incoming leg glows on; the new leg's streak starts at the wall
    b.origin = B.sub(pos, B.scale(nd, Tracers.NEAR_M))
    b.pos = B.add(pos, B.scale(nd, 0.02))
    b.vel = B.scale(nd, res.speedOut)
    return true
  end
  s.stops = s.stops + 1
  b.pos = pos -- where removeBullet leaves the tracer's afterglow
  return false
end

-- Cars -----------------------------------------------------------------------------------------------

local function settingsForVehicle(b, vehId)
  local inside = vehId == state.playerId and state.camPos ~= nil and adapter().firstPersonView(state.camPos)
  local au = audioMod()
  return {
    -- softer damage rules when someone else's round hits the car the player drives (pog_lib/hit_tuning)
    profile = Tune.profileFor(vehId, state.playerId, b.shooterId, cfg("weapons.policeDamage")),
    -- the mod's own impact sounds; the cabin version when the camera sits in the car that is hit
    impactFiles = USE_SOUND_FILES,
    listenerInside = inside,
    -- heard late when far (the listener in this car hears it at once), quieter while the ears ring
    soundDelay = (au and not inside) and au.delayFrom(b.pos) or 0, impactGain = au and au.duck() or 1,
    dentScale = cfg("weapons.dentScale"), thicknessScale = 1 / cfg("weapons.penetrationScale"),
    tireLeak = cfg("weapons.tireLeak"), tireLeakTauScale = cfg("weapons.tireLeakScale"),
    sideGlassShatterJ = cfg("weapons.sideGlassJ"), sideGlassMinHits = cfg("weapons.sideGlassHits"),
    rearGlassMinHits = cfg("weapons.rearGlassHits"), windshieldBreakJ = cfg("weapons.windshieldJ"),
    smallDents = cfg("weapons.smallDents"), applyDamage = cfg("weapons.applyDamage"),
  }
end

local function sendToVehicle(b, box, entryPos, dir, length, speed)
  local a = adapter()
  local req = {
    id = b.id, origin = entryPos, dir = dir, length = length, mass = b.mass, diameter = b.diameter,
    speed = speed, vehPos = a.position(box.id), seed = b.seed, settings = settingsForVehicle(b, box.id),
  }
  local ok, err = a.callVehicleExtensionEnsure(box.id, M.VEHICLE_EXTENSION, "hit", req)
  if not ok then
    state.stats.vehicleErrors = state.stats.vehicleErrors + 1
    state.stats.lastVehicleError = tostring(err)
    return false
  end
  b.pending = { vehId = box.id, sentAt = state.realTime, entry = entryPos, dir = dir, speed = speed,
    box = box, length = length }
  state.pending[b.id] = b
  return true
end

local function removeBullet(b, endPos)
  tracerEnded(b, endPos)
  for i, x in ipairs(state.bullets) do
    if x == b then
      table.remove(state.bullets, i)
      break
    end
  end
  state.pending[b.id] = nil
end

--- Resume a round that a car did not stop (miss, exit, timeout or error).
local function resume(b, pos, dir, speed, vehId)
  b.pending = nil
  state.pending[b.id] = nil
  b.pos = { x = pos.x, y = pos.y, z = pos.z }
  b.vel = B.scale(dir, speed)
  b.ignore[vehId] = b.age + IGNORE_AFTER_EXIT
  if speed < MIN_SPEED then removeBullet(b) end
end

-- Someone else's round damaged the car the player drives: tell the driver what matters (once per line while
-- it is on screen) and emit weapons.playerHit { vehId, shooterId, weapon, lines, effects } for other systems.
local function playerHit(b, vehId, effects)
  local lines = Tune.describe(effects)
  if #lines == 0 then return end
  state.stats.playerHits = (state.stats.playerHits or 0) + 1
  emit("weapons.playerHit", { vehId = vehId, shooterId = b.shooterId, weapon = b.weapon, lines = lines,
    effects = effects })
  if not cfg("weapons.playerHitMessages") then return end
  local now = state.ctx.scheduler.time()
  local fresh = {}
  for _, line in ipairs(lines) do
    local last = state.hitLineAt[line]
    if not last or now - last >= PLAYER_HIT.repeatS then
      state.hitLineAt[line] = now
      fresh[#fresh + 1] = line
    end
  end
  if #fresh > 0 then adapter().uiMessage(table.concat(fresh, ". "), PLAYER_HIT.messageS, "pogHit") end
end

-- Paint chips, sparks and glass bits where a round entered (and left) a car, see pog_lib/impact_fx.
local function carDebris(p, r, vehId, crossings)
  if not cfg("weapons.carImpactFx") then return end
  local a = adapter()
  local cam = a.camera()
  if cam and cam.pos and B.len(B.sub(crossings[1].pos, cam.pos)) > DEBRIS.drawM then return end
  local vel = a.velocity(vehId)
  if vel and B.len(vel) > a.MAX_PLAUSIBLE_SPEED then vel = nil end
  state.debris:add(FX.bursts(crossings, { dir = p.dir, exitDir = r.exit and r.exit.dir,
    exited = (not r.stopped) and r.exit ~= nil, rand = rand, paint = a.vehicleColor(vehId), carVel = vel }))
  state.debrisAt = state.ctx.scheduler.time()
  state.stats.debrisBursts = (state.stats.debrisBursts or 0) + 1
  ensureDrawTask()
end

--- Reply from a car's pog_ballistics.hit (called through queueGameEngineLua).
function M.onVehicleResult(r)
  if not state.ctx or type(r) ~= "table" then return end
  local b = state.pending[r.id]
  local s = state.stats
  if r.ms then
    s.vmMs = r.ms
    if r.ms > s.vmMaxMs then s.vmMaxMs = r.ms end
  end
  if r.modelMs then s.modelMs = math.max(s.modelMs, r.modelMs) end
  if r.lastError then s.lastVehicleError = r.lastError end
  if not b then return end -- timed out already, or the bullet was dropped
  local p = b.pending
  local waited = state.realTime - p.sentAt
  if waited > s.replyMaxS then s.replyMaxS = waited end
  if not r.ok then
    s.vehicleErrors = s.vehicleErrors + 1
    s.lastVehicleError = tostring(r.error)
    if s.vehicleErrors <= VEHICLE_ERRORS_LOGGED then
      state.ctx.log.warn(OWNER, "car %s could not trace a round: %s", tostring(r.vehId), tostring(r.error))
    end
    resume(b, B.add(p.entry, B.scale(p.dir, p.length)), p.dir, p.speed, p.vehId)
    return
  end
  local crossings = r.crossings or {}
  if #crossings > 0 then
    s.vehicleHits = s.vehicleHits + 1
    for _, c in ipairs(crossings) do
      if c.result == "penetrate" then s.penetrations = s.penetrations + 1
      elseif c.result == "ricochet" then s.ricochets = s.ricochets + 1
      elseif c.result == "stop" then s.stops = s.stops + 1 end
      if b.trail then
        b.trail[#b.trail + 1] = { x = c.pos.x, y = c.pos.y, z = c.pos.z, s = c.speedOut, hit = c.result }
      end
    end
    local victim = r.vehId or p.vehId
    if crossings[1].normal then carDebris(p, r, victim, crossings) end
    if victim == state.playerId and b.shooterId ~= victim then playerHit(b, victim, r.effects or {}) end
    logHit({ kind = "vehicle", vehId = r.vehId or p.vehId, weapon = b.weapon, shooterId = b.shooterId,
      crossings = crossings,
      effects = r.effects, pos = crossings[1].pos, result = crossings[#crossings].result, bullet = b.id,
      speedIn = crossings[1].speedIn, speedOut = r.stopped and 0 or (r.exit and r.exit.speed), ms = r.ms,
      tag = b.tag })
  end
  if r.stopped or not r.exit then
    local last = crossings[#crossings]
    removeBullet(b, last and last.pos or p.entry)
  else
    resume(b, r.exit.pos, r.exit.dir, r.exit.speed, r.vehId or p.vehId)
  end
  stopStepTaskIfIdle()
end

--- A car was reset or repaired (called by pog_ballistics.onReset).
function M.onVehicleReset(vehId)
  local gun = rawget(_G, "pog_weapons_gun") -- windows are back up after a reset
  if gun and gun.onVehicleReset then gun.onVehicleReset(vehId) end
end

--- Hit model summary from a car (debug panel), see pog_ballistics.describe.
function M.onVehicleInfo(info)
  if type(info) == "table" and info.vehId then state.carInfo[info.vehId] = info end
end

function M.describeVehicle(vehId)
  vehId = vehId or adapter().playerVehicleId()
  if not vehId then return false end
  return adapter().callVehicleExtensionEnsure(vehId, M.VEHICLE_EXTENSION, "describe")
end

-- Step -----------------------------------------------------------------------------------------------

local function stepBullet(b, dtSim, boxes, maxRange)
  local p0 = b.pos
  local p1, v1 = B.step(p0, b.vel, b.k, dtSim)
  local seg = B.sub(p1, p0)
  local dir, len = B.norm(seg)
  b.age = b.age + dtSim
  if not dir then return true end
  local speed = B.len(b.vel)
  local myBox
  for _, box in ipairs(boxes) do
    if box.id == state.playerId then myBox = box end
  end
  nearMiss(b, p0, p1, speed, myBox)

  -- static world
  local staticDist = adapter().castRay(p0, p1)
  local nearest = staticDist or math.huge
  -- cars
  local hitBox, tIn, tOut
  local margin = cfg("weapons.vehicleMargin")
  for _, box in ipairs(boxes) do
    local until_ = b.ignore[box.id]
    if not until_ or b.age > until_ then
      -- cheap sphere reject before the slab test
      if B.segmentSphere(p0, p1, box.center, box.radius + margin) then
        local e, x = B.rayBox(p0, dir, len, box, margin)
        if e and e < nearest then
          nearest, hitBox, tIn, tOut = e, box, e, x
        end
      end
    end
  end

  if hitBox then
    local entry = B.add(p0, B.scale(dir, tIn))
    -- the car traces the round through its whole box (plus margin), not just this frame's segment
    local _, fullOut = B.rayBox(entry, dir, 20, hitBox, margin)
    local length = (fullOut or (tOut - tIn)) + 0.05
    if b.trail then b.trail[#b.trail + 1] = { x = entry.x, y = entry.y, z = entry.z, s = speed } end
    b.vel = B.scale(dir, B.len(v1))
    if not sendToVehicle(b, hitBox, entry, dir, length, speed) then
      b.ignore[hitBox.id] = math.huge
      b.pos, b.vel = p1, v1
    end
    return true
  end
  if staticDist then
    local hitPos = B.add(p0, B.scale(dir, staticDist))
    return hitWorld(b, hitPos, dir, speed)
  end

  b.pos, b.vel = p1, v1
  b.travelled = b.travelled + len
  if b.trail then b.trail[#b.trail + 1] = { x = p1.x, y = p1.y, z = p1.z, s = B.len(v1) } end
  if b.travelled > maxRange or b.age > MAX_LIFE or B.len(v1) < MIN_SPEED then
    state.stats.expired = state.stats.expired + 1
    return false
  end
  return true
end

--- One frame of flight for every round (scheduler task while rounds are in flight).
function M.step(dtReal)
  if not state.ctx then return end
  local t0 = os.clock()
  state.realTime = state.realTime + (dtReal or 0)
  updateFx()
  local scale, running = adapter().simTime()
  local dtSim = running and (dtReal or 0) * scale or 0

  -- cars that did not answer in time: treat as a miss and fly on
  for _, b in pairs(state.pending) do
    local p = b.pending
    if p and state.realTime - p.sentAt > VEHICLE_REPLY_TIMEOUT then
      state.stats.timeouts = state.stats.timeouts + 1
      resume(b, B.add(p.entry, B.scale(p.dir, p.length)), p.dir, p.speed, p.vehId)
    end
  end

  if dtSim > 0 and #state.bullets > 0 then
    local cam = adapter().camera()
    state.camPos = cam and cam.pos
    local boxes = boxesThisFrame()
    local maxRange = cfg("weapons.maxRange")
    local i = 1
    while i <= #state.bullets do
      local b = state.bullets[i]
      local keep = true
      if not b.pending then
        keep = stepBullet(b, dtSim, boxes, maxRange)
      end
      if keep and state.bullets[i] == b then
        i = i + 1
      elseif not keep then
        removeBullet(b)
      end
    end
  end
  local ms = (os.clock() - t0) * 1000
  local s = state.stats
  s.stepMs = s.stepMs * 0.9 + ms * 0.1
  if ms > s.stepMaxMs then s.stepMaxMs = ms end
  stopStepTaskIfIdle()
end

-- Drawing --------------------------------------------------------------------------------------------

local HIT_COLOURS = {
  penetrate = { 0.2, 1, 0.3, 0.9 }, stop = { 1, 0.2, 0.2, 0.9 }, ricochet = { 0.3, 0.6, 1, 0.9 },
}

local function speedColour(s)
  local f = math.max(0, math.min(1, (s or 0) / 900))
  return { 1, 0.3 + 0.7 * (1 - f), 0.1, 0.9 }
end

local function drawHoles(camPos)
  local a, H = adapter(), holesMod()
  local maxD2 = cfg("weapons.holeDrawDistance") ^ 2
  local drawn = 0
  for _, h in ipairs(state.holes.world) do
    if not camPos or H.distance2(h.pos, camPos) < maxD2 then
      local tex, size = H.look(h.kind, h.diameter)
      local ok = a.drawDecal({ texture = tex, pos = h.pos, normal = h.normal, forward = H.forward(h.normal, h.roll),
        size = size, depth = WORLD_DECAL_DEPTH, rgba = { 1, 1, 1, 1 } })
      if ok then drawn = drawn + 1 else state.stats.decalFailures = state.stats.decalFailures + 1 end
    end
  end
  state.stats.holesDrawn = drawn
end

local function drawDebug()
  local a = adapter()
  for _, trail in ipairs(state.trails) do
    for i = 2, #trail do
      a.drawLine(trail[i - 1], trail[i], speedColour(trail[i].s))
      if trail[i].hit then
        a.drawSphere(trail[i], 0.05, HIT_COLOURS[trail[i].hit] or HIT_COLOURS.stop)
      end
    end
  end
  for i = 1, math.min(8, #state.hits) do
    local h = state.hits[i]
    if h.pos then
      local label
      if h.kind == "vehicle" then
        local c = h.crossings[1]
        label = string.format("%s %s %d>%d m/s x%d", h.weapon, c.kind, math.floor(c.speedIn or 0),
          math.floor(h.speedOut or 0), #h.crossings)
      else
        label = string.format("%s %s %s %d>%d m/s %d deg", h.weapon, h.material, h.result,
          math.floor(h.speedIn or 0), math.floor(h.speedOut or 0), math.floor(h.grazing or 0))
      end
      a.drawText({ x = h.pos.x, y = h.pos.y, z = h.pos.z + 0.25 }, label, { 1, 1, 1, 1 })
    end
  end
  for _, b in pairs(state.pending) do
    local box = b.pending and b.pending.box
    if box then a.drawSphere(box.center, 0.15, { 1, 0.8, 0.1, 0.8 }) end
  end
end

-- Tracer streaks (pog_lib/tracers): a camera-facing sliver per glowing round in the air, drawn from where the
-- round is (or, while a car traces it, where it entered that car) back by one frame of flight; afterglows of
-- rounds that just ended are drawn by begin().
-- One effect triangle within this frame's FX_TRI_BUDGET (counts what it had to leave out).
local function fxTri(p1, p2, p3, rgba)
  local f = state.frame
  if f.tris >= FX_TRI_BUDGET then
    state.stats.fxTrisSkipped = (state.stats.fxTrisSkipped or 0) + 1
    return false
  end
  f.tris = f.tris + 1
  return adapter().drawTriSolid(p1, p2, p3, rgba)
end

local function drawTracers(all, camPos)
  local tri = fxTri
  state.tracers:begin(state.ctx.scheduler.time(), camPos, tri)
  for _, b in ipairs(state.bullets) do
    if (all or b.tracer) and b.origin then
      local pos = b.pending and b.pending.entry or b.pos
      local speed = B.len(b.vel)
      local dir = B.norm(b.vel)
      if dir and speed > 0 then state.tracers:round(b.origin, pos, dir, speed, camPos, tri) end
    end
  end
end

local function drawSparks(camPos)
  local now = state.ctx.scheduler.time()
  for i = #state.sparks, 1, -1 do
    local burst = state.sparks[i]
    if now >= burst.untilT then
      table.remove(state.sparks, i)
    else
      local dt = math.max(0, now - (burst.drawnAt or burst.at))
      burst.drawnAt = now
      for _, sp in ipairs(burst.sparks) do
        local age = now - sp.born
        if age < sp.life then
          sp.vel = { x = sp.vel.x, y = sp.vel.y, z = sp.vel.z - SPARK_GRAVITY * dt }
          sp.pos = B.add(sp.pos, B.scale(sp.vel, dt))
          local tail = B.sub(sp.pos, B.scale(sp.vel, SPARK_TRAIL_S))
          local view = camPos and B.sub(camPos, sp.pos) or { x = 0, y = 0, z = 1 }
          local side = B.norm(B.cross(sp.vel, view))
          if side then
            local w = SPARK_WIDTH_M * (1 - 0.6 * age / sp.life)
            local l, r = B.add(sp.pos, B.scale(side, w)), B.sub(sp.pos, B.scale(side, w))
            local col = SPARK_COLOURS[math.min(3, 1 + math.floor(3 * age / sp.life))]
            fxTri(l, r, tail, col)
            fxTri(r, l, tail, col)
          end
        end
      end
    end
  end
end

-- Debris bits: moved by the time since they were last drawn, each triangle drawn from both sides.
local function drawDebris(camPos)
  local now = state.ctx.scheduler.time()
  local dt = math.max(0, now - (state.debrisAt or now))
  state.debrisAt = now
  state.debris:update(dt, camPos, function(p1, p2, p3, rgba)
    fxTri(p1, p2, p3, rgba)
    fxTri(p2, p1, p3, rgba)
  end)
end

local function guardDraw(what, fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok then
    local s = state.stats
    s.drawErrors = (s.drawErrors or 0) + 1
    if s.lastDrawError == nil then
      state.ctx.log.warn(OWNER, "draw %s failed: %s", what, tostring(err))
    end
    s.lastDrawError = what .. ": " .. tostring(err)
  end
end

-- Run one part of the drawing, isolated, and keep its time (ms, smoothed) in stats[key].
local function timedDraw(key, what, fn, ...)
  local t = os.clock()
  guardDraw(what, fn, ...)
  local ms = (os.clock() - t) * 1000
  local s = state.stats
  s[key] = (s[key] or 0) * 0.9 + ms * 0.1
  state.frame[what] = ms
end

function M.draw()
  if not state.ctx then return end
  local t0 = os.clock()
  local cam = adapter().camera()
  local camPos = cam and cam.pos
  -- each part is isolated: a failing debug label must not take the holes and tracers down with it
  -- (first in-game run: one bad colour argument stopped the whole draw task)
  local s = state.stats
  state.frame = { tris = 0 }
  if cfg("weapons.holes") then timedDraw("drawHolesMs", "holes", drawHoles, camPos) end
  if cfg("weapons.debug") then timedDraw("drawDebugMs", "debug", drawDebug) end
  timedDraw("drawTracersMs", "tracers", drawTracers, cfg("weapons.tracers"), camPos)
  if #state.sparks > 0 then timedDraw("drawSparksMs", "sparks", drawSparks, camPos) end
  if state.debris:count() > 0 then timedDraw("drawDebrisMs", "debris", drawDebris, camPos) end
  local ms = (os.clock() - t0) * 1000
  s.drawMs = s.drawMs * 0.9 + ms * 0.1
  if ms > s.drawMaxMs then s.drawMaxMs = ms end
  local now = state.ctx.scheduler.time()
  if ms >= SLOW_DRAW_MS and now - (state.slowDrawLoggedAt or -math.huge) >= SLOW_DRAW_LOG_GAP_S then
    state.slowDrawLoggedAt = now
    local f = state.frame
    state.ctx.log.warn(OWNER, string.format("slow draw %.1f ms: holes %.1f, debug %.1f, tracers %.1f, sparks %.1f, "
      .. "debris %.1f (%d bits, %d wall/road holes, %d rounds, %d effect triangles)", ms, f.holes or 0,
      f.debug or 0, f.tracers or 0, f.sparks or 0, f.debris or 0, state.debris:count(),
      state.holes:counts().worldHoles, #state.bullets, f.tris))
  end
  if state.holes:counts().worldHoles == 0 and not cfg("weapons.debug") and #state.bullets == 0
      and #state.sparks == 0 and state.debris:count() == 0 and state.tracers:count() == 0 then
    state.ctx.scheduler.cancel(state.drawTask)
    state.drawTask = nil
  end
end

ensureDrawTask = function()
  if state.ctx and not alive(state.drawTask) then
    state.drawTask = state.ctx.scheduler.every("weapons.draw", STEP_HZ, M.draw,
      { owner = OWNER, budgetMs = DRAW_BUDGET_MS })
  end
end

-- UI / commands --------------------------------------------------------------------------------------

function M.clearHoles()
  if state.holes then state.holes:clear() end
  state.trails = {}
end

function M.clearStats()
  state.stats = newStats()
  state.hits = {}
end

local function weaponList()
  local out = {}
  for _, id in ipairs(D.WEAPON_ORDER) do
    local w = D.weapon(id)
    out[#out + 1] = { id = id, label = w.label, round = w.roundLabel, speed = w.speed, mass = w.mass * 1000,
      energy = math.floor(B.energy(w.mass, w.speed)), rpm = w.rpm, auto = w.auto, pellets = w.pellets }
  end
  return out
end

local SETTING_KEYS = {}
for key in pairs(M.SETTINGS) do SETTING_KEYS[#SETTING_KEYS + 1] = key end
table.sort(SETTING_KEYS)

-- This module's settings and pog_weapons_audio's (loudness, ear ring, muzzle light: shown in the same app tab),
-- sorted by key: list of { key, spec }.
local function settingRows()
  local rows = {}
  for _, key in ipairs(SETTING_KEYS) do rows[#rows + 1] = { key = key, spec = M.SETTINGS[key] } end
  local au = rawget(_G, "pog_weapons_audio")
  if type(au) == "table" and type(au.SETTINGS) == "table" then
    for key, spec in pairs(au.SETTINGS) do
      if state.ctx.config.isDefined(key) then rows[#rows + 1] = { key = key, spec = spec } end
    end
    table.sort(rows, function(a, b) return a.key < b.key end)
  end
  return rows
end

function M.uiState()
  if not state.ctx then return { running = false } end
  local settings = {}
  for _, row in ipairs(settingRows()) do
    local spec = row.spec
    settings[#settings + 1] = { key = row.key, value = cfg(row.key), type = spec.type, min = spec.min,
      max = spec.max, values = spec.values, description = spec.description }
  end
  local hits = {}
  for i, h in ipairs(state.hits) do
    if i > 12 then break end
    local parts = {}
    for _, c in ipairs(h.crossings or {}) do
      parts[#parts + 1] = string.format("%s:%s %d>%d", c.kind, c.result, math.floor(c.speedIn or 0),
        math.floor(c.speedOut or 0))
    end
    local eff = {}
    for _, e in ipairs(h.effects or {}) do eff[#eff + 1] = e.type .. (e.group and ("(" .. e.group .. ")") or "") end
    hits[#hits + 1] = { kind = h.kind, weapon = h.weapon, vehId = h.vehId, material = h.material, result = h.result,
      detail = table.concat(parts, "  "), effects = table.concat(eff, ", "), ms = h.ms, age = state.realTime - h.t }
  end
  local cars = {}
  for id, info in pairs(state.carInfo) do cars[#cars + 1] = info; info.vehId = id end
  return {
    running = true, weapon = cfg("weapons.weapon"), weapons = weaponList(),
    -- the gun in the player's hand (pog_weapons_gun's setting; the app's "your gun" dropdown)
    gunWeapon = state.ctx.config.isDefined("gun.weapon") and cfg("gun.weapon") or nil, stats = state.stats,
    spreadDeg = state.lastSpreadDeg,
    inFlight = #state.bullets, pending = (function() local n = 0 for _ in pairs(state.pending) do n = n + 1 end
      return n end)(), holes = state.holes:counts(), settings = settings, hits = hits, cars = cars,
    fxDisabled = state.fxFailed, turrets = (function() local n = 0 for _ in pairs(state.turrets) do n = n + 1 end
      return n end)(), decalFailures = state.stats.decalFailures,
  }
end

M.REPORT_FILE = "settings/pog/weapons/report.json"
M.FX_TRI_BUDGET = FX_TRI_BUDGET

--- Write the counters, recent hits (full detail), car models and settings to a JSON file in the user folder,
-- so in-game test results can be read without screenshots. Console: pog_weapons_main.dumpReport()
-- Also written automatically when the level ends or the mod stops, if anything was fired.
-- Kept small (Greyson 2026-12-11): the newest REPORT_HITS hits, REPORT_CARS car models, and only the weapons
-- settings changed from their defaults; built directly, not through uiState (no app strings).
M.REPORT_HITS, M.REPORT_CARS = REPORT_HITS, REPORT_CARS
function M.dumpReport(path)
  if not state.ctx then return false, "weapons not running" end
  local t0 = os.clock()
  local hits = {}
  for i = 1, math.min(REPORT_HITS, #state.hits) do hits[i] = state.hits[i] end
  local cars = {}
  for id, info in pairs(state.carInfo) do
    info.vehId = id
    cars[#cars + 1] = info
  end
  table.sort(cars, function(a, b) return (tonumber(a.vehId) or 0) > (tonumber(b.vehId) or 0) end)
  for i = #cars, REPORT_CARS + 1, -1 do cars[i] = nil end
  local settings = {}
  for _, row in ipairs(settingRows()) do
    local value = cfg(row.key)
    if value ~= row.spec.default then settings[row.key] = value end
  end
  local report = { version = state.ctx.version, level = state.ctx.levelName, realTime = state.realTime,
    stats = state.stats, hits = hits, cars = cars, holes = state.holes:counts(), settings = settings,
    fxDisabled = state.fxFailed }
  local ok, err = adapter().writeJson(path or M.REPORT_FILE, report)
  if ok then
    state.reportDirty = false
    state.stats.reportsSaved = (state.stats.reportsSaved or 0) + 1
  end
  local ms = (os.clock() - t0) * 1000
  state.stats.reportMs = ms
  state.stats.reportMaxMs = math.max(state.stats.reportMaxMs or 0, ms)
  if ms >= REPORT_SLOW_MS and state.realTime - (state.reportSlowAt or -math.huge) >= REPORT_SLOW_LOG_S then
    state.reportSlowAt = state.realTime
    state.ctx.log.info(OWNER, "slow report write: %.1f ms (%d hits, %d cars, %d reports so far)", ms, #hits,
      #cars, state.stats.reportsSaved or 0)
  end
  return ok, err
end

function M.pushUi()
  adapter().uiTrigger(M.UI_EVENT, M.uiState())
end

--- Actions from the PogWeapons app (bridge.api.engineLua). Returns true when handled.
function M.uiAction(action, arg)
  if not state.ctx then return false end
  local a = adapter()
  -- (The camera / mouse test-fire buttons and the "shoot nearest car" turrets were removed 2026-12-11 with
  -- Greyson's OK: the player's gun, the police volley and the firing squad cover them. fireFromCamera,
  -- fireAtMouse and startTurret stay for the console and the specs.)
  if action == "policeTest" then
    if not M.policeTest({ rounds = arg }) then return false end
  elseif action == "firingSquad" then
    if not M.firingSquad() then return false end
  elseif action == "stopSquad" then M.stopSquad()
  elseif action == "stopTurrets" then
    for key in pairs(state.turrets) do M.stopTurret(tonumber(key) or key) end
  elseif action == "clearHoles" then M.clearHoles()
  elseif action == "clearStats" then M.clearStats()
  elseif action == "saveReport" then M.dumpReport()
  elseif action == "describe" then M.describeVehicle(arg)
  elseif action == "set" and type(arg) == "table" then
    local ok, err = state.ctx.config.set(arg.key, arg.value)
    if not ok and err then state.ctx.log.warn("weapons", "setting %s: %s", tostring(arg.key), tostring(err)) end
  elseif action == "cycleWeapon" then
    local cur = cfg("weapons.weapon")
    for i, id in ipairs(D.WEAPON_ORDER) do
      if id == cur then
        state.ctx.config.set("weapons.weapon", D.WEAPON_ORDER[i % #D.WEAPON_ORDER + 1])
        break
      end
    end
    a.uiMessage("Weapon: " .. D.weapon(cfg("weapons.weapon")).label, 2, "pogWeapons")
  elseif action == "toggleDebug" then
    state.ctx.config.set("weapons.debug", not cfg("weapons.debug"))
  else
    return false
  end
  M.pushUi()
  return true
end

local function onConfigChanged(change)
  if change.key == "weapons.maxWorldHoles" then
    state.holes:setLimits(cfg("weapons.maxWorldHoles"))
  elseif change.key == "weapons.debug" or change.key == "weapons.tracers" then
    if change.value then ensureDrawTask() end
    if change.key == "weapons.debug" and not change.value then state.trails = {} end
  end
end

-- Subsystem contract ---------------------------------------------------------------------------------

function M.pogStart(ctx)
  state.ctx = ctx
  state.bullets, state.pending, state.trails, state.hits, state.carInfo, state.fx = {}, {}, {}, {}, {}, {}
  state.sparks = {}
  state.debris = FX.newStore(DEBRIS.max)
  state.tracers = Tracers.new()
  state.fxPool, state.fxAll, state.fxCount, state.bloom = {}, {}, {}, {}
  state.lastShotAt = {}
  state.hitLineAt = {}
  state.turrets, state.fxFailed, state.realTime = {}, false, 0
  state.stats = newStats()
  state.seedBase = (ctx.seed or 1) % 100000
  state.holes = holesMod().new({ maxWorld = cfg("weapons.maxWorldHoles") })
  ctx.events.on("config.changed", onConfigChanged, OWNER)
  state.vehicleTask = ctx.scheduler.every("weapons.vehicles", VEHICLE_LIST_HZ, refreshVehicles, { owner = OWNER })
  state.uiTask = ctx.scheduler.every("weapons.ui", UI_HZ, M.pushUi, { owner = OWNER })
  -- run 2 ended without a report (it was only written at level end): save it while testing
  state.reportTask = ctx.scheduler.every("weapons.report", 1 / REPORT_AUTOSAVE_S, function()
    if state.reportDirty then M.dumpReport() end
  end, { owner = OWNER })
  refreshVehicles()
  if cfg("weapons.debug") then ensureDrawTask() end
end

function M.pogLevelReady()
  if not state.ctx then return end
  refreshVehicles()
  prewarmFx()
end

function M.pogLevelEnd()
  if not state.ctx then return end
  if state.stats.shots > 0 then M.dumpReport() end
  state.bullets, state.pending = {}, {}
  M.triggerUp()
  for key in pairs(state.turrets) do M.stopTurret(tonumber(key) or key) end
  for _, h in ipairs(state.fxAll) do adapter().deleteEmitter(h) end
  state.fx, state.fxPool, state.fxAll, state.fxCount = {}, {}, {}, {}
  M.clearHoles()
  state.debris:clear()
  state.tracers:clear()
  state.vehicles = {}
end

function M.pogStop(ctx)
  if not state.ctx then return end
  M.pogLevelEnd()
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  ctx.events.offOwner(OWNER)
  state.stepTask, state.drawTask, state.uiTask, state.vehicleTask, state.triggerTask = nil, nil, nil, nil, nil
  state.reportTask = nil
  state.ctx = nil
end

function M.pogStatus()
  if not state.ctx then return { running = false } end
  local pending = 0
  for _ in pairs(state.pending) do pending = pending + 1 end
  return { running = true, inFlight = #state.bullets, pending = pending, holes = state.holes:counts(),
    stats = state.stats, fxDisabled = state.fxFailed, vehicles = #state.vehicles,
    debris = state.debris:count() }
end

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then
    config.defineAll(M.SETTINGS)
  end
end

return M
