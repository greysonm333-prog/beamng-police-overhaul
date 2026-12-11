-- pog_chase_arrest: which police units can still make an arrest.
--
-- Greyson, 2026-12-11: "if cop car is wrapped around a pole destroyed, can it really arrest me even if im
-- stopped beside it?" It could: the brain took the nearest seeing unit's distance, whatever state its car
-- was in. Now only an able unit counts for an arrest or a surrender:
--   * crashed: it lost CRASH_DROP m/s or more at a deceleration no brakes give (a pole, a wall, a head-on),
--     until it has driven on again for a while (a car that cannot drive any more stays crashed);
--   * on its side or roof (its up vector tips past UP_MIN_Z);
--   * wrecked: dissipated-energy damage over a limit, only when one is set (the scale is not measured in game
--     yet; the chase log prints the values so it can be set).
-- Pure: the chase feeds each unit's speed, up vector and damage every tick (pog_chase_main).

local M = {}

M.DEFAULTS = {
  crashDecel = 20.0,   -- m/s2: faster than any brakes stop a car (about 1 g on good tyres), so it hit something
  crashDropMps = 6.0,  -- m/s lost in one run of such ticks: a crash, not a bump (PIT, brake check, a push)
  recoverMps = 4.0,    -- m/s: a crashed unit driving at least this fast ...
  recoverS = 2.0,      -- s ... for this long can drive and arrest again
  upMinZ = 0.5,        -- up vector z below this: on its side or roof (cos 60 deg)
  forgetS = 2.0,       -- s without an update: the car left (pool, replaced); forget it
}

local function cfgOf(cfg)
  return cfg or M.DEFAULTS
end

function M.new()
  return { units = {} }
end

local function unitOf(as, id)
  local u = as.units[id]
  if not u then
    u = { run = 0, crashed = false, drivenFor = 0 }
    as.units[id] = u
  end
  return u
end

--- Feed one unit's state for this tick: o = { speed (m/s), up = {x,y,z} or nil, damage = number or nil }.
-- Returns an event or nil: { kind = "crashed", lostMps, fromMps } when a crash run ends,
-- { kind = "recovered" } when a crashed unit has driven on.
function M.observe(as, id, t, o, cfg)
  local c = cfgOf(cfg)
  local u = unitOf(as, id)
  local speed = o.speed or 0
  local dt = u.t and (t - u.t) or 0
  local event
  if dt > 0 and u.speed then
    local drop = u.speed - speed
    if drop > 0 and drop / dt >= c.crashDecel then
      if u.run == 0 then u.runFrom = u.speed end
      u.run = u.run + drop
      if u.run >= c.crashDropMps and not u.crashed then
        u.crashed, u.drivenFor, u.reported = true, 0, false
      end
    elseif u.run > 0 then
      if u.crashed and not u.reported then
        event = { kind = "crashed", lostMps = u.run, fromMps = u.runFrom }
        u.reported = true
      end
      u.run = 0
    end
    if u.crashed and u.run == 0 then
      u.drivenFor = speed >= c.recoverMps and u.drivenFor + dt or 0
      if u.drivenFor >= c.recoverS - 1e-9 then
        u.crashed, u.drivenFor = false, 0
        event = { kind = "recovered" }
      end
    end
  end
  u.t, u.speed = t, speed
  u.upZ = o.up and o.up.z or nil
  u.damage = o.damage
  return event
end

--- Can this unit make an arrest? cfg.maxDamage (dissipated energy) applies only when set above 0.
-- Returns true, or false and why ("crashed", "on its side", "wrecked"). A unit never fed counts as able.
function M.able(as, id, cfg)
  local u = as.units[id]
  if not u then return true end
  local c = cfgOf(cfg)
  if (u.upZ or 1) < (c.upMinZ or M.DEFAULTS.upMinZ) then return false, "on its side" end
  if u.crashed then return false, "crashed" end
  if c.maxDamage and c.maxDamage > 0 and (u.damage or 0) > c.maxDamage then return false, "wrecked" end
  return true
end

--- Damage last fed for a unit (nil if none).
function M.damage(as, id)
  local u = as.units[id]
  return u and u.damage or nil
end

--- Nearest unit that sees the suspect and can arrest: units = { { id, dist, seen } }. Returns dist, id or nil.
function M.nearestAble(as, units, cfg)
  local best, bestId
  for _, it in ipairs(units) do
    if it.seen and it.dist and (not best or it.dist < best) and M.able(as, it.id, cfg) then
      best, bestId = it.dist, it.id
    end
  end
  return best, bestId
end

--- Forget units not fed for forgetS (returned to the pool, replaced by a new car).
function M.prune(as, t, cfg)
  local c = cfgOf(cfg)
  for id, u in pairs(as.units) do
    if not u.t or t - u.t > c.forgetS then as.units[id] = nil end
  end
end

--- One chase tick: list = { { id, speed, up, damage, seen, dist } } for every unit on the road. Feeds each,
-- forgets units gone, and returns the nearest able seeing unit's dist and id (nil: none can arrest) and the
-- events of this tick { { id, kind, ... } }. opts.maxDamage as for M.able.
function M.update(as, t, list, opts)
  local events = {}
  for _, it in ipairs(list) do
    local ev = M.observe(as, it.id, t, it)
    if ev then
      ev.id = it.id
      events[#events + 1] = ev
    end
  end
  M.prune(as, t)
  local d, id = M.nearestAble(as, list, opts)
  return d, id, events
end

return M
