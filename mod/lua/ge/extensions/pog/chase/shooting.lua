-- pog_chase_shooting: one officer's trigger discipline: whether he fires this tick. Pure logic, no engine calls.
--
-- Whether officers may fire at all is the use-of-force ladder's call (pog_chase_force: holstered, drawn,
-- free, and why). How well a shot is aimed is pog_chase_marksman's, where it comes from and whether the
-- officer has an angle is pog_chase_firepos's. This module is the officer between them. He fires only
--   * when the ladder says "free",
--   * with eyes on the suspect, inside his weapon's effective range,
--   * from a position that bears on it (canBear), and from a moving car only if he may (mobile: the partner
--     in the right seat, or anyone in fire mode "action"; a driver in mode "realistic" fires only from a
--     car that is (nearly) stopped, as most policies demand),
--   * with a safe line of fire (the caller checks it: pog_chase_firepos.lineSafe plus the static world).
-- Officers draw first: REACTION_S from the holster, DRAWN_REACTION_S when the ladder already had their
-- guns out. They fire controlled pairs, then pause and re-assess.
-- Fire discipline on top:
--   * cleared because of shots only: a car that drives away after the shooting has stopped is chased, not
--     shot at ("fleeing"). The window stays open for someone who stands or comes at the officers. (Cleared
--     because of a ram or the heat level, stopping the car is the point, and a car driving away is a target.)
--   * only the fire team shoots (the crews of the FIRE_TEAM nearest cars, see fireTeam); the others keep
--     their guns up and cover, so a stopped suspect is not shot at from every seat at once;
--   * a magazine is a magazine: after MAGAZINE rounds the officer reloads (RELOAD_S).
--
--   local F = pog_chase_shooting
--   local officer = F.newOfficer({ rifle = true })
--   local d = F.decide(officer, inp)   -- every chase tick, per officer
--
-- inp = { t, enabled, force (0 holstered | 1 drawn | 2 free), reason ("shots" | "ram" | "heat"),
--   lastThreatT (police-perceived shot, nil = none), sees, dist (m), ownSpeed (m/s), targetSpeed (m/s),
--   rangeRate (m/s the distance grows, optional), canBear (false: no position to fire from; default true),
--   mobile (may fire from a moving car), lineClear, onTeam (false: not on the fire team; default true),
--   windowDown (false: his window is still going down; default true), rand () -> [0,1) }
-- d = { fire = true, weapon, lead (0..1 of the target's travel to aim ahead) } or
--     { fire = false, reason = "holstered" | "hold fire" | "no sight" | "too far" | "fleeing" | "no angle" |
--       "moving" | "crossfire" | "covering" | "window" | "drawing" | "pause" | "reloading" | "off" }

local M = {}

M.THREAT_RECENT_S = 20         -- s: a shot this recent is a current threat
M.REACTION_S = { 0.8, 1.6 }    -- s to draw and get on target once firing is justified
M.DRAWN_REACTION_S = { 0.25, 0.6 } -- s to get on target with the gun already out
M.DRAWN_READY_S = 1.0          -- s the gun must have been out for the short reaction
M.PAIR = 2                     -- rounds per controlled pair
M.PAIR_GAP_S = 0.3             -- s between the rounds of a pair
M.PAUSE_S = { 1.2, 2.2 }       -- s to re-assess after a pair
M.SIDEARM_RANGE_M = 45         -- m: effective range of a duty pistol for a stressed officer
M.RIFLE_RANGE_M = 150          -- m: patrol rifle
M.RIFLE_FROM_M = 25            -- m: farther than this, an officer with a rifle uses it
M.STOPPED_SPEED = 3.0          -- m/s: an officer who may not fire on the move fires at or below this own speed
M.LEAD = 0.5                   -- officers lead a moving car about half as much as they should
M.FLEE_SPEED = 10              -- m/s: a car at least this fast ...
M.FLEE_RATE = 8                -- m/s: ... with the distance to the officer growing this fast is leaving ...
M.FLEE_GRACE_S = 4             -- s: ... and is no longer shot at this long after its last shot
M.FIRE_TEAM = 2                -- cars whose officers shoot at once; the others cover
M.TEAM_STICK_M = 5             -- m: an officer already firing stays on the team unless another is this much closer
M.MAGAZINE = { pistol = 15, pistol40 = 13, rifle = 30 } -- rounds
M.DEFAULT_MAGAZINE = 15
M.RELOAD_S = 2.8               -- s to change a magazine under stress
M.SIDEARMS = { "pistol", "pistol40" }
M.RIFLE = "rifle"
M.FREE = 2                     -- the ladder's "free" rung (pog_chase_force.FREE)

--- Whether the suspect is a threat to life at time t: the police perceived a shot (lastThreatT) no longer
-- than THREAT_RECENT_S ago. Officers may fire only then, and nobody is taken into custody meanwhile.
function M.threat(lastThreatT, t)
  return lastThreatT ~= nil and lastThreatT ~= false and t - lastThreatT <= M.THREAT_RECENT_S
end

--- A new officer. opts = { rifle (carries a patrol rifle), sidearm (weapon id), seat ("driver" | "passenger") }.
function M.newOfficer(opts)
  opts = opts or {}
  return { sidearm = opts.sidearm or M.SIDEARMS[1], rifle = opts.rifle and M.RIFLE or nil,
    seat = opts.seat or "driver", readyAt = nil, drawnSince = nil, nextShotAt = -math.huge, pairLeft = 0,
    shots = 0, lastReason = "holstered", engaged = false, fired = {}, reloads = 0, reloadUntil = nil }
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

--- One decision (see the header).
function M.decide(officer, inp)
  local rand = inp.rand or function() return 0.5 end
  local t = inp.t
  local force = inp.force or 0
  if not inp.enabled then
    officer.drawnSince = nil
    return hold(officer, "off")
  end
  if force < 1 then
    officer.drawnSince = nil
    return hold(officer, "holstered")
  end
  officer.drawnSince = officer.drawnSince or t
  if force < M.FREE then return hold(officer, "hold fire") end
  if not inp.sees then return hold(officer, "no sight") end
  local weapon, range = M.weaponFor(officer, inp.dist or math.huge)
  if (inp.dist or math.huge) > range then return hold(officer, "too far") end
  if (inp.reason == nil or inp.reason == "shots") and inp.lastThreatT
      and (inp.targetSpeed or 0) >= M.FLEE_SPEED and (inp.rangeRate or 0) >= M.FLEE_RATE
      and t - inp.lastThreatT > M.FLEE_GRACE_S then
    return hold(officer, "fleeing", true)
  end
  -- justified from here on: the officer gets on target; no angle, moving or a crossfire only hold the trigger
  if not officer.readyAt then
    local ready = t - officer.drawnSince >= M.DRAWN_READY_S
    officer.readyAt = t + between(ready and M.DRAWN_REACTION_S or M.REACTION_S, rand)
  end
  if inp.canBear == false then return hold(officer, "no angle", true) end
  if not inp.mobile and (inp.ownSpeed or 0) > M.STOPPED_SPEED then return hold(officer, "moving", true) end
  if not inp.lineClear then return hold(officer, "crossfire", true) end
  if inp.onTeam == false then return hold(officer, "covering", true) end
  if inp.windowDown == false then return hold(officer, "window", true) end -- rolling it down first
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
  return { fire = true, weapon = weapon, lead = M.LEAD }
end

--- Who shoots: the officers of the nearest cars that have one who can (sees the suspect, in range of his
-- weapon, with an angle, and stopped unless he may fire on the move). `opts.size` cars (default FIRE_TEAM);
-- both officers of a car on the team may fire. An officer already firing is kept unless another is
-- TEAM_STICK_M closer.
-- candidates = { { id, group (his car; default: himself), dist, sees, speed, range, engaged,
--   canBear (default true), mobile }, ... }; opts = { size }. Returns { [id] = true } for the team.
function M.fireTeam(candidates, opts)
  opts = opts or {}
  local able = {}
  for _, c in ipairs(candidates or {}) do
    local stopped = c.mobile or (c.speed or 0) <= M.STOPPED_SPEED
    if c.sees and c.canBear ~= false and c.dist and c.dist <= (c.range or M.SIDEARM_RANGE_M) and stopped then
      able[#able + 1] = { id = c.id, group = c.group ~= nil and c.group or c.id,
        key = c.dist - (c.engaged and M.TEAM_STICK_M or 0) }
    end
  end
  table.sort(able, function(a, b)
    if a.key ~= b.key then return a.key < b.key end
    return tostring(a.id) < tostring(b.id)
  end)
  local size = math.max(1, math.floor(opts.size or M.FIRE_TEAM))
  local team, groups, count = {}, {}, 0
  for _, a in ipairs(able) do
    if groups[a.group] or count < size then
      if not groups[a.group] then groups[a.group], count = true, count + 1 end
      team[a.id] = true
    end
  end
  return team
end

--- Forget the engagement (unit back to the pool, chase over). Keeps the officer's weapons and seat.
function M.reset(officer)
  officer.fired, officer.reloadUntil = {}, nil
  officer.readyAt, officer.nextShotAt, officer.pairLeft, officer.engaged = nil, -math.huge, 0, false
  officer.drawnSince, officer.lastReason = nil, "holstered"
end

return M
