--- Gunshot sound files and the small voice pool that plays them (pure, unit-tested).
--
-- Real recordings (Free Firearm Sound Library, CC0 1.0), cut by tools/import_gun_sounds.py: per sound up to
-- three separate shots (variants), each as an outside version (ext) and two versions for a shot fired inside
-- the car the camera is in: int (a window is open or broken) and cab (every window up: the blast is trapped).
-- The `interior` argument below takes false/nil (ext), true or "int" (int) and "cab" (cab; int when a sound has
-- no cab files). Weapons name their sound in ballistics_data (WEAPONS[id].sound). A shot picks a
-- random variant, never the one played last, so rapid fire does not sound machine-identical. The vehicle side
-- creates up to VOICES sources per file so rapid fire does not cut the previous shot's tail; a voice is free
-- again once its audible length (scaled by pitch) has passed, otherwise the oldest voice is reused.
local Data = require("pog_lib/gun_sound_data")
local D = require("pog_lib/ballistics_data")

local M = {}

M.VOICES = 3            -- sources per file (a 750 rpm rifle fires 0.08 s apart; tails overlap)
M.PITCH_JITTER = 0.03   -- +-3 % per shot on top of the variant
M.DESCRIPTION = "AudioDefault3D" -- non-looping 3D SFXDescription (run 5: shots heard, no source failure logged)

--- Sound id of a weapon (WEAPONS[id].sound, else the id itself), or nil when it has no recording.
function M.soundOf(weapon)
  local w = D.WEAPONS[weapon]
  local name = w and w.sound or weapon
  return Data.LENGTH[name] and name or nil
end

--- Which version an `interior` argument names for a recorded sound: "ext", "int" or "cab".
function M.kindOf(name, interior)
  if not interior then return "ext" end
  if interior == "cab" and Data.LENGTH[name] and Data.LENGTH[name].cab and #Data.LENGTH[name].cab > 0 then
    return "cab"
  end
  return "int"
end

--- Number of recorded variants of a weapon's sound (0 without a recording).
function M.variants(weapon, interior)
  local name = M.soundOf(weapon)
  if not name then return 0 end
  return #Data.LENGTH[name][M.kindOf(name, interior)]
end

--- Variant to play: from r in [0, 1), skipping `last` when there is more than one.
function M.pickVariant(count, r, last)
  if count <= 1 then return 1 end
  if last and last >= 1 and last <= count then
    local n = 1 + math.floor((r or 0) * (count - 1)) -- one of the other count - 1
    if n >= last then n = n + 1 end
    return math.min(n, count)
  end
  return math.min(count, 1 + math.floor((r or 0) * count))
end

--- File, audible length (s) and bank key of variant n (default 1) of a weapon's shot; nil without a file.
function M.file(weapon, interior, n)
  local name = M.soundOf(weapon)
  if not name then return nil end
  local kind = M.kindOf(name, interior)
  local lens = Data.LENGTH[name][kind]
  n = math.max(1, math.min(#lens, n or 1))
  local key = name .. "_" .. kind .. "_" .. n
  return Data.DIR .. "gun_" .. key .. ".ogg", lens[n], key
end

--- Pitch for one shot: 1 +- PITCH_JITTER from r in [0, 1).
function M.pitch(r)
  return 1 + (2 * (r or 0.5) - 1) * M.PITCH_JITTER
end

--- Voice to play on in a bank entry { voices = { { snd, busyUntil } ... } } at time now (s).
-- Returns the index of a free voice, "new" when every voice is busy and the pool may still grow, or the
-- index of the voice that frees soonest (the oldest shot) when the pool is full.
function M.pickVoice(entry, now)
  local voices = entry.voices
  local oldest, oldestT = nil, math.huge
  for i, voice in ipairs(voices) do
    if voice.busyUntil <= now then return i end
    if voice.busyUntil < oldestT then oldest, oldestT = i, voice.busyUntil end
  end
  if #voices < M.VOICES then return "new" end
  return oldest
end

--- Mark voice i busy for one shot of the given audible length at pitch.
function M.occupy(entry, i, now, length, pitch)
  entry.voices[i].busyUntil = now + length / math.max(pitch or 1, 0.1)
end

return M
