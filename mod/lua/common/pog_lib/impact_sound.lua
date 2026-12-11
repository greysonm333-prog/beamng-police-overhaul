--- The mod's own bullet impact sounds: which one for which hit, its files and variants (pure, unit-tested).
--
-- Greyson's pick 5 (2026-12-09, "impact feel"). The files are synthesized by tools/make_impact_sounds.py
-- (vanilla has no bullet sounds; a hit used to play the generic crash "part impact" clunk). Glass, lights and
-- mirrors keep the game's own glass recordings, which are good. The vehicle side (pog_ballistics) plays a
-- random variant on a pooled source, never the one played last, with the voice pool of pog_lib/gun_sound.
--
--   metal_ext  round into sheet steel, heard from outside     metal_int  the same from inside the car hit
--   ricochet   ping and falling whine (pistols, SMGs)         plastic    dull knock
--   ricochet_heavy  lower, longer howl with a crack (rifles, slugs, heavy rounds)
--   tire       thud and hiss                                  world      round stopped by concrete / asphalt
--   snap       supersonic crack of a round passing close by
local Data = require("pog_lib/impact_sound_data")

local M = {}

-- Playback volume per sound (1 = as loud as a gunshot file at volume 1). A hit on your own car is felt, the
-- snap is a very short click that needs the gain.
local VOLUME = { metal_ext = 0.9, metal_int = 1.2, ricochet = 0.55, ricochet_heavy = 0.65, plastic = 0.7,
  tire = 0.8, world = 0.8, snap = 1.3 }

-- Greyson, 2026-12-10 run: "the ricochets are way too loud up close, but sound fine farther away. also change
-- ricochet noise for heavy guns vs light smgs."
M.HEAVY_ROUND_J = 900      -- J: rifle rounds, slugs and up howl (5.56 has ~1700 J at the muzzle and stays above
                           -- this past 150 m); pistol, SMG rounds and buckshot pellets (under ~550 J) ping
M.RICOCHET_NEAR_GAIN = 0.3 -- a ricochet this close to the listener plays at this share of its volume ...
M.RICOCHET_NEAR_M = 8      -- m: ... inside this distance ...
M.RICOCHET_FULL_M = 35     -- m: ... rising to all of it from here on (the distance falloff does the rest)
local RICOCHET = { ricochet = true, ricochet_heavy = true }

local GLASS = { glass = true, windshield = true, light = true, mirror = true }

--- Number of variants of a sound (0 for an unknown name).
function M.variants(name)
  local lens = Data.LENGTH[name]
  return lens and #lens or 0
end

--- File, audible length (s) and bank key of variant n (default 1) of a sound; nil for an unknown name.
function M.file(name, n)
  local lens = Data.LENGTH[name]
  if not lens then return nil end
  n = math.max(1, math.min(#lens, n or 1))
  local key = name .. "_" .. n
  return Data.DIR .. "hit_" .. key .. ".ogg", lens[n], key
end

--- Playback volume of a sound (1 for an unknown name).
function M.volume(name)
  return VOLUME[name] or 1
end

--- Sound for a round hitting a car: kind and result of its first crossing, whether a pane shattered (kept
-- for symmetry with ballistics_data.impactSoundFor), and whether the listener sits inside this car.
-- nil = no own sound: play the game's event (glass, lights, mirrors).
function M.forCarHit(kind, result, _, inside, energyJ)
  if result == "ricochet" then return M.ricochetFor(energyJ) end
  if GLASS[kind] then return nil end
  if kind == "tire" then return "tire" end
  if kind == "plastic" then return "plastic" end
  return inside and "metal_int" or "metal_ext"
end

--- Sound for a round hitting the static world: result = "ricochet" | "stop"; energyJ = the round's muzzle energy.
function M.forWorldHit(result, energyJ)
  return result == "ricochet" and M.ricochetFor(energyJ) or "world"
end

--- Which ricochet a round makes: the heavy howl from HEAVY_ROUND_J of muzzle energy, else the light ping
-- (also when the energy is unknown).
function M.ricochetFor(energyJ)
  return (energyJ or 0) >= M.HEAVY_ROUND_J and "ricochet_heavy" or "ricochet"
end

--- Extra gain for a sound heard d metres away, on top of the usual distance falloff: ricochets are held
-- down close to the listener (a whine at full level next to your ear drowned everything), other sounds 1.
function M.nearGain(name, d)
  if not RICOCHET[name] or not d then return 1 end
  if d <= M.RICOCHET_NEAR_M then return M.RICOCHET_NEAR_GAIN end
  if d >= M.RICOCHET_FULL_M then return 1 end
  local k = (d - M.RICOCHET_NEAR_M) / (M.RICOCHET_FULL_M - M.RICOCHET_NEAR_M)
  return M.RICOCHET_NEAR_GAIN + (1 - M.RICOCHET_NEAR_GAIN) * k
end

return M
