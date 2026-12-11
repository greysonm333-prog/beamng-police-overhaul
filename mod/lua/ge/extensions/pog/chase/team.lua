-- pog_chase_team: the units working together (glue). Backup eyes and driving, the rolling box
-- (pog_chase_squad), the commander's roles and routes (pog_chase_command, pog_chase_predict) and the officers'
-- fire (pog_chase_gunfight).
-- State: pog_chase_ctx.state (pog_chase_main's). Split out of pog_chase_main 2026-12-11, behaviour unchanged.

local M = {}

local ROUTE_HORIZON_S = 16         -- s of suspect travel covered by the routes the commander splits
local POST_DIST_M = 300            -- m along each route out of the search area where a unit is posted
local BACKUP_LEAVE_MAX_S = 60      -- s a released backup may drive away in view before it is removed anyway
local BACKUP_LEAVE_HIDE_M = 120    -- m: a leaving backup this far away and out of view is removed

local function g(name) return rawget(_G, name) end
local function C() return g("pog_chase_ctx") end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function K() return g("pog_chase_knowledge") end
local function H() return g("pog_chase_heat") end
local function P() return g("pog_chase_perception") end
local function Roads() return g("pog_chase_roads") end
local function Pred() return g("pog_chase_predict") end
local function T() return g("pog_chase_tactics") end
local function S() return g("pog_chase_squad") end
local function Cmd() return g("pog_chase_command") end
local function Gf() return g("pog_chase_gunfight") end
local function Fleet() return g("pog_chase_fleet") end
local function Drive() return g("pog_chase_drive") end
local function pool() return g("pog_police_pool") end

local function cfg(key) return C().cfg(key) end
local function now() return C().now() end
local function dist2d(...) return C().dist2d(...) end
local function ray(...) return C().ray(...) end
local function say(...) return C().say(...) end
local function hiddenFromPlayer(...) return C().hiddenFromPlayer(...) end
local function commandUnit(...) return C().commandUnit(...) end
local function isNight(...) return C().isNight(...) end
local function playerLightsOff(...) return C().playerLightsOff(...) end
local function backupById(...) return C().backupById(...) end
local function callsignOf(...) return C().callsignOf(...) end

-- Backup perception (before the brain ticks): any unit that sees the suspect keeps the pursuit alive.
-- Returns seen, distance of the closest seeing unit.
function M.lookBackups(dt, pp)
  local state = C().state
  local seenAny, minDist = false, nil
  for _, b in ipairs(state.backups) do
    local bp = adapter().exists(b.vehId) and adapter().pose(b.vehId) or nil
    b.pose = bp and bp.valid and bp or nil
    b.seen = false
    if b.pose and not b.leaving then
      local seen, _, dist = P().look(b.eye, dt, b.pose, pp, { ray = ray, night = isNight(),
        targetLightsOff = playerLightsOff() })
      b.seen = seen
      if seen then
        seenAny = true
        minDist = math.min(minDist or math.huge, dist or dist2d(b.pose.pos, pp.pos))
      end
    end
  end
  return seenAny, minDist
end

function M.boxUnits(pp, up)
  local state = C().state
  local list = {}
  local function add(u, pose)
    if u and pose then
      local along, lateral = T().frame(pp.pos, pp.dir, pose.pos)
      list[#list + 1] = { id = u.vehId, along = along, lateral = lateral, dist = dist2d(pose.pos, pp.pos) }
    end
  end
  add(state.unit, up)
  for _, b in ipairs(state.backups) do
    if not b.leaving then add(b, b.pose) end
  end
  return list
end

local BOX_RADIO = { form = "boxForm", squeeze = "boxSqueeze", pinned = "boxPinned" }

-- Plan the rolling box for this tick (pursuit only).
function M.updateBox(dt, pp, up)
  local state = C().state
  local sq = state.squad
  if state.brain.state ~= "pursuit" then
    if sq.box then
      sq.box = nil
      state.boxState = nil
    end
    return
  end
  if up then Drive().predictAhead(pp, up) end
  local abort = state.boxAbort
  state.boxAbort = false
  local before = sq.box and sq.box.roles
  local box = S().box(sq, {
    t = now(), dt = dt, enabled = cfg("chase.boxEnabled") == true, heatLevel = H().level(state.heat),
    pursuitAge = state.pursuitSince and now() - state.pursuitSince or 0,
    suspectSpeed = math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2),
    suspectOffroad = (state.playerRoad and state.playerRoad.dist or 0) > T().DEFAULTS.offroadEnterM,
    straightAhead = state.prediction and state.prediction.straight == true,
    pitActive = state.tactics.pit.startedAt ~= nil, driverAbort = abort, units = M.boxUnits(pp, up),
    standOff = H().standsOff(state.heat, cfg("chase.armedResponse")),
  })
  state.boxState = box.phase
  local lead = state.brain.callsign
  if box.changed and box.phase then
    log().info("chase", "rolling box: %s", box.phase)
    say(lead, BOX_RADIO[box.phase], { unit = lead }, 2)
  elseif box.ended then
    log().info("chase", "rolling box ended: %s", box.ended)
    say(lead, "boxBroken", { unit = lead }, 2)
    -- The slot commands are replaced by each unit's tactics on the next tick.
    for id in pairs(before or {}) do
      local u = (state.unit and state.unit.vehId == id) and state.unit or backupById(id)
      if u then u.applied = { mode = "boxEnded", t = now() } end
    end
  end
end

-- Backup driving (after the brain ticks): dispatch more, drive each, send them away when it is over.
function M.driveBackups(dt, pp)
  local state = C().state
  local bstate = state.brain.state
  local want = S().backupsWanted(state.squad, { state = bstate, heatLevel = H().level(state.heat),
    pursuitAge = state.pursuitSince and now() - state.pursuitSince or 0, maxBackups = cfg("chase.maxBackups"),
    -- an armed suspect, or one officers are cleared to fire on, gets more units at once
    violent = state.heat.violent == true or (state.force ~= nil and state.force.level == 2) })
  if state.solo then want = state.soloBackups or 0 end -- one-on-one test: nobody joins (squad test: its backups)
  local active = 0
  for i = #state.backups, 1, -1 do
    local b = state.backups[i]
    if not adapter().exists(b.vehId) then
      table.remove(state.backups, i)
    elseif not b.leaving then
      active = active + 1
    end
  end
  for _, b in ipairs(state.backups) do
    if not b.leaving and (not C().CHASE_ACTIVE[bstate] or (active > want and not b.pinned)) then
      b.leaving, b.leftAt, active = true, now(), active - 1
      commandUnit(b, { mode = "aiTraffic" })
      Drive().unitLights(b, 0)
    end
  end
  if active < want then
    Fleet().requestBackup(pp)
  end
  local est = K().estimate(state.track, now())
  local night = isNight()
  for i = #state.backups, 1, -1 do
    local b = state.backups[i]
    local bp = b.pose
    -- Fallen far behind and losing ground, out of the player's view: back to the pool (frees the slot).
    local straggler = not b.leaving and bp and bstate == "pursuit" and g("pog_chase_straggler").update(
      state.straggle, b.vehId, now(), dist2d(bp.pos, pp.pos), hiddenFromPlayer(bp.pos))
    if straggler then
      log().info("chase", "backup %s (%s) %.0f m behind and losing ground; back to the pool", b.callsign,
        tostring(pool() and pool().tierOf(b.vehId)), dist2d(bp.pos, pp.pos))
      state.stragglers = (state.stragglers or 0) + 1
      Fleet().releaseBackup(i)
      state.lastBackupTry = -math.huge -- its replacement now: ahead of him on his road (pog_chase_fleet.placeAhead)
      Fleet().requestBackup(pp)
    elseif b.leaving then
      Drive().unitHeadlights(b, night and 1 or 0)
      local gone = bp and dist2d(bp.pos, pp.pos) > BACKUP_LEAVE_HIDE_M or now() - b.leftAt > BACKUP_LEAVE_MAX_S
      if not bp or (gone and hiddenFromPlayer(bp.pos)) then Fleet().releaseBackup(i) end
    elseif bp then
      Drive().unitLights(b, 2)
      Drive().unitHeadlights(b, night and 2 or 0)
      local role = S().roleOf(state.squad, b.vehId)
      local cr = state.roles[b.vehId]
      local goal
      if role then
        Drive().boxCommand(b, role, state.boxState)
        goal = pp.pos
      elseif state.contained[b.vehId] then
        goal = nil -- pog_chase_blockade drives it into its slot; standing there is not being stuck
      elseif cr then
        Drive().driveRole(b, cr, bp, pp, b.tactics, b.callsign, nil, est.pos or est.lastPos)
        goal = Drive().roleGoal(cr, pp, est)
      elseif bstate == "pursuit" then
        Drive().applyPro(b, b.tactics, b.callsign, nil, bp, pp, false, false)
        goal = pp.pos
      else
        goal = est.pos
        Drive().gotoUnit(b, goal, cfg("chase.responseSpeed"))
      end
      local far = goal and dist2d(bp.pos, goal) > Drive().STUCK_MIN_DIST_M
      b.slowFor = (far and bp.speed < Drive().STUCK_SPEED) and b.slowFor + dt or 0
      if b.slowFor >= Drive().STUCK_S then
        log().warn("chase", "backup %s not moving for %.0f s; releasing it", b.callsign, Drive().STUCK_S)
        Fleet().releaseBackup(i)
      end
    end
  end
end

local CONTACT_MODES = { pit = true, boxLead = true }

-- The force ladder, every officer's fire and the pass alongside (pog_chase_gunfight). Runs after the
-- blockade and before the units are driven: a unit it sends alongside joins state.contained, so the normal
-- driving leaves it alone.
function M.policeGunfight(dt, pp, up, bstate, seen)
  local state = C().state
  if not state.gunfight then return end
  local pitOn = state.tactics.pit.startedAt ~= nil
  local list = {}
  local function add(u, callsign, pose, sees, primary)
    local id = u.vehId
    local busy = state.contained[id] ~= nil or S().roleOf(state.squad, id) ~= nil or (primary and pitOn)
    list[#list + 1] = { u = u, callsign = callsign, pose = pose, sees = sees, primary = primary, busy = busy,
      expected = busy or u.applied.box == true or CONTACT_MODES[u.applied.mode] == true }
  end
  if state.unit and up then add(state.unit, state.brain.callsign, up, state.unitSeesPlayer, true) end
  for _, b in ipairs(state.backups) do
    if not b.leaving and b.pose then add(b, b.callsign, b.pose, b.seen, false) end
  end
  -- police cars that are not units any more (leaving, shot-up at the roadside): rounds pass them too
  local others = {}
  for _, b in ipairs(state.backups) do
    if b.leaving then others[#others + 1] = b.vehId end
  end
  for _, w in ipairs(state.wrecks) do others[#others + 1] = w.vehId end
  local rng = state.ctx.rng
  local out = Gf().update(state.gunfight, {
    t = now(), dt = dt, playerId = state.playerId, pp = pp,
    active = bstate == "pursuit" or bstate == "lost" or bstate == "search",
    engaged = bstate == "pursuit" or bstate == "lost" or bstate == "search" or bstate == "stop",
    pursuit = bstate == "pursuit" and seen == true,
    heatLevel = H().level(state.heat), armed = state.heat.violent == true,
    lastThreatT = state.gunfire and state.gunfire.lastThreatT, night = isNight(),
    targetLit = not playerLightsOff(), lead = state.brain.callsign, dispatch = C().DISPATCH,
    vehicle = state.vehicleLabel, units = list, others = others,
    settings = { shoot = cfg("chase.policeShoot") and cfg("chase.gunfireReactions"),
      mode = cfg("chase.policeFireMode"), accuracy = cfg("chase.policeAccuracy"),
      team = cfg("chase.policeFireTeam"), freeLevel = cfg("chase.weaponsFreeLevel"),
      ramForce = cfg("chase.forceOnRam"), alongside = cfg("chase.alongsideShooter"),
      fireDelay = cfg("chase.openFireDelayS") },
    command = commandUnit, say = say,
    offense = function(name) H().offense(state.heat, name, now()) end,
    rand = function() return rng:next() end,
  })
  state.force = out.force
  state.policeShots = (state.policeShots or 0) + out.fired
  if next(out.contained) then
    local merged = {}
    for id, role in pairs(state.contained) do merged[id] = role end
    for id, role in pairs(out.contained) do merged[id] = role end
    state.contained = merged
  end
end

-- Routes the suspect could take, refreshed every PREDICT_S: from its real pose while seen in a pursuit,
-- from the police picture otherwise. A search also looks back the way it came.
function M.refreshRoutes(pos, vel)
  local state = C().state
  local t = now()
  if state.routes and t - state.routes.t < C().PREDICT_S then
    return state.routes
  end
  local r = { t = t, list = {} }
  if pos and vel and state.index and state.index.done then
    local n1, n2 = adapter().closestRoad(pos)
    if n1 then
      local opts = { horizonS = ROUTE_HORIZON_S, yawRate = state.playerYaw and state.playerYaw.rate or 0 }
      -- Off the road: the roads it is heading for across country, so the cutoffs wait where it comes out.
      local off = (Roads().offRoadDistance(state.index, n1, n2, pos) or 0) > g("pog_chase_corridor").OFFROAD_SUSPECT_M
      r.list = off and Pred().exits(state.index, pos, vel, opts) or {}
      if #r.list == 0 then
        for _, route in ipairs(Pred().routes(state.index, pos, vel, n1, n2, opts)) do
          if not route.standing then r.list[#r.list + 1] = route end
        end
      end
      if state.brain.state == "search" then
        local back = { x = -vel.x, y = -vel.y, z = 0 }
        for _, route in ipairs(Pred().routes(state.index, pos, back, n1, n2, { horizonS = ROUTE_HORIZON_S })) do
          if not route.standing then r.list[#r.list + 1] = route end
        end
      end
    end
  end
  state.routes = r
  return r
end

local ROLE_RADIO = { cutoff = "cutoff", post = "posted" }

-- Give every unit its role for this tick (pog_chase_command).
function M.updateCommand(pp, up)
  local state = C().state
  local bstate = state.brain.state
  local est = K().estimate(state.track, now())
  local pos, vel
  if bstate == "pursuit" and state.seen then
    pos, vel = pp.pos, pp.vel
  else
    pos, vel = est.pos or est.lastPos, est.vel or { x = 0, y = 0, z = 0 }
  end
  local units = {}
  local function add(u, pose)
    if u and pose and pos then
      units[#units + 1] = { id = u.vehId, pos = pose.pos, speed = pose.speed, dist = dist2d(pose.pos, pos) }
    end
  end
  add(state.unit, up)
  for _, b in ipairs(state.backups) do
    if not b.leaving then add(b, b.pose) end
  end
  local options, posts = {}, {}
  local cache = state.commandCache
  if C().CHASE_ACTIVE[bstate] and #units > 1 and cache and state.routes and cache.t == state.routes.t
      and cache.n == #units and now() - state.routes.t < C().PREDICT_S then
    -- Intercepts are worked out once per route refresh (every PREDICT_S), not every tick: with several
    -- units and routes that is most of the commander's cost.
    options, posts = cache.options, cache.posts
  elseif C().CHASE_ACTIVE[bstate] and #units > 1 then
    local routes = M.refreshRoutes(pos, vel).list
    local speed = math.sqrt(vel.x ^ 2 + vel.y ^ 2)
    for _, u in ipairs(units) do
      local o = {}
      for i, route in ipairs(routes) do
        local ic = Pred().intercept(route, speed, u.pos, math.max(u.speed, Drive().CUTOFF_SPEED_CAP * 0.8))
        o[i] = ic and { node = ic.node, reachable = ic.reachable, x = ic.x, y = ic.y } or { reachable = false }
      end
      options[u.id] = o
    end
    if bstate == "search" then
      for _, route in ipairs(routes) do
        local pt = Pred().pointAt(route, math.min(POST_DIST_M, route.length))
        if pt.node then posts[#posts + 1] = { node = pt.node, x = pt.x, y = pt.y } end
      end
    end
    state.commandCache = { t = state.routes.t, n = #units, options = options, posts = posts }
  end
  local roles, changed = Cmd().assign(state.command, { t = now(), state = bstate, units = units, options = options,
    posts = posts })
  state.roles = roles
  for _, id in ipairs(changed) do
    local r, name = roles[id], callsignOf(id) or tostring(id)
    log().info("chase", "%s role: %s%s%s", name, r.role, r.node and (" at " .. r.node) or "",
      r.followId and (" behind " .. tostring(callsignOf(r.followId) or r.followId)) or "")
    if ROLE_RADIO[r.role] then say(name, ROLE_RADIO[r.role], { unit = name }, 1) end
  end
end

return M
