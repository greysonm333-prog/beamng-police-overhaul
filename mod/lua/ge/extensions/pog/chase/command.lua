-- pog_chase_command: the pursuit commander. Gives every unit a role from the shared police picture. Pure logic.
--
-- All units share one picture of the suspect (pog_chase_knowledge: last sighting, dead reckoning,
-- uncertainty). Without a commander every car went for the suspect on its own, so they piled onto the
-- same spot and into each other. The commander splits the work the way a pursuit supervisor would:
--
--   primary    the closest unit: presses the suspect (pog_chase_tactics: intercept, chase, trail, PIT)
--   secondary  follows the primary (or the car in front of it) at a distance and takes over if the primary
--              loses it; following a police car, not the suspect, keeps the units apart
--   cutoff     drives to a node on one of the suspect's possible routes ahead (pog_chase_predict.routes),
--              each cutoff on a different route, where it gets there before the suspect
--   respond    lost: drive to the believed position (the closest unit)
--   post       search: wait at an exit of the search area on one of the routes out (one unit per route)
--   search     search: roam around the last sighting (the closest unit)
--
--   local C = pog_chase_command
--   local cmd = C.new()
--   local roles = C.assign(cmd, inp)   -- { [unitId] = { role, node?, followId?, route? } }
--
-- inp = {
--   t, state,                     -- brain state: "pursuit" | "lost" | "search" (else no roles)
--   units = { { id, dist, pos } ... }, -- dist: m to the suspect (pursuit) or the believed position; pos {x, y}
--   options = { [unitId] = { [routeIndex] = { node, reachable, x, y } } },  -- intercept per unit and route
--   posts = { { node, x, y } ... },  -- search: one exit node per route out of the area
-- }

local M = {}

M.ROLES = { primary = true, secondary = true, cutoff = true, respond = true, post = true, search = true }

M.DEFAULTS = {
  primarySwitchRatio = 0.6,  -- another unit must be this much closer (fraction of the primary's distance) ...
  primarySwitchMinM = 40.0,  -- ... while the primary is farther than this ...
  primarySwitchHoldS = 2.0,  -- ... for this long before it becomes the primary
  cutoffHoldS = 2.0,         -- s a cutoff keeps its node before it is reconsidered
  cutoffMetM = 40.0,         -- m: a cutoff this close to the suspect has met it and joins the chase
  cutoffSpacingM = 60.0,     -- m between two cutoff nodes
}

--- A new commander. overrides: DEFAULTS keys.
function M.new(overrides)
  local cfg = {}
  for k, v in pairs(M.DEFAULTS) do cfg[k] = v end
  for k, v in pairs(overrides or {}) do
    if M.DEFAULTS[k] ~= nil and type(v) == "number" then cfg[k] = v end
  end
  return { cfg = cfg, roles = {}, primaryId = nil, challenger = nil, challengeSince = nil, state = nil }
end

--- Forget all assignments (a new pursuit).
function M.reset(cmd)
  cmd.roles, cmd.primaryId, cmd.challenger, cmd.challengeSince, cmd.state = {}, nil, nil, nil, nil
end

local ACTIVE = { pursuit = true, lost = true, search = true }

local function sortedByDist(units)
  local list = {}
  for _, u in ipairs(units) do
    if u.dist then list[#list + 1] = u end
  end
  table.sort(list, function(a, b)
    if a.dist ~= b.dist then return a.dist < b.dist end
    return a.id < b.id
  end)
  return list
end

-- Closest unit, with hysteresis so the primary does not flip between two similar cars.
local function choosePrimary(cmd, list, t)
  local c = cmd.cfg
  local current
  for _, u in ipairs(list) do
    if u.id == cmd.primaryId then current = u end
  end
  local best = list[1]
  if not current then
    cmd.primaryId, cmd.challenger, cmd.challengeSince = best.id, nil, nil
    return best.id
  end
  local muchCloser = best.dist < current.dist * c.primarySwitchRatio
  if best.id ~= current.id and current.dist > c.primarySwitchMinM and muchCloser then
    if cmd.challenger ~= best.id then
      cmd.challenger, cmd.challengeSince = best.id, t
    elseif t - cmd.challengeSince >= c.primarySwitchHoldS - 1e-9 then
      cmd.primaryId, cmd.challenger, cmd.challengeSince = best.id, nil, nil
      return best.id
    end
  else
    cmd.challenger, cmd.challengeSince = nil, nil
  end
  return current.id
end

local function farFromAll(c, opt, taken)
  for _, n in ipairs(taken) do
    if (opt.x - n.x) ^ 2 + (opt.y - n.y) ^ 2 < c.cutoffSpacingM ^ 2 then return false end
  end
  return true
end

-- Pursuit: primary, then cutoffs on free routes, the rest follow in a chain behind the primary.
local function assignPursuit(cmd, inp, list)
  local c, t = cmd.cfg, inp.t
  local roles, prev = {}, cmd.roles
  local primary = choosePrimary(cmd, list, t)
  roles[primary] = { role = "primary" }
  local takenRoutes, takenNodes = {}, {}
  -- Keep cutoffs that still hold a reachable node on a predicted route (hold time), so they do not wander.
  for _, u in ipairs(list) do
    local old = prev[u.id]
    local opts = inp.options and inp.options[u.id] or {}
    if u.id ~= primary and old and old.role == "cutoff" and u.dist > c.cutoffMetM then
      local opt = opts[old.route]
      local young = t - (old.since or t) < c.cutoffHoldS
      if opt and opt.node == old.node and (opt.reachable or young) and not takenRoutes[old.route] then
        roles[u.id] = { role = "cutoff", node = old.node, route = old.route, since = old.since }
        takenRoutes[old.route] = true
        takenNodes[#takenNodes + 1] = opt
      end
    end
  end
  local chainTail = primary
  for _, u in ipairs(list) do
    if not roles[u.id] then
      local opts = inp.options and inp.options[u.id] or {}
      local pick
      if u.dist > c.cutoffMetM then
        for r, opt in ipairs(opts) do
          if not takenRoutes[r] and opt.reachable and opt.node and farFromAll(c, opt, takenNodes) then
            pick = r
            break
          end
        end
      end
      if pick then
        local opt = opts[pick]
        roles[u.id] = { role = "cutoff", node = opt.node, route = pick, since = t }
        takenRoutes[pick] = true
        takenNodes[#takenNodes + 1] = opt
      else
        roles[u.id] = { role = "secondary", followId = chainTail }
        chainTail = u.id
      end
    end
  end
  return roles
end

-- Lost: the closest unit responds to the believed position, the others cut off the routes out of it.
local function assignLost(cmd, inp, list)
  local roles = assignPursuit(cmd, inp, list)
  for id, r in pairs(roles) do
    if r.role == "primary" then
      roles[id] = { role = "respond" }
    elseif r.role == "secondary" then
      roles[id] = { role = "respond" }
    end
  end
  return roles
end

-- Search: the closest unit roams; the others hold the exits (one per route out), sticky once posted.
local function assignSearch(cmd, inp, list)
  local roles, prev = {}, cmd.roles
  local searcher = list[1].id
  for _, u in ipairs(list) do
    if prev[u.id] and prev[u.id].role == "search" then searcher = u.id break end -- keep the roaming unit
  end
  roles[searcher] = { role = "search" }
  local taken = {}
  for _, u in ipairs(list) do
    local old = prev[u.id]
    if u.id ~= searcher and old and old.role == "post" and not taken[old.node] then
      roles[u.id] = old
      taken[old.node] = true
    end
  end
  for _, u in ipairs(list) do
    if not roles[u.id] then
      local best, bestD
      for _, p in ipairs(inp.posts or {}) do
        if p.node and not taken[p.node] then
          local d = u.pos and ((p.x - u.pos.x) ^ 2 + (p.y - u.pos.y) ^ 2) or 0
          if not bestD or d < bestD then best, bestD = p, d end
        end
      end
      if best then
        roles[u.id] = { role = "post", node = best.node }
        taken[best.node] = true
      else
        roles[u.id] = { role = "search" }
      end
    end
  end
  return roles
end

--- Assign roles for this tick. Returns { [unitId] = role table }, and the list of units whose role changed.
function M.assign(cmd, inp)
  if not ACTIVE[inp.state] then
    M.reset(cmd)
    return {}, {}
  end
  local list = sortedByDist(inp.units or {})
  if #list == 0 then
    cmd.roles, cmd.state = {}, inp.state
    return {}, {}
  end
  if cmd.state ~= inp.state and inp.state == "search" then
    cmd.roles = {} -- fresh posts for a new search
  end
  local roles
  if inp.state == "pursuit" then
    roles = assignPursuit(cmd, inp, list)
  elseif inp.state == "lost" then
    roles = assignLost(cmd, inp, list)
  else
    roles = assignSearch(cmd, inp, list)
  end
  local changed = {}
  for id, r in pairs(roles) do
    local old = cmd.roles[id]
    if not old or old.role ~= r.role or old.node ~= r.node or old.followId ~= r.followId then
      changed[#changed + 1] = id
    end
  end
  table.sort(changed)
  cmd.roles, cmd.state = roles, inp.state
  return roles, changed
end

--- Status for logs and the overlay: { { id, role, node, followId } ... } by id.
function M.status(cmd)
  local out = {}
  for id, r in pairs(cmd.roles) do
    out[#out + 1] = { id = id, role = r.role, node = r.node, followId = r.followId }
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

return M
