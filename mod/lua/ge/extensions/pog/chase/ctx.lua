-- pog_chase_ctx: the chase's shared state object and the small helpers every chase glue module uses.
--
-- pog_chase_main owns the state table (one chase, its units, the police picture) and binds it here at
-- pogStart; the glue modules split out of main (pog_chase_fleet, _drive, _team, _shots, _report) read and
-- write it through `pog_chase_ctx.state`. Nothing in here keeps state of its own.
--
--   local C = pog_chase_ctx
--   local state = C.state
--   if C.hiddenFromPlayer(pos) then ... end
--   C.say(callsign, "pitAttempt", { unit = callsign }, 2)

local M = {}

M.dependencies = { "pog_core_log", "pog_adapter", "pog_chase_radio" }

M.DISPATCH = "Dispatch"             -- radio speaker for the dispatcher
M.OWNER = "chase"                   -- scheduler and event owner of the chase
M.PREDICT_S = 0.5                   -- s between road predictions (graph walk and intercept point)
M.CHASE_ACTIVE = { pursuit = true, lost = true, search = true }
M.QUIET_STATES = { patrol = true, clear = true }

local CALLSIGN_NAMES = { "Adam", "Lincoln", "Mary", "King", "Edward", "Tom" }
local CALLSIGN_TRIES = 20
local VIEW_MARGIN_DEG = 15         -- extra angle outside the camera's field of view
local SPOT_EYE_HEIGHT_M = 1.5
local NIGHT_CHECK_S = 2.0          -- s between day/night checks

M.state = nil -- pog_chase_main's state table (bind)

local function g(name) return rawget(_G, name) end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end

--- Use `s` as the chase's state from now on (pog_chase_main, at pogStart).
function M.bind(s)
  M.state = s
end

function M.cfg(key) return M.state.ctx.config.get(key) end
function M.now() return M.state.ctx.scheduler.time() end

function M.dist2d(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

function M.ray(from, to)
  return adapter().castRay(from, to)
end

--- A random callsign ("Adam-12") that no unit on the map uses.
function M.newCallsign()
  local state = M.state
  local rng = state.ctx.rng
  local used = {}
  if state.brain then used[state.brain.callsign] = true end
  for _, b in ipairs(state.backups or {}) do used[b.callsign] = true end
  local name
  for _ = 1, CALLSIGN_TRIES do
    name = string.format("%s-%d", rng:pick(CALLSIGN_NAMES), rng:int(10, 39))
    if not used[name] then break end
  end
  return name
end

--- "the Pickup": how the radio names the suspect's car.
function M.vehicleLabel(id)
  local setup = id and adapter().vehicleSetup(id)
  local model = setup and type(setup.model) == "string" and setup.model or nil
  if not model or model == "" then
    return "the vehicle"
  end
  return "the " .. model:sub(1, 1):upper() .. model:sub(2)
end

--- Queue a radio call on the chase's channel (pog_chase_radio).
function M.say(speaker, key, fields, priority)
  local R = g("pog_chase_radio")
  local text = R.phrase(key, fields)
  R.say(M.state.channel, M.now(), { speaker = speaker, text = text, priority = priority,
    key = speaker .. ":" .. key })
end

--- Is `pos` out of the player's sight? Outside the camera's field of view (plus a margin),
-- or behind something static.
function M.hiddenFromPlayer(pos)
  local cam = adapter().camera()
  if not cam then
    return true
  end
  local dx, dy, dz = pos.x - cam.pos.x, pos.y - cam.pos.y, (pos.z + SPOT_EYE_HEIGHT_M) - cam.pos.z
  local len = math.sqrt(dx * dx + dy * dy + dz * dz)
  local fl = math.sqrt(cam.fwd.x ^ 2 + cam.fwd.y ^ 2 + cam.fwd.z ^ 2)
  if len < 1e-3 or fl < 1e-6 then
    return false
  end
  local cosA = (dx * cam.fwd.x + dy * cam.fwd.y + dz * cam.fwd.z) / (len * fl)
  local angle = math.deg(math.acos(math.max(-1, math.min(1, cosA))))
  if angle > (cam.fovDeg or 60) / 2 + VIEW_MARGIN_DEG then
    return true
  end
  return M.ray(cam.pos, { x = pos.x, y = pos.y, z = pos.z + SPOT_EYE_HEIGHT_M }) ~= nil
end

--- Send a driver command to unit `u` (the primary or a backup) and remember it as u.applied.
function M.commandUnit(u, cmd)
  local ok, err = g("pog_police_drivers").command(u.vehId, cmd)
  if not ok then
    log().warn("chase", "driver command %s refused: %s", cmd.mode, tostring(err))
    return false
  end
  u.applied = { mode = cmd.mode, node = cmd.node, gap = cmd.gap, side = cmd.side, squeeze = cmd.squeeze,
    offset = cmd.offset, targetId = cmd.targetId, box = cmd.box and true or nil, goal = cmd.goal, t = M.now(),
    catchUp = cmd.catchUp and true or nil }
  return true
end

--- Road node nearest to `pos` (the closer end of the closest road): name, index node; or nil.
function M.nodeNear(pos)
  local n1, n2 = adapter().closestRoad(pos)
  if not n1 then
    return nil
  end
  local index = M.state.index
  local a, b = index.byName[n1], index.byName[n2]
  if a and b and (b.x - pos.x) ^ 2 + (b.y - pos.y) ^ 2 < (a.x - pos.x) ^ 2 + (a.y - pos.y) ^ 2 then
    return n2, b
  end
  return n1, a
end

--- Position of road node `name` in the road index, or nil.
function M.nodePos(name)
  local index = M.state.index
  local n = name and index and index.byName[name]
  return n and { x = n.x, y = n.y, z = n.z } or nil
end

--- Night: refreshed every NIGHT_CHECK_S.
function M.isNight()
  local state = M.state
  local t = M.now()
  if state.nightAt == nil or t - state.nightAt >= NIGHT_CHECK_S then
    state.nightAt = t
    state.night = adapter().isNight() == true
  end
  return state.night
end

--- The player's blackout switch (POG item, pog_parts_lights): at night a car with every light off is
-- seen from closer (pog_chase_perception NIGHT_DARK_RANGE_M).
function M.playerLightsOff()
  local lights = rawget(_G, "pog_parts_lights")
  if type(lights) ~= "table" or type(lights.effects) ~= "function" then return false end
  local ok, fx = pcall(lights.effects)
  return ok and type(fx) == "table" and fx.blackout == true
end

function M.backupById(vehId)
  for _, b in ipairs(M.state.backups) do
    if b.vehId == vehId then return b end
  end
  return nil
end

function M.callsignOf(vehId)
  local state = M.state
  if state.unit and state.unit.vehId == vehId then return state.brain.callsign end
  local b = M.backupById(vehId)
  return b and b.callsign or nil
end

--- Every police car on the map: the primary, the backups (leaving ones too) and the shot-up cars.
function M.policeIds()
  local state = M.state
  local police = {}
  if state.unit then police[#police + 1] = state.unit.vehId end
  for _, b in ipairs(state.backups) do police[#police + 1] = b.vehId end
  for _, w in ipairs(state.wrecks) do police[#police + 1] = w.vehId end
  return police
end

return M
