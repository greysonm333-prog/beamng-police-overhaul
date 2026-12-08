--- Gunshot sound files and the small voice pool that plays them (pure, unit-tested).
--
-- The files are synthesized by tools/make_gun_sounds.py: per weapon an outside version (ext) and a version
-- for a shot fired inside the car the camera is in (int). The vehicle side creates up to VOICES sources per
-- file so rapid fire does not cut the previous shot's tail; a voice is free again once its audible length
-- (scaled by pitch) has passed, otherwise the oldest voice is reused.
local Data = require("pog_lib/gun_sound_data")

local M = {}

M.VOICES = 3            -- sources per file (a 750 rpm rifle fires 0.08 s apart; tails overlap)
M.PITCH_JITTER = 0.03   -- +-3 % per shot so repeated shots do not sound machine-identical
M.DESCRIPTION = "AudioDefault3D" -- non-looping 3D SFXDescription (named by modders' SFXProfile json)
M.ALIAS = { slug = "shotgun" }   -- weapons that share another weapon's sound

--- File, audible length (s) and bank key for a weapon's shot, or nil for a weapon without a file.
function M.file(weapon, interior)
  local name = M.ALIAS[weapon] or weapon
  local len = Data.LENGTH[name]
  if not len then return nil end
  local kind = interior and "int" or "ext"
  return Data.DIR .. "gun_" .. name .. "_" .. kind .. ".ogg", len[kind], name .. "_" .. kind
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
