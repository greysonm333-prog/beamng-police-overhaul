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
-- Fire discipline on top:
--   * a car that drives away after the shooting has stopped is chased, not shot at ("fleeing"): the
--     threat window stays open for someone who stands or comes at the officers, not for a car that leaves;
--   * only the fire team shoots (the FIRE_TEAM nearest officers who can, see fireTeam); the others keep
--     their guns up and cover, so a stopped suspect is not shot at from six cars at once;
--   * a magazine is a magazine: after MAGAZINE rounds the officer reloads (RELOAD_S).
--
--   local F = pog_chase_shooting
--   local officer = F.newOfficer({ rifle = true })
--   local d = F.decide(officer, inp)   -- every chase tick, per unit
--
-- inp = { t, dt, enabled, mode ("realistic"|"action"), lastThreatT (police-perceived shot, nil = none),
--   sees, dist (m), ownVel {x,y,z}, targetSpeed (m/s), rangeRate (m/s the distance grows, optional),
--   lineClear, onTeam (false: not on the fire team; default true), accuracy (setting, 1 = default),
--   rand () -> [0,1) }
-- d = { fire = true, weapon, spreadScale, lead (0..1 of the target's travel to aim ahead) } or
--     { fire = false, reason = "no threat" | "no sight" | "too far" | "fleeing" | "moving" | "crossfire" |
--       "covering" | "drawing" | "pause" | "reloading" | "off" }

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
M.FLEE_SPEED = 10              -- m/s: a car at least this fast ...
M.FLEE_RATE = 8                -- m/s: ... with the distance to the officer growing this fast is leaving ...
M.FLEE_GRACE_S = 4             -- s: ... and is no longer shot at this long after its last shot
M.FIRE_TEAM = 2                -- officers who shoot at once; the others cover
M.TEAM_STICK_M = 5             -- m: an officer already firing stays on the team unless another is this much closer
M.MAGAZINE = { pistol = 15, pistol40 = 13, rifle = 30 } -- rounds
M.DEFAULT_MAGAZINE = 15
M.RELOAD_S = 2.8               -- s to change a magazine under stress
M.SIDEARMS = { "pistol", "pistol40" }
M.RIFLE = "rifle"

--- Whether the suspect is a threat to life at time t: the police perceived a shot (lastThreatT) no longer
-- than THREAT_RECENT_S ago. Officers may fire only then, and nobody is taken into custody meanwhile.
function M.threat(lastThreatT, t)
  return lastThreatT ~= nil and lastThreatT ~= false and t - lastThreatT <= M.THREAT_RECENT_S
end

--- A new officer. opts = { rifle (carries a patrol rifle), sidearm (weapon id) }.
function M.newOfficer(opts)
  opts = opts or {}
  return { sidearm = opts.sidearm or M.SIDEARMS[1], rifle = opts.rifle and M.RIFLE or nil,
    readyAt = nil, nextShotAt = -math.huge, pairLeft = 0, steady = S.new(), shots = 0, lastReason = "no threat",
    engaged = false, fired = {}, reloads = 0, reloadUntil = nil }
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
  if not M.threat(inp.lastThreatT, t) then return hold(officer, "no threat") end
  if not inp.sees then return hold(officer, "no sight") end
  local weapon, range = M.weaponFor(officer, inp.dist or math.huge)
  if (inp.dist or math.huge) > range then return hold(officer, "too far") end
  if (inp.targetSpeed or 0) >= M.FLEE_SPEED and (inp.rangeRate or 0) >= M.FLEE_RATE
      and t - inp.lastThreatT > M.FLEE_GRACE_S then
    return hold(officer, "fleeing", true)
  end
  local v = inp.ownVel or { x = 0, y = 0, z = 0 }
  local ownSpeed = math.sqrt(v.x * v.x + v.y * v.y)
  -- justified from here on: the officer draws; moving or a crossfire only hold the trigger
  if not officer.readyAt then
    officer.readyAt = t + between(M.REACTION_S, rand)
  end
  if inp.mode ~= "action" and ownSpeed > M.STOPPED_SPEED then return hold(officer, "moving", true) end
  if not inp.lineClear then return hold(officer, "crossfire", true) end
  if inp.onTeam == false then return hold(officer, "covering", true) end
  if t < officer.readyAt then
    officer.lastReason = "drawing"
    return { fire = false, reason = "drawing" }
  end
  if officer.reloadUntil and t < officer.reloadUntil then
    officer.lastReason = "reloading"
    return { fire = false, reason = "reloading" }
  end
  officer.reloadUntil = nil
  if t < officer.nextShotAt then
    officer.lastReason = "pause"
    return { fire = false, reason = "pause" }
  end
  if officer.pairLeft <= 0 then officer.pairLeft = M.PAIR end
  officer.pairLeft = officer.pairLeft - 1
  officer.nextShotAt = t + (officer.pairLeft > 0 and M.PAIR_GAP_S or between(M.PAUSE_S, rand))
  officer.shots = officer.shots + 1
  officer.fired[weapon] = (officer.fired[weapon] or 0) + 1
  if officer.fired[weapon] >= (M.MAGAZINE[weapon] or M.DEFAULT_MAGAZINE) then
    officer.fired[weapon], officer.pairLeft = 0, 0
    officer.reloadUntil, officer.reloads = t + M.RELOAD_S, officer.reloads + 1
  end
  officer.engaged = true
  officer.lastReason = "firing"
  local moving = inp.mode == "action" and S.factor(officer.steady, 1) or 1
  local target = 1 + M.TARGET_SPEED_MAX_ADD * math.min(1, (inp.targetSpeed or 0) / M.TARGET_SPEED_REF)
  local accuracy = math.max(0.1, inp.accuracy or 1)
  local scale = math.min(M.MAX_SCALE, M.STRESS_SPREAD * moving * target / accuracy)
  return { fire = true, weapon = weapon, spreadScale = scale, lead = M.LEAD }
end

--- Who shoots: the nearest officers who can (see the suspect, in range of their weapon, stopped unless the
-- mode is "action"), `opts.size` of them (default FIRE_TEAM); one already firing is kept unless another is
-- TEAM_STICK_M closer. candidates = { { id, dist, sees, speed, range, engaged }, ... };
-- opts = { mode, size }. Returns { [id] = true } for the team.
function M.fireTeam(candidates, opts)
  opts = opts or {}
  local able = {}
  for _, c in ipairs(candidates or {}) do
    local stopped = opts.mode == "action" or (c.speed or 0) <= M.STOPPED_SPEED
    if c.sees and c.dist and c.dist <= (c.range or M.SIDEARM_RANGE_M) and stopped then
      able[#able + 1] = { id = c.id, key = c.dist - (c.engaged and M.TEAM_STICK_M or 0) }
    end
  end
  table.sort(able, function(a, b)
    if a.key ~= b.key then return a.key < b.key end
    return tostring(a.id) < tostring(b.id)
  end)
  local team = {}
  for i = 1, math.min(#able, math.max(1, math.floor(opts.size or M.FIRE_TEAM))) do
    team[able[i].id] = true
  end
  return team
end

--- Forget the engagement (unit back to the pool, chase over). Keeps the officer's weapons.
function M.reset(officer)
  officer.fired, officer.reloadUntil = {}, nil
  officer.readyAt, officer.nextShotAt, officer.pairLeft, officer.engaged = nil, -math.huge, 0, false
  S.reset(officer.steady)
end

return M
