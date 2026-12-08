-- pog_lib/dashcam_view: the dash cam split screen layout. Pure math.
--
-- The front dash cam is the main view (camera mode core/cameraModes/pog_dashcam.lua). The rear
-- dash cam is a second render drawn over the bottom part of the screen; its top edge fades into
-- the front view, like a hood reflection melting into the rear camera (Greyson's reference:
-- BriQ50 chase videos). strips() cuts that overlay into horizontal bands with rising opacity.
--
--   local strips = view.strips(1920, 1080, { split = 0.5, fade = 0.3, bands = 12, mirror = false })
--   -- each: { x0, y0, x1, y1, u0, v0, u1, v1, alpha }  (pixels, texture UVs, 0..1)

local M = {}

M.FRONT_PITCH_DEG = 9      -- front cam tipped down so the hood shows just above the split
M.SPLIT_PITCH_DEG = 16    -- with the rear view below, tip further so the hood sits just above the split
M.FRONT_FOV_DEG = 75
M.REAR_PITCH_DEG = 4
M.REAR_FOV_DEG = 80
M.SPLIT = 0.5              -- fraction of the screen height where the rear view starts
M.FADE = 0.3               -- fraction of the rear view's height used for the fade
M.BANDS = 12               -- fade bands (more = smoother, each is one image draw)
M.FRONT_NODE = "pog_dcf"
M.REAR_NODE = "pog_dcr"

local function smoothstep(t)
  t = math.max(0, math.min(1, t))
  return t * t * (3 - 2 * t)
end

-- Pitch of the front camera: steeper while the split screen covers the bottom half, so the hood
-- (the "reflection" the rear view fades out of) is still in sight.
function M.frontPitch(basePitch, split)
  if split then return M.SPLIT_PITCH_DEG + (basePitch or M.FRONT_PITCH_DEG) - M.FRONT_PITCH_DEG end
  return basePitch or M.FRONT_PITCH_DEG
end

-- Size in pixels of the rear render for a screen size and a quality factor (0.25..1).
function M.rearResolution(w, h, quality, split)
  quality = math.max(0.25, math.min(1, quality or 0.6))
  split = split or M.SPLIT
  local rw = math.max(64, math.floor(w * quality + 0.5))
  local rh = math.max(36, math.floor(h * (1 - split) * quality + 0.5))
  return rw, rh
end

function M.strips(w, h, opts)
  opts = opts or {}
  local split = math.max(0.05, math.min(0.95, opts.split or M.SPLIT))
  local fade = math.max(0, math.min(1, opts.fade or M.FADE))
  local bands = math.max(1, math.floor(opts.bands or M.BANDS))
  local u0, u1 = 0, 1
  if opts.mirror then u0, u1 = 1, 0 end
  local top = h * split
  local areaH = h - top
  local fadeH = areaH * fade
  local out = {}
  if fadeH > 0 then
    for i = 1, bands do
      local a, b = (i - 1) / bands, i / bands
      out[#out + 1] = { x0 = 0, y0 = top + fadeH * a, x1 = w, y1 = top + fadeH * b,
        u0 = u0, v0 = fadeH * a / areaH, u1 = u1, v1 = fadeH * b / areaH, alpha = smoothstep((a + b) / 2) }
    end
  end
  out[#out + 1] = { x0 = 0, y0 = top + fadeH, x1 = w, y1 = h, u0 = u0, v0 = fadeH / areaH, u1 = u1, v1 = 1,
    alpha = 1 }
  return out
end

return M
