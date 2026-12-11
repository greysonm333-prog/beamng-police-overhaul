--- Ringing ears after gunfire inside a car (pure, unit-tested).
--
-- Greyson 2026-12-11: "how it feels to shoot while in your car ... I'm fine if it's really loud ... realism".
-- A gun fired in a closed car is 150-175 dB at the ear (NIOSH: most guns over 140 dB at the shooter); people
-- describe a high whine and dull, muffled hearing afterwards. This module keeps one number, the level (0..1) of
-- that "blast exposure": every shot fired inside the car adds a dose (bigger guns more, the window-up cabin
-- most), and the level recovers over RECOVER_S. The game side turns the level into
--   * the whine: a ringing tone (hit_ring) started at RING_GAIN x level when the level jumps (ringCue);
--   * muffling: the game's own audio blur parameter, and our own sounds turned down (duck).
-- strength (setting) scales every dose; 0 = off.
local M = {}

M.RECOVER_S = 4.0         -- s: time constant the level falls back with
M.SEALED = 1.0            -- dose factor: every window up (the blast is trapped)
M.OPEN = 0.55             -- dose factor: a window open or broken
M.DOSE_MIN, M.DOSE_MAX = 0.12, 0.6 -- dose of the weakest (.38, ~300 J) and the strongest rounds (.50 BMG)
M.DOSE_REF_J = 300        -- J of muzzle energy that gives DOSE_MIN; each tenfold more energy adds DOSE_PER_DECADE
M.DOSE_PER_DECADE = 0.2
M.RING_FROM = 0.18        -- a whine starts when the level is above this ...
M.RING_STEP = 0.12        -- ... and has risen at least this much since the last whine started ...
M.RING_REPEAT_S = 3.5     -- ... or the last one started this long ago (its baked fade has run down)
M.RING_GAIN = 1.0         -- whine volume per level
M.DUCK = 0.6              -- at level 1 our own sounds play at 1 - DUCK
M.BLUR_FROM = 0.15        -- the game's audio blur starts above this level ...
M.BLUR_FULL = 0.7         -- ... and is full from here

--- New hearing state.
function M.new()
  return { level = 0, t = 0, ringLevel = 0, ringT = -math.huge }
end

--- Level at time now (s), with the recovery since the last change applied.
function M.level(st, now)
  local dt = math.max(0, (now or st.t) - st.t)
  return st.level * math.exp(-dt / M.RECOVER_S)
end

--- Dose of one shot: muzzle energy (J) of the round, sealed = every window up, strength = the setting.
function M.dose(energyJ, sealed, strength)
  local e = math.max(1, energyJ or M.DOSE_REF_J)
  local d = M.DOSE_MIN + M.DOSE_PER_DECADE * math.max(0, math.log10(e / M.DOSE_REF_J))
  d = math.min(M.DOSE_MAX, d)
  return d * (sealed and M.SEALED or M.OPEN) * math.max(0, strength or 1)
end

--- A shot fired inside the car at time now. Returns the new level.
function M.shot(st, now, energyJ, sealed, strength)
  local l = math.min(1, M.level(st, now) + M.dose(energyJ, sealed, strength))
  st.level, st.t = l, now
  return l
end

--- Volume for a new whine now, or nil when none should start (see RING_FROM / RING_STEP / RING_REPEAT_S).
function M.ringCue(st, now)
  local l = M.level(st, now)
  if l < M.RING_FROM then return nil end
  if l - st.ringLevel < M.RING_STEP and now - st.ringT < M.RING_REPEAT_S then return nil end
  st.ringLevel, st.ringT = l, now
  return M.RING_GAIN * l
end

--- Factor for our own sounds at time now (1 = untouched).
function M.duck(st, now)
  return 1 - M.DUCK * M.level(st, now)
end

--- The game's audio blur (0..1) at time now.
function M.blur(st, now)
  local l = M.level(st, now)
  if l <= M.BLUR_FROM then return 0 end
  return math.min(1, (l - M.BLUR_FROM) / (M.BLUR_FULL - M.BLUR_FROM))
end

--- Forget everything (level end, setting off).
function M.reset(st)
  st.level, st.t, st.ringLevel, st.ringT = 0, 0, 0, -math.huge
end

return M
