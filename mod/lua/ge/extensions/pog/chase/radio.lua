-- pog_chase_radio: radio traffic as text. Pure logic, no engine calls.
--
-- A queue of transmissions that never lets two voices overlap (design doc "Dispatch and
-- radio"): each message has a speaker, a priority and a speaking time; the next one starts
-- when the channel is free. Stale low-priority chatter is dropped instead of piling up.
-- M2 shows the text (HUD message + the "PogRadio" UI event); audio clips come later.
--
--   local R = pog_chase_radio
--   local ch = R.newChannel()
--   R.say(ch, t, { speaker = "Adam-12", text = R.phrase("pursuit", {...}), priority = R.PRIORITY.high })
--   for _, msg in ipairs(R.update(ch, t)) do show(msg) end   -- messages that start now

local M = {}

M.PRIORITY = { low = 1, normal = 2, high = 3, urgent = 4 }
M.WORDS_PER_S = 2.8          -- radio speech rate
M.MIN_TALK_S = 1.5
M.GAP_S = 0.4                -- s of silence between transmissions
M.MAX_WAIT_S = { [1] = 4, [2] = 8, [3] = 15, [4] = 30 } -- s a message may wait before it is dropped
M.MAX_QUEUE = 12

local COMPASS = { "eastbound", "northeastbound", "northbound", "northwestbound", "westbound",
  "southwestbound", "southbound", "southeastbound" }

--- Compass travel direction for a velocity or heading (BeamNG: x east, y north).
function M.compass(vx, vy)
  local a = math.deg(math.atan2(vy, vx)) % 360
  return COMPASS[math.floor((a + 22.5) / 45) % 8 + 1]
end

local MPH = 0.44704

--- Speed in whole mph, rounded to 5 above 20 mph (how officers call it).
function M.mph(speed)
  local v = (speed or 0) / MPH
  if v >= 20 then
    return math.floor(v / 5 + 0.5) * 5
  end
  return math.floor(v + 0.5)
end

-- Templates: {key} is replaced from the fields table; unknown keys become "unknown".
M.TEMPLATES = {
  radarHit = "{unit}, radar hit, {vehicle} {dir} at {speed}, I'll be making a stop.",
  noPlates = "{unit}, {vehicle} {dir} with no plates, I'll be making a stop.",
  stopping = "{unit}, traffic stop, {vehicle}, lights on.",
  stopComplete = "{unit}, driver pulled over, I'll be out with the vehicle.",
  failToYield = "{unit}, vehicle failing to yield, {dir} at {speed}, I'm in pursuit.",
  pursuit = "{unit}, still with it, {dir} at {speed}.",
  lostSight = "{unit}, I've lost sight, last seen {dir} at {speed}.",
  regained = "{unit}, I have the vehicle again, {dir} at {speed}.",
  searching = "{unit}, searching the area of last contact.",
  terminated = "Dispatch to {unit}, terminate the pursuit, {reason}. Lights and siren off.",
  escaped = "{unit}, no further sign of the vehicle, clearing the search.",
  arrest = "{unit}, suspect stopped and in custody.",
  surrender = "{unit}, driver has stopped and is complying.",
  ack = "Dispatch copies, {unit}.",
  disabled = "{unit}, I'm stuck, out of the pursuit.",
  pitAttempt = "{unit}, I have a clear road, attempting a PIT.",
  pitSpun = "{unit}, PIT successful, vehicle is spun out.",
  pitMissed = "{unit}, PIT unsuccessful, still in pursuit.",
  offroad = "{unit}, suspect is off-road, I'm following.",
  cutoff = "{unit}, I'll cut it off ahead.",
  posted = "{unit}, I'm posted on an exit route.",
  backupRequest = "{unit}, requesting backup, vehicle {dir}.",
  backupResponding = "{unit}, responding, I'll come in ahead of it.",
  blockStart = "{unit}, vehicle is stopping, block it in front and rear, easy on the contact.",
  boxForm = "{unit}, units, set up a rolling box.",
  boxSqueeze = "{unit}, box is set, slowing it down.",
  boxPinned = "{unit}, vehicle is boxed in and stopped.",
  boxBroken = "{unit}, box is broken, continuing pursuit.",
  shotsFired = "{unit}, shots fired, shots fired! Driver of {vehicle} is shooting, {dir}.",
  shotsHeard = "{unit}, I'm hearing shots fired close by, responding.",
  takingFire = "{unit}, I'm taking fire! Shots fired at officers!",
  armedSuspect = "Dispatch to all units, shots fired, suspect is armed. Use caution.",
  unitDown = "{unit}, I'm hit, my vehicle is disabled, I'm out of the pursuit.",
  unitReplaced = "Dispatch copies, {unit}. Sending another unit.",
  returningFire = "{unit}, returning fire!",
  openingFire = "{unit}, firing on the vehicle!",
  rammed = "{unit}, he just rammed my unit!",
  forceDrawn = "{unit}, felony stop. Guns out, hold your fire.",
  forceFreeRam = "All units, {vehicle} is ramming units. Cleared to fire.",
  forceFreeHeat = "All units, {vehicle} is a danger to the public. Cleared to fire.",
  forceHold = "All units, hold your fire.",
  alongside = "{unit}, coming up alongside, I have a shot.",
  witnessCall = "Dispatch to all units, caller reports shots fired from {vehicle}, last seen {dir}. Respond.",
  victimCall = "Dispatch to all units, caller says the driver of {vehicle} shot at their car, last seen {dir}.",
  witnessCallVague = "Dispatch, caller reports shots fired in the area, no vehicle description.",
  -- the helicopter (pog_police_heli; the crew logic is pog_lib/heli_crew)
  heliLaunch = "Dispatch to {unit}, launch for a pursuit in progress. All units, air support is on the way.",
  heliEnroute = "{unit}, airborne and en route, ETA {eta} seconds.",
  heliOnScene = "{unit}, overhead, I have the vehicle, {dir} at {speed}. Ground units, I'll call it.",
  heliOnSceneNoVisual = "{unit}, on scene, no visual on the vehicle yet, searching.",
  heliRelay = "{unit}, vehicle still {dir}, speed {speed}.",
  heliRelayStopped = "{unit}, vehicle is stopped. Units, move in.",
  heliLostVisual = "{unit}, lost visual, vehicle went under cover, last seen {dir}.",
  heliReacquired = "{unit}, I have the vehicle again, {dir} at {speed}.",
  heliLost = "{unit}, negative visual, I've lost it. Sweeping the area.",
  heliBingo = "{unit}, low on fuel, returning to base. Ground units, it's yours.",
  heliClear = "{unit}, clear of the area, returning to base.",
  -- the TV news helicopter (pog_police_news): atmosphere only
  newsOverhead = "Dispatch to all units, be advised, a news helicopter is over the pursuit. You're on live TV.",
  heliCancel = "Dispatch to {unit}, cancel your launch, the pursuit is over.",
}

--- Fill a template. Returns the text.
function M.phrase(key, fields)
  local tpl = M.TEMPLATES[key] or key
  return (tpl:gsub("{(%w+)}", function(k)
    local v = fields and fields[k]
    if v == nil then
      return "unknown"
    end
    return tostring(v)
  end))
end

--- Speaking time for a text.
function M.duration(text)
  local words = select(2, tostring(text):gsub("%S+", ""))
  return math.max(M.MIN_TALK_S, words / M.WORDS_PER_S)
end

--- A new radio channel.
function M.newChannel()
  return { queue = {}, busyUntil = -math.huge, seq = 0, log = {}, dropped = 0 }
end

--- Queue a transmission. msg = { speaker, text, priority (default normal), key (optional
-- dedupe key: a newer message with the same key replaces a queued one) }. Returns the queued
-- entry.
function M.say(ch, t, msg)
  ch.seq = ch.seq + 1
  local entry = { speaker = msg.speaker or "Dispatch", text = msg.text or "", priority = msg.priority or 2,
    key = msg.key, t = t, seq = ch.seq }
  if entry.key then
    for i = #ch.queue, 1, -1 do
      if ch.queue[i].key == entry.key then
        table.remove(ch.queue, i)
      end
    end
  end
  ch.queue[#ch.queue + 1] = entry
  if #ch.queue > M.MAX_QUEUE then
    -- drop the oldest of the lowest priority
    local worst = 1
    for i, e in ipairs(ch.queue) do
      local w = ch.queue[worst]
      if e.priority < w.priority or (e.priority == w.priority and e.seq < w.seq) then
        worst = i
      end
    end
    table.remove(ch.queue, worst)
    ch.dropped = ch.dropped + 1
  end
  return entry
end

--- Advance the channel to time t. Returns the list of transmissions that start now (at most
-- one, since voices never overlap), each { speaker, text, priority, t (start), duration }.
function M.update(ch, t)
  -- drop messages that waited too long
  for i = #ch.queue, 1, -1 do
    local e = ch.queue[i]
    if t - e.t > (M.MAX_WAIT_S[e.priority] or 8) then
      table.remove(ch.queue, i)
      ch.dropped = ch.dropped + 1
    end
  end
  local out = {}
  if t < ch.busyUntil or #ch.queue == 0 then
    return out
  end
  local best = 1
  for i, e in ipairs(ch.queue) do
    local b = ch.queue[best]
    if e.priority > b.priority or (e.priority == b.priority and e.seq < b.seq) then
      best = i
    end
  end
  local e = table.remove(ch.queue, best)
  local dur = M.duration(e.text)
  ch.busyUntil = t + dur + M.GAP_S
  local msg = { speaker = e.speaker, text = e.text, priority = e.priority, t = t, duration = dur }
  ch.log[#ch.log + 1] = msg
  if #ch.log > 50 then
    table.remove(ch.log, 1)
  end
  out[1] = msg
  return out
end

return M
