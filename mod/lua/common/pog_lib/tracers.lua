--- The glowing streak a round leaves in the air (pure, unit-tested).
--
-- Greyson 2026-12-10: "MAKE tracers work for guns". The first tracers were a debug line (one pixel, not
-- depth tested) from where the round was drawn last frame to where it is now, hidden for the first 15 m. A
-- pistol round that hits within 20 m lives one or two frames and is "pending" while a car traces it, so it
-- never drew anything. Now:
--
--   * a streak is a thin sliver that faces the camera (two solid, depth-tested triangles, one per side,
--     pointed at the tail), a couple of pixels wide at any distance;
--   * it starts NEAR_M from the muzzle and is full brightness from FULL_M (the shooter never sees a line
--     pointing back at the eye, Greyson run 4), and is one frame of flight long (never shorter than STREAK_S),
--     so the streaks of following frames join up;
--   * when a round ends (hit, stopped in a car, spent) its last streak glows on for AFTERGLOW_S, fading:
--     a round that hit a wall 8 m away within the first frame still shows.
--
-- Cost: two triangles per round in the air, at most MAX_DRAWN streaks a frame (the car holes that cost fps
-- were hundreds of triangles kept on screen for good).
--
--   local s = T.new()
--   s:begin(now, camPos, drawTri)                    -- every draw frame: draws the afterglows
--   s:round(origin, pos, dir, speed, camPos, drawTri) -- every round in the air
--   s:ended(origin, endPos, dir, speed, now)          -- when a round ends
local M = {}

M.NEAR_M = 2.0          -- m from the muzzle: no streak closer than this
M.FULL_M = 6.0          -- m from the muzzle: full brightness from here
M.STREAK_S = 0.012      -- s of flight a streak covers at least (the frame time when that is longer)
M.MAX_FRAME_S = 0.05    -- s: a longer gap between draws (a paused or restarted draw task) counts as this
M.AFTERGLOW_S = 0.06    -- s an ended round's last streak keeps glowing
M.WIDTH_TAN = 0.0009    -- half-width per metre from the camera: about two pixels wide on a 1080p screen
M.MIN_HALF_M = 0.006    -- m: half-width up close
M.MAX_HALF_M = 0.15     -- m: half-width far away
M.MAX_DRAWN = 60        -- streaks (live + afterglow) drawn in one frame at most
M.COLOUR = { 1, 0.62, 0.22 } -- hot orange
M.ALPHA = 0.9
M.ALPHA_STEPS = 6       -- brightness levels: one constant colour table each

local function sub(a, b) return { x = a.x - b.x, y = a.y - b.y, z = a.z - b.z } end
local function len(a) return math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z) end
local function cross(a, b)
  return { x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x }
end
local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

local colours = {}
for i = 1, M.ALPHA_STEPS do
  colours[i] = { M.COLOUR[1], M.COLOUR[2], M.COLOUR[3], M.ALPHA * i / M.ALPHA_STEPS }
end

--- Colour table for brightness k (0..1), one of ALPHA_STEPS constant tables.
function M.colour(k)
  return colours[clamp(math.ceil(k * M.ALPHA_STEPS), 1, M.ALPHA_STEPS)]
end

--- Brightness (0..1) of a streak whose head is `dist` metres from the muzzle.
function M.brightness(dist)
  return clamp((dist - M.NEAR_M) / (M.FULL_M - M.NEAR_M), 0, 1)
end

--- Tail and head of the streak of a round at `head` that left `origin` along `dir` at `speed` m/s, for a
-- frame of `dt` seconds; nil while the round is within NEAR_M of the muzzle. Third value: brightness.
function M.streak(origin, head, dir, speed, dt)
  local dist = len(sub(head, origin))
  if dist <= M.NEAR_M then return nil end
  local l = math.min(dist - M.NEAR_M, speed * math.max(M.STREAK_S, dt or 0))
  return { x = head.x - dir.x * l, y = head.y - dir.y * l, z = head.z - dir.z * l }, head, M.brightness(dist)
end

--- Draw one streak as a camera-facing sliver: drawTri(a, b, c, rgba) twice (one triangle per side).
function M.drawStreak(tail, head, camPos, k, drawTri)
  local along = sub(head, tail)
  local view = sub(camPos, head)
  local side = cross(along, view)
  local sl = len(side)
  if sl < 1e-9 then
    side = cross(along, { x = 0, y = 0, z = 1 })
    sl = len(side)
    if sl < 1e-9 then return false end
  end
  local half = clamp(len(view) * M.WIDTH_TAN, M.MIN_HALF_M, M.MAX_HALF_M) / sl
  local l = { x = head.x + side.x * half, y = head.y + side.y * half, z = head.z + side.z * half }
  local r = { x = head.x - side.x * half, y = head.y - side.y * half, z = head.z - side.z * half }
  local col = M.colour(k)
  drawTri(l, r, tail, col)
  drawTri(r, l, tail, col)
  return true
end

local Store = {}
Store.__index = Store

--- A frame's tracer drawing plus the afterglow of rounds that ended.
function M.new()
  return setmetatable({ glow = {}, drawn = 0, dt = 0 }, Store)
end

--- Start a draw frame at time `now` (s): works out the frame time and draws the afterglows.
function Store:begin(now, camPos, drawTri)
  self.dt = self.now and clamp(now - self.now, 0, M.MAX_FRAME_S) or 0
  self.now = now
  self.drawn = 0
  for i = #self.glow, 1, -1 do
    local g = self.glow[i]
    local age = now - g.born
    if age >= M.AFTERGLOW_S then
      table.remove(self.glow, i)
    elseif camPos and self.drawn < M.MAX_DRAWN then
      local k = g.k * (1 - age / M.AFTERGLOW_S)
      if k > 0 and M.drawStreak(g.tail, g.head, camPos, k, drawTri) then self.drawn = self.drawn + 1 end
    end
  end
end

--- Draw the streak of a round in the air this frame.
function Store:round(origin, pos, dir, speed, camPos, drawTri)
  if not camPos or self.drawn >= M.MAX_DRAWN then return end
  local tail, head, k = M.streak(origin, pos, dir, speed, self.dt)
  if tail and k > 0 and M.drawStreak(tail, head, camPos, k, drawTri) then self.drawn = self.drawn + 1 end
end

--- A round ended at endPos at time `now`: its last streak glows on for AFTERGLOW_S.
function Store:ended(origin, endPos, dir, speed, now)
  local tail, head, k = M.streak(origin, endPos, dir, speed, self.dt)
  if not tail or k <= 0 then return end
  self.glow[#self.glow + 1] = { tail = tail, head = { x = head.x, y = head.y, z = head.z }, k = k, born = now }
  while #self.glow > M.MAX_DRAWN do table.remove(self.glow, 1) end
end

--- Afterglows still kept.
function Store:count() return #self.glow end

function Store:clear() self.glow = {} end

return M
