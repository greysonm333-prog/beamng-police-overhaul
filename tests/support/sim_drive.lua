-- Closed-loop harness for driver tests: a track, the corridor windows the GE side would send, and a
-- loop that runs pog_lib/race_driver on a simulated car (sim_car) and records what happened.
--
--   local Drive = require("sim_drive")
--   local track = Drive.track({ { "s", 150 }, { "a", 20, 90 }, { "s", 150 } }, 5)   -- straight, arc, straight
--   local log = Drive.run({ track = track, car = car, driver = driver, seconds = 30 })
--   log.outside, log.maxLat, log.finished, log.samples[i] = { t, s, o, v, ay, steer, throttle, brake, ... }

local RL = require("pog_lib/raceline")
local RD = require("pog_lib/race_driver")
local Sim = require("sim_car")

local M = {}

M.FRAME_S = 1 / 60          -- the game calls the driver once per drawn frame
M.FEED_S = 0.5              -- the GE side sends a corridor this often
M.WINDOW_BACK_M = 6.0       -- a corridor starts this far behind the car

--- A track from parts: { "s", length } (straight) or { "a", radius, degrees } (arc, + = left), from the
-- origin heading +x. half: half road width (m); step: m between centre points (default 8); cap: speed
-- limit (optional). Returns a raceline corridor with .half and .length.
function M.track(parts, half, step, cap)
  step = step or 8
  local pts = {}
  local x, y, h = 0, 0, 0
  local function add()
    pts[#pts + 1] = { x = x, y = y, z = 0, wl = half, wr = half, cap = cap }
  end
  add()
  for _, part in ipairs(parts) do
    if part[1] == "s" then
      local n = math.max(1, math.floor(part[2] / step + 0.5))
      local d = part[2] / n
      for _ = 1, n do
        x, y = x + math.cos(h) * d, y + math.sin(h) * d
        add()
      end
    else
      local radius, angle = part[2], math.rad(part[3])
      local len = radius * math.abs(angle)
      local n = math.max(2, math.floor(len / math.min(step, radius * 0.25) + 0.5))
      local dh = angle / n
      local chord = 2 * radius * math.sin(math.abs(dh) / 2)
      for _ = 1, n do
        h = h + dh / 2
        x, y = x + math.cos(h) * chord, y + math.sin(h) * chord
        h = h + dh / 2
        add()
      end
    end
  end
  local C = RL.corridor(pts)
  C.half, C.length = half, C.arc[C.n]
  return C
end

--- The centre point and heading of a track at arc position s (clamped): x, y, tx, ty.
function M.pointAt(C, s)
  s = math.max(0, math.min(C.length, s))
  local i = 1
  while i < C.n - 1 and C.arc[i + 1] < s do i = i + 1 end
  local len = C.arc[i + 1] - C.arc[i]
  local u = (s - C.arc[i]) / len
  local ex, ey = C.x[i + 1] - C.x[i], C.y[i + 1] - C.y[i]
  return C.x[i] + ex * u, C.y[i] + ey * u, ex / len, ey / len
end

--- The corridor the GE side would send for a car at arc position s: the flat array of
-- { x, y, z, wl, wr, cap } from WINDOW_BACK_M behind it to `horizon` m ahead.
function M.window(C, s, horizon)
  local s0, s1 = math.max(0, s - M.WINDOW_BACK_M), math.min(C.length, s + horizon)
  local flat = {}
  local function push(x, y, i)
    local n = #flat
    flat[n + 1], flat[n + 2], flat[n + 3] = x, y, 0
    local cap = C.cap[i]
    flat[n + 4], flat[n + 5], flat[n + 6] = C.wl[i], C.wr[i], (cap and cap < math.huge) and cap or 0
  end
  local x0, y0 = M.pointAt(C, s0)
  local first = 1
  while first < C.n and C.arc[first] <= s0 + 0.1 do first = first + 1 end
  push(x0, y0, math.max(1, first - 1))
  local i = first
  while i <= C.n and C.arc[i] < s1 - 0.1 do
    push(C.x[i], C.y[i], i)
    i = i + 1
  end
  local x1, y1 = M.pointAt(C, s1)
  push(x1, y1, math.min(C.n, i))
  return flat
end

--- The horizon the GE side uses: room to stop from this speed, and never short.
function M.horizon(speed)
  return math.max(120, math.min(400, speed * speed / (2 * 8) * 1.2 + 80))
end

--- Run a driver on a car along a track.
-- opts = {
--   track, car (sim_car), driver (race_driver), seconds,
--   grip      = friction the car reports to the driver (number, function(car) or nil = not reported),
--   target    = function(t, dt) -> { x, y, vx, vy } (the suspect's rear bumper) or nil,
--   obstacles = function(t) -> list of { x, y, vx, vy, length, width } or nil,
--   feedUntil = s: no more corridors after this time (default: always),
--   vEnd      = speed allowed at the end of each corridor (default 0 at the track's end only),
--   each      = function(sample, car, out) called every frame (optional),
--   stopAtEnd = false to keep running after the car reaches the end of the track,
--   api       = { setCorridor(driver, flat, meta), update(driver, inp, dt) -> { steer, throttle, brake } }
--               to drive through another layer (default: pog_lib/race_driver itself),
-- }
-- Returns log = { samples, outside (max m any side of the car was beyond the road edge, <= 0 = never),
--   maxLat (m/s^2), maxSlip (rad), finished (reached the last 15 m), time (s when finished or stopped),
--   minGap (m, with a target), last (final driver output) }.
function M.run(opts)
  local C, car, d = opts.track, opts.car, opts.driver
  local api = opts.api or RD
  local log = { samples = {}, outside = -math.huge, maxLat = 0, maxSlip = 0, finished = false, minGap = math.huge }
  local nextFeed = 0
  local t = 0
  local frames = math.floor(opts.seconds / M.FRAME_S + 0.5)
  for _ = 1, frames do
    local inp = Sim.pose(car)
    local s, o = RL.locate(C, car.x, car.y)
    if t >= nextFeed and (not opts.feedUntil or t < opts.feedUntil) then
      nextFeed = nextFeed + M.FEED_S
      local sFront = RL.locate(C, inp.x, inp.y)
      local horizon = M.horizon(car.speed)
      local atEnd = sFront + horizon >= C.length
      api.setCorridor(d, M.window(C, sFront, horizon), {
        obstacles = opts.obstacles and opts.obstacles(t) or nil,
        vEnd = atEnd and 0 or opts.vEnd or 0,
      })
    end
    if type(opts.grip) == "function" then
      inp.grip = opts.grip(car)
    else
      inp.grip = opts.grip
    end
    local target = opts.target and opts.target(t, M.FRAME_S)
    if target then
      inp.target, inp.targetAge = target, 0
    end
    local out = api.update(d, inp, M.FRAME_S)
    local sample = { t = t, s = s, o = o, v = car.speed, ay = car.ay, ax = car.ax, steer = out.steer,
      throttle = out.throttle, brake = out.brake, state = out.state, slip = Sim.slip(car), x = car.x, y = car.y }
    if target then
      local dx, dy = target.x - inp.x, target.y - inp.y
      sample.gap = dx * inp.fx + dy * inp.fy
      sample.gapDist = math.sqrt(dx * dx + dy * dy)
      log.minGap = math.min(log.minGap, sample.gapDist)
    end
    log.samples[#log.samples + 1] = sample
    log.outside = math.max(log.outside, math.abs(o) + car.width / 2 - C.half)
    log.maxLat = math.max(log.maxLat, math.abs(car.ay))
    log.maxSlip = math.max(log.maxSlip, math.abs(sample.slip))
    log.last = out
    if opts.each then opts.each(sample, car, out) end
    Sim.step(car, out.steer, out.throttle, out.brake, M.FRAME_S)
    t = t + M.FRAME_S
    log.time = t
    if s > C.length - 15 then
      log.finished = true
      if opts.stopAtEnd ~= false then break end
    end
  end
  return log
end

--- Samples with arc position between s1 and s2.
function M.between(log, s1, s2)
  local out = {}
  for _, sm in ipairs(log.samples) do
    if sm.s >= s1 and sm.s <= s2 then out[#out + 1] = sm end
  end
  return out
end

--- Smallest and largest value of a field over samples.
function M.range(samples, field)
  local lo, hi = math.huge, -math.huge
  for _, sm in ipairs(samples) do
    local v = sm[field]
    if v then
      lo, hi = math.min(lo, v), math.max(hi, v)
    end
  end
  return lo, hi
end

return M
