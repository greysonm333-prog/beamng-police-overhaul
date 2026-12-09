-- pog_chase_contain: boxing in a slow or stopped car without ramming it. Pure logic.
--
-- Real officers contain a car that has stopped or is crawling: one car across its nose, one at its
-- rear bumper, one against the driver's door, the rest in cover behind. They block the way it is about
-- to go and they arrive slowly (a touch at most), because a rammed door hurts people and wrecks both
-- cars. A suspect who has been shooting is boxed in the same way (the units that pin it return fire, see
-- pog_chase_shooting) unless the officers stand off (cautious armed response): then everyone holds cover
-- well back and nobody goes to the bumpers.
--
--   local Ct = pog_chase_contain
--   local ct = Ct.new()
--   local plan = Ct.plan(ct, inp)   -- every chase tick
--
-- inp = {
--   t, dt,
--   enabled, pursuit, seen,        -- setting on, the brain is in a pursuit, a unit sees the suspect
--   standOff,                      -- officers keep their distance from a shooter: cover only
--   boxActive, pitActive,          -- a rolling box or a PIT is running (they own the units meanwhile)
--   spun,                          -- a PIT has just spun the car: box it in while it is still sliding
--   suspect = { pos, dir, vel, length, width },
--   roomAhead, roomBehind, roomLeft, roomRight,   -- m from its body to a wall (nil = open)
--   units = { { id, pos, dir, speed, length, width }, ... },   -- every police car in the chase
-- }
--
-- plan = {
--   active, started, ended (reason),
--   pForward (0..1: it will drive forward rather than back), escape ("front" | "rear": the end to block first),
--   pinned (both ends blocked and the car at rest), pinnedNow (true on the tick it became pinned),
--   roles = { [unitId] = { slot, command, corridor } },
-- }
--   slot     "front"  round the car and across its nose (driver mode boxLead, see docs/driver.md)
--            "rear"   up to its rear bumper
--            "left" / "right"   beside it, front bumpers level (its door will not open)
--            "nose"   a unit that comes head-on: nose to nose (a short straight corridor, then stop)
--            "cover"  behind it at a distance, off to one side
--            "hold"   stop where it is (it would otherwise drive into the car's side)
--   command  the driver command for that slot, without targetId
--   corridor flat corridor for a "nose" approach (pog_police_drivers.setCorridor), else nil
-- Units without a role keep their normal chase driving (too far away, or facing the wrong way).

local M = {}

M.SLOTS = { front = true, rear = true, left = true, right = true, nose = true, cover = true, hold = true }

M.DEFAULTS = {
  enterSpeed = 2.5,          -- m/s: a suspect slower than this ...
  minSlowS = 0.5,            -- ... for this long gets boxed in
  exitSpeed = 6.0,           -- m/s: faster than this it has broken out
  spunEnterSpeed = 9.0,      -- m/s: a car a PIT has just spun is boxed in at once below this (still sliding)
  spunExitSpeed = 10.0,      -- m/s: ... and has broken out only above this
  rangeM = 60.0,             -- m: units this close take part
  -- which way it will go
  moveSpeed = 0.7,           -- m/s along its heading that counts as rolling
  pMoving = 0.9,             -- it keeps going the way it rolls
  pStanding = 0.62,          -- a standing car drives off forwards more often than not
  pAfterReverse = 0.78,      -- it has just backed up (to make room): forward comes next
  moveMemoryS = 8.0,         -- s that "it has just backed up" is remembered
  awayFromPolice = 0.15,     -- more likely forward with police only behind ...
  towardPolice = 0.25,       -- ... less likely with police only ahead
  tightRoomM = 2.5,          -- m: less room than this at an end and it cannot go that way
  blockNearM = 7.0,          -- m: a police car this close in its lane blocks that end
  blockLateralM = 2.2,       -- m: ... centre this near the suspect's axis (a car across the nose stands off-centre)
  -- slots
  endGapM = 2.0,             -- m between bumpers at the front and rear slots (the driver routes no closer)
  closing = 2.5,             -- m/s: fastest approach to a slot at the car (a touch at most, never a ram)
  sideRoomM = 3.2,           -- m of room a side needs for a police car beside the suspect
  sideAlongM = 0.3,          -- m: a side unit's front bumper this far past the suspect's
  onSideM = 0.8,             -- m off the suspect's axis from which a unit passes on the side it is on
  pullOutM = 8.0,            -- m behind the suspect's rear bumper a unit in its lane needs to pull out round it
  passCostM = 3.0,           -- m: extra cost of going round the car compared with driving straight to a slot
  aheadReachM = 8.0,         -- m past the slot beyond which a unit ahead of the car is too far to block it
  stickM = 6.0,              -- m: a unit keeps its slot unless another is this much better placed
  noseBonusM = 5.0,          -- m: a head-on unit is preferred for the front (no pass needed)
  noseGapM = 2.5,            -- m between the bumpers, nose to nose
  noseNearM = 7.5,           -- m of bumper gap inside which a head-on unit just stops
  noseSpeed = 6.0,           -- m/s: fastest a head-on unit drives its last stretch
  noseRoomM = 2.5,           -- m of room each side on that stretch
  noseBackM = 6.0,           -- m the corridor starts behind the unit
  stopMarginM = 2.0,         -- m: the race driver stops this far before the end of its corridor
  noseLateralM = 6.0,        -- m off the suspect's axis within which a head-on unit can block its nose
  coverGapM = 12.0,          -- m behind the rear bumper for a cover unit
  coverOffsetM = 2.2,        -- m to the side (sees past the car in front)
  coverClosing = 4.0,        -- m/s
  violentGapM = 22.0,        -- m: cover distance from an armed suspect when standing off
  violentOffsetM = 3.0,      -- m between cover units side by side
  holdNearM = 20.0,          -- m: a unit crossing the suspect's side this close stops where it is
  violentHoldM = 40.0,       -- m: ... from an armed suspect
  brakeDecel = 6.0,          -- m/s^2 a unit can count on to slow down for its slot
  brakeMarginM = 1.0,        -- m to spare after that braking
  alignedCos = 0.5,          -- heading within 60 degrees of the suspect's (or of the opposite) counts as in line
  -- pinned
  pinnedSpeed = 1.0,         -- m/s
  pinnedHoldS = 1.5,         -- s at rest with both ends blocked
}

--- A new state. overrides: DEFAULTS keys.
function M.new(overrides)
  local cfg = {}
  for k, v in pairs(M.DEFAULTS) do cfg[k] = v end
  for k, v in pairs(overrides or {}) do
    if M.DEFAULTS[k] ~= nil and type(v) == "number" then cfg[k] = v end
  end
  return { cfg = cfg, active = false, slowFor = 0, slots = {}, pinned = false, pinnedFor = 0,
    lastMove = nil, lastMoveT = -math.huge, lastEscape = nil, pForward = cfg.pStanding, escape = "front" }
end

--- Forget the chase (a new one starts from scratch). Keeps the configuration.
function M.reset(ct)
  local fresh = M.new()
  fresh.cfg = ct.cfg
  for k in pairs(ct) do ct[k] = nil end
  for k, v in pairs(fresh) do ct[k] = v end
end

local function unit2(x, y)
  local l = math.sqrt(x * x + y * y)
  if l < 1e-9 then return 1, 0 end
  return x / l, y / l
end

--- Where a unit is in the suspect's frame: along (m, centre to centre, + ahead), lateral (m, + left) and
-- the cosine between the two headings (1 same way, -1 head-on).
function M.frame(suspect, unit)
  local fx, fy = unit2(suspect.dir.x, suspect.dir.y)
  local dx, dy = unit.pos.x - suspect.pos.x, unit.pos.y - suspect.pos.y
  local ux, uy = unit2(unit.dir.x, unit.dir.y)
  return dx * fx + dy * fy, -dx * fy + dy * fx, ux * fx + uy * fy
end

--- How likely the car drives forward rather than back (0..1), and why.
-- inp = { t, vAlong (m/s along its heading), roomAhead, roomBehind (m, nil = open),
--   unitsAhead, unitsBehind (police cars near it) }. Remembers the last movement in ct.
function M.predict(ct, inp)
  local c = ct.cfg
  local v = inp.vAlong or 0
  local p, why
  if v > c.moveSpeed then
    ct.lastMove, ct.lastMoveT = "forward", inp.t
    p, why = c.pMoving, "rolling forward"
  elseif v < -c.moveSpeed then
    ct.lastMove, ct.lastMoveT = "reverse", inp.t
    p, why = 1 - c.pMoving, "rolling back"
  else
    p, why = c.pStanding, "standing"
    if ct.lastMove == "reverse" and inp.t - ct.lastMoveT <= c.moveMemoryS then
      p, why = c.pAfterReverse, "backed up, forward next"
    end
    local ahead, behind = inp.unitsAhead or 0, inp.unitsBehind or 0
    if behind > 0 and ahead == 0 then
      p, why = p + c.awayFromPolice, why .. ", police behind"
    elseif ahead > 0 and behind == 0 then
      p, why = p - c.towardPolice, why .. ", police ahead"
    end
  end
  local noAhead = inp.roomAhead ~= nil and inp.roomAhead < c.tightRoomM
  local noBack = inp.roomBehind ~= nil and inp.roomBehind < c.tightRoomM
  if noAhead and noBack then
    p, why = 0.5, "no room at either end"
  elseif noAhead then
    p, why = math.min(p, 1 - c.pMoving), "no room ahead"
  elseif noBack then
    p, why = math.max(p, c.pMoving), "no room behind"
  end
  return math.max(0.05, math.min(0.95, p)), why
end

-- Geometry of one unit against the suspect: kind and the distances the slot rules need.
local function describe(c, s, u)
  local along, lateral, cos = M.frame(s, u)
  local L, W = s.length, s.width
  local ul, uw = u.length or 4.8, u.width or 1.9
  local g = { unit = u, along = along, lateral = lateral, cos = cos, length = ul, width = uw,
    dist = math.sqrt(along * along + lateral * lateral) }
  -- half of the unit's extent along the suspect's axis (a car standing at an angle is shorter that way)
  local ac = math.abs(cos)
  g.reach = ul / 2 * ac + uw / 2 * (1 - ac)
  g.clear = (W + uw) / 2 + 0.25 -- beside the suspect's lane from this lateral distance on
  if cos >= c.alignedCos then
    g.kind = (along - ul / 2 >= L / 2 - 0.5) and "ahead" or "behind"
  elseif cos <= -c.alignedCos and along - ul / 2 > L / 2 then
    g.kind = "facing"
  else
    g.kind = "cross"
  end
  g.gapAhead = along - L / 2 - g.reach   -- m from the suspect's nose to the unit's nearest end (when ahead)
  g.gapBehind = -along - L / 2 - g.reach -- m from its rear bumper (when behind)
  -- Too fast to stop short of the car: it brakes first (its own driving keeps a gap), then gets a slot.
  local v = u.speed or 0
  local stopping = v * v / (2 * c.brakeDecel)
  local rolling = v > c.closing + 0.5 -- at slot speed it is under control whatever the gap
  if g.kind == "behind" then
    g.tooFast = rolling and stopping + c.brakeMarginM > g.gapBehind
  elseif g.kind == "facing" then
    g.tooFast = rolling and stopping + c.brakeMarginM > g.gapAhead - c.noseGapM
  end
  return g
end

local function blocksFront(c, g)
  return g.along > 0 and math.abs(g.lateral) <= c.blockLateralM and g.gapAhead < c.blockNearM
end

local function blocksRear(c, g)
  return g.along < 0 and math.abs(g.lateral) <= c.blockLateralM and g.gapBehind < c.blockNearM
end

-- Cost (m, about the distance to drive) for a unit to take a slot, or nil when it cannot.
local function cost(c, s, g, slot)
  local L = s.length
  local front = g.along + g.length / 2 -- the unit's front bumper along the suspect's axis (same heading)
  local inLane = math.abs(g.lateral) < g.clear
  local roomToPullOut = (-L / 2) - front >= c.pullOutM
  if slot == "front" then
    if g.kind == "ahead" then
      local past = g.gapAhead - c.endGapM
      return math.abs(g.lateral) + math.max(0, past - c.aheadReachM) * 2
    elseif g.kind == "facing" and math.abs(g.lateral) <= c.noseLateralM then
      return math.max(0, g.gapAhead - c.noseGapM) - c.noseBonusM, "nose"
    elseif g.kind == "behind" and (not inLane or roomToPullOut) then
      return (L / 2 + c.endGapM + g.length + 3) - front + c.passCostM
    end
  elseif slot == "rear" then
    if g.kind == "behind" and front <= -L / 2 + 1 then
      return math.max(0, (-L / 2 - c.endGapM) - front) + math.abs(g.lateral)
    end
  elseif slot == "left" or slot == "right" then
    local side = slot == "left" and 1 or -1
    if g.kind == "behind" and front <= L / 2 + 1 and (not inLane or roomToPullOut) then
      return math.max(0, L / 2 - front) + math.abs(g.lateral - side * g.clear) + 1.5
    end
  elseif slot == "cover" then
    if g.kind == "behind" then
      return math.abs(-L / 2 - c.coverGapM - front)
    end
  end
  return nil
end

local function open(room, c)
  return room == nil or room >= c.sideRoomM
end

-- The side a unit passes the suspect on: where it already is, else left, unless a wall is there.
local function passSide(c, g, inp)
  local want
  if g.lateral >= c.onSideM then
    want = "left"
  elseif g.lateral <= -c.onSideM then
    want = "right"
  end
  local leftOpen, rightOpen = open(inp.roomLeft, c), open(inp.roomRight, c)
  if want == "left" and leftOpen then return "left" end
  if want == "right" and rightOpen then return "right" end
  if leftOpen then return "left" end
  if rightOpen then return "right" end
  return want or "left"
end

-- A short straight corridor for a head-on unit: from behind it to where its bumper stops.
local function noseCorridor(c, s, g)
  local u = g.unit
  local fx, fy = unit2(s.dir.x, s.dir.y)
  local stopAlong = s.length / 2 + c.noseGapM
  local tx, ty = s.pos.x + fx * stopAlong, s.pos.y + fy * stopAlong
  local dx, dy = unit2(tx - u.pos.x, ty - u.pos.y)
  local z = u.pos.z or 0
  local ex, ey = tx + dx * c.stopMarginM, ty + dy * c.stopMarginM
  return {
    u.pos.x - dx * c.noseBackM, u.pos.y - dy * c.noseBackM, z, c.noseRoomM, c.noseRoomM, c.noseSpeed,
    u.pos.x, u.pos.y, z, c.noseRoomM, c.noseRoomM, c.noseSpeed,
    ex, ey, s.pos.z or z, c.noseRoomM, c.noseRoomM, 0,
  }
end

local function commandFor(c, s, g, slot, inp, coverOffset)
  if slot == "front" then
    return { mode = "boxLead", gap = c.endGapM, box = true, closing = c.closing, side = passSide(c, g, inp) }
  elseif slot == "rear" then
    return { mode = "follow", gap = c.endGapM, box = true, closing = c.closing }
  elseif slot == "left" or slot == "right" then
    return { mode = "holdBeside", side = slot, along = s.length + c.sideAlongM, box = true, closing = c.closing }
  elseif slot == "nose" then
    if g.gapAhead <= c.noseNearM or g.tooFast then
      return { mode = "stop" }
    end
    return { mode = "race", pass = true, speedCap = c.noseSpeed }, noseCorridor(c, s, g)
  elseif slot == "cover" then
    return { mode = "follow", gap = inp.standOff and c.violentGapM or c.coverGapM, offset = coverOffset,
      closing = c.coverClosing }
  end
  return { mode = "stop" }
end

local function finishPlan(ct, plan)
  plan.pForward, plan.escape, plan.why = ct.pForward, ct.escape, ct.why
  return plan
end

local function stop(ct, reason)
  local was = ct.active
  ct.active, ct.slots, ct.pinned, ct.pinnedFor = false, {}, false, 0
  return finishPlan(ct, { active = false, roles = {}, pinned = false, ended = was and reason or nil })
end

--- Plan this tick. See the header for inp and the returned plan.
function M.plan(ct, inp)
  local c, s, t = ct.cfg, inp.suspect, inp.t
  local dt = inp.dt or 0.1
  if not inp.enabled then return stop(ct, "disabled") end
  if not inp.pursuit or not s then return stop(ct, "over") end
  if not inp.seen then return stop(ct, "lost sight") end
  if inp.boxActive then return stop(ct, "box") end
  if inp.pitActive then return stop(ct, "pit") end

  local fx, fy = unit2(s.dir.x, s.dir.y)
  local vAlong = (s.vel and (s.vel.x * fx + s.vel.y * fy)) or 0
  local speed = s.vel and math.sqrt(s.vel.x ^ 2 + s.vel.y ^ 2) or 0
  if ct.active and speed > (inp.spun and c.spunExitSpeed or c.exitSpeed) then
    ct.lastEscape = vAlong >= 0 and "forward" or "reverse"
    return stop(ct, "broke out")
  end

  local near = {}
  local ahead, behind = 0, 0
  local roomAhead, roomBehind = inp.roomAhead, inp.roomBehind
  local frontBlocked = roomAhead ~= nil and roomAhead < c.tightRoomM
  local rearBlocked = roomBehind ~= nil and roomBehind < c.tightRoomM
  for _, u in ipairs(inp.units or {}) do
    local g = describe(c, s, u)
    if g.dist <= c.rangeM then
      near[#near + 1] = g
      if g.along > 0 then ahead = ahead + 1 else behind = behind + 1 end
      if blocksFront(c, g) then
        roomAhead = math.min(roomAhead or math.huge, math.max(0, g.gapAhead))
        g.inFront = true
      elseif blocksRear(c, g) then
        roomBehind = math.min(roomBehind or math.huge, math.max(0, g.gapBehind))
        g.inRear = true
      end
    end
  end
  ct.pForward, ct.why = M.predict(ct, { t = t, vAlong = vAlong, roomAhead = roomAhead, roomBehind = roomBehind,
    unitsAhead = ahead, unitsBehind = behind })
  -- The end to block first. A little hysteresis, so a coin-flip prediction does not swap the plan about.
  if ct.pForward >= 0.5 + (ct.escape == "rear" and 0.05 or 0) then
    ct.escape = "front"
  elseif ct.pForward < 0.5 - (ct.escape == "front" and 0.05 or 0) then
    ct.escape = "rear"
  end

  local started = false
  if not ct.active then
    ct.slowFor = speed < c.enterSpeed and ct.slowFor + dt or 0
    local spunOut = inp.spun and speed < c.spunEnterSpeed
    if (ct.slowFor < c.minSlowS - 1e-9 and not spunOut) or #near == 0 then
      return finishPlan(ct, { active = false, roles = {}, pinned = false })
    end
    ct.active, ct.since, started = true, t, true
  elseif #near == 0 then
    return stop(ct, "no units")
  end
  ct.slowFor = 0

  -- Who takes which slot.
  local slotOf, taken = {}, {}
  local function give(g, slot)
    slotOf[g.unit.id], taken[slot] = slot, (taken[slot] or 0) + 1
    g.slot = slot
  end
  for _, g in ipairs(near) do
    if g.tooFast and g.kind == "behind" then g.slot = "none" end -- still braking: no slot yet
  end
  if inp.standOff then
    for _, g in ipairs(near) do
      if g.slot then -- luacheck: ignore 542
      elseif g.kind == "behind" then
        give(g, "cover")
      elseif g.dist <= c.violentHoldM then
        give(g, "hold")
      end
    end
  else
    -- Units that already stand in their slot keep it.
    for _, g in ipairs(near) do
      local had = ct.slots[g.unit.id]
      local holds = ((had == "front" or had == "nose") and g.inFront) or (had == "rear" and g.inRear)
      if holds then give(g, had) end
    end
    local wanted = {}
    local ends = ct.escape == "front" and { "front", "rear" } or { "rear", "front" }
    for _, e in ipairs(ends) do
      local walled = (e == "front" and inp.roomAhead ~= nil and inp.roomAhead < c.tightRoomM)
        or (e == "rear" and inp.roomBehind ~= nil and inp.roomBehind < c.tightRoomM)
      local held = e == "front" and (taken.front or taken.nose) or taken[e]
      if not walled and not held then wanted[#wanted + 1] = e end
    end
    -- Then the driver's side (or the open one), one unit in cover, and only then the other side.
    local sides = {}
    if open(inp.roomLeft, c) then sides[#sides + 1] = "left" end
    if open(inp.roomRight, c) then sides[#sides + 1] = "right" end
    wanted[#wanted + 1] = sides[1]
    wanted[#wanted + 1] = "cover"
    wanted[#wanted + 1] = sides[2]
    for _, slot in ipairs(wanted) do
      local best, bestCost, bestSlot
      for _, g in ipairs(near) do
        if not g.slot then
          local k, variant = cost(c, s, g, slot)
          if k then
            local had = ct.slots[g.unit.id]
            if had == (variant or slot) then k = k - c.stickM end
            if not bestCost or k < bestCost then best, bestCost, bestSlot = g, k, variant or slot end
          end
        end
      end
      if best then give(best, bestSlot) end
    end
    for _, g in ipairs(near) do
      if not g.slot then
        if g.kind == "behind" then
          give(g, "cover")
        elseif g.dist <= c.holdNearM then
          give(g, "hold")
        end
      end
    end
  end

  -- Commands. Cover units fan out: away from a side unit first, then alternating.
  local roles = {}
  local covers = 0
  table.sort(near, function(a, b) return a.unit.id < b.unit.id end)
  for _, g in ipairs(near) do
    local slot = g.slot ~= "none" and g.slot or nil
    if slot then
      local offset
      if slot == "cover" then
        covers = covers + 1
        local width = inp.standOff and c.violentOffsetM or c.coverOffsetM
        local first = taken.left and not taken.right and -1 or 1
        offset = first * ((covers % 2 == 1) and 1 or -1) * width * math.ceil(covers / 2)
      end
      local command, corridor = commandFor(c, s, g, slot, inp, offset)
      roles[g.unit.id] = { slot = slot, command = command, corridor = corridor }
      if slot == "front" or slot == "nose" then
        frontBlocked = frontBlocked or g.inFront == true
      elseif slot == "rear" then
        rearBlocked = rearBlocked or g.inRear == true
      end
    end
  end
  ct.slots = slotOf

  local wasPinned = ct.pinned
  if speed < c.pinnedSpeed and frontBlocked and rearBlocked then
    ct.pinnedFor = ct.pinnedFor + dt
    if ct.pinnedFor >= c.pinnedHoldS - 1e-9 then ct.pinned = true end
  else
    ct.pinnedFor, ct.pinned = 0, false
  end
  return finishPlan(ct, { active = true, started = started, roles = roles, pinned = ct.pinned,
    pinnedNow = ct.pinned and not wasPinned })
end

--- Status for logs and the overlay: { active, pForward, escape, why, pinned, lastEscape, slots = { [id] = slot } }.
function M.status(ct)
  local slots = {}
  for id, slot in pairs(ct.slots) do slots[id] = slot end
  return { active = ct.active, pForward = ct.pForward, escape = ct.escape, why = ct.why, pinned = ct.pinned,
    lastEscape = ct.lastEscape, slots = slots }
end

return M
