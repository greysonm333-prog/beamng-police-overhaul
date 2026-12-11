-- pog_chase_fleet: police cars in and out of the chase (glue). Brings parked pool cars onto the road out of the
-- player's view (the unit, backups ahead of the suspect, the POG Cops "behind me" tests), counts them in when the
-- pool reports them, sends them back (released backups, shot-up wrecks, stragglers) and keeps one unit on the map.
-- State: pog_chase_ctx.state (pog_chase_main's). Split out of pog_chase_main 2026-12-11, behaviour unchanged.

local M = {}

local SPAWN_RETRY_S = 2.0
local PENDING_TIMEOUT_S = 3.0      -- s for a materialize to report back
local RESPAWN_MIN_M, RESPAWN_MAX_M = 120, 250 -- m from the last known position after a stuck unit
local RESPAWN_FALLBACK_FAILS = 4   -- failed respawns near the last known position before trying near the player
local SPAWN_RING_GROWTH = 0.5      -- each failed try widens the ring by this fraction ...
local SPAWN_RING_GROWTH_STEPS = 4  -- ... up to this many times (3x)
local SPAWN_FAIL_LOG_EVERY = 5
-- One-on-one test car: right behind the player, in line with the player's car (same road, same heading).
-- Steps are reference point to reference point along the player's heading: 8 m leaves about a 3 m bumper gap
-- between two ~5 m cars; the later steps are tried when a car or wall is in the way. Last resort: any road
-- spot within FALLBACK_M of the player (in view is fine; it is a test button).
local SOLO = { STEPS_M = { 8, 10, 13, 17, 22 }, LIFT_M = 1.0, FALLBACK_MIN_M = 6, FALLBACK_M = 40,
  STOPPED_SPEED = 3,  -- m/s: a player slower than this may get the fallback car beside or ahead of him
  ROAD_SLACK_M = 0.5 } -- m outside the road edge an in-line spot may be
local BACKUP_AHEAD_M = 300         -- m along the predicted road where backup is placed (ahead of the suspect)
local BACKUP_MIN_M, BACKUP_MAX_M = 40, 180    -- m around that point
local BACKUP_FALLBACK_MIN_M, BACKUP_FALLBACK_MAX_M = 200, 350 -- m from the suspect when no prediction fits
local WRECK_HIDE_M = 80            -- m: a shot-up unit this far away and out of view goes back to the pool ...
local WRECK_MAX_S = 180            -- s: ... or after this long anyway (a pool car is too precious to keep)

local SWAP_TRIES = 10             -- spots tried (one view ray each) per fresh car placed ahead
local SWAP_HORIZON_S = 16         -- s of the suspect's driving predicted for the spots

local Spots = require("pog_lib/swap_spots")

local function g(name) return rawget(_G, name) end
local function C() return g("pog_chase_ctx") end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function K() return g("pog_chase_knowledge") end
local function H() return g("pog_chase_heat") end
local function P() return g("pog_chase_perception") end
local function R() return g("pog_chase_radio") end
local function Roads() return g("pog_chase_roads") end
local function Pred() return g("pog_chase_predict") end
local function T() return g("pog_chase_tactics") end
local function G() return g("pog_chase_gunfire") end
local function Gf() return g("pog_chase_gunfight") end
local function pool() return g("pog_police_pool") end
local function drivers() return g("pog_police_drivers") end

local function cfg(key) return C().cfg(key) end
local function now() return C().now() end
local function dist2d(...) return C().dist2d(...) end
local function ray(...) return C().ray(...) end
local function newCallsign(...) return C().newCallsign(...) end
local function say(...) return C().say(...) end
local function hiddenFromPlayer(...) return C().hiddenFromPlayer(...) end

-- Pool tiers a new unit may come from now (pog_police_configs.tiersFor the heat level), best first; the
-- one-on-one test always gets a patrol car. Nil without the configs extension (any parked car).
function M.tierPrefs()
  local state = C().state
  local c = rawget(_G, "pog_police_configs")
  if not c or not c.tiersFor then return nil end
  if state.solo then return { "patrol" } end
  return c.tiersFor(state.heat and H().level(state.heat) or 0)
end

-- Bring a parked pool car onto a road near `center`. Returns true if a car is on its way.
-- `tiers`: pool tiers in order of preference (default tierPrefs()).
function M.spawnNear(center, minR, maxR, purpose, tiers)
  local state = C().state
  local p = pool()
  if not p then
    state.lastSpawnError = "no pool"
    return false
  end
  if (p.counts().parked or 0) == 0 then
    state.lastSpawnError = "no parked pool car"
    return false
  end
  local why
  local spot = Roads().sampleSpawn(state.index, center, minR, maxR, state.ctx.rng, function(s)
    if not hiddenFromPlayer(s.pos) then
      why = "in view"
      return false
    end
    local slot, err = p.materialize(s.pos, s.dir, 0, tiers or M.tierPrefs())
    if not slot then
      why = err
      return false
    end
    state.pending = { slot = slot, t = now(), purpose = purpose, spot = s }
    return true
  end)
  if not spot then
    state.lastSpawnError = why or "no road in range"
    return false
  end
  state.lastSpawnError = nil
  log().info("chase", "%s: unit placed %.0f m from %s (%s)", purpose, dist2d(spot.pos, center),
    purpose == "respawn" and "the last known position" or "the player", spot.node)
  return true
end

-- Back to the pool; a car our rounds hit is reset first so it comes back undamaged.
-- [unverified in game: reset right before parking, the same order as the self-test]
function M.returnToPool(vehId)
  local state = C().state
  if state.gunfire and state.gunfire.damage[vehId] then
    adapter().resetVehicle(vehId)
  end
  if state.gunfight then Gf().release(state.gunfight, vehId) end -- the officers leave the seats
  if state.straggle then g("pog_chase_straggler").forget(state.straggle, vehId) end
  if pool() then pool().dematerialize(vehId) end
end

function M.releaseUnit()
  local state = C().state
  local u = state.unit
  state.unit, state.lastLights = nil, nil
  state.lastHeadlights = nil
  if u then
    M.returnToPool(u.vehId)
  end
end

-- Each car's crew (pog_chase_gunfight): a driver with a duty pistol, in some cars a partner and a patrol
-- rifle; always both in backup sent once guns are out. The one-on-one test cop always has a partner.
function M.crewUp(vehId, partner)
  local state = C().state
  if not state.gunfight then return end
  local rng = state.ctx.rng
  Gf().crew(state.gunfight, vehId, { rand = function() return rng:next() end,
    figures = cfg("chase.officerFigures") == true, partner = partner })
end

function M.poolMaterialized(p)
  local state = C().state
  local pend = state.pending
  if not pend or p.slot ~= pend.slot then
    return
  end
  state.pending = nil
  if state.straggle then g("pog_chase_straggler").forget(state.straggle, p.vehId) end -- a fresh start
  log().info("chase", "%s: %s car on its way (slot %d)", pend.purpose,
    tostring(pool() and pool().tierOf(p.vehId) or "untiered"), p.slot)
  -- Placed ahead of him on his road: it leads (drives on ahead) until he catches it (pog_chase_drive.leadDrive).
  local lead = pend.spot and pend.spot.kind == "ahead" and { since = now() } or nil
  if pend.purpose == "backup" then
    local n = #state.backups + 1
    local b = { vehId = p.vehId, slot = p.slot, eye = P().newEye(), applied = {}, spawnedAt = now(), slowFor = 0,
      tactics = T().new(), callsign = newCallsign(), leaving = false, pinned = pend.pinned == true, lead = lead }
    M.crewUp(p.vehId)
    state.backups[n] = b
    state.spawns = state.spawns + 1
    say(b.callsign, "backupResponding", { unit = b.callsign }, 2)
    return
  end
  state.unit = { vehId = p.vehId, slot = p.slot, eye = P().newEye(), applied = {}, spawnedAt = now(),
    slowFor = 0, farFor = 0, lead = lead }
  M.crewUp(p.vehId, state.solo and true or nil)
  state.lastLights, state.searchWp, state.pendingAbort = nil, nil, nil
  state.lastHeadlights = nil
  if pend.purpose == "respawn" then
    state.respawns = state.respawns + 1
  elseif pend.purpose == "relocate" then
    state.relocations = state.relocations + 1
  else
    state.spawns = state.spawns + 1
  end
end

function M.poolDematerialized(p)
  local state = C().state
  for i = #state.backups, 1, -1 do
    if state.backups[i].vehId == p.vehId then table.remove(state.backups, i) end
  end
  for i = #state.wrecks, 1, -1 do
    if state.wrecks[i].vehId == p.vehId then table.remove(state.wrecks, i) end
  end
  if state.gunfire then G().forgetUnit(state.gunfire, p.vehId) end
  if state.gunfight then Gf().release(state.gunfight, p.vehId) end
  if state.unit and p.vehId == state.unit.vehId then
    state.unit, state.lastLights = nil, nil
    state.lastHeadlights = nil
  end
end

function M.canSpawn()
  local state = C().state
  local p = pool()
  return state.index and state.index.done and p and not state.pending
end

function M.releaseBackup(i)
  local state = C().state
  local b = table.remove(state.backups, i)
  if b then M.returnToPool(b.vehId) end
end

function M.releaseAllBackups()
  local state = C().state
  for i = #state.backups, 1, -1 do M.releaseBackup(i) end
end

-- Ask the pool for one more backup car: ahead of the suspect on its predicted road if possible.
--- Is `pos` on a road (within SOLO.ROAD_SLACK_M of its edge)? Unknown (no road index) counts as yes.
function M.onRoad(pos)
  local state = C().state
  if not (state.index and state.index.done) then return true end
  local n1, n2 = adapter().closestRoad(pos)
  if not n1 then return false end
  local off = Roads().offRoadDistance(state.index, n1, n2, pos)
  return off == nil or off <= SOLO.ROAD_SLACK_M
end

-- One-on-one test (POG Cops "1 cop behind me"): a fast sedan right behind the player's car, facing the same
-- way at the player's speed. Tries the SOLO steps straight back (no wall between), then any nearby road spot.
-- (The squad test places its backups the same way, further back: steps, tiers and purpose.) `tiers`: pool tiers or
-- "model/config" to take the car from (default a patrol car); `pinned`: the car joins as a backup the backup count
-- does not send home (test: POG Cops "behind me" buttons).
function M.placeSolo(pp, steps, tiers, purpose, pinned)
  local state = C().state
  purpose = purpose or (pinned and "backup") or "solo"
  local p = pool()
  if not p or (p.counts().parked or 0) == 0 then
    state.lastSpawnError = p and "no parked pool car" or "no pool"
    return false
  end
  local fl = math.sqrt(pp.dir.x * pp.dir.x + pp.dir.y * pp.dir.y)
  if fl < 1e-6 then
    state.lastSpawnError = "player heading is vertical"
    return false
  end
  local f = { x = pp.dir.x / fl, y = pp.dir.y / fl, z = 0 }
  local fwdSpeed = math.max(0, (pp.vel.x or 0) * f.x + (pp.vel.y or 0) * f.y)
  local eye = { x = pp.pos.x, y = pp.pos.y, z = pp.pos.z + SOLO.LIFT_M }
  local function place(pos, dir, speed, how)
    local slot, err = p.materialize(pos, dir, speed, tiers or { "patrol" })
    if not slot then return false, err end
    state.pending = { slot = slot, t = now(), purpose = purpose, pinned = pinned,
      spot = { pos = pos, dir = dir, node = how } }
    state.lastSpawnError = nil
    log().info("chase", "%s: unit placed %.1f m behind the player (%s)", purpose, dist2d(pos, pp.pos), how)
    return true
  end
  local why
  for _, back in ipairs(steps or SOLO.STEPS_M) do
    local pos = { x = pp.pos.x - f.x * back, y = pp.pos.y - f.y * back, z = pp.pos.z }
    if ray(eye, { x = pos.x, y = pos.y, z = pos.z + SOLO.LIFT_M }) then
      why = "wall behind the player"
      break -- further back is behind the same wall
    end
    if M.onRoad(pos) then
      local ok, err = place(pos, f, fwdSpeed, "in line")
      if ok then return true end
      why = err
    else
      why = "behind the player is off the road" -- a bend: straight back is the verge or a wall
    end
  end
  -- Nearest road nodes first (a random sample rarely lands in so small a circle), facing the player's way.
  local near = {}
  for _, node in ipairs(state.index and state.index.list or {}) do
    local d = dist2d(node, pp.pos)
    -- A standing car beside or ahead of a moving player is in his way: behind him only, unless he is stopped.
    local back = (pp.pos.x - node.x) * f.x + (pp.pos.y - node.y) * f.y
    local fine = fwdSpeed < SOLO.STOPPED_SPEED or back >= SOLO.FALLBACK_MIN_M
    if fine and d >= SOLO.FALLBACK_MIN_M and d <= SOLO.FALLBACK_M then near[#near + 1] = { node = node, d = d } end
  end
  table.sort(near, function(a, b) return a.d < b.d end)
  for _, c in ipairs(near) do
    local ok, err = place({ x = c.node.x, y = c.node.y, z = c.node.z }, f, 0, c.node.name)
    if ok then return true end
    why = err
  end
  state.lastSpawnError = why or "no road in range"
  return false
end

--- Put a fresh car where the suspect is about to be (pog_lib/swap_spots): ahead on his predicted road, in his lane,
-- facing his way and rolling, out of the player's view. It leads until he catches it (pog_chase_drive.leadDrive).
-- Only with the suspect on a road (chase.swapAhead, chase.swapLeadS). Returns true if a car is on its way, or false
-- and why.
function M.placeAhead(pp, purpose, tiers)
  local state = C().state
  if not cfg("chase.swapAhead") then return false, "off" end
  local p = pool()
  if not p or (p.counts().parked or 0) == 0 then return false, "no parked pool car" end
  local road = state.playerRoad
  if not (road and road.n1 and state.index and state.index.done) or (road.dist or 0) > T().DEFAULTS.offroadEnterM then
    return false, "suspect off the road"
  end
  local leadS = cfg("chase.swapLeadS")
  local speed = math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2)
  local path = Pred().path(state.index, pp.pos, pp.vel, road.n1, road.n2,
    { horizonS = math.max(SWAP_HORIZON_S, 2 * leadS), yawRate = state.playerYaw and state.playerYaw.rate or 0 })
  local spots = Spots.candidates(state.index, path, { speed = speed, leadS = leadS })
  if #spots == 0 then return false, "no road ahead" end
  local why = "every spot ahead in view"
  for i = 1, math.min(#spots, SWAP_TRIES) do
    local s = spots[i]
    if hiddenFromPlayer(s.pos) then
      local slot, err = p.materialize(s.pos, s.dir, s.speed, tiers or M.tierPrefs())
      if slot then
        state.pending = { slot = slot, t = now(), purpose = purpose,
          spot = { pos = s.pos, dir = s.dir, node = s.node, kind = s.kind, along = s.along } }
        state.lastSpawnError = nil
        state.placedAhead = (state.placedAhead or 0) + 1
        log().info("chase", "%s: fresh car placed %.0f m ahead of the suspect (%.0f m away, his lane, %s, %.0f m/s)",
          purpose, s.along, dist2d(s.pos, pp.pos), tostring(s.node), s.speed)
        return true
      end
      why = err or why
    end
  end
  return false, why
end

function M.requestBackup(pp)
  local state = C().state
  local t = now()
  if not M.canSpawn() or t - state.lastBackupTry < SPAWN_RETRY_S then
    return
  end
  state.lastBackupTry = t
  if state.solo and (state.soloPlaced or 0) < (state.soloBackups or 0) then
    -- Squad test (POG Cops "several cops behind me"): in line behind the player, each further back than the last.
    -- Only while the squad forms: a replacement later in that chase (a straggler, a wreck) comes in the usual way,
    -- out of view (his 2026-12-11 evening run: refills kept landing 29 m behind him at his speed, one off the road).
    local base = 18 + 11 * #state.backups
    if M.placeSolo(pp, { base, base + 3, base + 7, base + 12 }, state.soloTiers or M.tierPrefs(), "backup") then
      state.soloPlaced = (state.soloPlaced or 0) + 1
    end
    return
  end
  if not state.backupCalled then
    state.backupCalled = true
    local unitName = state.brain.callsign
    say(unitName, "backupRequest", { unit = unitName, dir = R().compass(pp.vel.x, pp.vel.y) }, 2)
  end
  -- In a pursuit with eyes on him: ahead on his road, where it is any use (else around the predicted point).
  if state.brain.state == "pursuit" and state.seen and M.placeAhead(pp, "backup") then return end
  local pr = state.prediction
  local ok = false
  if pr and pr.path and pr.path.length > BACKUP_MIN_M then
    local ahead = Pred().pointAt(pr.path, math.min(BACKUP_AHEAD_M, pr.path.length))
    ok = M.spawnNear(ahead, BACKUP_MIN_M, BACKUP_MAX_M, "backup")
  end
  if not ok then
    M.spawnNear(pp.pos, BACKUP_FALLBACK_MIN_M, BACKUP_FALLBACK_MAX_M, "backup")
  end
end

-- A unit shot out of the pursuit: it pulls over, lights on, and stays until the player cannot see it go;
-- the chase goes on and a replacement comes (the primary's brain gets a new car and a new callsign,
-- a backup slot is refilled by dispatch).
function M.disableUnit(vehId)
  local state = C().state
  local callsign
  if state.unit and state.unit.vehId == vehId then
    callsign = state.brain.callsign
    state.unit, state.lastLights, state.lastHeadlights = nil, nil, nil
    state.brain.callsign = newCallsign()
  else
    for i, b in ipairs(state.backups) do
      if b.vehId == vehId then
        callsign = b.callsign
        table.remove(state.backups, i)
        break
      end
    end
  end
  if not callsign then return end
  drivers().command(vehId, { mode = "stop" })
  drivers().setLights(vehId, 1)
  state.wrecks[#state.wrecks + 1] = { vehId = vehId, since = now(), callsign = callsign }
  say(C().DISPATCH, "unitReplaced", { unit = callsign }, 3)
  log().info("chase", "%s shot out of the pursuit (%d damage points)", callsign,
    state.gunfire.damage[vehId] or 0)
end

function M.updateWrecks(pp)
  local state = C().state
  for i = #state.wrecks, 1, -1 do
    local w = state.wrecks[i]
    local wp = adapter().exists(w.vehId) and adapter().pose(w.vehId) or nil
    local release = not wp or now() - w.since > WRECK_MAX_S
      or (dist2d(wp.pos, pp.pos) > WRECK_HIDE_M and hiddenFromPlayer(wp.pos))
    if release then
      table.remove(state.wrecks, i)
      if wp then M.returnToPool(w.vehId) end
      if state.gunfire then G().forgetUnit(state.gunfire, w.vehId) end
    end
  end
end

function M.releaseAllWrecks()
  local state = C().state
  for i = #state.wrecks, 1, -1 do
    local w = table.remove(state.wrecks, i)
    if adapter().exists(w.vehId) then M.returnToPool(w.vehId) end
  end
end

function M.maintainUnit(playerPose)
  local state = C().state
  local t = now()
  if state.pending and t - state.pending.t > PENDING_TIMEOUT_S then
    log().warn("chase", "materialize of slot %s never reported back", tostring(state.pending.slot))
    state.pending = nil
  end
  if state.unit and not adapter().exists(state.unit.vehId) then
    state.unit, state.lastLights = nil, nil
    state.lastHeadlights = nil
  end
  if state.soloSpawn and not state.unit and M.canSpawn() and t - state.lastSpawnTry >= SPAWN_RETRY_S then
    state.lastSpawnTry = t
    if M.placeSolo(playerPose, nil, state.soloTiers) then state.soloSpawn = nil end
    return
  end
  if state.held then return end -- cops removed from the test app: none until one is asked for
  if not state.unit and M.canSpawn() and t - state.lastSpawnTry >= SPAWN_RETRY_S then
    state.lastSpawnTry = t
    local est = K().estimate(state.track, t)
    local last = est.lastPos or est.pos
    -- After a few failures near the last known position (every spot in view, no road), fall back to the player.
    local chasing = state.brain.state ~= "patrol" and state.brain.state ~= "clear" and last ~= nil
    local respawn = chasing and state.spawnFails < RESPAWN_FALLBACK_FAILS
    local tries = (chasing and not respawn) and state.spawnFails - RESPAWN_FALLBACK_FAILS or state.spawnFails
    local grow = 1 + SPAWN_RING_GROWTH * math.min(tries, SPAWN_RING_GROWTH_STEPS)
    local ok, purpose
    if respawn then
      purpose = "respawn"
      -- A pursuit the police can see (a straggler swapped out, a stuck or shot-up car replaced): ahead of him.
      local fresh = est.status == "visual" or est.status == "recent"
      ok = state.brain.state == "pursuit" and fresh and M.placeAhead(playerPose, purpose) or false
      ok = ok or M.spawnNear(last, RESPAWN_MIN_M * grow, RESPAWN_MAX_M * grow, purpose)
    else
      local minR = cfg("chase.spawnMinM")
      purpose = (state.relocating and "relocate") or (state.brain.state ~= "patrol" and "respawn") or "spawn"
      ok = M.spawnNear(playerPose.pos, minR * grow, math.max(cfg("chase.spawnMaxM"), minR + 30) * grow, purpose)
    end
    if ok then
      state.spawnFails = 0
    else
      state.spawnFails = state.spawnFails + 1
      if state.spawnFails == 1 or state.spawnFails % SPAWN_FAIL_LOG_EVERY == 0 then
        log().warn("chase", "%s failed %d time(s): %s", purpose, state.spawnFails, tostring(state.lastSpawnError))
      end
    end
    state.relocating = nil
  end
end

return M
