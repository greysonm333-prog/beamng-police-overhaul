-- pog_chase_straggler: spot chase units that have fallen hopelessly behind. Pure logic, no engine calls.
--
-- Greyson 2026-12-10: patrol cars stay in the chase when faster cars join at higher wanted levels, but he
-- worried they "will just fall behind and lag the game without catching up like ever". A unit is a
-- straggler when it is more than MIN_DIST_M from the suspect and has not closed in by at least CLOSING_M
-- over the last WINDOW_S; once that has held for AFTER_S and the player cannot see the car, it goes back
-- to the hidden pool (a parked car costs no physics), which frees its chase slot for a faster car.
--
--   local St = pog_chase_straggler
--   local tr = St.new()
--   if St.update(tr, unitId, t, distToSuspect, hiddenFromPlayer) then ... send it back ... end
--   St.forget(tr, unitId)   -- the unit left the chase for another reason

local M = {}

M.MIN_DIST_M = 350     -- m from the suspect before a unit can count as left behind
M.WINDOW_S = 10.0      -- s over which the gap must have shrunk ...
M.CLOSING_M = 15       -- ... by at least this many metres, or the unit is losing ground
M.AFTER_S = 12.0       -- s of losing ground before the unit is sent back (only out of the player's view)
M.SAMPLE_S = 1.0       -- s between two remembered distances
M.RECENT_S = 3.0       -- s: a unit closing in at the window's rate over this long is not losing (no window lag)

function M.new()
  return { units = {} }
end

--- Feed one unit's distance to the suspect at time `t` (s). `hidden`: the player cannot see the car.
-- Returns true when the unit should go back to the pool now (it is then forgotten).
function M.update(tr, id, t, dist, hidden)
  local u = tr.units[id]
  if not u then
    u = { samples = {}, since = nil }
    tr.units[id] = u
  end
  local s = u.samples
  if #s == 0 or t - s[#s].t >= M.SAMPLE_S - 1e-6 then
    s[#s + 1] = { t = t, d = dist }
  end
  while #s > 1 and t - s[2].t >= M.WINDOW_S - 1e-6 do
    table.remove(s, 1)
  end
  local old, recent = s[1], nil
  for i = #s, 1, -1 do
    if t - s[i].t >= M.RECENT_S - 1e-6 then recent = s[i] break end
  end
  local closingNow = recent ~= nil and recent.d - dist >= M.CLOSING_M * (t - recent.t) / M.WINDOW_S
  local losing = dist > M.MIN_DIST_M and t - old.t >= M.WINDOW_S - 1e-6 and old.d - dist < M.CLOSING_M
    and not closingNow
  if not losing then
    u.since = nil
    return false
  end
  u.since = u.since or t
  if t - u.since >= M.AFTER_S - 1e-6 and hidden then
    tr.units[id] = nil
    return true
  end
  return false
end

--- How long the unit has been losing ground (s), or nil when it is keeping up.
function M.losingFor(tr, id, t)
  local u = tr.units[id]
  return u and u.since and t - u.since or nil
end

function M.forget(tr, id)
  tr.units[id] = nil
end

return M
