-- pog_chase_witness: bystanders and gunfire. Pure logic, no engine calls.
--
-- Greyson's pick 6 (2026-12-08): traffic reacts to the player's gunfire and witnesses call it in, so a
-- shooting the police did not perceive themselves still reaches them, late and roughly.
--   * Reaction: traffic cars within REACT_M of a shot either flee from the shooter or pull over (and some
--     honk); a car that takes a round always flees. One reaction per car per REACT_REPEAT_S.
--   * Witnesses: traffic within earshot (half the police hearing range: civilians are not listening for it)
--     may call 911. Each one calls with CALL_CHANCE, so with several witnesses a call is near certain. The
--     call comes CALL_DELAY_S later (finding the phone, talking to the call taker); a victim always calls,
--     sooner. One call per incident (shots less than INCIDENT_S apart); none when the police perceived the
--     incident themselves. A caller within DESCRIBE_M with a clear view describes the car, which books the
--     offense (the police know who to look for); without a description units only check the area.
--
--   local W = pog_chase_witness
--   local st = W.new()
--   local reactions = W.shot(st, t, shot, civilians, ctx)  -- { { id, action = "flee"|"pullOver", honkS } }
--   local reactions = W.hit(st, t, hit, civilians, ctx)
--   for _, call in ipairs(W.update(st, t)) do ... end       -- calls that come through now
--
-- civilians = { { id, pos, sees } ... } (traffic cars near the shot; sees = clear line to the shooter)
-- ctx = { rand () -> [0,1), policePerceived (bool), hearRange (police hearing range of this weapon, m:
--   pog_chase_gunfire.hearRange), dir (compass text of the shooter's travel) }
-- call = { pos (the incident, as the caller places it), described, victim, dir, shots, incidentT }

local M = {}

M.REACT_M = 120                -- m: traffic this close to a shot reacts
M.REACT_REPEAT_S = 20          -- s between two reactions of the same car
M.FLEE_SHARE = 0.6             -- share of reacting cars that flee; the rest pull over
M.HONK_SHARE = 0.3             -- share that also honk
M.HONK_S = 1.2                 -- s of horn
M.WITNESS_HEAR_FACTOR = 0.5    -- civilians notice shots at this fraction of the police hearing range
M.DEFAULT_HEAR_M = 500        -- m: police hearing range when ctx.hearRange is not given (a handgun)
M.DESCRIBE_M = 60              -- m: a witness this close with a clear view describes the car
M.CALL_CHANCE = 0.5            -- each witness calls with this chance
M.CALL_DELAY_S = { 20, 50 }    -- s from the first shot to the call reaching dispatch
M.VICTIM_DELAY_S = { 10, 25 }  -- s for a driver whose car was shot
M.INCIDENT_S = 60              -- s: shots closer together than this are one incident
M.LOCATION_ERROR_M = 25        -- m: a caller places the incident up to this far off

--- A new bystander record.
function M.new()
  return { incident = nil, lastReact = {}, calls = 0, reactions = 0 }
end

local function between(range, rand)
  return range[1] + (range[2] - range[1]) * rand()
end

local function dist(a, b)
  local dx, dy, dz = a.x - b.x, a.y - b.y, (a.z or 0) - (b.z or 0)
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

--- Range at which civilians notice shots that the police would hear at `hearRange` m.
function M.witnessRange(hearRange)
  return (hearRange or M.DEFAULT_HEAR_M) * M.WITNESS_HEAR_FACTOR
end

-- The current incident, or a new one when the last shot was long enough ago.
local function incidentAt(st, t, pos, ctx)
  local inc = st.incident
  if not inc or t - inc.lastT > M.INCIDENT_S then
    inc = { firstT = t, lastT = t, pos = { x = pos.x, y = pos.y, z = pos.z }, shots = 0, call = nil,
      policeAware = false, described = false, victim = false, dir = ctx and ctx.dir }
    st.incident = inc
  end
  inc.lastT = t
  inc.shots = inc.shots + 1
  if ctx and ctx.policePerceived then inc.policeAware = true end
  return inc
end

-- Schedule (or bring forward) the incident's 911 call.
-- Several callers are merged by dispatch: the earliest time, a description if any caller gave one.
local function schedule(inc, at, described, victim)
  local c = inc.call
  if not c then
    inc.call = { at = at, described = described, victim = victim }
    return
  end
  c.at = math.min(c.at, at)
  c.described = c.described or described
  c.victim = c.victim or victim
end

local function react(st, t, out, id, action, honk)
  local last = st.lastReact[id]
  if last and t - last < M.REACT_REPEAT_S then return end
  st.lastReact[id] = t
  st.reactions = st.reactions + 1
  out[#out + 1] = { id = id, action = action, honkS = honk and M.HONK_S or 0 }
end

--- A shot by the player (weapons.shot payload: origin, weapon). Returns the traffic reactions.
function M.shot(st, t, shot, civilians, ctx)
  local out = {}
  if type(shot) ~= "table" or type(shot.origin) ~= "table" then return out end
  local rand = (ctx and ctx.rand) or function() return 0.5 end
  local inc = incidentAt(st, t, shot.origin, ctx)
  local range = M.witnessRange(ctx and ctx.hearRange)
  for _, c in ipairs(civilians or {}) do
    if c.pos then
      local d = dist(c.pos, shot.origin)
      if d <= M.REACT_M then
        react(st, t, out, c.id, rand() < M.FLEE_SHARE and "flee" or "pullOver", rand() < M.HONK_SHARE)
      end
      if d <= range and not inc.policeAware and rand() < M.CALL_CHANCE then
        schedule(inc, t + between(M.CALL_DELAY_S, rand), c.sees == true and d <= M.DESCRIBE_M, false)
      end
    end
  end
  return out
end

--- A round of the player's in a traffic car (weapons.hit payload: kind, vehId). The driver flees and calls.
function M.hit(st, t, hit, civilians, ctx)
  local out = {}
  if type(hit) ~= "table" or hit.kind ~= "vehicle" then return out end
  local victim
  for _, c in ipairs(civilians or {}) do
    if c.id == hit.vehId then victim = c end
  end
  if not victim then return out end
  local rand = (ctx and ctx.rand) or function() return 0.5 end
  local inc = incidentAt(st, t, victim.pos or hit.pos or { x = 0, y = 0, z = 0 }, ctx)
  inc.shots = inc.shots - 1 -- the shot itself was counted by M.shot
  inc.victim = true
  st.lastReact[victim.id] = nil -- a car that takes a round reacts again whatever it did before
  react(st, t, out, victim.id, "flee", true)
  if not inc.policeAware then
    schedule(inc, t + between(M.VICTIM_DELAY_S, rand), victim.sees ~= false, true)
  end
  return out
end

--- The police perceived the incident themselves (a unit saw or heard it): no 911 call needed.
function M.policeAware(st)
  if st.incident then
    st.incident.policeAware = true
    st.incident.call = nil
  end
end

--- Calls that reach dispatch at time t (at most one per incident). ctx = { rand }.
function M.update(st, t, ctx)
  local inc = st.incident
  if not inc or not inc.call or t < inc.call.at then return {} end
  local call = inc.call
  inc.call = nil
  if inc.policeAware then return {} end
  inc.policeAware = true -- one call per incident: dispatch now knows
  st.calls = st.calls + 1
  local rand = (ctx and ctx.rand) or function() return 0.5 end
  local err, ang = M.LOCATION_ERROR_M * rand(), rand() * 2 * math.pi
  return { {
    pos = { x = inc.pos.x + err * math.cos(ang), y = inc.pos.y + err * math.sin(ang), z = inc.pos.z },
    described = call.described, victim = call.victim, dir = inc.dir, shots = inc.shots, incidentT = inc.firstT,
  } }
end

--- Counters for the status page.
function M.status(st)
  return { calls = st.calls, reactions = st.reactions,
    pendingCallIn = st.incident and st.incident.call and st.incident.call.at or nil }
end

return M
