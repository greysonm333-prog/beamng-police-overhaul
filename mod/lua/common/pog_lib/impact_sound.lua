--- The mod's own bullet impact sounds: which one for which hit, its files and variants, and the follow-up
-- sounds of a hit (pure, unit-tested).
--
-- The files are synthesized by tools/make_impact_sounds.py (vanilla has no bullet sounds). Since 2026-12-11
-- (Greyson: "what gunshots sound like hitting your car, and different parts of your car ... realism") every
-- part of a car the hit model tells apart sounds like what it is, each with a version heard from inside the
-- car that is hit (_int: the shell thumps like a drum, highs blocked, close reflections):
--
--   panel     sheet steel (doors, fenders, hood, roof): crack, short metallic thwack, the panel's low bong
--   block     engine block, oil pan: dead, heavy clunk      radiator  soft punch, then coolant spraying out
--   tank      fuel tank: hollow bonk, a little slosh        rim       alloy wheel: bright ping
--   tire      dull thup and air rushing out                 plastic   bumper cover, trim: pock and rattle
--   cabin     (inside only) a round ending in a seat or the dash
--   ricochet / ricochet_heavy  the whine of a round glancing off (light / heavy rounds)
--   world     a round stopped by concrete or asphalt         snap      supersonic crack of a near miss
-- Follow-ups (M.followUps): glassrain (tempered glass falling after a side window shatters), drip (fuel running
-- out of a holed tank). Other files: brass_small / brass_large / shell (spent cases landing in the car, played
-- by the player's gun) and ring (ringing ears, pog_lib/hearing).
-- Glass, windshields, lights and mirrors keep the game's own glass recordings, which are good. The vehicle side
-- (pog_ballistics) plays a random variant on a pooled source, never the one played last.
local Data = require("pog_lib/impact_sound_data")

local M = {}

-- Playback volume per sound (1 = as loud as a gunshot file at volume 1). A hit on your own car is felt; the
-- snap is a very short click that needs the gain.
local VOLUME = {
  panel_ext = 0.9, panel_int = 1.25, block_ext = 0.85, block_int = 1.0, radiator_ext = 0.8, radiator_int = 0.9,
  tank_ext = 0.85, tank_int = 1.0, rim_ext = 0.8, rim_int = 0.95, tire_ext = 0.8, tire_int = 0.95,
  plastic_ext = 0.7, plastic_int = 0.9, cabin_int = 1.1, glassrain_ext = 0.55, glassrain_int = 0.7,
  drip_ext = 0.45, ricochet = 0.55, ricochet_heavy = 0.65, world = 0.8, snap = 1.3,
  brass_small = 0.5, brass_large = 0.55, shell = 0.5, ring = 0.35,
}

-- Hit model part kind (pog_lib/vehicle_hits) -> sound. Glass kinds are absent: the game's recordings play.
local PART = {
  steel = "panel", plastic = "plastic", tire = "tire", rim = "rim", engine = "block", oilPan = "block",
  radiator = "radiator", oilRadiator = "radiator", fuelTank = "tank",
}
M.PART = PART

-- Greyson, 2026-12-10 run: "the ricochets are way too loud up close, but sound fine farther away. also change
-- ricochet noise for heavy guns vs light smgs."
M.HEAVY_ROUND_J = 900      -- J: rifle rounds, slugs and up howl (5.56 has ~1700 J at the muzzle and stays above
                           -- this past 150 m); pistol, SMG rounds and buckshot pellets (under ~550 J) ping
M.RICOCHET_NEAR_GAIN = 0.3 -- a ricochet this close to the listener plays at this share of its volume ...
M.RICOCHET_NEAR_M = 8      -- m: ... inside this distance ...
M.RICOCHET_FULL_M = 35     -- m: ... rising to all of it from here on (the distance falloff does the rest)
local RICOCHET = { ricochet = true, ricochet_heavy = true }

-- Follow-ups of one hit (M.followUps). Delays are s after the hit sound.
M.NEXT_PART_DELAY = 0.004  -- the round reaching the next part it crosses (a door's inner skin, the far side)
M.NEXT_PART_GAIN = 0.55    -- ... is quieter: the round lost most of its energy in the first
M.CABIN_DELAY = 0.006      -- a round through the outer skin of the car the listener sits in ends in the cabin
M.CABIN_GAIN = 0.85
M.GLASSRAIN_DELAY = 0.04   -- the cubes of a shattered side window start falling
M.DRIP_DELAY = 0.35        -- fuel starts running out of a holed tank
M.MAX_FOLLOW_UPS = 3
local INTO_CABIN = { steel = true, plastic = true, glass = true }  -- a round through these can end in the cabin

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

--- Which ricochet a round makes: the heavy howl from HEAVY_ROUND_J of muzzle energy, else the light ping
-- (also when the energy is unknown).
function M.ricochetFor(energyJ)
  return (energyJ or 0) >= M.HEAVY_ROUND_J and "ricochet_heavy" or "ricochet"
end

--- Sound of one part hit: part kind (rim = a wheel triangle that is not the tyre), whether the listener sits
-- inside the car that is hit. nil for glass kinds (the game's recordings) and unknown kinds.
function M.partSound(kind, inside, rim)
  local part = (kind == "tire" and rim) and "rim" or PART[kind]
  if not part then return nil end
  if inside then return part .. "_int" end
  return part .. "_ext"
end

--- Sound for a round hitting a car: kind and result of its first crossing, (unused, kept for symmetry with
-- ballistics_data.impactSoundFor), whether the listener sits inside this car, the round's energy (J) and
-- whether the triangle hit is a wheel's rim. nil = no own sound: play the game's event (glass, lights, mirrors).
function M.forCarHit(kind, result, _, inside, energyJ, rim)
  if result == "ricochet" then return M.ricochetFor(energyJ) end
  return M.partSound(kind, inside, rim)
end

--- Sound for a round hitting the static world: result = "ricochet" | "stop"; energyJ = the round's muzzle energy.
function M.forWorldHit(result, energyJ)
  return result == "ricochet" and M.ricochetFor(energyJ) or "world"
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

--- The sounds that follow the first one of a hit, from the hit model's result:
--   crossings = { { kind, result, rim, pos } ... } in the order the round met them,
--   effects = { { type, kind } ... }, inside = the listener sits in the car that is hit.
-- Returns a list of { name, delay (s), gain (on top of the sound's own volume), crossing (index, where it
-- plays; nil = where the first one played) }, at most MAX_FOLLOW_UPS:
--   * the next part the round crosses, if it is a different part with an own sound (a round through a door
--     that then hits the engine, or the far side of the car);
--   * inside the car: the round ending in the cabin after it went through the outer skin;
--   * glass cubes falling after a side window shattered; fuel dripping from a holed tank.
function M.followUps(crossings, effects, inside)
  local out = {}
  local function add(name, delay, gain, crossing)
    if #out < M.MAX_FOLLOW_UPS and name and M.variants(name) > 0 then
      out[#out + 1] = { name = name, delay = delay, gain = gain, crossing = crossing }
    end
  end
  crossings, effects = crossings or {}, effects or {}
  local first = crossings[1]
  if first then
    local firstSound = first.result ~= "ricochet" and M.partSound(first.kind, inside, first.rim) or nil
    for i = 2, #crossings do
      local c = crossings[i]
      if c.result ~= "ricochet" then
        local s = M.partSound(c.kind, inside, c.rim)
        if s and s ~= firstSound then
          add(s, M.NEXT_PART_DELAY, M.NEXT_PART_GAIN, i)
          break
        end
      end
    end
    if inside and first.result == "penetrate" and INTO_CABIN[first.kind] then
      add("cabin_int", M.CABIN_DELAY, M.CABIN_GAIN)
    end
  end
  local rain, drip = false, false
  for _, e in ipairs(effects) do
    if e.type == "glassShatter" and e.kind == "glass" then rain = true end
    if e.kind == "fuelTank" and (e.type == "breakBeam" or e.type == "breakGroup") then drip = true end
  end
  if rain then add(inside and "glassrain_int" or "glassrain_ext", M.GLASSRAIN_DELAY, 1) end
  if drip then add("drip_ext", M.DRIP_DELAY, 1) end
  return out
end

return M
