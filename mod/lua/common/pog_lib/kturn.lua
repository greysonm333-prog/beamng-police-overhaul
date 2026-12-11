-- pog_lib/kturn: a three-point turn (K-turn) on a road too narrow to turn round in one sweep. Pure logic.
--
-- Greyson 2026-12-11: the race driver must never hand a turn-round over to the game's AI. On a narrow road the
-- car turns round in legs at walking pace: forward on full left lock until its nose nears the far edge, back on
-- full right lock until its tail nears the near edge, forward on full left again; as many legs as it takes
-- (MAX_LEGS), until it points back along the road. A leg also ends when the car stands still against something
-- (a kerb, a wall) for STUCK_S, or when it already points the way it must go.
--
--   local K = require("pog_lib/kturn")
--   local ks = K.new({ ax, ay, ex, ey, halfWidth }, { length, width })  -- road axis point, the way the car points now
--   local o = K.step(ks, { x, y (front bumper), fx, fy, v (m/s along its heading, < 0 backwards) }, dt)
--   -- o = { steer (-1..1, + = left wheel), dir (+1 forward, -1 back, 0 hold), go (0..1), brake (0..1),
--   --       phase, legs, done, failed, why }
--
-- Gears are the caller's: M.pedals turns (dir, go, brake) and the gear the car is in into pedal inputs.

local M = {}

M.CREEP_MPS = 2.2        -- m/s: speed of a leg
M.EDGE_MARGIN_M = 0.35   -- m: a leg ends when a bumper corner is this far from the road's edge
M.ALIGNED_COS = 0.95     -- cos of the angle (18 deg) to the way back at which the turn is done
M.REVERSE_DONE_COS = 0.5 -- reversing: pointing within 60 deg of the way back, the next forward leg finishes it
M.STOPPED_MPS = 0.25     -- m/s: stopped between legs
M.STUCK_S = 1.2          -- s pushing without moving: something is in the way, next leg
M.START_S = 2.0          -- s more for a leg that has not moved yet (the gearbox selecting reverse or drive)
M.MOVED_MPS = 0.5        -- m/s: a leg has moved once it went this fast
M.MAX_LEGS = 7
M.MAX_S = 30.0           -- s for the whole turn
M.GO_GAIN = 0.35         -- pedal per m/s of speed below the creep speed
M.GO_MAX = 0.45
M.BRAKE_GAIN = 0.5
M.SLOW_BRAKE = 0.6       -- brake while slowing to the creep speed before the first leg

local function clamp(v, lo, hi)
  return v < lo and lo or (v > hi and hi or v)
end

--- A new turn. road = { ax, ay (a point on the road's middle), ex, ey (unit vector the car points along now),
-- halfWidth (m, from the middle to the usable edge) }, car = { length, width (m) }.
function M.new(road, car)
  local n = math.sqrt(road.ex * road.ex + road.ey * road.ey)
  local ex, ey = road.ex / n, road.ey / n
  return {
    ax = road.ax, ay = road.ay, ex = ex, ey = ey, nx = -ey, ny = ex, -- n: left of the way the car points now
    w = road.halfWidth, length = car.length or 4.8, half = (car.width or 1.9) / 2,
    phase = "forward", legs = 1, t = 0, stuckFor = 0, stopping = false,
  }
end

-- Lateral position (+ = left of the original heading) of a point.
local function lateral(ks, x, y)
  return (x - ks.ax) * ks.nx + (y - ks.ay) * ks.ny
end

local function result(ks, steer, dir, go, brake)
  return { steer = steer, dir = dir, go = go, brake = brake, phase = ks.phase, legs = ks.legs,
    done = ks.phase == "done", failed = ks.phase == "failed", why = ks.why }
end

local function fail(ks, why)
  ks.phase, ks.why = "failed", why
end

--- One step. p = { x, y (front bumper), fx, fy (unit heading), v (signed speed along the heading) }.
function M.step(ks, p, dt)
  ks.t = ks.t + dt
  if ks.phase == "done" or ks.phase == "failed" then
    return result(ks, 0, 0, 0, 1)
  end
  if ks.t > M.MAX_S then fail(ks, "time") return result(ks, 0, 0, 0, 1) end
  local back = -(p.fx * ks.ex + p.fy * ks.ey) -- cos of the angle to the way back
  -- the bumpers' outermost corners across the road (+ = left)
  local side = math.abs(ks.half * (p.fx * ks.ex + p.fy * ks.ey)) -- a corner's lateral reach beyond the centre
  local fc = lateral(ks, p.x, p.y)
  local rc = lateral(ks, p.x - p.fx * ks.length, p.y - p.fy * ks.length)
  local front, rear = fc + side, rc - side
  local edge = ks.w - M.EDGE_MARGIN_M
  local forward = ks.phase == "forward"
  local dir = forward and 1 or -1

  if ks.stopping then
    if math.abs(p.v) <= M.STOPPED_MPS then
      ks.stopping, ks.stuckFor = false, 0
      if back >= M.ALIGNED_COS then
        ks.phase = "done"
        return result(ks, 0, 0, 0, 1)
      end
      ks.legs = ks.legs + 1
      if ks.legs > M.MAX_LEGS then fail(ks, "legs") return result(ks, 0, 0, 0, 1) end
      ks.phase = forward and "reverse" or "forward"
      forward, dir = not forward, -dir
    else
      -- the wheels turn over to the next leg's lock while it stops
      return result(ks, forward and -1 or 1, dir, 0, 1)
    end
  end

  -- Coming in faster than the creep: slow down in a straight line first (full lock at speed spins it).
  if not ks.started then
    if p.v > M.CREEP_MPS + 0.8 then return result(ks, 0, 1, 0, M.SLOW_BRAKE) end
    ks.started = true
  end
  -- Forward legs on left lock (the nose swings left, across the road); reversing on right lock swings it on.
  local steer = forward and 1 or -1
  if forward and back >= M.ALIGNED_COS then
    ks.phase = "done"
    return result(ks, 0, 0, 0, 1)
  end
  local endLeg
  if forward then
    endLeg = front >= edge
  else
    endLeg = rear <= -edge or back >= M.REVERSE_DONE_COS and rear <= 0
  end
  local moving = p.v * dir
  if moving < M.STOPPED_MPS then
    ks.stuckFor = ks.stuckFor + dt
  else
    ks.stuckFor = 0
    if moving >= M.MOVED_MPS then ks.movedLeg = ks.legs end
  end
  if not endLeg and ks.stuckFor >= M.STUCK_S + (ks.movedLeg == ks.legs and 0 or M.START_S) then
    if ks.movedLeg ~= ks.legs then
      fail(ks, forward and "no_drive" or "no_reverse") -- never moved on this leg: no gear, no grip
      return result(ks, 0, 0, 0, 1)
    end
    endLeg = true -- against a kerb or a wall: the next leg
  end
  if endLeg and ks.movedLeg ~= ks.legs and ks.stuckFor < M.STUCK_S then
    endLeg = false -- just started: the edge it stopped at is behind it now
  end
  if endLeg then
    ks.stopping = true
    return result(ks, -steer, dir, 0, 1)
  end
  local go = clamp((M.CREEP_MPS - moving) * M.GO_GAIN, 0, M.GO_MAX)
  local brake = moving > M.CREEP_MPS + 0.5 and clamp((moving - M.CREEP_MPS) * M.BRAKE_GAIN, 0, 1) or 0
  return result(ks, steer, dir, go, brake)
end

--- Pedal inputs for a wanted direction, from the gear the car is in.
-- want = { dir, go, brake }; gear = { index (electrics gearIndex: < 0 reverse, 0 neutral/park, > 0 forward),
-- arcade (true: the arcade gearbox, which selects reverse when the brake is held at a standstill and then swaps
-- the pedals), swapped (true/false: measured pedal swap in reverse, nil: not known yet) }, speed (m/s, >= 0).
-- Returns { throttle, brake, parkingbrake, shift (gear index to select through the gearbox, or nil) }.
function M.pedals(want, gear, speed)
  local idx = gear.index or 1
  local inReverse = idx < 0
  if want.dir == 0 or (want.go <= 0 and want.brake > 0) then
    -- stopping: in reverse with swapped pedals the throttle is the brake
    if inReverse and gear.swapped ~= false and gear.arcade then
      return { throttle = want.brake, brake = 0, parkingbrake = speed < M.STOPPED_MPS and 1 or 0 }
    end
    return { throttle = 0, brake = want.brake, parkingbrake = speed < M.STOPPED_MPS and 1 or 0 }
  end
  if want.dir < 0 and not inReverse then
    if speed > M.STOPPED_MPS then return { throttle = 0, brake = 1, parkingbrake = 0 } end
    if gear.arcade then
      return { throttle = 0, brake = 1, parkingbrake = 0 } -- held at a standstill: the arcade box selects reverse
    end
    return { throttle = 0, brake = 1, parkingbrake = 0, shift = -1 }
  end
  if want.dir > 0 and inReverse then
    if speed > M.STOPPED_MPS then
      return gear.arcade and gear.swapped ~= false and { throttle = 1, brake = 0, parkingbrake = 0 }
        or { throttle = 0, brake = 1, parkingbrake = 0 }
    end
    if gear.arcade then
      return { throttle = 1, brake = 0, parkingbrake = 0 } -- arcade: throttle at a standstill selects drive
    end
    return { throttle = 0, brake = 1, parkingbrake = 0, shift = 1 }
  end
  if inReverse and gear.arcade and gear.swapped ~= false then
    return { throttle = want.brake, brake = want.go, parkingbrake = 0 }
  end
  return { throttle = want.go, brake = want.brake, parkingbrake = 0 }
end

return M
