-- pog_police_pool: hidden, pre-spawned police cars that appear without a frame freeze.
--
-- Why: spawning a car blocks the game for 400-880 ms (M0). Activating, unhiding and
-- teleporting an existing car each cost under 2 ms. So on level load the pool spawns
-- `pool.size` police cars (one per frame, behind the loading moment; Greyson accepted
-- ~3-5 s extra load time), parks them hidden and deactivated, and later "materializes"
-- one wherever a unit is needed.
--
-- Materialize sequence (one call, finished over the next frames):
--   frame 0  checks: ground under the spot, no vehicle overlapping it
--            setActive(true) while still hidden, then teleport
--            (M0: a teleport made while inactive does not stick, 58-126 m off)
--   frame 1  verify the car is where we put it (within PLACE_TOLERANCE_M); retry the
--            teleport up to PLACE_RETRIES times, else park it again and report failure
--            unhide, set velocity along the heading, emit "pool.materialized"
-- Dematerialize: stop, hide, teleport to the parking spot (while active), tell the car to switch its
-- light bar off, deactivate a few frames later (a deactivated car runs no Lua).
--
-- Placement errors are recorded so the M1 run sheet can confirm the fix in game.

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_adapter", "pog_police_configs" }

M.SETTINGS = {
  ["pool.size"] = { type = "integer", default = 9, min = 0, max = 12,
    description = "Police cars pre-spawned at level load, all tiers together (at most 6 chase at once)." },
  ["pool.fastCars"] = { type = "integer", default = 3, min = 0, max = 11,
    description = "Of those, 3-star cars (police Bastion Sport GT)." },
  ["pool.pursuitCars"] = { type = "integer", default = 3, min = 0, max = 11,
    description = "Of those, 4-5 star cars (police Bastion Battlehawk, police ETK KC8x). The rest are patrol cars." },
  ["pool.fleet"] = { type = "string", default = "",
    description = "Optional fleet override: \"model/config, model/config\" (one tier). Empty = cars by wanted level." },
  ["pool.fleetMode"] = { type = "enum", values = { "tiered", "all" }, default = "tiered",
    description = "tiered: police cars by wanted level (patrol, 3-star, 4-5 star); all: any stock police config." },
  ["pool.maxModels"] = { type = "integer", default = 3, min = 1, max = 6,
    description = "Most distinct vehicle models in mode all (each one adds load time and memory)." },
}

local QUIET_FRAMES = 3            -- frames a parked car stays active so its queued "lights off" runs
local PARK_SPACING_M = 8          -- distance between parked cars
local PARK_MIN_DISTANCE_M = 300   -- parking node at least this far from the player when possible
local SPAWN_LIFT_M = 0.3          -- teleport height above the ground hit
local GROUND_PROBE_ABOVE_M = 5    -- ray starts this far above the requested point
local GROUND_PROBE_DEPTH_M = 30   -- and searches this far down
local GROUND_MAX_STEP_M = 3       -- the ground may differ from the requested z by at most this
local CLEARANCE_MARGIN_M = 1.0    -- extra space required around the car
local PLACE_TOLERANCE_M = 1.5     -- horizontal error accepted after the teleport
local PLACE_RETRIES = 2
local ERROR_HISTORY = 20          -- placement errors kept for status
local GRAPH_POLL_HZ = 2           -- how often level ready re-checks for the road graph
local GRAPH_WAIT_S = 20           -- build anyway (parking near the player) after this long
local DEFAULT_DIMS = { length = 5.0, width = 2.0, height = 1.5, front = 2.5, rear = 2.5 }

local state = {
  ctx = nil,
  slots = {},        -- array of slot records
  byVeh = {},        -- vehId -> slot record
  building = false,
  wanted = 0,
  failedSpawns = 0,
  park = nil,        -- { pos, dir } of the parking spot
  placementErrors = {},
  orphans = {},      -- vehicle ids left by a previous Lua session (onDeserialized)
}

local function adapter() return rawget(_G, "pog_adapter") end
local function log() return rawget(_G, "pog_core_log") end
local function events() return rawget(_G, "pog_core_events") end
local function configs() return rawget(_G, "pog_police_configs") end

local function dist2d(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

local function parkPosition(index)
  local p, d = state.park.pos, state.park.dir
  return { x = p.x + d.x * PARK_SPACING_M * (index - 1), y = p.y + d.y * PARK_SPACING_M * (index - 1), z = p.z }
end

-- Pick a parking spot: the road node farthest from the player (at least PARK_MIN_DISTANCE_M if any).
local function chooseParking()
  local graph = adapter().roadGraph()
  local playerId = adapter().playerVehicleId()
  local from = (playerId and adapter().position(playerId)) or { x = 0, y = 0, z = 0 }
  local best, bestD
  if graph and type(graph.nodes) == "table" then
    for _, node in pairs(graph.nodes) do
      local pos = type(node) == "table" and adapter().xyz(node.pos)
      if pos then
        local d = dist2d(pos, from)
        if not bestD or d > bestD then
          best, bestD = pos, d
        end
      end
    end
  end
  if not best then
    log().warn("pool", "no road graph; parking pool cars next to the player position")
    best = { x = from.x + 50, y = from.y, z = from.z }
  elseif bestD < PARK_MIN_DISTANCE_M then
    log().warn("pool", "farthest road node is only %.0f m from the player", bestD)
  end
  return { pos = best, dir = { x = 1, y = 0, z = 0 } }
end

-- Hide a car at its parking spot. It is deactivated only QUIET_FRAMES later: a deactivated car runs no Lua,
-- so a siren left on would sound again for a moment the next time the car is taken out (Greyson heard it
-- on silent approaches, 2026-12-10). While still awake it is told to go dark; the drivers' release, sent
-- on "pool.dematerialized", gets the same frames.
local function park(slot)
  local a = adapter()
  a.setVelocity(slot.vehId, 0, 0, 0)
  a.setHidden(slot.vehId, true)
  a.teleport(slot.vehId, slot.parkPos, state.park.dir) -- while still active, so it sticks
  a.lightbarOff(slot.vehId)
  slot.state = "parked"
  slot.pos = nil
  slot.parkSeq = (slot.parkSeq or 0) + 1
  local seq, left = slot.parkSeq, QUIET_FRAMES
  local sched = state.ctx and state.ctx.scheduler
  local function sleep()
    if slot.state ~= "parked" or slot.parkSeq ~= seq or not adapter().exists(slot.vehId) then
      return -- taken out again, or gone
    end
    left = left - 1
    if left > 0 then
      sched.nextFrame(sleep, { owner = "pool", name = "pool.sleep" })
      return
    end
    adapter().setActive(slot.vehId, false)
  end
  if sched then
    sched.nextFrame(sleep, { owner = "pool", name = "pool.sleep" })
  else
    a.setActive(slot.vehId, false)
  end
end

local function spawnNext()
  local index = #state.slots + 1
  if index > state.wanted then
    state.building = false
    local built = 0
    for _, s in ipairs(state.slots) do
      if s.vehId then built = built + 1 end
    end
    log().info("pool", "pool ready: %d of %d cars (%d failed)", built, state.wanted, state.failedSpawns)
    events().emit("pool.ready", { size = state.wanted, built = built, failed = state.failedSpawns })
    return false
  end
  local car = state.fleet[index]
  local slot = { slot = index, model = car.model, config = car.config, source = car.source, tier = car.tier,
    parkPos = parkPosition(index), state = "spawning" }
  state.slots[index] = slot
  local a = adapter()
  local t0 = a.clock()
  local id, err = a.spawnVehicle(car.model, car.config, slot.parkPos, state.park.dir)
  slot.spawnMs = (a.clock() - t0) * 1000
  if not id then
    state.failedSpawns = state.failedSpawns + 1
    slot.state, slot.error = "failed", tostring(err)
    log().error("pool", "spawn %d (%s/%s) failed: %s", index, car.model, tostring(car.config), tostring(err))
    return true
  end
  slot.vehId = id
  state.byVeh[id] = slot
  a.markIgnoredByTraffic(id)
  local dims, dimErr = a.dimensions(id)
  if not dims then
    log().warn("pool", "car %d: size unreadable (%s); assuming 5.0 x 2.0 m", id, tostring(dimErr))
  end
  slot.dims = dims or DEFAULT_DIMS
  park(slot)
  return true
end

local function deleteAll()
  for _, slot in ipairs(state.slots) do
    if slot.vehId then
      adapter().deleteVehicle(slot.vehId)
    end
  end
  state.slots, state.byVeh, state.building = {}, {}, false
end

local function deleteOrphans()
  for _, id in ipairs(state.orphans) do
    if adapter().exists(id) then
      adapter().deleteVehicle(id)
      log().info("pool", "deleted pool car %s left by a previous Lua session", tostring(id))
    end
  end
  state.orphans = {}
end

-- Build the pool for the current level (called on level ready; safe to call again).
function M.build()
  deleteAll()
  local ctx = state.ctx
  state.wanted = ctx.config.get("pool.size")
  state.failedSpawns = 0
  if state.wanted == 0 then
    events().emit("pool.ready", { size = 0, built = 0, failed = 0 })
    return
  end
  state.fleet = nil
  local all = configs().normalizeConfigList(adapter().configList())
  local override = ctx.config.get("pool.fleet")
  if ctx.config.get("pool.fleetMode") == "tiered" and override == "" then
    state.fleet = configs().chooseTieredFleet(all, configs().tierCounts(state.wanted,
      ctx.config.get("pool.fastCars"), ctx.config.get("pool.pursuitCars")))
  end
  if not state.fleet or #state.fleet == 0 then
    state.fleet = configs().chooseFleet(configs().findPoliceConfigs(all), state.wanted, override,
      ctx.config.get("pool.maxModels"))
  end
  state.park = chooseParking()
  state.building = true
  log().info("pool", "building pool of %d cars (%s) at %.0f, %.0f", state.wanted, state.fleet[1].source,
    state.park.pos.x, state.park.pos.y)
  -- One spawn per frame: each blocks, so spreading them keeps every frame bounded to one spawn.
  ctx.scheduler.every("pool.build", 1000, function()
    if not spawnNext() then
      ctx.scheduler.cancelOwner("pool.build")
    end
  end, { owner = "pool.build", immediate = true })
end

-- Why a spot is unusable, or nil if it is fine. Returns the corrected position too.
function M.checkPlacement(pos, dims, ignoreId)
  local a = adapter()
  local ground = a.groundZ(pos, GROUND_PROBE_ABOVE_M, GROUND_PROBE_DEPTH_M)
  if not ground then
    return "no ground under the spot"
  end
  if math.abs(ground - pos.z) > GROUND_MAX_STEP_M then
    return string.format("ground is %.1f m from the requested height", ground - pos.z)
  end
  local radius = dims.length / 2 + CLEARANCE_MARGIN_M
  for _, id in ipairs(a.vehicleIds()) do
    local slot = state.byVeh[id]
    local parked = slot and slot.state == "parked"
    if id ~= ignoreId and not parked then
      local p = a.position(id)
      if p and dist2d(p, pos) < radius + DEFAULT_DIMS.length / 2 then
        return string.format("vehicle %s is in the way", tostring(id))
      end
    end
  end
  return nil, { x = pos.x, y = pos.y, z = ground + SPAWN_LIFT_M }
end

local function recordError(err)
  table.insert(state.placementErrors, err)
  if #state.placementErrors > ERROR_HISTORY then
    table.remove(state.placementErrors, 1)
  end
end

-- Bring a parked car to `pos` facing `dir`, moving at `speed` m/s along it.
-- Returns the slot number (the car appears on the next frame, then "pool.materialized"
-- is emitted), or nil and a reason ("no parked car", "no ground under the spot", ...).
-- `tiers` (optional): tier names in order of preference (pog_police_configs.tiersFor), or "model/config" for
-- one car (test); only a parked car of one of them is used. Cars of an untiered fleet (override, mode all)
-- count as every tier. Nil = any car.
function M.materialize(pos, dir, speed, tiers)
  local slot
  if type(tiers) == "table" then
    for _, want in ipairs(tiers) do
      local oneCar = want:find("/", 1, true) ~= nil
      for _, s in ipairs(state.slots) do
        local fits
        if oneCar then fits = (s.model or "") .. "/" .. (s.config or "") == want
        else fits = s.tier == nil or s.tier == want end
        if s.state == "parked" and fits then
          slot = s
          break
        end
      end
      if slot then break end
    end
  else
    for _, s in ipairs(state.slots) do
      if s.state == "parked" then slot = s break end
    end
  end
  if not slot then
    return nil, type(tiers) == "table" and ("no parked " .. table.concat(tiers, "/") .. " car") or "no parked car"
  end
  local reason, placed = M.checkPlacement(pos, slot.dims, slot.vehId)
  if reason then
    return nil, reason
  end
  local a = adapter()
  slot.state = "materializing"
  a.setActive(slot.vehId, true)
  a.lightbarOff(slot.vehId, "pog_police_pool.onWokeLit") -- dark and quiet before it is shown
  local method, err = a.teleport(slot.vehId, placed, dir)
  if not method then
    park(slot)
    return nil, "teleport failed: " .. tostring(err)
  end
  local tries = 0
  local function verify()
    local now = a.position(slot.vehId)
    local errM = now and dist2d(now, placed) or math.huge
    if errM > PLACE_TOLERANCE_M and tries < PLACE_RETRIES then
      tries = tries + 1
      a.teleport(slot.vehId, placed, dir)
      state.ctx.scheduler.nextFrame(verify, { owner = "pool", name = "pool.verify" })
      return
    end
    recordError(errM)
    if errM > PLACE_TOLERANCE_M then
      log().warn("pool", "car %d landed %.1f m off after %d retries; parking it", slot.vehId, errM, tries)
      park(slot)
      return
    end
    a.setHidden(slot.vehId, false)
    speed = speed or 0
    if speed > 0 then
      a.setVelocity(slot.vehId, dir.x * speed, dir.y * speed, 0)
    end
    slot.state, slot.pos = "active", placed
    events().emit("pool.materialized", { slot = slot.slot, vehId = slot.vehId, pos = placed, dir = dir, speed = speed })
  end
  state.ctx.scheduler.nextFrame(verify, { owner = "pool", name = "pool.verify" })
  return slot.slot
end

-- Return an active car to the pool. Accepts a slot number or a vehicle id.
function M.dematerialize(slotOrVeh)
  local slot = state.byVeh[slotOrVeh] or state.slots[slotOrVeh]
  if not slot or slot.state ~= "active" then
    return false, "not an active pool car"
  end
  park(slot)
  events().emit("pool.dematerialized", { slot = slot.slot, vehId = slot.vehId })
  return true
end

--- A car's reply to the wake-up check in materialize: its light bar was still at `level` (1 lights,
-- 2 siren) when it came out of the pool. It was switched off before the car was shown.
function M.onWokeLit(id, level)
  state.wokeLit = (state.wokeLit or 0) + 1
  log().warn("pool", "car %s came out of the pool with its light bar still at %s; switched off before it showed",
    tostring(id), tostring(level))
end

--- Size of a pool car, measured right after it spawned: { length, width, height, front, rear }
-- (front/rear: m from the vehicle position to each bumper), or nil for other cars.
function M.dimsOf(id)
  local slot = state.byVeh[id]
  return slot and slot.dims or nil
end

function M.isPoolVehicle(id)
  return state.byVeh[id] ~= nil
end

--- A pool car's { slot, model, config, tier, source }, or nil for other cars.
function M.slotOf(id)
  local s = state.byVeh[id]
  return s and { slot = s.slot, model = s.model, config = s.config, tier = s.tier, source = s.source } or nil
end

--- Tier of a pool car ("patrol" | "fast" | "pursuit"), or nil for other cars and untiered fleets.
function M.tierOf(id)
  local slot = state.byVeh[id]
  return slot and slot.tier or nil
end

-- Counts by state, for callers deciding whether a unit can materialize.
function M.counts()
  local c = { parked = 0, active = 0, materializing = 0, failed = 0, spawning = 0 }
  for _, s in ipairs(state.slots) do
    c[s.state] = (c[s.state] or 0) + 1
  end
  return c
end

-- Subsystem ------------------------------------------------------------------------------------

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then
    config.defineAll(M.SETTINGS)
  end
end

function M.pogStart(ctx)
  state.ctx = ctx
  if not ctx.config.isDefined("pool.size") then
    ctx.config.defineAll(M.SETTINGS)
  end
  deleteOrphans()
end

local function hasRoadGraph()
  local graph = adapter().roadGraph()
  return type(graph) == "table" and type(graph.nodes) == "table" and next(graph.nodes) ~= nil
end

-- In game the road graph is not loaded yet when the level reports ready (seen in the first
-- M1 run: the pool parked next to the player). Wait for it, up to GRAPH_WAIT_S, then build.
function M.pogLevelReady(ctx)
  state.ctx = ctx
  deleteOrphans()
  if hasRoadGraph() then
    return M.build()
  end
  local polls = 0
  log().info("pool", "road graph not loaded yet; waiting up to %d s before building the pool", GRAPH_WAIT_S)
  ctx.scheduler.every("pool.waitGraph", GRAPH_POLL_HZ, function()
    polls = polls + 1
    if hasRoadGraph() or polls >= GRAPH_WAIT_S * GRAPH_POLL_HZ then
      ctx.scheduler.cancelOwner("pool.waitGraph")
      M.build()
    end
  end, { owner = "pool.waitGraph" })
end

function M.pogLevelEnd(ctx)
  ctx.scheduler.cancelOwner("pool.waitGraph")
  ctx.scheduler.cancelOwner("pool.build")
  ctx.scheduler.cancelOwner("pool")
  for _, slot in ipairs(state.slots) do
    if slot.state == "active" then
      events().emit("pool.dematerialized", { slot = slot.slot, vehId = slot.vehId })
    end
  end
  deleteAll()
end

function M.pogStop(ctx)
  M.pogLevelEnd(ctx)
  state.ctx = nil
end

function M.pogStatus()
  local slots = {}
  for i, s in ipairs(state.slots) do
    slots[i] = { slot = s.slot, vehId = s.vehId, state = s.state, model = s.model, config = s.config,
      tier = s.tier, source = s.source, pos = s.pos, spawnMs = s.spawnMs, error = s.error }
  end
  local worst = 0
  for _, e in ipairs(state.placementErrors) do
    worst = math.max(worst, e)
  end
  return { wanted = state.wanted, building = state.building, failedSpawns = state.failedSpawns,
    counts = M.counts(), slots = slots, wokeLit = state.wokeLit or 0,
    placementErrors = state.placementErrors, worstPlacementErrorM = worst,
    park = state.park and state.park.pos or nil }
end

-- Lua reload (Ctrl+L): our state is lost but the cars stay. Hand their ids to the next session.
function M.onSerialize()
  local ids = {}
  for _, s in ipairs(state.slots) do
    if s.vehId then ids[#ids + 1] = s.vehId end
  end
  return { ids = ids }
end

function M.onDeserialized(data)
  if type(data) == "table" and type(data.ids) == "table" then
    state.orphans = data.ids
  end
end

-- Test hook.
function M._state() return state end

return M
