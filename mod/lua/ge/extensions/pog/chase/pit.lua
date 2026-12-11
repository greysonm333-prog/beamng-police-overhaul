-- pog_chase_pit: when a PIT is realistic, and from which side. Pure rules plus a small measuring step.
--
-- A PIT (precision immobilisation technique) is a use of force. Officers are trained to use it only
-- when the chase is serious enough, at a speed their policy allows (roughly 35-45 mph; higher only when
-- deadly force is justified), on a stretch with room for the car to spin without hitting a wall or a
-- bystander, on a vehicle a patrol car can turn, and with another unit close enough to pin the car
-- once it has spun. The car spins towards the side the patrol car pushes from, so that side needs the
-- room; with a free choice the push comes from the right, which sends the car to the roadside and not
-- into oncoming traffic (right-hand traffic).
--
-- pog_chase_tactics still owns the moment (unit lined up behind, straight road, attempts, cooldown);
-- this module answers "may it, and from which side" and feeds it (pitEnabled, pitSide, pitMaxSpeed).
--
--   local P = pog_chase_pit
--   local ps = P.new()
--   local a = P.assess(ps, inp)            -- pure: { allowed, why, side, level, maxSpeed }
--   local a = P.update(ps, env)            -- in the game: observe (rooms, bystanders, size), then assess
--
-- inp = {
--   t, enabled,                 -- setting chase.pitEnabled and nobody else owns the unit
--   boxActive, containActive,   -- a rolling box or a blockade is running
--   violent,                    -- shots fired on record: deadly force is justified ("forced" level)
--   pursuitAge,                 -- s since the pursuit started
--   suspectSpeed,               -- m/s
--   suspectYawRate,             -- rad/s (weaving or turning: wait)
--   suspect = { length, width },
--   lateral,                    -- m, the unit's place in the suspect's frame (+ = to its left)
--   roomLeft, roomRight,        -- m of clear room beside the suspect's body over the next stretch (nil = open)
--   bystanders,                 -- vehicles a spinning car could reach (see M.bystanders)
--   bystandersClose,            -- the same, in the smaller zone that calls a running push off (nil: bystanders)
--   backupDist,                 -- m from the suspect to the closest other unit (nil = none)
--   needsBackup,                -- false: setting chase.pitNeedsBackup is off (a lone unit may PIT)
--   activeSide,                 -- "left" | "right" while this unit's PIT is running, else nil
-- }
--
-- Engine calls (through pog_adapter, in observe only): castRay [verified, static geometry only], pose
-- [verified], trafficIds [verified], liveBox [unverified]. Limits: a drop beside the road is not seen
-- (the rays are level), and the rules themselves have not run in the game yet.

local M = {}

M.dependencies = { "pog_adapter" }

M.DEFAULTS = {
  minSpeed = 8.0,            -- m/s (~18 mph): slower, the car is boxed in instead
  -- Greyson, in-game run 2026-12-09: "allow pitting up to 90 mph" (the policy limit of 45 mph never let a
  -- cop try one in a real chase). Some US agencies do PIT at such speeds.
  standardMaxSpeed = 40.3,   -- m/s (90 mph)
  forcedMaxSpeed = 45.0,     -- m/s (~100 mph): against a suspect who has been shooting
  maxLength = 6.5,           -- m: longer vehicles (trucks, buses) are not spun with a patrol car
  maxWidth = 2.4,            -- m
  swerveYawRate = 0.25,      -- rad/s: the suspect is weaving or turning harder than this
  sideRoomM = 4.0,           -- m of room beside the suspect that the patrol car and the spin need
  backupM = 200.0,           -- m: a second unit this close can pin the car after the spin
  soloAgeS = 120.0,          -- s: a pursuit this old is ended by a lone unit too
  sideHoldM = 1.0,           -- m: a unit this far to one side pushes from that side
  preferLeft = 0,            -- 1 = with a free choice push from the left (left-hand traffic maps)
}

M.LOOK_AHEAD_S = { 0, 0.75, 1.5 }   -- s ahead along the suspect's way where the room is measured
M.SIDE_REACH_M = 8.0                -- m beyond the suspect's body that the rays look
M.RAY_HEIGHT_M = 0.5                -- m above its position (bumper height)
-- Where other cars count as bystanders a spinning car could reach (setting chase.pitBystanders):
--   aheadS s of the suspect's speed ahead on its way (at least aheadMinM), behindM behind it, lateralM to a side.
-- "strict" was the only rule until 2026-12-11: at 90 mph it looked 120 m ahead across 24 m (every lane and the
-- oncoming ones), so on a road with any traffic a PIT never started or was called off mid-push (Greyson's run:
-- "loosen it"). "loose" (default) counts only a car in his lane or the next one, about a second ahead; once the
-- push is on, only a car right in front or beside him ("push") calls it off. "off" ignores traffic.
M.ZONES = {
  strict = { aheadS = 3.0, aheadMinM = 30.0, behindM = 15.0, lateralM = 12.0 },
  loose = { aheadS = 1.0, aheadMinM = 12.0, behindM = 5.0, lateralM = 5.0 },
  push = { aheadS = 0.5, aheadMinM = 8.0, behindM = 3.0, lateralM = 4.0 },
}
M.BYSTANDER_MODES = { "loose", "strict", "off" }
M.OBSERVE_S = 0.5                   -- s between measurements
M.SPUN_PIN_S = 6.0                  -- s after a spin in which the units box the car in while it still slides
M.DEFAULT_SIZE = { length = 4.6, width = 1.9 }

local function g(name) return rawget(_G, name) end
local function adapter() return g("pog_adapter") end
local function pool() return g("pog_police_pool") end

--- A new state. overrides: DEFAULTS keys.
function M.new(overrides)
  local cfg = {}
  for k, v in pairs(M.DEFAULTS) do cfg[k] = v end
  for k, v in pairs(overrides or {}) do
    if M.DEFAULTS[k] ~= nil and type(v) == "number" then cfg[k] = v end
  end
  return { cfg = cfg, last = {}, seen = nil }
end

--- A new pursuit: nothing is remembered. Keeps the configuration.
function M.reset(ps)
  ps.last, ps.seen = {}, nil
end

local function done(ps, a)
  ps.last = a
  return a
end

local function hasRoom(c, room)
  return room == nil or room >= c.sideRoomM
end

--- May a PIT start (or carry on) now, and from which side? See the header for inp.
-- Returns { allowed, why (when not allowed), side, level ("standard" | "forced"), maxSpeed (m/s) }.
function M.assess(ps, inp)
  local c = ps.cfg
  local level = inp.violent and "forced" or "standard"
  local maxSpeed = inp.violent and c.forcedMaxSpeed or c.standardMaxSpeed
  local function no(why)
    return done(ps, { allowed = false, why = why, level = level, maxSpeed = maxSpeed, side = inp.activeSide })
  end
  if not inp.enabled then return no("disabled") end
  if inp.boxActive or inp.containActive then return no("boxing") end
  local running = inp.activeSide
  local near = inp.bystanders
  if running and inp.bystandersClose ~= nil then near = inp.bystandersClose end
  if (near or 0) > 0 then return no("bystanders") end

  if running then
    -- The push is on: only what makes it dangerous calls it off (pog_chase_tactics watches the speed).
    local open
    if running == "left" then open = hasRoom(c, inp.roomLeft) else open = hasRoom(c, inp.roomRight) end
    if not open then return no("no room") end
    return done(ps, { allowed = true, side = running, level = level, maxSpeed = maxSpeed })
  end

  local size = inp.suspect or M.DEFAULT_SIZE
  if (size.length or 0) > c.maxLength or (size.width or 0) > c.maxWidth then return no("too big") end
  local v = inp.suspectSpeed or 0
  if v > maxSpeed then return no("too fast") end
  if v < c.minSpeed then return no("too slow") end
  if math.abs(inp.suspectYawRate or 0) > c.swerveYawRate then return no("swerving") end
  local backup = inp.backupDist ~= nil and inp.backupDist <= c.backupM
  local alone = not backup and inp.needsBackup ~= false
  if alone and not inp.violent and (inp.pursuitAge or 0) < c.soloAgeS then return no("no backup") end

  local left, right = hasRoom(c, inp.roomLeft), hasRoom(c, inp.roomRight)
  if not left and not right then return no("no room") end
  local side
  if left and right then
    local lateral = inp.lateral or 0
    if math.abs(lateral) >= c.sideHoldM then
      side = lateral > 0 and "left" or "right"
    else
      side = c.preferLeft == 1 and "left" or "right"
    end
  else
    side = left and "left" or "right"
  end
  return done(ps, { allowed = true, side = side, level = level, maxSpeed = maxSpeed })
end

local function heading(pose)
  local l = math.sqrt(pose.dir.x ^ 2 + pose.dir.y ^ 2)
  if l < 1e-9 then return 1, 0 end
  return pose.dir.x / l, pose.dir.y / l
end

--- Clear room (m) beside the suspect's body, left and right, over the stretch it covers in the next
-- LOOK_AHEAD_S seconds. cast(from, to) returns the distance to static geometry or nil. nil = open.
function M.sideRooms(cast, pose, size)
  local fx, fy = heading(pose)
  local speed = pose.vel and math.sqrt(pose.vel.x ^ 2 + pose.vel.y ^ 2) or 0
  local half = (size and size.width or M.DEFAULT_SIZE.width) / 2
  local reach = half + M.SIDE_REACH_M
  local z = (pose.pos.z or 0) + M.RAY_HEIGHT_M
  local left, right
  for _, s in ipairs(M.LOOK_AHEAD_S) do
    local from = { x = pose.pos.x + fx * speed * s, y = pose.pos.y + fy * speed * s, z = z }
    local hitL = cast(from, { x = from.x - fy * reach, y = from.y + fx * reach, z = z })
    local hitR = cast(from, { x = from.x + fy * reach, y = from.y - fx * reach, z = z })
    if hitL then left = math.min(left or math.huge, math.max(0, hitL - half)) end
    if hitR then right = math.min(right or math.huge, math.max(0, hitR - half)) end
  end
  return left, right
end

--- How many of `positions` ({x, y}: vehicles that are neither police nor the suspect) a spinning car
-- could reach: ahead on its way, just behind it, or beside it, within `zone` (M.ZONES entry, default strict).
function M.bystanders(pose, positions, zone)
  zone = zone or M.ZONES.strict
  local fx, fy = heading(pose)
  local speed = pose.vel and math.sqrt(pose.vel.x ^ 2 + pose.vel.y ^ 2) or 0
  local ahead = math.max(zone.aheadMinM, speed * zone.aheadS)
  local n = 0
  for _, p in ipairs(positions or {}) do
    local dx, dy = p.x - pose.pos.x, p.y - pose.pos.y
    local along, lateral = dx * fx + dy * fy, -dx * fy + dy * fx
    if along >= -zone.behindM and along <= ahead and math.abs(lateral) <= zone.lateralM then
      n = n + 1
    end
  end
  return n
end

--- Measure what assess needs from the world (every OBSERVE_S, else the last reading).
--   env = { t, pp = suspect pose, playerId, police = { vehId, ... }, bystanderMode = "loose"|"strict"|"off" }
-- Returns { t, size = { length, width }, roomLeft, roomRight, bystanders (start zone), bystandersClose (zone
-- that calls a running push off) }.
function M.observe(ps, env)
  local seen = ps.seen
  if seen and env.t - seen.t < M.OBSERVE_S then
    return seen
  end
  local a, p = adapter(), pool()
  local police = {}
  for _, id in ipairs(env.police or {}) do police[id] = true end
  local others = {}
  for _, id in ipairs(a.trafficIds()) do
    if id ~= env.playerId and not police[id] and not (p and p.isPoolVehicle(id)) then
      local pose = a.pose(id)
      if pose and pose.valid then others[#others + 1] = pose.pos end
    end
  end
  local size = a.liveBox(env.playerId)
  if not (size and size.length and size.width) then size = M.DEFAULT_SIZE end
  local left, right = M.sideRooms(a.castRay, env.pp, size)
  local mode = env.bystanderMode
  if not M.ZONES[mode] and mode ~= "off" then mode = "loose" end
  local startN, closeN = 0, 0
  if mode ~= "off" then
    startN = M.bystanders(env.pp, others, M.ZONES[mode])
    closeN = M.bystanders(env.pp, others, mode == "strict" and M.ZONES.strict or M.ZONES.push)
  end
  ps.seen = { t = env.t, size = size, roomLeft = left, roomRight = right, bystanders = startN,
    bystandersClose = closeN, mode = mode }
  return ps.seen
end

--- Measure and assess in one step (what the chase calls every tick for the unit that may PIT).
--   env = observe's env plus assess's inp without suspect, suspectSpeed, rooms and bystanders.
function M.update(ps, env)
  local seen = M.observe(ps, env)
  local pp = env.pp
  return M.assess(ps, {
    t = env.t, enabled = env.enabled, boxActive = env.boxActive, containActive = env.containActive,
    violent = env.violent, pursuitAge = env.pursuitAge, suspectYawRate = env.suspectYawRate,
    suspectSpeed = math.sqrt(pp.vel.x ^ 2 + pp.vel.y ^ 2), suspect = seen.size, lateral = env.lateral,
    roomLeft = seen.roomLeft, roomRight = seen.roomRight, bystanders = seen.bystanders,
    bystandersClose = seen.bystandersClose, backupDist = env.backupDist, needsBackup = env.needsBackup,
    activeSide = env.activeSide,
  })
end

--- Status for logs and pogStatus: the last assessment and the last measurement.
function M.status(ps)
  local a, seen = ps.last, ps.seen
  return { allowed = a.allowed, why = a.why, side = a.side, level = a.level, maxSpeed = a.maxSpeed,
    roomLeft = seen and seen.roomLeft, roomRight = seen and seen.roomRight,
    bystanders = seen and seen.bystanders }
end

local MPS_TO_MPH = 2.23694

-- Contact log -------------------------------------------------------------------------------------
-- Greyson 2026-12-11: "log the contact speed and angle of every attempt and tune from real spins, not
-- simulation". At the first touch of a PIT: speeds, the angle of the unit's nose to the suspect, how fast it
-- pushes sideways, where on the suspect's side; then how the suspect turned over the next CONTACT_WATCH_S.

M.CONTACT_TOUCH_M = 0.35   -- m: the unit's nose this close to the suspect's side counts as touching
M.CONTACT_WATCH_S = 2.5    -- s the suspect is watched after the touch

function M.contactNew()
  return { rec = nil, last = nil, count = 0 }
end

local function headingOf(d) return math.atan2(d.y, d.x) end
local function wrapPi(a) return (a + math.pi) % (2 * math.pi) - math.pi end

--- Feed every chase tick while a PIT runs and for a while after.
--   inp = { t, active (the PIT is on), unitNose = {x,y} (front bumper centre), unitDir, unitVel,
--     suspect = { center = {x,y}, dir, vel, length, width }, suspectYawRate (rad/s) }
-- Returns the finished record (once, CONTACT_WATCH_S after the touch) or nil.
function M.contactTrack(cs, inp)
  local rec = cs.rec
  if not rec then
    if not inp.active or not inp.suspect then return nil end
    local sp = inp.suspect
    local fx, fy = heading(sp)
    local dx, dy = inp.unitNose.x - sp.center.x, inp.unitNose.y - sp.center.y
    local s, y = dx * fx + dy * fy, -dx * fy + dy * fx -- along the suspect, left of it
    local halfL, halfW = (sp.length or M.DEFAULT_SIZE.length) / 2, (sp.width or M.DEFAULT_SIZE.width) / 2
    if math.abs(s) > halfL + M.CONTACT_TOUCH_M or math.abs(y) > halfW + M.CONTACT_TOUCH_M then return nil end
    local side = y >= 0 and 1 or -1
    local rvx, rvy = inp.unitVel.x - sp.vel.x, inp.unitVel.y - sp.vel.y
    local into = -side * (-rvx * fy + rvy * fx) -- m/s towards the suspect's centre line
    local rel = wrapPi(headingOf(inp.unitDir) - headingOf(sp.dir))
    cs.rec = {
      t = inp.t, unitSpeed = math.sqrt(inp.unitVel.x ^ 2 + inp.unitVel.y ^ 2),
      suspectSpeed = math.sqrt(sp.vel.x ^ 2 + sp.vel.y ^ 2),
      noseInDeg = math.deg(-side * rel), -- + = nose turned in towards the suspect
      intoMps = into, fromRearM = s + halfL, side = side > 0 and "left" or "right",
      h0 = headingOf(sp.dir), yawPeak = 0, turned = 0,
    }
    return nil
  end
  rec.yawPeak = math.max(rec.yawPeak, math.abs(inp.suspectYawRate or 0))
  if inp.suspect then rec.turned = math.max(rec.turned, math.abs(wrapPi(headingOf(inp.suspect.dir) - rec.h0))) end
  if inp.t - rec.t >= M.CONTACT_WATCH_S - 1e-9 then
    cs.rec, cs.last, cs.count = nil, rec, cs.count + 1
    return rec
  end
  return nil
end

--- One log line for a contact record.
function M.contactLine(rec)
  return string.format("PIT contact: unit %.0f mph, suspect %.0f mph, nose %.0f deg %s, pushing %.1f m/s "
    .. "sideways, %.1f m from the rear bumper on the %s; then yaw up to %.0f deg/s, turned %.0f deg in %.1f s",
    rec.unitSpeed * MPS_TO_MPH, rec.suspectSpeed * MPS_TO_MPH, math.abs(rec.noseInDeg),
    rec.noseInDeg >= 0 and "in" or "out", rec.intoMps, rec.fromRearM, rec.side, math.deg(rec.yawPeak),
    math.deg(rec.turned), M.CONTACT_WATCH_S)
end

--- One line for the log about how a PIT ended, for reading a run afterwards.
--   result = pog_chase_tactics' pitEnded ("spun", "pushed", "alignTimeout", or why it was called off)
--   tel    = the unit's driver telemetry (gapError: + = it must move forward to its place beside the rear
--            quarter; lateralError: + = it must move left), optional
function M.report(result, unitSpeed, suspectSpeed, tel)
  local line = string.format("PIT ended (%s): unit %.0f mph, suspect %.0f mph", tostring(result),
    (unitSpeed or 0) * MPS_TO_MPH, (suspectSpeed or 0) * MPS_TO_MPH)
  if tel and tel.gapError and tel.lateralError then
    line = line .. string.format(", %.1f m %s its place along, %.1f m %s of it", math.abs(tel.gapError),
      tel.gapError >= 0 and "short of" or "past", math.abs(tel.lateralError),
      tel.lateralError >= 0 and "right" or "left")
  end
  return line
end

return M
