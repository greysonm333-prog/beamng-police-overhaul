-- pog_chase_firepos: where an officer fires from, whether he has an angle, whether the line is safe, and
-- when a unit pulls alongside to shoot. Pure geometry seen from above, no engine calls.
--
-- Greyson's pick (2026-12-10): a passenger-side shooter pulls alongside, cops at a stop fire from behind
-- their cars, and they hold fire when civilians or other cops are in the line.
--
-- Every police car has a driver (left seat) and may have a partner (right seat). Where each one can fire:
--
--   car moving   the driver drives (he fires only in fire mode "action": one hand out of his window, to his
--                own side). The partner fires out of the right window at anything on his side that the car's
--                own body does not hide, up to REAR_LIMIT_DEG behind; nearly straight ahead he has to lean
--                out, which is a worse hold ("lean").
--   car stopped  both stand in their open doors: their own side all the way round to REAR_LIMIT_DEG, and
--                across the hood up to HOOD_CROSS_DEG past the nose ("door", braced on the door frame).
--   on foot      an officer who has stepped out fires from cover: behind the engine block on the side of
--                the car away from the suspect, over the hood ("cover", the best hold). When the suspect is
--                straight ahead or behind there is no far side: he stays behind his own open door.
--
--   local Fp = pog_chase_firepos
--   local car = { center = {x, y, z}, dir = {x, y}, length, width }
--   local shot = Fp.shot("passenger", car, targetPos, { moving = true, mode = "realistic" })
--   -- shot = { muzzle = {x, y, z}, stance = "window", factor = 1.0, bearing } or nil, "no angle"
--   local ok, why, id = Fp.lineSafe(muzzle, targetPos, sigmaDeg, others, ownCarId)
--   local slot = Fp.gunner(gs, inp)    -- the unit that pulls alongside to fire, or nil
--   local path = Fp.route(doorPos, Fp.cover(car, targetPos, "driver").pos, car)   -- on foot round the car

local M = {}

M.SEATS = { driver = -1, passenger = 1 }   -- side of the car: -1 left, +1 right (left-hand drive)
M.STANCE = { cover = 0.8, door = 0.9, window = 1.0, lean = 1.5, driving = 1.6 } -- spread factors
M.SEAT_FWD_M = 0.15        -- m ahead of the car's centre: the front seats' windows
M.ARM_OUT_M = -0.1         -- m from the car's widest point (its mirrors): the gun at the window opening.
                           -- In game the rounds started in the air beside the car (0.25 m past the mirrors,
                           -- 0.45 m and a metre ahead when stopped): police rounds pass the own car anyway
M.LEAN_OUT_M = 0.25        -- m beyond the car's widest point: the partner leaning out to fire ahead
M.WINDOW_UP_M = 0.35       -- m above the car's centre (window height)
M.DOOR_FWD_M = 0.9         -- m ahead of the centre: standing in the open door, at the hinge
M.DOOR_OUT_M = 0.45        -- m beyond the car's side
M.DOOR_UP_M = 0.75         -- m above the centre: over the door top and the roof line
M.COVER_FWD = 0.55         -- fraction of half the length ahead of the centre: behind the engine block
M.COVER_OUT_M = 0.45       -- m beyond the car's side
M.COVER_UP_M = 0.6         -- m above the centre: over the hood
M.REAR_LIMIT_DEG = 150     -- an officer cannot turn further back than this from the nose
M.LEAN_DEG = 25            -- closer to straight ahead than this, the partner leans out of the window
M.DRIVER_MIN_DEG = 25      -- a driving officer cannot fire closer to straight ahead than this
M.HOOD_CROSS_DEG = 40      -- standing in the door: this far past the nose across the hood
M.OWN_SHRINK_M = 0.2       -- the own-car test uses a slightly smaller body (mirrors, rounded corners)
M.AHEAD_HALF_M = 0.5       -- a suspect within this of the car's centre line (plus half its width) is
                           -- "straight ahead": no far side to take cover on
M.ROUTE_CLEAR_M = 0.55     -- m an officer on foot keeps from the car's body when he walks round it
M.ROUTE_CUT = 0.5          -- share of that he may cut (corners, stepping out of the door)
-- Line safety
M.POLICE_MARGIN_M = 0.4    -- m around a police car that a line must clear
M.CIVILIAN_MARGIN_M = 1.2  -- m around a bystander's car
M.BACKDROP_M = 25          -- m past the target in which a bystander is in the backdrop
M.SAFE_SIGMAS = 2.0        -- a bystander's margin grows with distance by this many sigmas of the spread ...
M.WANDER_MAX_M = 3.0       -- ... up to this much
-- Pulling alongside
M.GUNNER = {
  minSpeed = 4.0,          -- m/s: slower, the units block the car in instead
  maxSpeed = 24.0,         -- m/s (54 mph): faster, the car beside cannot hold the slot
  dropSpeed = 2.0,         -- m/s: a pass in progress ends below this ...
  abortSpeed = 28.0,       -- ... or above this
  rangeM = 50.0,           -- m: a unit this close may take the slot
  aheadM = 8.0,            -- m: ... unless it is further ahead of the suspect than this
  sideRoomM = 1.2,         -- m of room beside the suspect on top of the unit's width and the gap
  gapM = 1.6,              -- m between the two cars' sides (a clear shot, no contact)
  targetFraction = 0.35,   -- the shooter sits level with this point of the suspect (from its rear bumper)
  seatBack = 0.45,         -- the front seats are this fraction of the unit's length behind its front bumper
  holdS = 12.0,            -- s in the slot before the unit drops back (a pass, not an escort)
  closeS = 15.0,           -- s to reach the slot before giving up
  cooldownS = 10.0,        -- s between two passes
  inSlotAlongM = 2.5,      -- m: the unit is in the slot within this along ...
  inSlotLateralM = 1.5,    -- ... and this across
  defaultLength = 5.0, defaultWidth = 2.0,
}

local function unit2(x, y)
  local l = math.sqrt(x * x + y * y)
  if l < 1e-6 then return 0, 1 end
  return x / l, y / l
end

--- Target in the car's frame: metres ahead of its centre, metres to its right, and the bearing in degrees
-- from the nose (+ to the right, -180..180).
function M.locate(car, target)
  local fx, fy = unit2(car.dir.x, car.dir.y)
  local dx, dy = target.x - car.center.x, target.y - car.center.y
  local ahead, right = dx * fx + dy * fy, dx * fy - dy * fx
  return ahead, right, math.deg(math.atan2(right, ahead))
end

-- A point in the car's frame (m ahead, m right, m up from the centre) in the world.
local function at(car, ahead, right, up)
  local fx, fy = unit2(car.dir.x, car.dir.y)
  return { x = car.center.x + fx * ahead + fy * right, y = car.center.y + fy * ahead - fx * right,
    z = (car.center.z or 0) + up }
end

--- Whether the segment a -> b passes through a rectangle (centre, dir, length, width) grown by margin m.
-- Returns true and the fraction of the segment where it enters.
function M.segmentHits(a, b, rect, margin)
  local fx, fy = unit2(rect.dir.x, rect.dir.y)
  local c = rect.center or rect.pos
  local function loc(p)
    local dx, dy = p.x - c.x, p.y - c.y
    return dx * fx + dy * fy, dx * fy - dy * fx
  end
  local a1, a2 = loc(a)
  local b1, b2 = loc(b)
  local h1, h2 = rect.length / 2 + (margin or 0), rect.width / 2 + (margin or 0)
  if h1 <= 0 or h2 <= 0 then return false end
  local t0, t1 = 0, 1
  for _, s in ipairs({ { a1, b1 - a1, h1 }, { a2, b2 - a2, h2 } }) do
    local p, d, h = s[1], s[2], s[3]
    if math.abs(d) < 1e-9 then
      if p < -h or p > h then return false end
    else
      local e0, e1 = (-h - p) / d, (h - p) / d
      if e0 > e1 then e0, e1 = e1, e0 end
      t0, t1 = math.max(t0, e0), math.min(t1, e1)
      if t0 > t1 then return false end
    end
  end
  return true, t0
end

--- Where an officer stands when he steps out of his door (on the ground plane of the car's centre):
-- { pos, side (-1 left, +1 right) }, or nil for a seat that is not a front seat.
function M.door(car, seat)
  local side = M.SEATS[seat]
  if not side then return nil end
  return { pos = at(car, M.SEAT_FWD_M, side * (car.width / 2 + M.DOOR_OUT_M), 0), side = side }
end

--- Where an officer who has stepped out takes cover behind his car, for a suspect at `target`:
-- { pos (where he stands, on the ground plane of the car's centre), muzzle, stance, side (-1 left, +1 right) }.
-- seat: his own seat ("driver" | "passenger"), used when the suspect is straight ahead or behind.
function M.cover(car, target, seat)
  local _, right = M.locate(car, target)
  local side
  local stance = "cover"
  if math.abs(right) <= car.width / 2 + M.AHEAD_HALF_M then
    side, stance = M.SEATS[seat] or -1, "door" -- no far side: behind his own open door
    local pos = at(car, M.DOOR_FWD_M, side * (car.width / 2 + M.DOOR_OUT_M), 0)
    local out = side * (car.width / 2 + M.DOOR_OUT_M)
    return { pos = pos, muzzle = at(car, M.DOOR_FWD_M, out, M.DOOR_UP_M), stance = stance,
      factor = M.STANCE[stance], side = side }
  end
  side = right > 0 and -1 or 1 -- the side away from the suspect
  local ahead = M.COVER_FWD * car.length / 2
  local out = side * (car.width / 2 + M.COVER_OUT_M)
  return { pos = at(car, ahead, out, 0), muzzle = at(car, ahead, out, M.COVER_UP_M), stance = stance,
    factor = M.STANCE[stance], side = side }
end

--- The shot an officer in `seat` has at `target`, or nil and "no angle".
-- opts = { moving (the car is driving), mode ("realistic" | "action"), onFoot (he has stepped out) }.
-- Returns { muzzle, stance, factor (spread factor of the hold), bearing (deg from the nose, + right) }.
function M.shot(seat, car, target, opts)
  opts = opts or {}
  local side = M.SEATS[seat]
  if not side then return nil, "no seat" end
  local _, _, bearing = M.locate(car, target)
  if opts.onFoot then
    local c = M.cover(car, target, seat)
    return { muzzle = c.muzzle, stance = c.stance, factor = c.factor, bearing = bearing, pos = c.pos }
  end
  local own = bearing * side          -- + on the officer's own side of the car
  local off = math.abs(bearing)
  if off > M.REAR_LIMIT_DEG then return nil, "no angle" end
  if not opts.moving then
    if own < -M.HOOD_CROSS_DEG then return nil, "no angle" end
    -- stopped, he braces on his door, but he is still in his seat: the round leaves his window
    -- (standing in the open door is M.cover's, for an officer who has stepped out)
    return { muzzle = at(car, M.SEAT_FWD_M, side * (car.width / 2 + M.ARM_OUT_M), M.WINDOW_UP_M),
      stance = "door", factor = M.STANCE.door, bearing = bearing }
  end
  local stance
  if seat == "driver" then
    if opts.mode ~= "action" or own < M.DRIVER_MIN_DEG then return nil, "no angle" end
    stance = "driving"
  else
    stance = own < M.LEAN_DEG and "lean" or "window"
  end
  local muzzle = at(car, M.SEAT_FWD_M, side * (car.width / 2 + (stance == "lean" and M.LEAN_OUT_M or M.ARM_OUT_M)),
    M.WINDOW_UP_M)
  -- out of a window: the car's own body must not be in the way
  local body = { center = car.center, dir = car.dir, length = car.length - 2 * M.OWN_SHRINK_M,
    width = car.width - 2 * M.OWN_SHRINK_M }
  if M.segmentHits(muzzle, target, body, 0) then return nil, "no angle" end
  return { muzzle = muzzle, stance = stance, factor = M.STANCE[stance], bearing = bearing }
end

--- Whether a shot from `from` at `to` endangers nobody. sigmaDeg: the shot's spread (1 sigma).
-- others = { { id, kind = "police" | "civilian", center, dir, length, width }, ... } (not the target; the
-- shooter's own car is skipped by its id, skipId). A police car blocks where the line runs through or close
-- past it on the way to the target; a bystander's car also blocks in the backdrop, BACKDROP_M past the
-- target, and the margin around it grows with its distance, because a loose shot wanders further.
-- Returns true, or false, the reason ("officer in line" | "bystander in line" | "bystander behind") and the
-- id of the car in the way.
function M.lineSafe(from, to, sigmaDeg, others, skipId)
  local dx, dy = to.x - from.x, to.y - from.y
  local len = math.sqrt(dx * dx + dy * dy)
  if len < 1e-3 then return false, "too close" end
  local ux, uy = dx / len, dy / len
  local past = { x = to.x + ux * M.BACKDROP_M, y = to.y + uy * M.BACKDROP_M }
  local wander = math.tan(math.rad(M.SAFE_SIGMAS * math.max(0, sigmaDeg or 0)))
  for _, o in ipairs(others or {}) do
    if skipId == nil or o.id ~= skipId then
      local c = o.center or o.pos
      local d = math.sqrt((c.x - from.x) ^ 2 + (c.y - from.y) ^ 2)
      local police = o.kind == "police"
      -- police rounds pass police cars (pog_weapons_main ignoreIds): a colleague's car blocks only where
      -- the line itself runs through it, or the cars of a box could never fire
      local margin = police and M.POLICE_MARGIN_M
        or M.CIVILIAN_MARGIN_M + math.min(M.WANDER_MAX_M, d * wander)
      if M.segmentHits(from, to, o, margin) then
        return false, police and "officer in line" or "bystander in line", o.id
      end
      if not police and M.segmentHits(to, past, o, margin) then
        return false, "bystander behind", o.id
      end
    end
  end
  return true
end

--- The way on foot from `from` to `to` around a car: the points to walk to in order, ending with `to`.
-- The path keeps `clearance` m (default ROUTE_CLEAR_M) from the car's body and takes the shorter way round
-- (nose or tail). Returns the list and its length in metres; a start or end inside the kept-clear zone is
-- allowed (an officer stepping out of the door starts there).
function M.route(from, to, car, clearance)
  clearance = clearance or M.ROUTE_CLEAR_M
  local h1, h2 = car.length / 2 + clearance, car.width / 2 + clearance
  local nodes = { { x = from.x, y = from.y }, { x = to.x, y = to.y } }
  for _, c in ipairs({ { h1, h2 }, { h1, -h2 }, { -h1, -h2 }, { -h1, h2 } }) do
    local p = at(car, c[1], c[2], 0)
    nodes[#nodes + 1] = { x = p.x, y = p.y }
  end
  -- a leg is walkable when it does not cut through the body itself (a little inside the kept-clear zone)
  local body = { center = car.center, dir = car.dir, length = car.length, width = car.width }
  local function open(a, b) return not M.segmentHits(a, b, body, clearance * M.ROUTE_CUT) end
  local function len(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end
  local dist, prev, done = { 0 }, {}, {}
  for i = 2, #nodes do dist[i] = math.huge end
  for _ = 1, #nodes do
    local u
    for i = 1, #nodes do
      if not done[i] and (not u or dist[i] < dist[u]) then u = i end
    end
    if not u or dist[u] == math.huge then break end
    done[u] = true
    for v = 1, #nodes do
      if not done[v] and open(nodes[u], nodes[v]) then
        local d = dist[u] + len(nodes[u], nodes[v])
        if d < dist[v] then dist[v], prev[v] = d, u end
      end
    end
  end
  if dist[2] == math.huge then return { { x = to.x, y = to.y } }, len(from, to) end
  local path, i = {}, 2
  while i and i ~= 1 do
    table.insert(path, 1, nodes[i])
    i = prev[i]
  end
  return path, dist[2]
end

-- Pulling alongside ---------------------------------------------------------------------------------------

--- A new gunner state (one per chase).
function M.newGunner()
  return { id = nil, side = nil, since = nil, inSlotSince = nil, readyAt = -math.huge, passes = 0 }
end

--- Forget the pass (a new chase).
function M.resetGunner(gs)
  gs.id, gs.side, gs.since, gs.inSlotSince, gs.readyAt, gs.passes = nil, nil, nil, nil, -math.huge, 0
end

local function sideFor(g, inp, unit)
  local need = (unit.width or g.defaultWidth) + g.gapM + g.sideRoomM
  local function open(room) return room == nil or room >= need end
  -- the shooter's window has to face the suspect: the partner's (right) from the suspect's left; the
  -- driver's (left) from its right, which only counts when officers may fire while driving
  if unit.partner and open(inp.roomLeft) then return "left" end
  if inp.mode == "action" and open(inp.roomRight) then return "right" end
  return nil
end

-- The slot command for a unit beside a suspect (pog_police_drivers holdBeside).
local function slotCommand(g, inp, unit, side)
  local s = inp.suspect
  local along = g.targetFraction * (s.length or 4.6) + g.seatBack * (unit.length or g.defaultLength)
  return { mode = "holdBeside", side = side, along = along, gap = g.gapM }
end

--- The unit that pulls alongside the suspect to fire, for this tick.
-- inp = { t, free (officers are cleared to fire), enabled, mode ("realistic" | "action"),
--   suspect = { speed, length, width }, roomLeft, roomRight (m of open road beside the suspect; nil = open),
--   units = { { id, along, lateral (m in the suspect's frame, + ahead / + left), dist, partner (a second
--     officer rides along), busy (a box, a blockade or a PIT has it), length, width }, ... } }.
-- Returns nil, or { id, side, command, inSlot, started, ended (reason, on the tick the pass ends) }.
function M.gunner(gs, inp)
  local g = M.GUNNER
  local t = inp.t
  local speed = inp.suspect and inp.suspect.speed or 0
  local byId = {}
  for _, u in ipairs(inp.units or {}) do byId[u.id] = u end
  local function stop(reason)
    local out = { id = gs.id, ended = reason }
    gs.id, gs.side, gs.since, gs.inSlotSince = nil, nil, nil, nil
    gs.readyAt = t + g.cooldownS
    return out
  end
  if gs.id then
    local u = byId[gs.id]
    if not inp.enabled or not inp.free then return stop("hold fire") end
    if not u or u.busy then return stop("unit taken") end
    if speed < g.dropSpeed then return stop("stopped") end
    if speed > g.abortSpeed then return stop("too fast") end
    if sideFor(g, inp, u) ~= gs.side then return stop("no room") end
    local sign = gs.side == "left" and 1 or -1
    local cmd = slotCommand(g, inp, u, gs.side)
    local offset = ((inp.suspect.width or 1.9) + (u.width or g.defaultWidth)) / 2 + g.gapM
    -- the unit's centre when its front bumper is at the slot
    local centreAlong = cmd.along - (inp.suspect.length or 4.6) / 2 - (u.length or g.defaultLength) / 2
    local inSlot = math.abs(u.along - centreAlong) <= g.inSlotAlongM
      and math.abs(u.lateral - sign * offset) <= g.inSlotLateralM
    if inSlot then
      gs.inSlotSince = gs.inSlotSince or t
      if t - gs.inSlotSince >= g.holdS then return stop("pass done") end
    else
      gs.inSlotSince = nil
      if t - gs.since >= g.closeS then return stop("could not close") end
    end
    return { id = gs.id, side = gs.side, command = cmd, inSlot = inSlot }
  end
  if not inp.enabled or not inp.free or t < gs.readyAt then return nil end
  if speed < g.minSpeed or speed > g.maxSpeed then return nil end
  local best, bestSide
  for _, u in ipairs(inp.units or {}) do
    if not u.busy and (u.dist or math.huge) <= g.rangeM and (u.along or 0) <= g.aheadM then
      local side = sideFor(g, inp, u)
      if side and (not best or u.dist < best.dist) then best, bestSide = u, side end
    end
  end
  if not best then return nil end
  gs.id, gs.side, gs.since, gs.inSlotSince = best.id, bestSide, t, nil
  gs.passes = gs.passes + 1
  return { id = best.id, side = bestSide, command = slotCommand(g, inp, best, bestSide), inSlot = false,
    started = true }
end

--- For status pages.
function M.gunnerStatus(gs)
  return { id = gs.id, side = gs.side, passes = gs.passes, inSlot = gs.inSlotSince ~= nil }
end

return M
