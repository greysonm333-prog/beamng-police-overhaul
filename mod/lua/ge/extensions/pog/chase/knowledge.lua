-- pog_chase_knowledge: what the police believe about the suspect. Pure logic, no engine calls.
--
-- Police never read the player's position directly (design pillar "information, not
-- omniscience"). Every position they act on comes from a sighting report, and between
-- sightings the picture ages: the believed position is dead-reckoned for a short while and
-- the uncertainty radius grows with time, until the track is "lost" and the pursuit becomes
-- a search.
--
--   local K = pog_chase_knowledge
--   local track = K.new()
--   K.report(track, { t = 12.0, pos = {x, y, z}, vel = {x, y}, source = "eyes", confidence = 1 })
--   K.estimate(track, 14.5)   -- { pos, vel, radius, age, status = "visual"|"recent"|"stale"|"lost" }
--
-- Status (by time since the last sighting):
--   none     no sighting yet
--   visual   seen within VISUAL_S (a unit has eyes on)
--   recent   up to RECENT_S: the position is dead-reckoned from the last velocity
--   stale    up to LOST_S: position held at the last sighting plus a bounded drift, radius grows
--   lost     beyond LOST_S, or the radius passed LOST_RADIUS_M: search mode

local M = {}

M.VISUAL_S = 1.0            -- s: a sighting this fresh means eyes on
M.RECENT_S = 4.0            -- s: dead-reckon the last velocity this long
M.LOST_S = 25.0             -- s: no sighting this long means the track is lost
M.BASE_RADIUS_M = 5.0       -- m: uncertainty of a fresh, confident sighting
M.RADIUS_GROWTH_MPS = 12.0  -- m/s: radius growth per second without a sighting (a car at city speed)
M.LOST_RADIUS_M = 300.0     -- m: a radius this large is a lost track whatever its age
M.MAX_DRIFT_S = 4.0         -- s: dead reckoning never runs further than this past the sighting

local function copy3(p)
  return p and { x = p.x or 0, y = p.y or 0, z = p.z or 0 } or nil
end

--- A new, empty track.
function M.new()
  return { last = nil, sightings = 0, firstT = nil }
end

--- Record a sighting. r = { t, pos = {x,y,z}, vel = {x,y} (optional), source (string),
-- confidence (0..1, default 1), speed (optional, m/s) }. Older reports than the last are
-- ignored (radio delay can reorder them). Returns true if the report was used.
function M.report(track, r)
  if type(r) ~= "table" or type(r.t) ~= "number" or type(r.pos) ~= "table" then
    return false
  end
  if track.last and r.t < track.last.t then
    return false
  end
  local vel = r.vel and { x = r.vel.x or 0, y = r.vel.y or 0 } or { x = 0, y = 0 }
  local speed = r.speed or math.sqrt(vel.x * vel.x + vel.y * vel.y)
  track.last = {
    t = r.t, pos = copy3(r.pos), vel = vel, speed = speed, source = tostring(r.source or "unknown"),
    confidence = math.max(0, math.min(1, r.confidence or 1)),
  }
  track.sightings = track.sightings + 1
  track.firstT = track.firstT or r.t
  return true
end

--- Status name for a sighting `age` seconds old with uncertainty `radius`.
function M.statusFor(age, radius)
  if age == nil then
    return "none"
  end
  if age > M.LOST_S or radius > M.LOST_RADIUS_M then
    return "lost"
  end
  if age <= M.VISUAL_S then
    return "visual"
  end
  if age <= M.RECENT_S then
    return "recent"
  end
  return "stale"
end

--- Best estimate at time `t`: { pos, vel, speed, radius, age, status, source }, or a table
-- with status "none" when nothing was ever seen.
function M.estimate(track, t)
  local s = track.last
  if not s then
    return { status = "none" }
  end
  local age = math.max(0, t - s.t)
  local drift = math.min(age, M.MAX_DRIFT_S)
  local pos = { x = s.pos.x + s.vel.x * drift, y = s.pos.y + s.vel.y * drift, z = s.pos.z }
  local radius = M.BASE_RADIUS_M / math.max(s.confidence, 0.1) + M.RADIUS_GROWTH_MPS * age
  return {
    pos = pos, vel = { x = s.vel.x, y = s.vel.y }, speed = s.speed, radius = radius, age = age,
    status = M.statusFor(age, radius), source = s.source, lastPos = copy3(s.pos),
  }
end

--- Forget everything (pursuit over).
function M.clear(track)
  track.last, track.sightings, track.firstT = nil, 0, nil
end

return M
