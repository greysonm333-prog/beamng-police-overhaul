--- The gun crosshair as flat screen shapes (pure, unit-tested), for the copy the game itself draws.
--
-- Greyson, 2026-12-10 run: the third-person crosshair on the mouse cursor "looks like its at 10 fps", "laggy
-- and disconnected". It was drawn by the HUD page, which the game paints a few frames behind and at its own
-- rate. In third person the game now draws it every frame at the cursor (adapter.drawScreenShapes, imgui
-- background list); the HUD keeps the first-person one. Same look as the POG Gun app: four short thick
-- see-through lines whose gap is the spread, a small centre dot (back on 2026-12-10: "i liked it better like
-- that"), white = clear, yellow = your window breaks first, red = no shot, grey = reloading; a small X for a
-- moment on a hit (white) or critical hit (red).
local M = {}

M.TICK = 6        -- px, length of each line
M.THICK = 3       -- px, line thickness
M.MIN_GAP = 3     -- px, gap at zero spread
M.DOT_R = 1.5     -- px, radius of the centre dot
M.KICK_PX = 3     -- px the lines jump out per shot ...
M.KICK_MAX = 14   -- px ... at most, stacked over rapid fire
M.KICK_TAU_S = 0.11 -- s, settle time constant
M.HIT_S = 0.14    -- s the hit marker shows
M.HIT_ARM = 5     -- px, length of each hit marker stroke

-- r, g, b 0..1 and alpha, as in the HUD app
M.COLOUR = {
  clear = { 0.973, 0.980, 0.988, 0.72 }, glass = { 0.980, 0.800, 0.082, 0.78 },
  blocked = { 0.937, 0.267, 0.267, 0.78 }, reload = { 0.580, 0.639, 0.722, 0.6 },
}
M.HIT_COLOUR = { hit = { 1, 1, 1, 0.65 }, crit = { 0.937, 0.267, 0.267, 0.85 } }
local SHADOW = { 0, 0, 0, 0.45 }

--- The kick left `age` seconds after it was `kick` px.
function M.kickAt(kick, age)
  return (kick or 0) * math.exp(-math.max(0, age or 0) / M.KICK_TAU_S)
end

--- The kick right after one more shot.
function M.kickAfterShot(kickNow, shots)
  return math.min(M.KICK_MAX, (kickNow or 0) + M.KICK_PX * (shots or 1))
end

--- Gap between the centre and the lines, px: the spread as a fraction of half the view height, plus the kick.
function M.gap(spreadFrac, halfHeightPx, kickPx)
  local g = math.max(M.MIN_GAP, math.min(halfHeightPx * 0.5, (spreadFrac or 0) * halfHeightPx))
  return g + (kickPx or 0)
end

--- Shapes of the crosshair around (0, 0), px (x right, y down), back to front:
--   { kind = "rect", x0, y0, x1, y1, col } | { kind = "dot", x, y, r, col } | { kind = "line", x0, y0, x1, y1,
--   col, thick }.
-- o = { status ("clear" | "glass" | "blocked" | "reload"), gap (px), dot (bool, default true),
--   hit (nil | "hit" | "crit") }. `out` is reused when given; returns it and the count.
function M.build(o, out)
  out = out or {}
  local n = 0
  local function add(s)
    n = n + 1
    out[n] = s
  end
  local col = M.COLOUR[o.status] or M.COLOUR.clear
  local g, t, h = o.gap or M.MIN_GAP, M.TICK, M.THICK / 2
  local bars = {
    { -g - t, -h, -g, h }, { g, -h, g + t, h }, { -h, -g - t, h, -g }, { -h, g, h, g + t },
  }
  for _, b in ipairs(bars) do -- a thin dark edge so the lines read on a bright road
    add({ kind = "rect", x0 = b[1] - 1, y0 = b[2] - 1, x1 = b[3] + 1, y1 = b[4] + 1, col = SHADOW })
  end
  for _, b in ipairs(bars) do
    add({ kind = "rect", x0 = b[1], y0 = b[2], x1 = b[3], y1 = b[4], col = col })
  end
  if o.dot ~= false then
    add({ kind = "dot", x = 0, y = 0, r = M.DOT_R + 1, col = SHADOW })
    add({ kind = "dot", x = 0, y = 0, r = M.DOT_R, col = col })
  end
  if o.hit then
    local hc = M.HIT_COLOUR[o.hit] or M.HIT_COLOUR.hit
    local r0 = (g + t + 3) * 0.7
    local r1 = r0 + M.HIT_ARM * 0.7
    for _, s in ipairs({ { 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 } }) do
      add({ kind = "line", x0 = s[1] * r0, y0 = s[2] * r0, x1 = s[1] * r1, y1 = s[2] * r1, col = hc, thick = 1.5 })
    end
  end
  for i = n + 1, #out do out[i] = nil end
  return out, n
end

return M
