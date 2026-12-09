-- pog_lib/radar_detector: what the player's radar detector picks up from police radar. Pure math.
--
-- Police units run moving radar (pog_chase_perception: a beam RADAR_HALF_ANGLE_DEG wide, front and
-- rear, reading out to RADAR_RANGE_M). A detector hears that beam much farther than the radar can
-- read a speed, which is the whole point of having one: inside the beam it alerts out to
-- DETECT_FACTOR x the radar range. Outside the beam it only hears reflections, weaker and closer
-- (SCATTER_*). Strength 0..1 drives the bars and the beep rate.
--
--   local hit = det.scan(player, emitters, { radarRange = 250 })
--   -- player = { pos, dir }, emitters = { { id, pos, dir } }; nil when nothing is heard
--   -- hit = { strength, bars, arrow = "front" | "rear" | "side", band, ghz, distance, id }

local M = {}

M.RADAR_RANGE_M = 250       -- default; the caller passes pog_chase_perception.RADAR_RANGE_M
M.BEAM_HALF_ANGLE_DEG = 25  -- matches the police radar beam
M.DETECT_FACTOR = 2.2       -- alert range inside the beam, as a multiple of the radar range
M.SCATTER_FACTOR = 0.9      -- alert range from reflections outside the beam
M.SCATTER_GAIN = 0.45       -- reflections are this much weaker
M.BARS = 8
M.FRONT_DEG = 60            -- bearing from the player's heading counted as "front" (and 180-60 "rear")
M.BEEP_SLOW_S = 1.2         -- beep interval at the weakest alert
M.BEEP_FAST_S = 0.09        -- beep interval at full strength
M.ATTACK_PER_S = 8          -- smoothing: strength rises fast...
M.RELEASE_PER_S = 0.7       -- ...and falls slowly, so a passing unit does not flicker

-- Police Ka-band frequencies (GHz) a unit's radar may use; picked per unit so it stays stable.
M.KA_GHZ = { 33.800, 34.700, 35.500 }

local function d2(a, b)
  return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
end

-- Angle (deg, 0..180) between a heading and the direction from `from` to `to`.
local function bearing(from, dir, to)
  local dx, dy = to.x - from.x, to.y - from.y
  local len = math.sqrt(dx * dx + dy * dy)
  local dl = math.sqrt((dir.x or 0) ^ 2 + (dir.y or 0) ^ 2)
  if len < 1e-6 or dl < 1e-6 then return 0 end
  local c = (dx * dir.x + dy * dir.y) / (len * dl)
  return math.deg(math.acos(math.max(-1, math.min(1, c))))
end

local function inBeam(emitter, target)
  local b = bearing(emitter.pos, emitter.dir, target)
  return b <= M.BEAM_HALF_ANGLE_DEG or b >= 180 - M.BEAM_HALF_ANGLE_DEG
end

function M.frequency(id)
  local n = math.floor(math.abs(tonumber(id) or 0))
  return M.KA_GHZ[(n % #M.KA_GHZ) + 1] + (n % 7) * 0.003
end

function M.arrow(player, pos)
  local b = bearing(player.pos, player.dir, pos)
  if b <= M.FRONT_DEG then return "front" end
  if b >= 180 - M.FRONT_DEG then return "rear" end
  return "side"
end

-- Signal strength 0..1 of one emitter at the player.
function M.signal(player, emitter, radarRange)
  local r = radarRange or M.RADAR_RANGE_M
  local d = d2(player.pos, emitter.pos)
  local beam = inBeam(emitter, player.pos)
  local range = r * (beam and M.DETECT_FACTOR or M.SCATTER_FACTOR)
  if d >= range then return 0, d end
  local s = (1 - d / range) ^ 0.7
  if not beam then s = s * M.SCATTER_GAIN end
  return s, d
end

function M.scan(player, emitters, opts)
  if type(player) ~= "table" or not player.pos or not player.dir then return nil end
  local best, bestS, bestD = nil, 0, nil
  for _, e in ipairs(emitters or {}) do
    if e.pos and e.dir then
      local s, d = M.signal(player, e, opts and opts.radarRange)
      if s > bestS then best, bestS, bestD = e, s, d end
    end
  end
  if not best then return nil end
  return { strength = bestS, bars = M.bars(bestS), arrow = M.arrow(player, best.pos), band = "Ka",
    ghz = M.frequency(best.id), distance = bestD, id = best.id }
end

function M.bars(strength)
  if not strength or strength <= 0 then return 0 end
  return math.max(1, math.min(M.BARS, math.ceil(strength * M.BARS)))
end

-- Seconds between beeps for a strength (0 = silent -> nil).
function M.beepInterval(strength)
  if not strength or strength <= 0 then return nil end
  local s = math.min(1, strength)
  return M.BEEP_SLOW_S + (M.BEEP_FAST_S - M.BEEP_SLOW_S) * s
end

-- Smoothed strength: rises at ATTACK_PER_S, falls at RELEASE_PER_S (both per second).
function M.smooth(prev, target, dt)
  prev, target = prev or 0, target or 0
  if target > prev then return math.min(target, prev + M.ATTACK_PER_S * dt) end
  return math.max(target, prev - M.RELEASE_PER_S * dt)
end

return M
