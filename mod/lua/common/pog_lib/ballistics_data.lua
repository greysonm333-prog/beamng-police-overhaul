-- pog_lib/ballistics_data: rounds, weapons and surface materials for the bullet system.
--
-- Shared by the GE VM (flight, world impacts) and the vehicle VMs (car impacts), loaded
-- with require("pog_lib/ballistics_data"). Pure data plus small lookup helpers.
--
-- Rounds use published nominal figures (mass, muzzle velocity, diameter) for common US
-- police and civilian loads; cd is a rough form-drag coefficient chosen so the drop and
-- velocity loss over 100 m are in the right range. They are a starting point to tune in
-- game, not a ballistics table.
--
-- Materials: k = joules per mm of thickness per mm of caliber (see pog_lib/ballistics.impact),
-- thickness in mm, ricochetDeg = grazing angle below which the round glances off,
-- ricochetKeep = share of speed kept on a ricochet, deflectDeg = max path change after
-- going through. Car steel is calibrated so 0.8 mm costs a 9 mm round ~120 J.

local M = {}

local GRAIN = 6.479891e-5   -- kg per grain

-- Rounds ---------------------------------------------------------------------------------------------
-- pellets > 1 fires several projectiles per shot (buckshot).
M.ROUNDS = {
  ["9mm"] = { label = "9x19 mm 124 gr FMJ", mass = 124 * GRAIN, diameter = 0.00901, speed = 360, cd = 0.30 },
  ["40sw"] = { label = ".40 S&W 180 gr JHP", mass = 180 * GRAIN, diameter = 0.01016, speed = 300, cd = 0.32 },
  ["556"] = { label = "5.56x45 mm 62 gr", mass = 62 * GRAIN, diameter = 0.0057, speed = 930, cd = 0.27, tracer = true },
  ["308"] = { label = ".308 Win 150 gr", mass = 150 * GRAIN, diameter = 0.00782, speed = 860, cd = 0.26 },
  ["00buck"] = { label = "12 ga 00 buckshot (9 pellets)", mass = 54 * GRAIN, diameter = 0.00838, speed = 400,
    cd = 0.47, pellets = 9, pelletSpreadDeg = 0.8 },
  ["slug"] = { label = "12 ga 1 oz slug", mass = 437.5 * GRAIN, diameter = 0.0185, speed = 480, cd = 0.40 },
  ["762x39"] = { label = "7.62x39 mm 123 gr FMJ", mass = 123 * GRAIN, diameter = 0.00791, speed = 715, cd = 0.30 },
  ["38spl"] = { label = ".38 Special 158 gr", mass = 158 * GRAIN, diameter = 0.00907, speed = 270, cd = 0.33 },
  ["50bmg"] = { label = ".50 BMG 660 gr (test round)", mass = 660 * GRAIN, diameter = 0.0127, speed = 890,
    cd = 0.25, tracer = true },
}

-- Weapons --------------------------------------------------------------------------------------------
-- rpm: fastest repeat rate; auto: holds fire; spreadDeg: shooter + weapon error (1 sigma); sound: recorded
-- gunshot (pog_lib/gun_sound_data); pelletSpreadDeg overrides the round's (short barrel).
M.WEAPONS = {
  -- police pool
  pistol = { label = "Duty pistol (9 mm)", round = "9mm", rpm = 400, auto = false, spreadDeg = 0.35, magazine = 17,
    sound = "pistol9" },
  pistol40 = { label = "Duty pistol (.40)", round = "40sw", rpm = 360, auto = false, spreadDeg = 0.40, magazine = 15,
    sound = "pistol45" },
  rifle = { label = "Patrol rifle (5.56)", round = "556", rpm = 750, auto = true, spreadDeg = 0.12, magazine = 30,
    sound = "ar15" },
  shotgun = { label = "Shotgun (00 buck)", round = "00buck", rpm = 70, auto = false, spreadDeg = 0.25, magazine = 6,
    sound = "shotgun" },
  slug = { label = "Shotgun (slug)", round = "slug", rpm = 70, auto = false, spreadDeg = 0.30, magazine = 6,
    sound = "shotgun" },
  marksman = { label = "Marksman rifle (.308)", round = "308", rpm = 120, auto = false, spreadDeg = 0.05,
    magazine = 10, sound = "marksman" },
  -- player (street) pool
  glock = { label = "Glock 19 (9 mm)", round = "9mm", rpm = 450, auto = false, spreadDeg = 0.40, magazine = 15,
    sound = "pistol9" },
  glockauto = { label = "Glock, auto switch (9 mm)", round = "9mm", rpm = 1100, auto = true, spreadDeg = 0.55,
    magazine = 31, sound = "pistol9" },
  revolver = { label = ".38 snub revolver", round = "38spl", rpm = 220, auto = false, spreadDeg = 0.50,
    magazine = 5, sound = "revolver" },
  smg = { label = "Micro SMG (9 mm)", round = "9mm", rpm = 950, auto = true, spreadDeg = 0.45, magazine = 32,
    sound = "smg" },
  draco = { label = "AK pistol (7.62x39)", round = "762x39", rpm = 500, auto = false, spreadDeg = 0.30,
    magazine = 30, sound = "ak47" },
  ak = { label = "AK-47 (7.62x39)", round = "762x39", rpm = 600, auto = true, spreadDeg = 0.18, magazine = 30,
    sound = "ak47" },
  ar15 = { label = "AR-15 (5.56)", round = "556", rpm = 600, auto = false, spreadDeg = 0.14, magazine = 30,
    sound = "ar15" },
  sawedoff = { label = "Sawed-off shotgun", round = "00buck", rpm = 200, auto = false, spreadDeg = 0.50,
    magazine = 2, pelletSpreadDeg = 2.2, sound = "sawedoff" },
  -- test
  heavy = { label = "Test: .50 BMG", round = "50bmg", rpm = 600, auto = true, spreadDeg = 0.10, magazine = 10,
    sound = "heavy" },
}

--- Who carries what. police: the duty kit future police shooters draw from; player: the street guns the player's
--- gun cycles through (Greyson 2026-12-08: "cops have a gun pool, player has a gun pool with glocks / smgs / ars").
M.POOLS = {
  police = { "pistol", "pistol40", "rifle", "shotgun", "slug", "marksman" },
  player = { "glock", "glockauto", "revolver", "smg", "draco", "ak", "ar15", "sawedoff" },
  test = { "heavy" },
}

--- Every weapon, police first (the weapons test bench lists and cycles all of them).
M.WEAPON_ORDER = {}
for _, pool in ipairs({ "police", "player", "test" }) do
  for _, id in ipairs(M.POOLS[pool]) do M.WEAPON_ORDER[#M.WEAPON_ORDER + 1] = id end
end

--- Every weapon in the order the player's gun lists and cycles them: street guns first, then the police duty guns,
--- then the test guns (Greyson 2026-12-11: "pick any weapon from a dropdown").
M.GUN_ORDER = {}
for _, pool in ipairs({ "player", "police", "test" }) do
  for _, id in ipairs(M.POOLS[pool]) do M.GUN_ORDER[#M.GUN_ORDER + 1] = id end
end

-- Recoil bloom: each shot adds `perShot` heat (0..1); heat decays with time constant `recoverS`; the spread is
-- spreadDeg * (1 + heat * maxFactor). Rapid fire opens the group, a pause brings it back.
M.BLOOM = {
  pistol = { perShot = 0.30, maxFactor = 3, recoverS = 0.35 },
  pistol40 = { perShot = 0.35, maxFactor = 3, recoverS = 0.40 },
  rifle = { perShot = 0.10, maxFactor = 5, recoverS = 0.30 },
  shotgun = { perShot = 0.60, maxFactor = 2, recoverS = 0.60 },
  slug = { perShot = 0.60, maxFactor = 2, recoverS = 0.60 },
  marksman = { perShot = 0.80, maxFactor = 4, recoverS = 0.80 },
  heavy = { perShot = 0.15, maxFactor = 6, recoverS = 0.40 },
  glock = { perShot = 0.32, maxFactor = 3, recoverS = 0.35 },
  glockauto = { perShot = 0.22, maxFactor = 6, recoverS = 0.45 },
  revolver = { perShot = 0.45, maxFactor = 3, recoverS = 0.45 },
  smg = { perShot = 0.14, maxFactor = 5, recoverS = 0.35 },
  draco = { perShot = 0.40, maxFactor = 4, recoverS = 0.50 },
  ak = { perShot = 0.14, maxFactor = 5, recoverS = 0.35 },
  ar15 = { perShot = 0.18, maxFactor = 4, recoverS = 0.30 },
  sawedoff = { perShot = 0.70, maxFactor = 2, recoverS = 0.60 },
}

-- Player gun: magazine, reload (Greyson: "kinda short"), reticle recoil (deg up, +- deg sideways).
M.HANDLING = {
  pistol = { magazine = 17, reloadS = 1.2, recoil = { pitch = 1.6, yaw = 0.6 } },
  pistol40 = { magazine = 15, reloadS = 1.2, recoil = { pitch = 2.0, yaw = 0.7 } },
  rifle = { magazine = 30, reloadS = 1.7, recoil = { pitch = 0.9, yaw = 0.45 } },
  shotgun = { magazine = 6, reloadS = 2.0, recoil = { pitch = 4.0, yaw = 1.0 } },
  slug = { magazine = 6, reloadS = 2.0, recoil = { pitch = 4.5, yaw = 1.0 } },
  marksman = { magazine = 10, reloadS = 1.8, recoil = { pitch = 2.5, yaw = 0.6 } },
  heavy = { magazine = 10, reloadS = 2.4, recoil = { pitch = 5.0, yaw = 1.2 } },
  glock = { magazine = 15, reloadS = 1.1, recoil = { pitch = 1.8, yaw = 0.7 } },
  glockauto = { magazine = 31, reloadS = 1.4, recoil = { pitch = 1.4, yaw = 1.1 } },
  revolver = { magazine = 5, reloadS = 2.2, recoil = { pitch = 2.6, yaw = 0.8 } },
  smg = { magazine = 32, reloadS = 1.5, recoil = { pitch = 0.9, yaw = 0.7 } },
  draco = { magazine = 30, reloadS = 1.8, recoil = { pitch = 2.4, yaw = 1.0 } },
  ak = { magazine = 30, reloadS = 1.9, recoil = { pitch = 1.2, yaw = 0.6 } },
  ar15 = { magazine = 30, reloadS = 1.7, recoil = { pitch = 1.0, yaw = 0.45 } },
  sawedoff = { magazine = 2, reloadS = 1.8, recoil = { pitch = 5.0, yaw = 1.4 } },
}

-- Materials ------------------------------------------------------------------------------------------
M.MATERIALS = {
  -- vehicle
  steel = { k = 16.7, thickness = 0.8, ricochetDeg = 10, ricochetKeep = 0.65, deflectDeg = 4 },
  plastic = { k = 2.0, thickness = 3.0, ricochetDeg = 4, ricochetKeep = 0.5, deflectDeg = 3 },
  glass = { k = 3.5, thickness = 4.0, ricochetDeg = 6, ricochetKeep = 0.5, deflectDeg = 3 },
  windshield = { k = 4.5, thickness = 6.0, ricochetDeg = 8, ricochetKeep = 0.5, deflectDeg = 6 },
  rubber = { k = 1.5, thickness = 10.0, ricochetDeg = 0, deflectDeg = 2 },
  wheel = { k = 16.7, thickness = 5.0, ricochetDeg = 12, ricochetKeep = 0.6, deflectDeg = 6 },
  engine = { k = 16.7, thickness = 40.0, ricochetDeg = 15, ricochetKeep = 0.5, deflectDeg = 8 },
  -- world
  concrete = { stops = true, ricochetDeg = 14, ricochetKeep = 0.55, deflectDeg = 5 },
  asphalt = { stops = true, ricochetDeg = 9, ricochetKeep = 0.6, deflectDeg = 4 },
  terrain = { stops = true, ricochetDeg = 4, ricochetKeep = 0.4, deflectDeg = 6 },
}

-- Node material ids used by vehicles (particles.json order; beamstate.lua checks 3 for
-- plastic and 6 for wood).
M.NODE_MATERIAL = { [2] = "steel", [3] = "plastic", [4] = "rubber", [5] = "glass", [6] = "plastic" }

-- Vanilla particle effect numbers (BNGP_<n>) used for hits; beamstate.lua uses 56-58 for
-- plastic chunks and 68/69 for glass shards; particles.json uses 1 for metal sparks.
M.PARTICLES = {
  sparks = 1, glass1 = 68, glass2 = 69, plastic = 56, dust = 4,
}

-- Vanilla FMOD events (vehicle sounds.lua).
M.SOUNDS = {
  metal = "event:>Destruction>Vehicle>vehicle_part_impact",
  plastic = "event:>Destruction>Vehicle>vehicle_part_impact_plastic",
  break_ = "event:>Destruction>Vehicle>vehicle_part_break",
  -- Placeholder gunshot: vanilla has no gun sounds, this is an exhaust backfire crack (a vanilla FMOD event
  -- used by combustion engines), pitched per weapon below. Replace with a real gunshot bank later.
  shot = "event:>Vehicle>Afterfire>01_Single_EQ1",
  -- Placeholders too (vanilla has no bullet sounds): supersonic crack of a round passing close to the
  -- listener (the backfire crack, pitched up), ricochet ping and world impact thud (vanilla part impacts).
  crack = "event:>Vehicle>Afterfire>01_Single_EQ1",
  ricochet = "event:>Destruction>Vehicle>vehicle_part_impact",
  impactWorld = "event:>Destruction>Vehicle>vehicle_part_impact_plastic",
  -- Glass: vanilla events named in the game's own car jbeam (roamer glass/door parts, 0.40.6): the
  -- windshield impact for a splinter, a glass break for a shattering pane, the exterior lens break for lights.
  glassCrack = "event:>Destruction>Vehicle>Glass>impact_glass_windscreen_01",
  glassShatter = {
    "event:>Destruction>Vehicle>Glass>glassbreaksound1", "event:>Destruction>Vehicle>Glass>glassbreaksound2",
    "event:>Destruction>Vehicle>Glass>glassbreaksound3", "event:>Destruction>Vehicle>Glass>glassbreaksound5",
    "event:>Destruction>Vehicle>Glass>glassbreaksound6",
  },
  lightBreak = "event:>Destruction>Vehicle>Glass>extglassbreaksound2",
  -- Tyre: no bullet-into-rubber sound in vanilla; a low-pitched plastic part impact reads as a dull thud.
  tire = "event:>Destruction>Vehicle>vehicle_part_impact_plastic",
  -- Player gun placeholders (vanilla has no gun sounds). Interior clicks named in the game's jbeam: magazine
  -- out/in for reloads; a soft, high-pitched click, very quiet, for brass landing on seats/carpet (Greyson:
  -- muted, no metal-on-metal tinkle).
  magOut = "event:>Vehicle>Interior>Indicator>FIPA_Click",
  magIn = "event:>Vehicle>Interior>Indicator>FIPA_Clack",
  brass = "event:>Vehicle>Interior>Indicator>FIPA_Click",
  dryFire = "event:>Vehicle>Interior>Indicator>FIPA_Click",
}

--- Pitch for the car impact sound of a surface kind (pairs with M.impactSoundFor).
M.IMPACT_PITCH = { steel = 1.4, plastic = 1.4, light = 1.3, tire = 0.55, glass = 1.25, windshield = 1.0 }

--- Sound event for a car hit: first crossing kind, whether a pane shattered, a random number 0..1.
function M.impactSoundFor(kind, shattered, r)
  if kind == "glass" or kind == "windshield" or kind == "mirror" then
    if shattered then
      local list = M.SOUNDS.glassShatter
      return list[math.min(#list, 1 + math.floor((r or 0) * #list))]
    end
    return M.SOUNDS.glassCrack
  elseif kind == "light" then
    return M.SOUNDS.lightBreak
  elseif kind == "tire" then
    return M.SOUNDS.tire
  elseif kind == "plastic" then
    return M.SOUNDS.plastic
  end
  return M.SOUNDS.metal
end

--- Gunshot pitch per weapon (placeholder sound above); unknown weapons use 1.
M.SHOT_PITCH = { pistol = 1.6, pistol40 = 1.45, rifle = 1.8, shotgun = 0.95, slug = 0.9, marksman = 1.25,
  heavy = 0.7, glock = 1.6, glockauto = 1.6, revolver = 1.4, smg = 1.65, draco = 1.3, ak = 1.4, ar15 = 1.8,
  sawedoff = 0.9 }

--- Weapon definition merged with its round, or nil for an unknown id.
function M.weapon(id)
  local w = M.WEAPONS[id]
  if not w then return nil end
  local r = M.ROUNDS[w.round]
  if not r then return nil end
  local out = { id = id }
  for k, val in pairs(r) do out[k] = val end
  for k, val in pairs(w) do out[k] = val end
  out.roundLabel = r.label
  out.label = w.label
  out.pellets = r.pellets or 1
  out.bloom = M.BLOOM[id]
  local hd = M.HANDLING[id] or M.HANDLING.pistol
  out.magazine, out.reloadS, out.recoil = hd.magazine, hd.reloadS, hd.recoil
  return out
end

function M.material(name)
  return M.MATERIALS[name] or M.MATERIALS.steel
end

return M
