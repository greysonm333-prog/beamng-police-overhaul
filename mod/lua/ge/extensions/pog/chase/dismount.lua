-- pog_chase_dismount: officers who step out of their car and shoot from behind it. Engine glue.
--
-- FIRST STEP, a test (Greyson's pick 2026-12-10: "seated now, test stepping out"): one officer of one car
-- steps out on a button, walks round his car to cover on the side away from the suspect, crouches there
-- and fires over the hood; a second press sends him back to his seat. Nothing sends officers out by
-- itself yet. The rest (every stopped unit, roadblocks, a gun in the hand) waits for the in-game verdict.
--
-- The officer on foot is the game's own walking figure (vehicle "unicycle"), spawned next to his door and
-- steered by the vehicle extension pog_walker. His seat figure leaves the seat meanwhile. Where he stands
-- and where he fires from comes from pog_chase_firepos (cover, route); pog_chase_gunfight fires his rounds
-- once he is in position (setOnFoot ready).
--
--   local Dm = pog_chase_dismount
--   local ds = Dm.new()                                   -- per level, kept by pog_chase_gunfight
--   Dm.stepOut(ds, gf, vehId, "driver", car, target, t)   -- car: { center, dir, length, width }
--   Dm.update(ds, gf, { t, target, cars = { [vehId] = { car, speed } } })   -- every chase tick
--   Dm.stepIn(ds, gf, vehId, "driver")                    -- walk back and take the seat
--   Dm.clear(ds, gf)                                      -- everyone back at once (level end, reset)
--
-- Engine calls (through pog_adapter): spawnWalker, deleteVehicle, pose, groundZ, callVehicleExtensionEnsure
-- (pog_walker.order / face / stop). All [unverified in game]: this has never run.

local M = {}

M.dependencies = { "pog_adapter", "pog_core_log", "pog_chase_firepos", "pog_chase_gunfight" }

M.WALKER_EXTENSION = "pog_walker"
M.ARRIVE_M = 0.7           -- m from his cover: he is in position and may fire
M.REPATH_M = 1.0           -- m the cover point has to move before he is sent again
M.FACE_S = 0.5             -- s between updates of where he looks
M.FACE_MOVE_M = 1.0        -- m the suspect has to move before he is told to look again
M.CAR_MOVES_SPEED = 2.5    -- m/s: his car drives off: he is back in his seat at once
M.WALK_TIMEOUT_S = 25      -- s to get somewhere before he gives up and is back in his seat
M.SPRINT = 0.55            -- 0 walk (1.8 m/s) .. 1 sprint (5 m/s): a quick jog round the car
M.SPAWN_UP_M = 0.4         -- m above the ground the figure is put down
M.LEAVE_SPEED = 6.0        -- m/s: the suspect drives off this fast ...
M.LEAVE_M = 35.0           -- ... and is this far away: the officer goes back to his seat

local function g(name) return rawget(_G, name) end
local function adapter() return g("pog_adapter") end
local function log() return g("pog_core_log") end
local function Fp() return g("pog_chase_firepos") end
local function Gf() return g("pog_chase_gunfight") end

local function key(vehId, seat) return tostring(vehId) .. ":" .. seat end

local function dist2d(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end

--- State for one level.
function M.new()
  return { out = {}, seq = 0, spawned = 0, info = {} }
end

local function walkerPos(rec)
  local pose = adapter().pose(rec.walker)
  return pose and pose.pos or nil
end

-- Send the walker along the way round the car to `goal`, facing `face` once there.
local function send(ds, rec, car, goal, face, crouch)
  local from = walkerPos(rec)
  if not from then return false end
  local path = Fp().route(from, goal, car)
  ds.seq = ds.seq + 1
  rec.goal, rec.sentAt, rec.face = { x = goal.x, y = goal.y }, rec.t, face and { x = face.x, y = face.y } or nil
  return adapter().callVehicleExtensionEnsure(rec.walker, M.WALKER_EXTENSION, "order",
    { points = path, face = rec.face, crouch = crouch == true, sprint = M.SPRINT, seq = ds.seq })
end

-- The officer is back in his seat: the walking figure goes, the seat figure returns.
local function seatAgain(ds, gf, rec, why)
  adapter().deleteVehicle(rec.walker)
  Gf().setOnFoot(gf, rec.vehId, rec.seat, nil)
  ds.out[key(rec.vehId, rec.seat)] = nil
  ds.info[rec.walker] = nil
  log().info("chase", "officer (%s) of unit %s is back in his seat%s", rec.seat, tostring(rec.vehId),
    why and (": " .. why) or "")
end

--- An officer steps out. car = { center, dir, length, width, ground (z of the road under it) } of his unit,
-- target = the suspect's position.
-- Returns true, or false and the reason.
function M.stepOut(ds, gf, vehId, seat, car, target, t)
  if ds.out[key(vehId, seat)] then return false, "already out" end
  local crew = gf.crews[vehId]
  if not crew or not crew[seat] then return false, "no such officer" end
  local door = Fp().door(car, seat)
  if not door then return false, "no such seat" end
  local a = adapter()
  local z = a.groundZ({ x = door.pos.x, y = door.pos.y, z = car.center.z }, 2, 6)
  local pos = { x = door.pos.x, y = door.pos.y, z = (z or car.ground or car.center.z) + M.SPAWN_UP_M }
  local walker, err = a.spawnWalker(pos, car.dir)
  if not walker then
    log().warn("chase", "officer could not step out of unit %s: %s", tostring(vehId), tostring(err))
    return false, tostring(err)
  end
  ds.spawned = ds.spawned + 1
  local rec = { vehId = vehId, seat = seat, walker = walker, phase = "out", t = t, since = t, goal = nil }
  ds.out[key(vehId, seat)] = rec
  Gf().setOnFoot(gf, vehId, seat, walker, { ready = false })
  local cover = Fp().cover(car, target, seat)
  send(ds, rec, car, cover.pos, target, true)
  log().info("chase", "officer (%s) of unit %s steps out to cover on the %s side", seat, tostring(vehId),
    cover.side < 0 and "left" or "right")
  return true
end

--- The officer walks back to his door and takes his seat. Returns true, or false and the reason.
function M.stepIn(ds, gf, vehId, seat)
  local rec = ds.out[key(vehId, seat)]
  if not rec then return false, "not out" end
  if rec.phase ~= "back" then
    rec.phase, rec.goal, rec.since = "back", nil, rec.t
    Gf().setOnFoot(gf, vehId, seat, rec.walker, { ready = false })
  end
  return true
end

--- Whether that officer is out of his car, and his phase ("out" walking, "cover", "back").
function M.isOut(ds, vehId, seat)
  local rec = ds.out[key(vehId, seat)]
  return rec ~= nil, rec and rec.phase or nil
end

--- One chase tick. env = { t, target = the suspect's position or nil, targetSpeed (m/s),
--   cars = { [vehId] = { car = { center, dir, length, width }, speed } } (units on the map) }.
function M.update(ds, gf, env)
  local list = {}
  for _, rec in pairs(ds.out) do list[#list + 1] = rec end
  for _, rec in ipairs(list) do
    rec.t = env.t
    local unit = env.cars and env.cars[rec.vehId]
    local pos = walkerPos(rec)
    if not unit or not gf.crews[rec.vehId] then
      seatAgain(ds, gf, rec, "his unit left")
    elseif not pos then
      seatAgain(ds, gf, rec, "the figure is gone")
    elseif unit.speed > M.CAR_MOVES_SPEED then
      seatAgain(ds, gf, rec, "the unit drives off")
    elseif env.t - rec.since > M.WALK_TIMEOUT_S and rec.phase ~= "cover" then
      seatAgain(ds, gf, rec, "could not get there")
    elseif rec.phase == "back" then
      local door = Fp().door(unit.car, rec.seat)
      if dist2d(pos, door.pos) <= M.ARRIVE_M then
        seatAgain(ds, gf, rec)
      elseif not rec.goal or dist2d(rec.goal, door.pos) > M.REPATH_M then
        send(ds, rec, unit.car, door.pos, nil, false)
      end
    elseif env.target and (env.targetSpeed or 0) > M.LEAVE_SPEED
        and dist2d(unit.car.center, env.target) > M.LEAVE_M then
      M.stepIn(ds, gf, rec.vehId, rec.seat) -- the suspect is leaving: back to the car
    elseif env.target then
      local cover = Fp().cover(unit.car, env.target, rec.seat)
      if not rec.goal or dist2d(rec.goal, cover.pos) > M.REPATH_M then
        -- the suspect went round to the other side: the cover is somewhere else now
        if rec.phase == "cover" then
          rec.phase, rec.since = "out", env.t
          Gf().setOnFoot(gf, rec.vehId, rec.seat, rec.walker, { ready = false })
        end
        send(ds, rec, unit.car, cover.pos, env.target, true)
      elseif rec.phase == "out" and dist2d(pos, cover.pos) <= M.ARRIVE_M then
        rec.phase = "cover"
        Gf().setOnFoot(gf, rec.vehId, rec.seat, rec.walker, { ready = true })
        log().info("chase", "officer (%s) of unit %s is in cover", rec.seat, tostring(rec.vehId))
      elseif rec.phase == "cover" and dist2d(pos, cover.pos) > 2 * M.ARRIVE_M then
        rec.phase, rec.since = "out", env.t -- pushed out of his spot: the figure walks back by itself
        Gf().setOnFoot(gf, rec.vehId, rec.seat, rec.walker, { ready = false })
      elseif rec.face and env.t - (rec.facedAt or rec.sentAt or 0) >= M.FACE_S
          and dist2d(rec.face, env.target) > M.FACE_MOVE_M then
        rec.face, rec.facedAt = { x = env.target.x, y = env.target.y }, env.t
        adapter().callVehicleExtensionEnsure(rec.walker, M.WALKER_EXTENSION, "face", rec.face)
      end
    end
  end
end

--- A unit goes back to the pool: its officers on foot go with it.
function M.unitGone(ds, gf, vehId)
  local list = {}
  for _, rec in pairs(ds.out) do
    if rec.vehId == vehId then list[#list + 1] = rec end
  end
  for _, rec in ipairs(list) do seatAgain(ds, gf, rec, "his unit left") end
end

--- The units that have an officer out of the car: { [vehId] = true }. They stay where they are.
function M.held(ds)
  local out = {}
  for _, rec in pairs(ds.out) do out[rec.vehId] = true end
  return out
end

--- Everyone back in their seats at once (level end, reset, the mod stops).
function M.clear(ds, gf)
  local list = {}
  for _, rec in pairs(ds.out) do list[#list + 1] = rec end
  for _, rec in ipairs(list) do seatAgain(ds, gf, rec, "cleared") end
end

--- Called from the walking figure's VM (pog_walker): how it steers, or what is missing.
function M.walkerInfo(walkerId, text)
  local gf = g("pog_chase_main") and g("pog_chase_main")._state and g("pog_chase_main")._state().gunfight
  local ds = gf and gf.dismount
  if ds then ds.info[walkerId] = tostring(text) end
  log().info("chase", "officer on foot (%s): %s", tostring(walkerId), tostring(text))
end

--- For status pages: { out = { { vehId, seat, phase, walker, info } }, spawned }.
function M.status(ds)
  local out = {}
  for _, rec in pairs(ds.out) do
    out[#out + 1] = { vehId = rec.vehId, seat = rec.seat, phase = rec.phase, walker = rec.walker,
      info = ds.info[rec.walker] }
  end
  table.sort(out, function(a, b) return key(a.vehId, a.seat) < key(b.vehId, b.seat) end)
  return { out = out, spawned = ds.spawned }
end

return M
