-- pog_lib/chase_tape: the chase recording format ("tape"). Pure logic, no engine calls.
--
-- Greyson 2026-12-11: "Chase recorder: save each chase (positions, roles, inputs) to a file you can replay in our
-- simulator. Every bug you hit becomes a test, and it is the data a learned driving model would need later."
--
-- A tape holds, for one chase:
--   meta     level, game version, start time, the chase settings in force, sample rate
--   units    every police car that took part, in order of first appearance: { key, vehId, callsign, car, tier }
--   frames   one per sample: { t, p = player row, u = { unit rows } } with numbers only (columns below), so a
--            ten-minute chase stays well under a few MB of JSON
--   changes  discrete values when they change: { t, who, field, value } (who = "chase" or a unit key; fields
--            state, level, seen, picture, role, mode, tactic, callsign, lights)
--   events   what happened: { t, kind, text } (state changes, radio, gunfire, 911 calls, marks, the outcome)
--   road     the road graph around the chase (nodes within ROAD_RADIUS_M of the player's path), so a replay
--            runs on the same roads: { { name, x, y, z, r, links = { { to, sl, dr, ow, in } } } }
--   outcome  the scorecard, endT
--
--   local Tape = require("pog_lib/chase_tape")
--   local tape = Tape.new({ level = "west_coast_usa", hz = 5 })
--   Tape.frame(tape, t, { player = {...}, units = {...}, chase = {...} })
--   Tape.event(tape, t, "radio", "Adam-12: in pursuit")
--   Tape.finish(tape, t, scorecard, Tape.roadNear(index.list, Tape.path(tape), Tape.ROAD_RADIUS_M))
--   local at = Tape.at(tape, t)   -- { player = pose, units = { [i] = pose } } for a replay

local M = {}

M.FORMAT = "pog-chase-tape"
M.VERSION = 1
M.MAX_FRAMES = 6000              -- 20 min at 5 Hz; later samples are dropped (counted in meta.dropped)
M.MAX_EVENTS = 2000
M.ROAD_RADIUS_M = 400            -- m around the player's path whose road nodes go into the tape
M.ROAD_CELL_M = 200              -- m grid cell for that search
M.PLAYER_COLS = { "x", "y", "z", "dx", "dy", "vx", "vy", "vz", "thr", "brk", "str", "gear" }
M.UNIT_COLS = { "i", "x", "y", "z", "dx", "dy", "vx", "vy", "vz", "thr", "brk", "str" }
M.UNIT_FIELDS = { "role", "mode", "tactic", "callsign", "lights" }
M.CHASE_FIELDS = { "state", "level", "seen", "picture" }

local POS_DIGITS = 2             -- cm
local DIR_DIGITS = 3
local VEL_DIGITS = 2
local INPUT_DIGITS = 3

local function round(v, digits)
  if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then return 0 end
  local m = 10 ^ digits
  return math.floor(v * m + 0.5) / m
end

local function vec(v)
  return type(v) == "table" and v or { x = 0, y = 0, z = 0 }
end

--- A new, empty tape. meta: { level, game, hz, startedAt, settings }.
function M.new(meta)
  meta = meta or {}
  return {
    format = M.FORMAT, version = M.VERSION,
    meta = { level = meta.level, game = meta.game, hz = meta.hz, startedAt = meta.startedAt,
      settings = meta.settings or {}, startT = nil, endT = nil, dropped = 0 },
    playerCols = M.PLAYER_COLS, unitCols = M.UNIT_COLS,
    units = {}, frames = {}, changes = {}, events = {}, road = {}, outcome = nil,
    _byVeh = {}, _last = {},
  }
end

--- Index of the unit for vehicle `vehId` (added on first sight). info: { callsign, car, tier }.
function M.unitIndex(tape, vehId, info)
  local i = tape._byVeh[vehId]
  if i then return i end
  i = #tape.units + 1
  info = info or {}
  tape.units[i] = { key = "u" .. i, vehId = vehId, callsign = info.callsign, car = info.car, tier = info.tier }
  tape._byVeh[vehId] = i
  return i
end

local function change(tape, t, who, field, value)
  local key = who .. "." .. field
  if tape._last[key] == value then return end
  tape._last[key] = value
  tape.changes[#tape.changes + 1] = { t, who, field, value == nil and "" or value }
end

--- Add one sample at time t (s).
-- f.player = { pos, dir, vel, thr, brk, str, gear }
-- f.units = { { vehId, pos, dir, vel, thr, brk, str, role, mode, tactic, callsign, lights, car, tier }, ... }
-- f.chase = { state, level, seen, picture }
-- Returns false once the tape is full (the sample is dropped and counted).
function M.frame(tape, t, f)
  if #tape.frames >= M.MAX_FRAMES then
    tape.meta.dropped = tape.meta.dropped + 1
    return false
  end
  t = round(t, 2)
  tape.meta.startT = tape.meta.startT or t
  local p = f.player or {}
  local pos, dir, vel = vec(p.pos), vec(p.dir), vec(p.vel)
  local row = { round(pos.x, POS_DIGITS), round(pos.y, POS_DIGITS), round(pos.z, POS_DIGITS),
    round(dir.x, DIR_DIGITS), round(dir.y, DIR_DIGITS), round(vel.x, VEL_DIGITS), round(vel.y, VEL_DIGITS),
    round(vel.z, VEL_DIGITS), round(p.thr, INPUT_DIGITS), round(p.brk, INPUT_DIGITS), round(p.str, INPUT_DIGITS),
    round(p.gear, 0) }
  local rows = {}
  for _, u in ipairs(f.units or {}) do
    local i = M.unitIndex(tape, u.vehId, u)
    local unit = tape.units[i]
    unit.callsign = u.callsign or unit.callsign
    local up, ud, uv = vec(u.pos), vec(u.dir), vec(u.vel)
    rows[#rows + 1] = { i, round(up.x, POS_DIGITS), round(up.y, POS_DIGITS), round(up.z, POS_DIGITS),
      round(ud.x, DIR_DIGITS), round(ud.y, DIR_DIGITS), round(uv.x, VEL_DIGITS), round(uv.y, VEL_DIGITS),
      round(uv.z, VEL_DIGITS), round(u.thr, INPUT_DIGITS), round(u.brk, INPUT_DIGITS), round(u.str, INPUT_DIGITS) }
    for _, field in ipairs(M.UNIT_FIELDS) do change(tape, t, unit.key, field, u[field]) end
  end
  for _, field in ipairs(M.CHASE_FIELDS) do change(tape, t, "chase", field, (f.chase or {})[field]) end
  tape.frames[#tape.frames + 1] = { t = t, p = row, u = rows }
  return true
end

--- Note something that happened (kind: "state", "radio", "gunfire", "witness", "mark", "outcome", ...).
function M.event(tape, t, kind, text)
  if #tape.events >= M.MAX_EVENTS then return false end
  tape.events[#tape.events + 1] = { round(t, 2), kind, text ~= nil and tostring(text) or "" }
  return true
end

--- The player's path: every frame's position { x, y } (for roadNear).
function M.path(tape)
  local pts = {}
  for _, fr in ipairs(tape.frames) do pts[#pts + 1] = { x = fr.p[1], y = fr.p[2] } end
  return pts
end

--- Road nodes of a pog_chase_roads index list within `radius` m of any point of `points`, in tape form.
-- A grid of `points` keeps this linear in the number of nodes.
function M.roadNear(list, points, radius)
  local cell = M.ROAD_CELL_M
  local grid = {}
  for _, p in ipairs(points or {}) do
    local key = math.floor(p.x / cell) .. ":" .. math.floor(p.y / cell)
    local bucket = grid[key]
    if not bucket then bucket = {} grid[key] = bucket end
    bucket[#bucket + 1] = p
  end
  local reach = math.ceil(radius / cell)
  local r2 = radius * radius
  local out = {}
  for _, n in ipairs(list or {}) do
    local cx, cy = math.floor(n.x / cell), math.floor(n.y / cell)
    local near = false
    for gx = cx - reach, cx + reach do
      for gy = cy - reach, cy + reach do
        for _, p in ipairs(grid[gx .. ":" .. gy] or {}) do
          if (p.x - n.x) ^ 2 + (p.y - n.y) ^ 2 <= r2 then near = true break end
        end
        if near then break end
      end
      if near then break end
    end
    if near then
      local links = {}
      for _, l in ipairs(n.links or {}) do
        links[#links + 1] = { to = l.to, sl = l.speedLimit, dr = l.drivability, ow = l.oneWay or nil,
          ["in"] = l.inNode }
      end
      out[#out + 1] = { name = n.name, x = round(n.x, POS_DIGITS), y = round(n.y, POS_DIGITS),
        z = round(n.z, POS_DIGITS), r = round(n.radius or 4, 2), links = links }
    end
  end
  return out
end

--- Close the tape: end time, the scorecard (or nil) and the road around the chase.
function M.finish(tape, t, outcome, road)
  tape.meta.endT = round(t, 2)
  tape.outcome = outcome
  tape.road = road or tape.road
  tape.meta.frames, tape.meta.units = #tape.frames, #tape.units
  return tape
end

--- The tape as plain data for a JSON file (no helper fields).
function M.export(tape)
  local out = {}
  for k, v in pairs(tape) do
    if k:sub(1, 1) ~= "_" then out[k] = v end
  end
  return out
end

--- The road in the form of the game's map.getMap().nodes ({ [name] = { pos, radius, links = { [to] = edge } } }),
-- for the fake engine in a replay.
function M.roadGraph(tape)
  local nodes = {}
  for _, n in ipairs(tape.road or {}) do
    local links = {}
    for _, l in ipairs(n.links or {}) do
      links[l.to] = { speedLimit = l.sl, drivability = l.dr, oneWay = l.ow == true, inNode = l["in"] }
    end
    nodes[n.name] = { pos = { x = n.x, y = n.y, z = n.z }, radius = n.r, links = links }
  end
  return nodes
end

-- Index of the last frame at or before t (binary search), or 0.
local function frameAt(frames, t)
  local lo, hi = 1, #frames
  if hi == 0 or frames[1].t > t then return 0 end
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if frames[mid].t <= t then lo = mid else hi = mid - 1 end
  end
  return lo
end

local function lerp(a, b, k) return a + (b - a) * k end

local function pose(rowA, rowB, k, off)
  off = off or 0
  local function c(j) return rowB and lerp(rowA[j + off], rowB[j + off], k) or rowA[j + off] end
  local dx, dy = c(4), c(5)
  local dl = math.sqrt(dx * dx + dy * dy)
  if dl < 1e-6 then dx, dy, dl = 1, 0, 1 end
  local vx, vy, vz = c(6), c(7), c(8)
  return { pos = { x = c(1), y = c(2), z = c(3) }, dir = { x = dx / dl, y = dy / dl, z = 0 },
    vel = { x = vx, y = vy, z = vz }, speed = math.sqrt(vx * vx + vy * vy + vz * vz),
    thr = c(9), brk = c(10), str = c(11) }
end

local function unitRows(fr)
  local m = {}
  for _, r in ipairs(fr.u or {}) do m[r[1]] = r end
  return m
end

--- Poses at time t, interpolated between samples: { player = pose, units = { [unitIndex] = pose } }. A unit
-- that is not in both neighbouring samples is taken from the nearer one it is in (or left out). Before the first
-- sample the first is used, after the last the last. Returns nil for an empty tape.
function M.at(tape, t)
  local frames = tape.frames
  if #frames == 0 then return nil end
  local i = math.max(1, frameAt(frames, t))
  local a, b = frames[i], frames[i + 1]
  local k = 0
  if b and b.t > a.t and t > a.t then k = math.min(1, (t - a.t) / (b.t - a.t)) else b = nil end
  local out = { t = t, player = pose(a.p, b and b.p, k), units = {} }
  local ua, ub = unitRows(a), b and unitRows(b) or {}
  for idx, ra in pairs(ua) do
    out.units[idx] = pose(ra, ub[idx], k, 1)
  end
  if b and k >= 0.5 then
    for idx, rb in pairs(ub) do
      if not ua[idx] then out.units[idx] = pose(rb, nil, 0, 1) end
    end
  end
  return out
end

--- The discrete value `field` of `who` ("chase" or a unit key) in force at time t, or nil.
function M.valueAt(tape, who, field, t)
  local v
  for _, c in ipairs(tape.changes) do
    if c[1] > t then break end
    if c[2] == who and c[3] == field then v = c[4] end
  end
  if v == "" then return nil end
  return v
end

--- Every change of `field` (of `who`, or of anyone when who is nil): { { t, who, value }, ... }.
function M.changesOf(tape, field, who)
  local out = {}
  for _, c in ipairs(tape.changes) do
    if c[3] == field and (who == nil or c[2] == who) then out[#out + 1] = { t = c[1], who = c[2], value = c[4] } end
  end
  return out
end

--- First and last time a unit is in the tape: firstT, lastT (nil if never).
function M.unitSpan(tape, idx)
  local first, last
  for _, fr in ipairs(tape.frames) do
    for _, r in ipairs(fr.u) do
      if r[1] == idx then
        first = first or fr.t
        last = fr.t
        break
      end
    end
  end
  return first, last
end

--- Is this a tape we can read? Returns true, or false and why.
function M.validate(tape)
  if type(tape) ~= "table" then return false, "not a table" end
  if tape.format ~= M.FORMAT then return false, "not a chase tape (format " .. tostring(tape.format) .. ")" end
  if tape.version ~= M.VERSION then return false, "tape version " .. tostring(tape.version) .. " unsupported" end
  if type(tape.frames) ~= "table" or type(tape.units) ~= "table" then return false, "no frames or units" end
  local lastT = -math.huge
  for n, fr in ipairs(tape.frames) do
    if type(fr.t) ~= "number" or type(fr.p) ~= "table" or #fr.p < #M.PLAYER_COLS then
      return false, "frame " .. n .. " malformed"
    end
    if fr.t < lastT then return false, "frame " .. n .. " goes back in time" end
    lastT = fr.t
    for _, r in ipairs(fr.u or {}) do
      if type(r[1]) ~= "number" or not tape.units[r[1]] or #r < #M.UNIT_COLS then
        return false, "frame " .. n .. " has a malformed unit row"
      end
    end
  end
  return true
end

--- A short account of a tape: { durationS, frames, units, roleChanges = { [callsign] = n }, states = {..},
-- outcome } (for logs and replay reports).
function M.summary(tape)
  local s = { frames = #tape.frames, units = #tape.units, roleChanges = {}, states = {} }
  local first, last = tape.frames[1], tape.frames[#tape.frames]
  s.durationS = (first and last) and round(last.t - first.t, 1) or 0
  local names = {}
  for _, u in ipairs(tape.units) do names[u.key] = u.callsign or u.key end
  for _, c in ipairs(tape.changes) do
    if c[3] == "role" and c[2] ~= "chase" then
      local name = names[c[2]] or c[2]
      s.roleChanges[name] = (s.roleChanges[name] or 0) + 1
    elseif c[2] == "chase" and c[3] == "state" then
      s.states[#s.states + 1] = c[4]
    end
  end
  s.outcome = tape.outcome and tape.outcome.kind or nil
  return s
end

return M
