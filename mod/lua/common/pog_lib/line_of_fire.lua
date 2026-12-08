-- pog_lib/line_of_fire: can the player shoot from their own car at a point, and from where (pure, no engine).
--
-- Greyson's rules (run 4, 2026-12-08), the same in first and third person:
--   grey   "blocked": your own car is in the way (body, pillar, dash or the windshield, which never opens):
--                     the gun does not fire.
--   yellow "glass":   only your own side glass is in the way: you can fire, the round breaks that window.
--   green  "clear":   nothing in the way (open or already broken window, or leaning out of the window).
--
-- First person shoots from the camera (the vanilla driver camera already moves the head out of the window
-- when the player looks far to the side). Third person shoots from the driver's head, leaning up to
-- LEAN_OFFSETS out of the driver's window, whichever lean gives the best line: that is the "grace" that
-- keeps a shot possible when a stiff single origin would clip a pillar or a mirror.
--
-- traceFn(origin, dir, length) -> status (as pog_lib/vehicle_hits.probe returns it) for the player's car.

local M = {}

M.RANK = { clear = 3, glass = 2, blocked = 1 }
M.LEAN_OFFSETS = { 0, 0.3, 0.55 }   -- m from the driver's eye towards the driver's window, then out of it
M.LEAN_UP = { 0, 0.04, 0.08 }       -- m up with each lean (the head clears the door frame)
M.MAX_TRACE = 6                     -- m: farther than any car is long; the own-car trace stops there
M.CONFIRM_BLOCKED = 2               -- probes in a row that must say "blocked" before firing is refused
M.FRESH_S = 0.35                    -- s a probe result stays valid for refusing a shot

local function sub(a, b) return { x = a.x - b.x, y = a.y - b.y, z = a.z - b.z } end
local function add(a, b) return { x = a.x + b.x, y = a.y + b.y, z = a.z + b.z } end
local function scale(a, s) return { x = a.x * s, y = a.y * s, z = a.z * s } end
local function len(a) return math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z) end

--- The worse of two statuses (blocked < glass < clear).
function M.worst(a, b)
  if not a then return b end
  if not b then return a end
  return M.RANK[a] <= M.RANK[b] and a or b
end

--- Status along a segment from p to q (traced at most MAX_TRACE metres: the car is not longer than that).
function M.segment(traceFn, p, q)
  local d = sub(q, p)
  local l = len(d)
  if l < 1e-4 then return "clear" end
  return traceFn(p, scale(d, 1 / l), math.min(l, M.MAX_TRACE)) or "clear"
end

--- Lean origins from the eye towards the driver's window. leanDir: unit vector to the driver's side,
-- up: the car's up vector. Returns { {pos, lean}, ... } in order of increasing lean.
function M.candidates(eye, leanDir, up)
  local out = {}
  for i, off in ipairs(M.LEAN_OFFSETS) do
    local p = add(eye, scale(leanDir, off))
    if up then p = add(p, scale(up, M.LEAN_UP[i] or 0)) end
    out[#out + 1] = { pos = p, lean = off }
  end
  return out
end

--- Best origin for a shot at `target`: for each lean the head's path from the eye (through a closed driver
-- window it breaks it, through the body it is impossible) and the shot from there both count; the best
-- status wins, the smallest lean on a tie. Returns { status, origin, lean, tried = { status... } }.
function M.best(traceFn, eye, leanDir, up, target)
  local best, tried = nil, {}
  for _, c in ipairs(M.candidates(eye, leanDir, up)) do
    local head = c.lean > 0 and M.segment(traceFn, eye, c.pos) or "clear"
    local st = head == "blocked" and "blocked" or M.worst(head, M.segment(traceFn, c.pos, target))
    tried[#tried + 1] = st
    if not best or M.RANK[st] > M.RANK[best.status] then
      best = { status = st, origin = c.pos, lean = c.lean }
    end
    if st == "clear" then break end
  end
  best.tried = tried
  return best
end

--- Display / fire filter over probe replies (async, a few per second): a single "blocked" between clear
-- results (a pillar edge, a probe from a frame ago) does not stop the gun; two in a row do.
function M.newFilter() return { status = "clear", display = "clear", blockedRun = 0, t = -math.huge } end

function M.update(f, status, t)
  f.status = status or "clear"
  f.t = t
  if f.status == "blocked" then f.blockedRun = f.blockedRun + 1 else f.blockedRun = 0 end
  -- the colour turns grey only once confirmed; until then it keeps what it showed
  if f.status ~= "blocked" or f.blockedRun >= M.CONFIRM_BLOCKED then f.display = f.status end
  return f
end

--- Colour to show (clear / glass / blocked).
function M.shown(f) return f.display end

--- May the gun fire now? Refused only for a confirmed, fresh "blocked".
function M.canFire(f, t)
  return not (f.status == "blocked" and f.blockedRun >= M.CONFIRM_BLOCKED and (t - f.t) <= M.FRESH_S)
end

return M
