-- Two simulated cars (sim_car) that can touch: a penalty contact between their body boxes, so that tests
-- can tell a PIT that turns the other car from one that only rubs along its side. Nothing here is BeamNG
-- (no crumple zones, no soft bodies): the box contact only has to push the right way, at the right point.
--
--   local Contact = require("sim_contact")
--   local hit = Contact.step(a, b, dt)   -- sets a.push and b.push for the next Sim.step of each car
--   hit = { depth, x, y, nx, ny, force } or nil (no contact)
--
-- Conventions as in sim_car: x, y = centre of gravity; heading in rad; left of heading (fx, fy) is (-fy, fx).

local M = {}

M.STIFFNESS = 1.5e6      -- N/m of overlap (a bumper and a door skin give way a little before they push)
M.DAMPING = 2.0e4        -- N per m/s of closing speed along the contact normal
M.FRICTION = 0.35        -- paint on paint and sheet metal: the bodies slide along each other
M.SLIDE_SPEED = 0.5      -- m/s of sliding at which the friction is fully built up

--- Body box of a car: centre, axes and half sizes (the box is not centred on the centre of gravity).
function M.box(car)
  local fx, fy = math.cos(car.heading), math.sin(car.heading)
  local front, rear = car.cgToFront + car.frontOverhang, car.cgToRear + car.rearOverhang
  local off = (front - rear) / 2
  return { cx = car.x + fx * off, cy = car.y + fy * off, fx = fx, fy = fy,
    hl = (front + rear) / 2, hw = car.width / 2 }
end

local function corners(b)
  local out = {}
  for _, sl in ipairs({ -1, 1 }) do
    for _, sw in ipairs({ -1, 1 }) do
      out[#out + 1] = { x = b.cx + b.fx * b.hl * sl - b.fy * b.hw * sw,
        y = b.cy + b.fy * b.hl * sl + b.fx * b.hw * sw }
    end
  end
  return out
end

-- How deep point p lies inside box b along each of b's axes (both > 0: inside).
local function inside(b, p)
  local dx, dy = p.x - b.cx, p.y - b.cy
  local along, side = dx * b.fx + dy * b.fy, -dx * b.fy + dy * b.fx
  return b.hl - math.abs(along), b.hw - math.abs(side), along, side
end

-- The deepest corner of `from` inside `into`: point, depth and the normal (out of `into`, at that corner).
local function deepest(from, into)
  local best
  for _, p in ipairs(corners(from)) do
    local dl, dw, along, side = inside(into, p)
    if dl > 0 and dw > 0 then
      local depth, nx, ny
      if dw <= dl then
        local s = side >= 0 and 1 or -1
        depth, nx, ny = dw, -into.fy * s, into.fx * s
      else
        local s = along >= 0 and 1 or -1
        depth, nx, ny = dl, into.fx * s, into.fy * s
      end
      if not best or depth > best.depth then best = { x = p.x, y = p.y, depth = depth, nx = nx, ny = ny } end
    end
  end
  return best
end

-- Velocity of a car's body at world point (x, y).
local function pointVel(car, x, y)
  local c, s = math.cos(car.heading), math.sin(car.heading)
  local vx, vy = car.vx * c - car.vy * s, car.vx * s + car.vy * c
  local rx, ry = x - car.x, y - car.y
  return vx - car.r * ry, vy + car.r * rx
end

-- World force (Fx, Fy) at (x, y) as sim_car's body-frame push (force x, y and torque about the CG).
local function addPush(car, x, y, Fx, Fy)
  local c, s = math.cos(car.heading), math.sin(car.heading)
  local push = car.push or { x = 0, y = 0, torque = 0 }
  push.x = push.x + Fx * c + Fy * s
  push.y = push.y - Fx * s + Fy * c
  push.torque = push.torque + (x - car.x) * Fy - (y - car.y) * Fx
  car.push = push
end

--- Contact between cars a and b over the next step: sets a.push and b.push (cleared when apart).
-- Returns the contact { depth, x, y, nx, ny (normal pushing b away from a), force } or nil.
function M.step(a, b)
  a.push, b.push = nil, nil
  local ba, bb = M.box(a), M.box(b)
  local c1, c2 = deepest(ba, bb), deepest(bb, ba)
  local hit
  if c1 and (not c2 or c1.depth >= c2.depth) then
    -- a corner of a is inside b: the normal points out of b at that corner, so b is pushed against it
    hit = { x = c1.x, y = c1.y, depth = c1.depth, nx = -c1.nx, ny = -c1.ny }
  elseif c2 then
    hit = { x = c2.x, y = c2.y, depth = c2.depth, nx = c2.nx, ny = c2.ny }
  else
    return nil
  end
  local avx, avy = pointVel(a, hit.x, hit.y)
  local bvx, bvy = pointVel(b, hit.x, hit.y)
  local rvx, rvy = bvx - avx, bvy - avy               -- b relative to a at the contact
  local closing = -(rvx * hit.nx + rvy * hit.ny)        -- > 0: b moves into a
  local fn = math.max(0, M.STIFFNESS * hit.depth + M.DAMPING * closing)
  local tx, ty = -hit.ny, hit.nx
  local slide = rvx * tx + rvy * ty
  local ft = -M.FRICTION * fn * math.tanh(slide / M.SLIDE_SPEED)
  local Fx, Fy = fn * hit.nx + ft * tx, fn * hit.ny + ft * ty
  addPush(b, hit.x, hit.y, Fx, Fy)
  addPush(a, hit.x, hit.y, -Fx, -Fy)
  hit.force = fn
  return hit
end

return M
