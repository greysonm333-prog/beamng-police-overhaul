-- pog_chase_blockade: boxes in a slow or stopped car. Engine glue around pog_chase_contain.
--
-- Every chase tick it measures the suspect (size, room to the walls around it), asks pog_chase_contain
-- who should block which end, and commands those units into their slots with the car driver's precise
-- modes (boxLead across the nose, follow at the rear bumper, holdBeside at the door, follow at a
-- distance for cover, a short straight race corridor for a unit that comes head-on). Units with a slot
-- are skipped by the chase's normal driving; when the car breaks out the chase takes them back.
--
--   local bs = pog_chase_blockade.new()                 -- per level
--   pog_chase_blockade.newChase(bs)                     -- a new pursuit
--   local roles = pog_chase_blockade.update(bs, env)    -- every tick; { [vehId] = role } (may be empty)
--
-- Engine calls (through pog_adapter): liveBox [unverified], castRay [verified, 7 us per ray]. The
-- driving itself (docs/driver.md) is unit-tested only; no in-game run yet.

local M = {}

M.dependencies = { "pog_adapter", "pog_core_log", "pog_chase_contain", "pog_police_drivers" }

M.ROOM_S = 0.5              -- s between measurements of the room around the suspect
M.ROOM_REACH_M = 8.0        -- m beyond its body that the rays look
M.ROOM_HEIGHT_M = 0.5       -- m above its position for the rays (bumper height)
M.CORRIDOR_S = 0.5          -- s between corridors for a head-on unit
M.RETRY_S = 3.0             -- s before a unit whose driver gave up in its slot is commanded again
M.DEFAULT_SIZE = { length = 4.6, width = 1.9 }

local function g(name) return rawget(_G, name) end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function Ct() return g("pog_chase_contain") end
local function drivers() return g("pog_police_drivers") end
local function pool() return g("pog_police_pool") end

--- State for one level.
function M.new()
  return { ct = Ct().new(), rooms = nil, sent = {}, roles = {} }
end

--- A new pursuit: nothing is remembered of the last one.
function M.newChase(bs)
  Ct().reset(bs.ct)
  bs.rooms, bs.sent, bs.roles = nil, {}, {}
end

-- Room (m) from the suspect's body to static geometry ahead, behind, left and right; nil = open.
local function measureRooms(bs, t, pp, size)
  if bs.rooms and t - bs.rooms.t < M.ROOM_S then
    return bs.rooms
  end
  local a = adapter()
  local l = math.sqrt(pp.dir.x ^ 2 + pp.dir.y ^ 2)
  local fx, fy = pp.dir.x / l, pp.dir.y / l
  local from = { x = pp.pos.x, y = pp.pos.y, z = (pp.pos.z or 0) + M.ROOM_HEIGHT_M }
  local function room(dx, dy, half)
    local reach = half + M.ROOM_REACH_M
    local hit = a.castRay(from, { x = from.x + dx * reach, y = from.y + dy * reach, z = from.z })
    return hit and math.max(0, hit - half) or nil
  end
  bs.rooms = { t = t, ahead = room(fx, fy, size.length / 2), behind = room(-fx, -fy, size.length / 2),
    left = room(-fy, fx, size.width / 2), right = room(fy, -fx, size.width / 2) }
  return bs.rooms
end

-- What makes two slot commands differ (a new one is sent only then).
local function signature(role)
  local c = role.command
  return table.concat({ role.slot, c.mode, tostring(c.side), tostring(c.gap), tostring(c.offset) }, "|")
end

--- Plan and command the blockade for this tick.
--   env = { t, dt, enabled, pursuit, seen, standOff, boxActive, pitActive, spun, playerId, pp = suspect pose,
--     units = { { u = the chase's unit record, pose = its pose }, ... },
--     command = function(u, cmd) -> ok, say = function(key) (radio, from the lead unit) }
-- Returns the roles by vehicle id (see pog_chase_contain); units in it are driven here.
function M.update(bs, env)
  local a, t = adapter(), env.t
  local pp = env.pp
  local size = M.DEFAULT_SIZE
  local rooms, units, byId = {}, {}, {}
  for _, e in ipairs(env.units or {}) do
    if e.u then byId[e.u.vehId] = e.u end
  end
  if pp and env.enabled and env.pursuit then
    local box = a.liveBox(env.playerId)
    if box and box.length and box.width then size = box end
    local speed = math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2)
    if speed < bs.ct.cfg.spunExitSpeed then rooms = measureRooms(bs, t, pp, size) end
    local p = pool()
    for _, e in ipairs(env.units or {}) do
      if e.u and e.pose then
        local dims = p and p.dimsOf and p.dimsOf(e.u.vehId)
        units[#units + 1] = { id = e.u.vehId, pos = e.pose.pos, dir = e.pose.dir, speed = e.pose.speed,
          length = dims and dims.length, width = dims and dims.width }
      end
    end
  end
  local plan = Ct().plan(bs.ct, {
    t = t, dt = env.dt, enabled = env.enabled, pursuit = env.pursuit, seen = env.seen, standOff = env.standOff,
    boxActive = env.boxActive, pitActive = env.pitActive, spun = env.spun,
    suspect = pp and { pos = pp.pos, dir = pp.dir, vel = pp.vel, length = size.length, width = size.width },
    roomAhead = rooms.ahead, roomBehind = rooms.behind, roomLeft = rooms.left, roomRight = rooms.right,
    units = units,
  })
  if plan.started then
    log().info("chase", "blockade: boxing it in (forward %.2f: %s)", plan.pForward, tostring(plan.why))
    env.say("blockStart")
  elseif plan.ended then
    log().info("chase", "blockade ended: %s", plan.ended)
    if plan.ended == "broke out" then env.say("boxBroken") end
    -- The chase's normal driving re-commands each unit on its next tick.
    for id in pairs(bs.roles) do
      local u = byId[id]
      if u and u.applied then u.applied = { mode = "blockEnded", t = t } end
    end
    bs.sent = {}
  end
  if plan.pinnedNow then
    log().info("chase", "blockade: pinned")
    env.say("boxPinned")
  end
  for id, role in pairs(plan.roles) do
    local u = byId[id]
    local sig = signature(role)
    local sent = bs.sent[id]
    -- A unit whose driver gave up in its slot stands still (that blocks too); it is sent in again later.
    if u and sent and u.applied.mode == "abortedController" and not sent.retryAt then
      sent.retryAt = t + M.RETRY_S
    end
    local waiting = sent and sent.retryAt and t < sent.retryAt
    if u and not waiting and (not sent or sent.sig ~= sig or u.applied.mode ~= role.command.mode) then
      local cmd = {}
      for k, v in pairs(role.command) do cmd[k] = v end
      if cmd.mode ~= "stop" and cmd.mode ~= "race" then cmd.targetId = env.playerId end
      if env.command(u, cmd) then
        if not sent or sent.slot ~= role.slot then
          log().info("chase", "blockade: unit %d takes %s", id, role.slot)
        end
        bs.sent[id] = { sig = sig, slot = role.slot, fedAt = -math.huge }
      end
    end
    sent = bs.sent[id]
    if u and sent and role.corridor and t - sent.fedAt >= M.CORRIDOR_S then
      local ok, why = drivers().setCorridor(id, role.corridor, { vEnd = 0, obstacles = {} })
      if ok then
        sent.fedAt = t
      else
        log().warn("chase", "blockade: corridor for unit %d refused: %s", id, tostring(why))
      end
    end
  end
  for id in pairs(bs.sent) do
    if not plan.roles[id] then bs.sent[id] = nil end
  end
  bs.roles = plan.roles
  return plan.roles
end

--- For status pages: pog_chase_contain.status plus the room measured around the suspect.
function M.status(bs)
  local s = Ct().status(bs.ct)
  s.rooms = bs.rooms and { ahead = bs.rooms.ahead, behind = bs.rooms.behind, left = bs.rooms.left,
    right = bs.rooms.right } or nil
  return s
end

return M
