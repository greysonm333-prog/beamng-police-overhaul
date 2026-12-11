-- pog_lib/debug_digest: what the POG Debug app shows, built from the subsystems' own status tables. Pure logic.
--
-- pog_ui_devtools collects the raw tables (pog_chase_main.pogStatus(), the pool, the helicopter, the bullets, the
-- scheduler, the log) and this module cuts them down to a small, JSON-friendly payload. It reads fields by name
-- and skips what is missing, so a subsystem that adds or drops a field never breaks the app; the PIT, race-driver,
-- box and helicopter sections are shown as plain key = value lines for the same reason.
--
--   local D = require("pog_lib/debug_digest")
--   local payload = D.build({ chase = ..., pool = ..., heli = ..., weapons = ..., tasks = ..., log = ...,
--     perf = { latest, trend, suspects, recording, samples }, units = { [vehId] = { dist, mph } }, failures = ... })

local M = {}

M.MAX_TASKS = 8         -- costliest scheduler tasks listed
M.MAX_LOG = 8           -- recent warnings and errors listed
M.MAX_RADIO = 5         -- last radio calls listed
M.MAX_HISTORY = 5       -- last brain state changes listed
M.MAX_FLAT = 14         -- key = value lines per flat section

local function scalar(v)
  local t = type(v)
  return t == "string" or t == "boolean" or (t == "number" and v == v and v ~= math.huge and v ~= -math.huge)
end

local function round(v, digits)
  if type(v) ~= "number" then return v end
  local m = 10 ^ (digits or 2)
  return math.floor(v * m + 0.5) / m
end

--- Scalar fields of a table as sorted { k, v } pairs (numbers rounded to 2 places), at most max, or nil.
function M.flat(t, max)
  if type(t) ~= "table" then return nil end
  local keys = {}
  for k, v in pairs(t) do
    if type(k) == "string" and scalar(v) then keys[#keys + 1] = k end
  end
  if #keys == 0 then return nil end
  table.sort(keys)
  local out = {}
  for i, k in ipairs(keys) do
    if i > (max or M.MAX_FLAT) then break end
    out[i] = { k = k, v = round(t[k], 2) }
  end
  return out
end

local function last(list, n)
  if type(list) ~= "table" then return {} end
  local out = {}
  for i = math.max(1, #list - n + 1), #list do out[#out + 1] = list[i] end
  return out
end

-- The chase in a few fields, or nil when it is not running.
local function chaseDigest(c)
  if type(c) ~= "table" or not c.running then return nil end
  local hist = {}
  for _, h in ipairs(last(c.history, M.MAX_HISTORY)) do
    local why = h.why and (" (" .. tostring(h.why) .. ")") or ""
    hist[#hist + 1] = string.format("%s -> %s%s", tostring(h.from), tostring(h.to), why)
  end
  local radio = {}
  for _, r in ipairs(last(c.radio, M.MAX_RADIO)) do
    radio[#radio + 1] = tostring(r.speaker) .. ": " .. tostring(r.text)
  end
  local pred = c.prediction
  -- pogStatus().force is the gunfight status { force = { name, ... }, shots, crews, ... } (uiState's plain name is
  -- overwritten by it); accept a plain name or { name } too
  local force = c.force
  if type(force) == "table" then
    force = force.name or (type(force.force) == "table" and force.force.name) or nil
  end
  return {
    state = c.state, level = c.level, points = round(c.points, 1), seen = c.seen, picture = c.picture,
    force = force, armed = c.armedSuspect,
    callsign = c.callsign, driverMode = c.driverMode, sightReason = c.sightReason,
    solo = c.solo, held = c.held, silent = c.silentApproach, box = c.box,
    offenses = type(c.offenses) == "table" and c.offenses or nil,
    spawns = c.spawns, respawns = c.respawns, stragglers = c.stragglers, wrecks = c.wrecks,
    policeShots = c.policeShots, lastAbort = c.lastAbortReason, lastSpawnError = c.lastSpawnError,
    intercept = pred and (pred.interceptNode and (pred.interceptReachable and "reachable" or "not reachable")
      or (pred.straightAhead and "straight ahead" or "none")) or nil,
    history = hist, radio = radio,
  }
end

-- Every police car in the chase: callsign, role, driver mode, tactic, plus distance and speed from poses.
local function unitsDigest(c, poses)
  if type(c) ~= "table" or not c.running then return {} end
  poses = poses or {}
  local out, byId = {}, {}
  local function add(vehId, fields)
    local u = byId[vehId]
    if not u then
      u = { vehId = vehId }
      byId[vehId] = u
      out[#out + 1] = u
      local p = poses[vehId]
      if p then u.dist, u.mph = p.dist, p.mph end
    end
    for k, v in pairs(fields) do
      if v ~= nil and u[k] == nil then u[k] = v end
    end
  end
  if c.unitVehId then
    add(c.unitVehId, { callsign = c.callsign, mode = c.driverMode, lead = true })
  end
  for _, b in ipairs(c.backupUnits or {}) do
    if not b.leaving then
      add(b.vehId, { callsign = b.callsign, mode = b.driverMode, tactic = b.tactic, role = b.role })
    end
  end
  for _, r in ipairs(c.roles or {}) do
    if byId[r.vehId] then add(r.vehId, { callsign = r.callsign, role = r.role, follows = r.follows }) end
  end
  return out
end

local function tasksDigest(tasks)
  local out = {}
  for i, t in ipairs(tasks or {}) do
    if i > M.MAX_TASKS then break end
    out[i] = { name = t.name, avgMs = round(t.avgMs, 3), maxMs = round(t.maxMs, 2), overBudget = t.overBudget,
      errors = t.errors }
  end
  return out
end

local function logDigest(entries)
  local out = {}
  for _, e in ipairs(entries or {}) do
    if e.level == "warn" or e.level == "error" then
      out[#out + 1] = { level = e.level, tag = e.tag, message = e.message }
    end
  end
  return last(out, M.MAX_LOG)
end

local function weaponsDigest(w)
  if type(w) ~= "table" or not w.running then return nil end
  local s = w.stats or {}
  return { inFlight = w.inFlight, pending = w.pending, holes = w.holes and w.holes.worldHoles or nil,
    debris = w.debris, cars = w.vehicles, shots = s.shots, hits = s.vehicleHits, errors = s.vehicleErrors,
    lastError = s.lastVehicleError or s.lastFxError, stepMs = round(s.stepMs, 3), drawMs = round(s.drawMs, 3) }
end

local function perfDigest(p)
  if type(p) ~= "table" then return nil end
  local l = p.latest or {}
  local t = p.trend
  return {
    fps = round(l.fps, 0), avgMs = round(l.avgMs, 1), worstMs = round(l.worstMs, 1), luaMB = round(l.luaMB, 1),
    vehicles = l.vehicles, traffic = l.traffic, police = l.police,
    recording = p.recording == true, samples = p.samples or 0, file = p.file,
    trend = t and { minutes = round(t.durationS / 60, 1), fpsStart = round(t.fpsStart, 0), fpsNow = round(t.fpsNow, 0),
      luaMBPerMin = round(t.luaMBPerMin, 1) } or nil,
    suspects = p.suspects or {},
  }
end

--- The POG Debug payload. Every input is optional.
function M.build(input)
  input = input or {}
  local pool = input.pool
  return {
    level = input.level, running = input.running == true,
    perf = perfDigest(input.perf),
    chase = chaseDigest(input.chase),
    units = unitsDigest(input.chase, input.units),
    pit = M.flat(input.chase and input.chase.pit),
    race = M.flat(input.chase and input.chase.race),
    contain = M.flat(input.chase and input.chase.contain),
    -- the chase's own 15 s frame window (cop driving thread: fps, worstMs, slowFrames, ourAvgMs, memMB, ...)
    framePerf = M.flat(input.chase and input.chase.framePerf),
    heli = M.flat(input.heli),
    weapons = weaponsDigest(input.weapons),
    pool = type(pool) == "table" and { counts = pool.counts, wanted = pool.wanted, building = pool.building } or nil,
    tasks = tasksDigest(input.tasks),
    log = logDigest(input.log),
    failures = input.failures,
    marks = input.marks,
  }
end

return M
