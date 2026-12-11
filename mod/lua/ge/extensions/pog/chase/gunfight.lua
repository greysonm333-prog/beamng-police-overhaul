-- pog_chase_gunfight: police gunfire in a chase. Engine glue around
--   pog_chase_force     the use-of-force ladder (holstered, drawn, free) and rams,
--   pog_chase_shooting  each officer's trigger discipline,
--   pog_chase_marksman  how well he aims right now,
--   pog_chase_firepos   where he fires from, whether the line is safe, the pass alongside.
--
-- Every police car has a crew: a driver and, in some cars, a partner in the right seat (always in backup
-- sent after guns are out). The game's own seat system shows them as figures in the seats. Each chase tick
-- this module
--   * looks for rams and books them (offense ramPolice, radio call),
--   * steps the ladder and puts its changes on the radio,
--   * lets every officer track the suspect and, when the ladder is "free", fire from his seat's position
--     (or from cover behind the car when he has stepped out) with the spread the marksman gives him,
--   * sends one unit with a partner alongside the suspect for a firing pass (holdBeside), and tells the
--     chase which unit that is so its normal driving leaves it alone,
--   * waits openFireDelay (3-5 s) after the ladder turns "free" for heat or rams before anyone fires, and
--     has each seated officer roll his window down before his first shot (the glass fades out over
--     WINDOW_ROLL_S; pog_ballistics in the car opens the pane), up again when guns are holstered,
--   * walks officers who have stepped out (pog_chase_dismount; a test button for now) and keeps their cars
--     where they are meanwhile.
--
--   local gf = pog_chase_gunfight.new()                      -- per level
--   pog_chase_gunfight.crew(gf, vehId, { rand, figures })    -- a car comes out of the pool
--   local out = pog_chase_gunfight.update(gf, env)           -- every chase tick
--   pog_chase_gunfight.release(gf, vehId)                    -- the car goes back
--
-- Engine calls (through pog_adapter): objectBox, castRay, vehicleIds, isActive, pose [in use since the
-- bullet system]; frontSeats, setSeatFigure, clearSeatFigures [verified in game Lua, unverified in game].
-- Rounds are fired by pog_weapons_main.fire.

local B3 = require("pog_lib/ballistics")
local WD = require("pog_lib/ballistics_data")

local M = {}

M.dependencies = { "pog_adapter", "pog_core_log", "pog_core_events", "pog_chase_force", "pog_chase_shooting",
  "pog_chase_marksman", "pog_chase_firepos", "pog_chase_pit" }

M.SEATS = { "driver", "passenger" }
M.AIM_HEIGHT_M = 0.2         -- m above the target's box centre (the cabin)
M.FIRE_CALL_S = 20           -- s between a unit's "firing" radio calls
M.RAM_NEAR_M = 14            -- m between centres: closer than this the bodies are checked for a ram
M.ROOM_S = 0.5               -- s between measurements of the room beside the suspect
M.LANE_BEHIND_M = 8          -- m behind the suspect: a bystander from here ...
M.LANE_AHEAD_MIN_M = 40      -- ... to at least this far ahead ...
M.LANE_AHEAD_S = 5           -- ... or this many seconds of the suspect's speed ...
M.LANE_LATERAL_M = 6         -- ... and within this of its side is in the lane a unit alongside would use
M.LANE_CLEAR_M = 1.0         -- m kept to such a car
M.DEFAULT_SIZE = { length = 4.6, width = 1.9 }
M.FORCE_EVENT = "chase.force"
M.WINDOW_ROLL_S = 1.5        -- s a power window takes to go down; the officer fires once it is down
M.FIRE_DELAY_JITTER_S = 1.0  -- s: the wait after weapons free is the setting plus or minus this
M.DEFAULT_FIRE_DELAY_S = 4.0 -- s, when the settings give none
M.WINDOW_SEAT = { driver = "driver", passenger = "passenger" } -- pane names pog_ballistics knows
M.WINDOW_REPLY = "pog_chase_gunfight.onWindow"

local function g(name) return rawget(_G, name) end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function Fo() return g("pog_chase_force") end
local function F() return g("pog_chase_shooting") end
local function Mk() return g("pog_chase_marksman") end
local function Fp() return g("pog_chase_firepos") end
local function weapons() return g("pog_weapons_main") end
local function Dm() return g("pog_chase_dismount") end

-- Officers on foot (pog_chase_dismount keeps their state here once it is loaded).
local function dismount(gf)
  if not gf.dismount and Dm() then gf.dismount = Dm().new() end
  return gf.dismount
end

local function dist2d(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

--- State for one level.
function M.new()
  return { force = Fo().new(), gunner = Fp().newGunner(), crews = {}, onFoot = {}, walkers = {},
    last = { level = 0, name = "holstered" }, shots = 0, rooms = nil, sentTo = nil, figureWarned = false,
    dismount = nil, held = {}, windows = {}, freeAt = nil, windowSeq = 0 }
end

--- A new pursuit: the pass alongside starts over. The ladder stays with the record.
function M.newChase(gf)
  Fp().resetGunner(gf.gunner)
  gf.sentTo, gf.rooms = nil, nil
end

--- The heat record was dealt with (arrest): the ladder starts over.
function M.newRecord(gf)
  Fo().reset(gf.force)
  gf.last = { level = 0, name = "holstered" }
end

-- Crews --------------------------------------------------------------------------------------------------

local function seat(officer)
  return { officer = officer, aim = Mk().new(), calledAt = nil }
end

--- Give a police car its crew. opts = { rand () -> [0, 1), figures (show them in the seats),
--   partner, rifle (fix the loadout instead of rolling it) }. Returns the crew
-- { driver = { officer, aim }, passenger = { officer, aim } or nil, figures = { [seat] = seatId } }.
function M.crew(gf, vehId, opts)
  opts = opts or {}
  local rand = opts.rand or math.random
  local kit = Fo().loadout(gf.force, rand)
  if opts.partner ~= nil then kit.partner = opts.partner end
  if opts.rifle ~= nil then kit.rifle = opts.rifle end
  local sidearms = F().SIDEARMS
  local function sidearm() return sidearms[math.min(#sidearms, 1 + math.floor(rand() * #sidearms))] end
  local crew = { figures = {} }
  -- the long gun rides with the partner when there is one: the driver has the wheel
  crew.driver = seat(F().newOfficer({ sidearm = sidearm(), rifle = kit.rifle and not kit.partner,
    seat = "driver" }))
  if kit.partner then
    crew.passenger = seat(F().newOfficer({ sidearm = sidearm(), rifle = kit.rifle, seat = "passenger" }))
  end
  gf.crews[vehId] = crew
  if opts.figures then
    local seats, why = adapter().frontSeats(vehId)
    for _, name in ipairs(M.SEATS) do
      if seats and seats[name] and crew[name] then
        local ok, err = adapter().setSeatFigure(vehId, seats[name], true)
        if ok then crew.figures[name] = seats[name] else why = err end
      end
    end
    if why and not gf.figureWarned then
      gf.figureWarned = true
      log().warn("chase", "officers are not shown in the seats of unit %s: %s", tostring(vehId), tostring(why))
    end
  end
  return crew
end

--- The car goes back to the pool: its figures leave the seats, its crew is forgotten.
function M.release(gf, vehId)
  M.closeWindows(gf, vehId)
  if gf.dismount then Dm().unitGone(gf.dismount, gf, vehId) end
  gf.held[vehId] = nil
  local crew = gf.crews[vehId]
  if crew and next(crew.figures) then adapter().clearSeatFigures(vehId) end
  gf.crews[vehId] = nil
  for _, rec in pairs(gf.onFoot[vehId] or {}) do gf.walkers[rec.id] = nil end
  gf.onFoot[vehId] = nil
end

--- Every car's crew leaves (the level ends).
function M.releaseAll(gf)
  if gf.dismount then Dm().clear(gf.dismount, gf) end
  local ids = {}
  for id in pairs(gf.crews) do ids[#ids + 1] = id end
  for _, id in ipairs(ids) do M.release(gf, id) end
end

--- An officer has stepped out of (walkerId = the walking figure's vehicle id) or back into (nil) his car.
-- On foot he fires from cover behind the car (pog_chase_firepos.cover); his figure leaves the seat
-- meanwhile. opts.ready = false: he is still on his way there and holds his fire (default true).
function M.setOnFoot(gf, vehId, seatName, walkerId, opts)
  local crew = gf.crews[vehId]
  if not crew or not crew[seatName] then return false, "no such officer" end
  local was = gf.onFoot[vehId] and gf.onFoot[vehId][seatName]
  if was then gf.walkers[was.id] = nil end
  gf.onFoot[vehId] = gf.onFoot[vehId] or {}
  gf.onFoot[vehId][seatName] = walkerId and { id = walkerId, ready = not opts or opts.ready ~= false } or nil
  if walkerId then gf.walkers[walkerId] = true end
  if crew.figures[seatName] and (was == nil) ~= (walkerId == nil) then
    adapter().setSeatFigure(vehId, crew.figures[seatName], walkerId == nil)
  end
  return true
end

--- The officer on foot of a car's seat: { id = walker, ready } or nil.
function M.onFoot(gf, vehId, seatName)
  return gf.onFoot[vehId] and gf.onFoot[vehId][seatName] or nil
end

-- Geometry -----------------------------------------------------------------------------------------------

-- A car seen from above: { center, dir, length, width } from its live box, else from its pose and a size.
local function rect(id, pose, size)
  local dir = { x = pose.dir.x, y = pose.dir.y }
  local box = adapter().objectBox(id)
  if box then
    local f, fBest = 1, -1
    for i = 1, 3 do
      local along = math.abs(box.axes[i].x * dir.x + box.axes[i].y * dir.y)
      if along > fBest then f, fBest = i, along end
    end
    local w, wBest = nil, math.huge
    for i = 1, 3 do
      if i ~= f and math.abs(box.axes[i].z) < wBest then w, wBest = i, math.abs(box.axes[i].z) end
    end
    return { center = box.center, pos = box.center, dir = dir, length = 2 * box.half[f],
      width = 2 * box.half[w], ground = pose.pos.z }
  end
  size = size or M.DEFAULT_SIZE
  return { center = pose.pos, pos = pose.pos, dir = dir, length = size.length, width = size.width,
    ground = pose.pos.z }
end

-- Every other car on the map, once per tick and only when someone needs it:
-- { id, kind = "police" | "civilian", center, dir, length, width }.
local function otherCars(gf, env, tick)
  if tick.others then return tick.others end
  local a = adapter()
  local list = {}
  for _, id in ipairs(a.vehicleIds() or {}) do
    if id ~= env.playerId and not gf.walkers[id] and a.isActive(id) ~= false then
      local pose = a.pose(id)
      if pose then
        local r = rect(id, pose)
        r.id, r.kind = id, tick.police.set[id] and "police" or "civilian"
        list[#list + 1] = r
      end
    end
  end
  tick.others = list
  return list
end

-- Rams ---------------------------------------------------------------------------------------------------

local function checkRams(gf, env, tick)
  local units = {}
  for _, e in ipairs(tick.units) do
    if dist2d(e.pose.pos, env.pp.pos) <= M.RAM_NEAR_M then
      units[#units + 1] = { id = e.u.vehId, pos = e.car.center, vel = e.pose.vel, dir = e.car.dir,
        length = e.car.length, width = e.car.width, expected = e.expected or e.busy }
    end
  end
  local s = tick.suspect
  local rams = Fo().rams(gf.force, { t = env.t, dt = env.dt, units = units,
    suspect = { pos = s.center, vel = env.pp.vel, dir = s.dir, length = s.length, width = s.width } })
  for _, ram in ipairs(rams) do
    local callsign = "a unit"
    for _, e in ipairs(tick.units) do
      if e.u.vehId == ram.id then callsign = e.callsign end
    end
    log().info("chase", "%s rammed at %.0f mph%s", callsign, ram.speed / 0.44704, ram.hard and " (hard)" or "")
    if env.offense then env.offense("ramPolice") end
    if env.say then env.say(callsign, "rammed", { unit = callsign }, 4) end -- before dispatch's answer
  end
  return #rams
end

-- The ladder ---------------------------------------------------------------------------------------------

local function stepForce(gf, env)
  local s = env.settings
  local f = Fo().update(gf.force, { t = env.t, enabled = s.shoot, active = env.active, engaged = env.engaged,
    heatLevel = env.heatLevel,
    armed = env.armed, threat = F().threat(env.lastThreatT, env.t), freeLevel = s.freeLevel,
    ramForce = s.ramForce })
  if f.level < Fo().FREE then
    gf.freeAt = nil
  elseif not gf.freeAt then
    -- just cleared: they wait a moment first (a fair warning), unless the suspect shot first
    local delay = 0
    if f.reason ~= "shots" then
      local base = s.fireDelay or M.DEFAULT_FIRE_DELAY_S
      local rand = env.rand or math.random
      delay = base > 0 and math.max(0, base + (rand() * 2 - 1) * M.FIRE_DELAY_JITTER_S) or 0
    end
    gf.freeAt = env.t + delay
    log().info("chase", "cleared to fire (%s): first shot in %.1f s at the earliest", tostring(f.reason), delay)
  elseif f.reason == "shots" and gf.freeAt > env.t then
    gf.freeAt = env.t -- he shot while they waited: no more waiting
  end
  if f.changed then
    log().info("chase", "use of force: %s%s", f.name, f.reason and (" (" .. f.reason .. ")") or "")
    if f.radio and env.say then
      if f.level == Fo().DRAWN and gf.last.level < Fo().DRAWN then
        env.say(env.lead, f.radio, { unit = env.lead }, 1) -- colour: dropped when the channel is busy
      else
        env.say(env.dispatch, f.radio, { vehicle = env.vehicle or "the vehicle" }, 4)
      end
    end
    local events = g("pog_core_events")
    if events then events.emit(M.FORCE_EVENT, { level = f.level, name = f.name, reason = f.reason }) end
  end
  gf.last = { level = f.level, name = f.name, reason = f.reason }
  return f
end

-- Windows ------------------------------------------------------------------------------------------------

local function ballisticsExt()
  local wm = weapons()
  return wm and wm.VEHICLE_EXTENSION or "pog_ballistics"
end

-- An officer's window: { t0 (when it started down), id, meshes (glass to fade, from the car), alpha } or nil.
local function windowOf(gf, vehId, seatName)
  local car = gf.windows[vehId]
  return car and car[seatName] or nil
end

-- Start an officer's window down (once). The car opens the pane and answers with its glass (M.onWindow).
local function openWindow(gf, env, vehId, seatName)
  local w = windowOf(gf, vehId, seatName)
  if w then return w end
  gf.windowSeq = gf.windowSeq + 1
  w = { t0 = env.t, id = gf.windowSeq, meshes = nil, alpha = 1 }
  gf.windows[vehId] = gf.windows[vehId] or {}
  gf.windows[vehId][seatName] = w
  adapter().callVehicleExtensionEnsure(vehId, ballisticsExt(), "setWindow", M.WINDOW_SEAT[seatName], true, w.id,
    "police")
  return w
end

-- The window is down: WINDOW_ROLL_S after it started (whether or not the car found a pane to open).
local function windowDown(w, t)
  return w ~= nil and t - w.t0 >= M.WINDOW_ROLL_S
end

-- The glass of windows on their way down fades with them (every tick).
local function stepWindows(gf, env)
  local a = adapter()
  for vehId, seats in pairs(gf.windows) do
    for _, w in pairs(seats) do
      if w.meshes and w.alpha > 0 then
        local alpha = math.max(0, 1 - (env.t - w.t0) / M.WINDOW_ROLL_S)
        if alpha < w.alpha then
          for _, mesh in ipairs(w.meshes) do a.setMeshAlpha(vehId, alpha, mesh) end
          w.alpha = alpha
        end
      end
    end
  end
end

--- A car's windows go up again (guns holstered, the car goes back to the pool): glass shown, panes closed.
function M.closeWindows(gf, vehId)
  local seats = gf.windows[vehId]
  if not seats then return end
  gf.windows[vehId] = nil
  local a = adapter()
  for seatName, w in pairs(seats) do
    if w.meshes and w.alpha < 1 then
      for _, mesh in ipairs(w.meshes) do a.setMeshAlpha(vehId, 1, mesh) end
    end
    a.callVehicleExtensionEnsure(vehId, ballisticsExt(), "setWindow", M.WINDOW_SEAT[seatName], false, 0, "police")
  end
end

local function closeAllWindows(gf)
  local ids = {}
  for id in pairs(gf.windows) do ids[#ids + 1] = id end
  for _, id in ipairs(ids) do M.closeWindows(gf, id) end
end

--- The car's answer to setWindow (pog_ballistics): { id, vehId, which, found, pane, open, broken, meshes }.
-- A window going down fades its glass; no pane or a broken one: nothing to fade, the officer still waits
-- the roll time (he does not know).
function M.onWindow(r)
  if type(r) ~= "table" or not r.vehId or not r.open then return end
  local main = g("pog_chase_main")
  local gf = main and main._state and main._state().gunfight
  if not gf then return end
  for seatName, which in pairs(M.WINDOW_SEAT) do
    local w = which == r.which and windowOf(gf, r.vehId, seatName)
    if w and w.id == r.id then
      w.meshes = (r.found and not r.broken and type(r.meshes) == "table") and r.meshes or nil
      log().info("chase", "unit %s %s window down (%s, %d glass meshes)", tostring(r.vehId), seatName,
        tostring(r.pane or "no pane"), w.meshes and #w.meshes or 0)
    end
  end
end

-- Officers -----------------------------------------------------------------------------------------------

-- What one officer could do this tick: his shot (position and hold), weapon, distance.
local function officerContext(gf, env, tick, e, seatName, member)
  local foot = gf.onFoot[e.u.vehId] and gf.onFoot[e.u.vehId][seatName]
  local onFoot = foot ~= nil
  local moving = e.pose.speed > F().STOPPED_SPEED
  local shot = Fp().shot(seatName, e.car, tick.target, { moving = moving, mode = env.settings.mode,
    onFoot = onFoot })
  if foot and not foot.ready then shot = nil end -- still walking to his cover
  local from = shot and shot.muzzle or e.car.center
  local dist = dist2d(from, tick.target)
  local weapon, range = F().weaponFor(member.officer, dist)
  local lx, ly = tick.target.x - from.x, tick.target.y - from.y
  local l = math.sqrt(lx * lx + ly * ly)
  return { e = e, seat = seatName, member = member, shot = shot, dist = dist, weapon = weapon, range = range,
    los = l > 1e-3 and { x = lx / l, y = ly / l } or nil,
    mobile = onFoot or env.settings.mode == "action" or seatName == "passenger",
    id = tostring(e.u.vehId) .. ":" .. seatName }
end

local function aimInput(env, c)
  return { dist = c.dist, range = c.range, targetVel = env.pp.vel, ownVel = c.e.pose.vel, los = c.los,
    night = env.night, targetLit = env.targetLit, stance = c.shot and c.shot.factor or 1,
    accuracy = env.settings.accuracy }
end

-- The officer's line to the target. Returns open (nothing static and no car in the line itself: he can
-- hold his aim on the target) and safe (also nobody near enough to it for a shot as loose as his is now).
local function lineClear(gf, env, tick, c, sigmaDeg)
  local from = c.shot.muzzle
  local to = { x = tick.target.x, y = tick.target.y, z = tick.target.z + M.AIM_HEIGHT_M }
  if adapter().castRay(from, to) then return false, false end
  local others = otherCars(gf, env, tick)
  if Fp().lineSafe(from, to, 0, others, c.e.u.vehId) ~= true then return false, false end
  return true, Fp().lineSafe(from, to, sigmaDeg, others, c.e.u.vehId) == true
end

local function fire(gf, env, tick, c, d)
  local w = WD.weapon(d.weapon)
  local k, parts = Mk().scale(c.member.aim, aimInput(env, c))
  local flight = w and w.speed and c.dist / w.speed or 0
  local v, target = env.pp.vel, tick.target
  local aim = { x = target.x + v.x * flight * d.lead, y = target.y + v.y * flight * d.lead,
    z = target.z + M.AIM_HEIGHT_M + (v.z or 0) * flight * d.lead }
  local callsign = c.e.callsign
  local shotId, err = weapons().fire({ origin = c.shot.muzzle, dir = B3.sub(aim, c.shot.muzzle),
    weapon = d.weapon, shooterId = c.e.u.vehId, spreadScale = k, tag = "police:" .. callsign,
    ignoreIds = tick.police.ids })
  if not shotId then
    log().warn("chase", "%s could not fire: %s", callsign, tostring(err))
    return false
  end
  local member = c.member
  member.lastShot = { scale = k, settle = c.member.aim.settle, stance = c.shot.stance, parts = parts }
  if not member.calledAt or env.t - member.calledAt >= M.FIRE_CALL_S then
    member.calledAt = env.t
    local key = (tick.force.reason == "shots" or tick.force.reason == nil) and "returningFire" or "openingFire"
    if env.say then env.say(callsign, key, { unit = callsign }, 4) end
    local ahead, right = Fp().locate(c.e.car, c.shot.muzzle)
    log().info("chase", "%s (%s, %s) firing the %s at %.0f m, spread x%.1f; muzzle %.1f m ahead, %.1f m right, "
      .. "%.1f m up of the car's centre (car %.1f x %.1f m)", callsign, c.seat, c.shot.stance, d.weapon, c.dist,
      k, ahead, right, c.shot.muzzle.z - (c.e.car.center.z or 0), c.e.car.length, c.e.car.width)
  end
  gf.shots = gf.shots + 1
  return true
end

local function officersFire(gf, env, tick)
  local f = tick.force
  local enabled = env.settings.shoot and weapons() ~= nil
  local list, cands = {}, {}
  for _, e in ipairs(tick.units) do
    local crew = gf.crews[e.u.vehId]
    for _, seatName in ipairs(M.SEATS) do
      local member = crew and crew[seatName]
      if member then
        local c = officerContext(gf, env, tick, e, seatName, member)
        list[#list + 1] = c
        cands[#cands + 1] = { id = c.id, group = e.u.vehId, dist = c.dist, sees = e.sees, speed = e.pose.speed,
          range = c.range, engaged = member.officer.engaged, canBear = c.shot ~= nil, mobile = c.mobile }
      end
    end
  end
  local team = F().fireTeam(cands, { size = env.settings.team })
  local rand = env.rand or math.random
  local fired = 0
  local waiting = gf.freeAt ~= nil and env.t < gf.freeAt -- cleared, but they give him a moment
  for _, c in ipairs(list) do
    local member, e = c.member, c.e
    -- a seated officer who is cleared and has the suspect in his sights rolls his window down (also while
    -- they wait: the glass going down is the warning)
    local seated = not (gf.onFoot[e.u.vehId] and gf.onFoot[e.u.vehId][c.seat])
    local win = windowOf(gf, e.u.vehId, c.seat)
    if seated and enabled and f.level >= Fo().FREE and e.sees and c.shot then
      win = openWindow(gf, env, e.u.vehId, c.seat)
    end
    -- the line check costs a few rays and box tests: only for an officer who is cleared to fire and has a
    -- shot. His aim settles from that moment on, so the first rounds are the loose ones. It settles on an
    -- open line even while a bystander is too close for a loose shot: once it is tight enough, he fires.
    local open, clear = false, false
    if enabled and f.level >= Fo().FREE and not waiting and e.sees and c.shot then
      local w = WD.weapon(c.weapon)
      local k = Mk().scale(member.aim, aimInput(env, c))
      open, clear = lineClear(gf, env, tick, c, (w and w.spreadDeg or 0.3) * k)
    end
    Mk().track(member.aim, { dt = env.dt, holding = open, ownVel = e.pose.vel, targetVel = env.pp.vel,
      los = c.los, dist = c.dist })
    local rangeRate = (member.lastDist and env.dt and env.dt > 0) and (c.dist - member.lastDist) / env.dt or 0
    member.lastDist = c.dist
    local d = F().decide(member.officer, { t = env.t, enabled = enabled,
      force = waiting and math.min(f.level, Fo().DRAWN) or f.level, reason = f.reason,
      lastThreatT = env.lastThreatT, sees = e.sees, dist = c.dist, ownSpeed = e.pose.speed,
      targetSpeed = math.sqrt(env.pp.vel.x ^ 2 + env.pp.vel.y ^ 2), rangeRate = rangeRate,
      canBear = c.shot ~= nil, mobile = c.mobile, lineClear = clear, onTeam = team[c.id] == true,
      windowDown = not seated or windowDown(win, env.t), rand = rand })
    if d.fire and fire(gf, env, tick, c, d) then fired = fired + 1 end
  end
  return fired
end

-- The pass alongside ---------------------------------------------------------------------------------------

local function sideRooms(gf, env, tick)
  if gf.rooms and env.t - gf.rooms.t < M.ROOM_S then return gf.rooms end
  local a = adapter()
  local s = tick.suspect
  local left, right = g("pog_chase_pit").sideRooms(function(from, to) return a.castRay(from, to) end,
    { pos = env.pp.pos, dir = env.pp.dir, vel = env.pp.vel }, s)
  -- traffic in the lane a unit beside the suspect would drive in closes that side too
  local speed = math.sqrt(env.pp.vel.x ^ 2 + env.pp.vel.y ^ 2)
  local ahead = math.max(M.LANE_AHEAD_MIN_M, speed * M.LANE_AHEAD_S)
  for _, o in ipairs(otherCars(gf, env, tick)) do
    if o.kind == "civilian" then
      local along, toRight = Fp().locate(s, o.center)
      local beside = math.abs(toRight) - s.width / 2 - o.width / 2 - M.LANE_CLEAR_M
      if along >= -M.LANE_BEHIND_M and along <= ahead and math.abs(toRight) <= M.LANE_LATERAL_M then
        if toRight < 0 then
          left = math.min(left or math.huge, math.max(0, beside))
        else
          right = math.min(right or math.huge, math.max(0, beside))
        end
      end
    end
  end
  gf.rooms = { t = env.t, left = left, right = right }
  return gf.rooms
end

local function updateGunner(gf, env, tick, out)
  local gs = gf.gunner
  local free = tick.force.level == Fo().FREE
  local enabled = env.settings.alongside == true and env.pursuit == true
  if not gs.id and not (enabled and free) then return end
  local rooms = sideRooms(gf, env, tick)
  local s = tick.suspect
  local units, byId = {}, {}
  for _, e in ipairs(tick.units) do
    local id = e.u.vehId
    byId[id] = e
    local along, toRight = Fp().locate(s, e.car.center)
    local crew = gf.crews[id]
    -- with other units in the chase the lead car keeps pressing and PITting; alone, it makes the pass
    -- (and finishes one it has begun when backup turns up)
    local busy = e.busy or (e.primary and #tick.units > 1 and gs.id ~= id)
    -- a unit whose driver gave up the slot (or was given another job) is off the pass
    if gs.id == id and gf.sentTo == id and e.u.applied and e.u.applied.mode ~= "holdBeside" then busy = true end
    units[#units + 1] = { id = id, along = along, lateral = -toRight, dist = dist2d(e.car.center, s.center),
      partner = crew ~= nil and crew.passenger ~= nil, busy = busy, length = e.car.length, width = e.car.width }
  end
  local slot = Fp().gunner(gs, { t = env.t, free = free, enabled = enabled, mode = env.settings.mode,
    suspect = { speed = math.sqrt(env.pp.vel.x ^ 2 + env.pp.vel.y ^ 2), length = s.length, width = s.width },
    roomLeft = rooms.left, roomRight = rooms.right, units = units })
  if not slot then return end
  local e = byId[slot.id]
  if slot.ended then
    log().info("chase", "pass alongside ended: %s", slot.ended)
    -- the chase's normal driving re-commands the unit on its next tick
    if e and gf.sentTo == slot.id and e.u.applied and e.u.applied.mode == "holdBeside" then
      e.u.applied = { mode = "gunnerEnded", t = env.t }
    end
    gf.sentTo = nil
    return
  end
  if not e then return end
  if slot.started or gf.sentTo ~= slot.id then
    local cmd = { targetId = env.playerId }
    for k, v in pairs(slot.command) do cmd[k] = v end
    if env.command and env.command(e.u, cmd) then
      gf.sentTo = slot.id
      log().info("chase", "%s pulls alongside on the %s to fire", e.callsign, slot.side)
      if env.say then env.say(e.callsign, "alongside", { unit = e.callsign }, 3) end
    end
  end
  out.contained[slot.id] = "gunner"
end

-- Officers on foot ---------------------------------------------------------------------------------------

-- Walk the officers who are out of their cars, and keep those cars where they are meanwhile.
local function officersOnFoot(gf, env, tick, out)
  local ds = gf.dismount
  if not ds or (not next(ds.out) and not next(gf.held)) then return end
  local cars, byId = {}, {}
  for _, e in ipairs(tick.units) do
    cars[e.u.vehId], byId[e.u.vehId] = { car = e.car, speed = e.pose.speed }, e
  end
  Dm().update(ds, gf, { t = env.t, target = tick.target,
    targetSpeed = math.sqrt(env.pp.vel.x ^ 2 + env.pp.vel.y ^ 2), cars = cars })
  local held = Dm().held(ds)
  for id in pairs(held) do
    local e = byId[id]
    if e then
      if not gf.held[id] and env.command then env.command(e.u, { mode = "stop" }) end
      gf.held[id] = true
      out.contained[id] = "dismounted"
    end
  end
  for id in pairs(gf.held) do
    if not held[id] then
      gf.held[id] = nil
      local e = byId[id]
      -- the chase's normal driving re-commands the unit on its next tick
      if e and e.u.applied and e.u.applied.mode == "stop" then e.u.applied = { mode = "dismountEnded", t = env.t } end
    end
  end
end

--- Test: an officer of a unit steps out to cover behind his car, or goes back to his seat when he is out.
-- opts = { vehId, pose (the unit's), seat ("driver" default), target (the suspect's position), t }.
-- Returns true and "out" | "back", or false and the reason.
function M.toggleDismount(gf, opts)
  local ds = dismount(gf)
  if not ds then return false, "pog_chase_dismount is not loaded" end
  local seatName = opts.seat or "driver"
  if Dm().isOut(ds, opts.vehId, seatName) then
    local ok, why = Dm().stepIn(ds, gf, opts.vehId, seatName)
    return ok, ok and "back" or why
  end
  if not opts.pose or not opts.target then return false, "no unit or no suspect" end
  local pool = g("pog_police_pool")
  local car = rect(opts.vehId, opts.pose, pool and pool.dimsOf and pool.dimsOf(opts.vehId))
  local ok, why = Dm().stepOut(ds, gf, opts.vehId, seatName, car, opts.target, opts.t or 0)
  return ok, ok and "out" or why
end

-- Tick -----------------------------------------------------------------------------------------------------

--- One chase tick.
--   env = { t, dt, playerId, pp = suspect pose, active (pursuit, lost or search), engaged (those or a
--     stop; default: active), pursuit,
--     heatLevel, armed (shots on the record), lastThreatT, night, targetLit, lead (callsign), dispatch,
--     vehicle (label for the radio),
--     units = { { u = the chase's unit record, callsign, pose, sees, primary,
--       busy (a box, a blockade or a PIT has it), expected (contact with the suspect is its job) }, ... },
--     others = { vehId, ... } (police cars that are not units any more: wrecks at the roadside),
--     settings = { shoot, mode, accuracy, team, freeLevel, ramForce, alongside },
--     command = function(u, cmd) -> ok, say = function(speaker, key, fields, priority),
--     offense = function(name), rand }
-- Returns { force = { level, name, reason }, contained = { [vehId] = "gunner" }, fired, rams }.
function M.update(gf, env)
  local out = { contained = {}, fired = 0, rams = 0 }
  local tick = { units = {}, police = { ids = {}, set = {} } }
  local a = adapter()
  local function own(id)
    if not tick.police.set[id] then
      tick.police.ids[#tick.police.ids + 1], tick.police.set[id] = id, true
    end
  end
  for _, e in ipairs(env.units or {}) do
    own(e.u.vehId)
    if e.pose then
      local pool = g("pog_police_pool")
      e.car = rect(e.u.vehId, e.pose, pool and pool.dimsOf and pool.dimsOf(e.u.vehId))
      tick.units[#tick.units + 1] = e
    end
  end
  for _, id in ipairs(env.others or {}) do own(id) end
  for id in pairs(gf.walkers) do own(id) end -- police rounds pass officers on foot too
  if env.pp then
    tick.suspect = rect(env.playerId, env.pp)
    local tbox = a.objectBox(env.playerId)
    tick.target = tbox and tbox.center or env.pp.pos
    out.rams = checkRams(gf, env, tick)
  end
  tick.force = stepForce(gf, env)
  out.force = tick.force
  if tick.force.level < Fo().DRAWN then closeAllWindows(gf) end -- guns away: windows up
  stepWindows(gf, env)
  if env.pp then
    officersOnFoot(gf, env, tick, out)
    out.fired = officersFire(gf, env, tick)
    updateGunner(gf, env, tick, out)
  end
  return out
end

-- Status ---------------------------------------------------------------------------------------------------

local function memberStatus(member)
  if not member then return nil end
  local o = member.officer
  return { reason = o.lastReason, shots = o.shots, rifle = o.rifle ~= nil, settle = member.aim.settle,
    last = member.lastShot and { scale = member.lastShot.scale, stance = member.lastShot.stance } or nil }
end

--- One unit's crew for status pages: { driver = { reason, shots, rifle, settle }, passenger = ... or nil }.
function M.crewStatus(gf, vehId)
  local crew = gf.crews[vehId]
  if not crew then return nil end
  local figures = 0
  for _ in pairs(crew.figures) do figures = figures + 1 end
  return { driver = memberStatus(crew.driver), passenger = memberStatus(crew.passenger), figures = figures }
end

--- For the self-test: { cars, officers, shown (officers with a figure in their seat) }. An officer who is
-- out of his car on foot counts as shown.
function M.figureStatus(gf)
  local cars, officers, shown = 0, 0, 0
  for vehId, crew in pairs(gf.crews) do
    cars = cars + 1
    for _, name in ipairs(M.SEATS) do
      if crew[name] then
        officers = officers + 1
        if crew.figures[name] or (gf.onFoot[vehId] and gf.onFoot[vehId][name]) then shown = shown + 1 end
      end
    end
  end
  return { cars = cars, officers = officers, shown = shown }
end

--- For status pages.
function M.status(gf)
  local crews = 0
  for _ in pairs(gf.crews) do crews = crews + 1 end
  local windows = 0
  for _, seats in pairs(gf.windows) do
    for _ in pairs(seats) do windows = windows + 1 end
  end
  return { force = Fo().status(gf.force), gunner = Fp().gunnerStatus(gf.gunner), shots = gf.shots,
    crews = crews, rooms = gf.rooms and { left = gf.rooms.left, right = gf.rooms.right } or nil,
    onFoot = gf.dismount and Dm().status(gf.dismount) or nil, freeAt = gf.freeAt, windowsDown = windows }
end

return M
