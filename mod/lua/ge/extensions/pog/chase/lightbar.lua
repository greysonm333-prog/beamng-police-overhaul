-- pog_chase_lightbar: when a unit's light bar and siren actually come on. Pure logic.
--
-- The brain says what a unit wants (0 off, 1 lights, 2 lights and siren). Real officers need a moment
-- to react and flick the switch, so going up waits a short random reaction time; going down is at once.
-- Silent approach (Greyson, 2026-12-09): units sent to shots they did not see (heard, 911 call) drive dark
-- and quiet so the shooter cannot hear them coming, and light up on contact: a unit sees the suspect or
-- gets within `contactM` of where it is believed to be. Contact by one unit ends the silence for all.
--
--   local L = pog_chase_lightbar
--   local lb = L.new()
--   L.setSilent(lb, true)                                  -- a response to gunfire nobody saw
--   local n = L.lights(lb, unitId, t, wanted, { sees, dist, rand })  -- what to send to the car now
--   L.forget(lb, unitId); L.reset(lb)

local M = {}

M.DEFAULTS = {
  reactMinS = 0.8,    -- s: fastest an officer gets lights or siren on after deciding to
  reactMaxS = 2.2,    -- s: slowest
  contactM = 150.0,   -- m from the believed suspect position that ends a silent approach
}

function M.new(cfg)
  local c = {}
  for k, v in pairs(M.DEFAULTS) do c[k] = v end
  for k, v in pairs(cfg or {}) do c[k] = v end
  return { cfg = c, units = {}, silent = false }
end

function M.reset(lb)
  lb.units, lb.silent = {}, false
end

function M.forget(lb, id)
  lb.units[id] = nil
end

--- Start or end a silent approach for every unit.
function M.setSilent(lb, on)
  lb.silent = on == true
end

--- Lights to send to unit `id` at time `t` for the brain's `wanted` level.
-- ctx = { sees = bool, dist = m to the believed suspect position or nil, rand = function() -> [0, 1) }.
function M.lights(lb, id, t, wanted, ctx)
  ctx = ctx or {}
  local c = lb.cfg
  local u = lb.units[id]
  if not u then
    u = { shown = 0 }
    lb.units[id] = u
  end
  local target = wanted or 0
  if lb.silent and target > 0 then
    if ctx.sees or (ctx.dist and ctx.dist <= c.contactM) then
      lb.silent = false
    else
      target = 0
    end
  end
  if target <= u.shown then
    u.shown, u.pending = target, nil
  elseif not u.pending or u.pending.level ~= target then
    local r = ctx.rand and ctx.rand() or 0.5
    u.pending = { level = target, at = t + c.reactMinS + (c.reactMaxS - c.reactMinS) * r }
  end
  if u.pending and t >= u.pending.at - 1e-9 then
    u.shown, u.pending = u.pending.level, nil
  end
  return u.shown
end

return M
