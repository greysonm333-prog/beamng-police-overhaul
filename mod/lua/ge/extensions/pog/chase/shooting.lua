-- pog_chase_shooting: when a police officer shoots back, and how well. Pure logic, no engine calls.
--
-- Greyson's pick 3 (2026-12-08): cops shoot back by real use-of-force rules. Deadly force only against an
-- imminent threat to life, which here means: the police saw or heard the suspect fire within the last
-- THREAT_RECENT_S (pog_chase_gunfire). Never for driving offenses, fleeing or ramming; an armed suspect who
-- has stopped shooting and drives away is chased, not shot at. On top of that, each officer only fires
--   * with eyes on the suspect, inside the weapon's effective range,
--   * with a clear line of fire (no other car in or just past the line; main checks it),
--   * in mode "realistic" only while the own car is (nearly) stopped (most policies forbid shooting from a
--     moving car); in mode "action" also on the move, with the car's motion widening the spread
--     (pog_lib/gun_steadiness, the same rule as the player's gun).
-- Officers draw first (REACTION_S), fire controlled pairs, then pause and re-assess.
--
--   local F = pog_chase_shooting
--   local officer = F.newOfficer({ rifle = true })
--   local d = F.decide(officer, inp)   -- every chase tick, per unit
--
-- inp = { t, dt, enabled, mode ("realistic"|"action"), lastThreatT (police-perceived shot, nil = none),
--   sees, dist (m), ownVel {x,y,z}, targetSpeed (m/s), lineClear, accuracy (setting, 1 = default),
--   rand () -> [0,1) }
-- d = { fire = true, weapon, spreadScale, lead (0..1 of the target's travel to aim ahead) } or
--     { fire = false, reason = "no threat" | "no sight" | "too far" | "moving" | "crossfire" | "drawing" |
--       "pause" | "off" }

local S = require("pog_lib/gun_steadiness")

local M = {}

M.THREAT_RECENT_S = 20         -- s: a shot this recent is a current threat
M.REACTION_S = { 0.8, 1.6 }    -- s to draw and get on target once firing is justified
M.PAIR = 2                     -- rounds per controlled pair
M.PAIR_GAP_S = 0.3             -- s between the rounds of a pair
M.PAUSE_S = { 1.2, 2.2 }       -- s to re-assess after a pair
M.SIDEARM_RANGE_M = 45         -- m: effective range of a duty pistol for a stressed officer
M.RIFLE_RANGE_M = 150          -- m: patrol rifle
M.RIFLE_FROM_M = 25            -- m: farther than this, an officer with a rifle uses it
M.STOPPED_SPEED = 3.0          -- m/s: "realistic" mode fires only at or below this own speed
M.STRESS_SPREAD = 2.0          -- spread multiplier: an officer under fire is no test bench
M.TARGET_SPEED_REF = 20        -- m/s: a target this fast doubles the miss distance ...
M.TARGET_SPEED_MAX_ADD = 1.5   -- ... up to this much extra
M.MAX_SCALE = 8                -- cap of the total spread multiplier
M.LEAD = 0.5                   -- officers lead a moving car about half as much as they should
M.SIDEARMS = { "pistol", "pistol40" }
M.RIFLE = "rifle"

--- A new officer. opts = { rifle (carries a patrol rifle), sidearm (weapon id) }.
function M.newOfficer(opts)
  opts = opts or {}
  return { sidearm = opts.sidearm or M.SIDEARMS[1], rifle = opts.rifle and M.RIFLE or nil,
    readyAt = nil, nextShotAt = -math.huge, pairLeft = 0, steady = S.new(), shots = 0, lastReason = "no threat",
    engaged = false }
end

--- The weapon for a distance, and its effective range.
function M.weaponFor(officer, dist)
  if officer.rifle and dist > M.RIFLE_FROM_M then
    return officer.rifle, M.RIFLE_RANGE_M
  end
  return officer.sidearm, M.SIDEARM_RANGE_M
end

local function between(range, rand)
  return range[1] + (range[2] - range[1]) * rand()
end

local function hold(officer, reason, keepReady)
  officer.lastReason = reason
  officer.pairLeft = 0
  if not keepReady then
    officer.readyAt = nil
    officer.engaged = false
  end
  return { fire = false, reason = reason }
end

--- One decision (see the header). Also keeps the officer's own steadiness up to date.
function M.decide(officer, inp)
  if inp.ownVel then S.update(officer.steady, inp.ownVel, inp.dt or 0.1) end
  local rand = inp.rand or function() return 0.5 end
  local t = inp.t
  if not inp.enabled then return hold(officer, "off") end
  if not inp.lastThreatT or t - inp.lastThreatT > M.THREAT_RECENT_S then return hold(officer, "no threat") end
  if not inp.sees then return hold(officer, "no sight") end
  local weapon, range = M.weaponFor(officer, inp.dist or math.huge)
  if (inp.dist or math.huge) > range then return hold(officer, "too far") end
  local v = inp.ownVel or { x = 0, y = 0, z = 0 }
  local ownSpeed = math.sqrt(v.x * v.x + v.y * v.y)
  -- justified from here on: the officer draws; moving or a crossfire only hold the trigger
  if not officer.readyAt then
    officer.readyAt = t + between(M.REACTION_S, rand)
  end
  if inp.mode ~= "action" and ownSpeed > M.STOPPED_SPEED then return hold(officer, "moving", true) end
  if not inp.lineClear then return hold(officer, "crossfire", true) end
  if t < officer.readyAt then
    officer.lastReason = "drawing"
    return { fire = false, reason = "drawing" }
  end
  if t < officer.nextShotAt then
    officer.lastReason = "pause"
    return { fire = false, reason = "pause" }
  end
  if officer.pairLeft <= 0 then officer.pairLeft = M.PAIR end
  officer.pairLeft = officer.pairLeft - 1
  officer.nextShotAt = t + (officer.pairLeft > 0 and M.PAIR_GAP_S or between(M.PAUSE_S, rand))
  officer.shots = officer.shots + 1
  officer.engaged = true
  officer.lastReason = "firing"
  local moving = inp.mode == "action" and S.factor(officer.steady, 1) or 1
  local target = 1 + M.TARGET_SPEED_MAX_ADD * math.min(1, (inp.targetSpeed or 0) / M.TARGET_SPEED_REF)
  local accuracy = math.max(0.1, inp.accuracy or 1)
  local scale = math.min(M.MAX_SCALE, M.STRESS_SPREAD * moving * target / accuracy)
  return { fire = true, weapon = weapon, spreadScale = scale, lead = M.LEAD }
end

--- Forget the engagement (unit back to the pool, chase over). Keeps the officer's weapons.
function M.reset(officer)
  officer.readyAt, officer.nextShotAt, officer.pairLeft, officer.engaged = nil, -math.huge, 0, false
  S.reset(officer.steady)
end

return M
