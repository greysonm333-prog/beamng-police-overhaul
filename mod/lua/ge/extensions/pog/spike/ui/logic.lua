-- pog_spike_ui_logic: pure logic for the `ui` spike (HUD app round trips).
--
-- No BeamNG dependencies: every function takes its inputs as arguments, so the
-- whole module is unit-tested outside the game (tests/spec/ui_logic_spec.lua).
--
-- Contents:
--   speed helpers      speedFromVelocity, mpsToKmh, mpsToMph
--   packet building    buildPacket (the table the GE side sends to the HUD apps)
--   app kinds          APP_KIND codes the apps send back, kindName
--   statistics         summarize (min, max, mean, p50, p95, standard deviation)
--   round-trip tracker newTracker (matches app pings to the packets they echo)
--   poll statistics    newPollStats (the pull path: apps call Lua and read its return value)

local M = {}

local MPS_TO_KMH = 3.6
local MPS_TO_MPH = 2.2369362920544

-- Packets remembered for matching pings. At 10 Hz this is 20 s of history,
-- far more than any plausible UI round trip, and it bounds memory.
M.DEFAULT_HISTORY = 200

-- Largest round trip an app may report for the poll path, in ms. Anything
-- above (or negative, or not a number) is treated as "no measurement".
M.MAX_REPORTED_RTT_MS = 10000

-- Version of the packet layout. The apps show it, so a stale app is obvious.
M.PACKET_VERSION = 1

-- Codes the HUD apps pass as the first argument of onAppPing / onAppCommand.
-- Numbers, not strings, so the Lua code the JS builds contains no quoted text.
M.APP_KIND = {
  vueBridge = 1,  -- Vue app, Lua called through useBridge().api.engineLua
  vueWindow = 2,  -- Vue app, Lua called through window.bngApi.engineLua (fallback)
  angular = 3,    -- legacy AngularJS app, Lua called through bngApi.engineLua
}

local KIND_NAMES = {}
for name, code in pairs(M.APP_KIND) do
  KIND_NAMES[code] = name
end

-- Name of an app kind code, or "unknown(<value>)" for anything else.
function M.kindName(code)
  return KIND_NAMES[code] or ("unknown(" .. tostring(code) .. ")")
end

-- Speed in m/s from velocity components. Non-numbers count as 0.
function M.speedFromVelocity(x, y, z)
  x = tonumber(x) or 0
  y = tonumber(y) or 0
  z = tonumber(z) or 0
  return math.sqrt(x * x + y * y + z * z)
end

-- m/s to km/h.
function M.mpsToKmh(mps)
  return (tonumber(mps) or 0) * MPS_TO_KMH
end

-- m/s to mph.
function M.mpsToMph(mps)
  return (tonumber(mps) or 0) * MPS_TO_MPH
end

local function round(value, decimals)
  if type(value) ~= "number" then
    return nil
  end
  local scale = 10 ^ (decimals or 0)
  return math.floor(value * scale + 0.5) / scale
end
M.round = round

-- Build the data packet sent to the HUD apps.
--   fields: {
--     seq           = packet number (1, 2, ...),
--     t             = seconds since the spike started,
--     remaining     = seconds left in the run,
--     speedMps      = player vehicle speed in m/s, or nil if unknown,
--     state         = "running" | "finished",
--     pingsReceived = app pings the GE side has received so far,
--     lastRttMs     = latest measured round trip in ms, or nil,
--   }
-- Returns a flat table of numbers, strings and booleans (JSON friendly).
-- Unknown speed is sent as speedOk = false with zero speeds, so the apps never
-- receive null where they expect a number.
function M.buildPacket(fields)
  fields = fields or {}
  local speedOk = type(fields.speedMps) == "number"
  local mps = speedOk and fields.speedMps or 0
  return {
    v = M.PACKET_VERSION,
    seq = fields.seq or 0,
    t = round(fields.t or 0, 2),
    remaining = round(math.max(0, fields.remaining or 0), 1),
    state = fields.state or "running",
    speedOk = speedOk,
    speedMps = round(mps, 3),
    speedKmh = round(M.mpsToKmh(mps), 1),
    speedMph = round(M.mpsToMph(mps), 1),
    pingsReceived = fields.pingsReceived or 0,
    lastRttMs = round(fields.lastRttMs, 1) or -1,
  }
end

local function percentile(sorted, p)
  -- Nearest-rank percentile on an ascending array (p in 0..100).
  local n = #sorted
  if n == 0 then
    return nil
  end
  local rank = math.ceil(p / 100 * n)
  if rank < 1 then
    rank = 1
  end
  return sorted[rank]
end

-- Summary statistics of an array of numbers.
-- Returns { count, min, max, mean, p50, p95, stddev }; all but count are nil
-- for an empty array. Values are rounded to 0.1 for readable result files.
function M.summarize(values)
  local sorted = {}
  local sum = 0
  for _, value in ipairs(values or {}) do
    if type(value) == "number" then
      sorted[#sorted + 1] = value
      sum = sum + value
    end
  end
  local n = #sorted
  if n == 0 then
    return { count = 0 }
  end
  table.sort(sorted)
  local mean = sum / n
  local squares = 0
  for _, value in ipairs(sorted) do
    squares = squares + (value - mean) ^ 2
  end
  return {
    count = n,
    min = round(sorted[1], 1),
    max = round(sorted[n], 1),
    mean = round(mean, 1),
    p50 = round(percentile(sorted, 50), 1),
    p95 = round(percentile(sorted, 95), 1),
    stddev = round(math.sqrt(squares / n), 1),
  }
end

local Tracker = {}
Tracker.__index = Tracker

-- Create a round-trip tracker.
--   options.history : packets remembered for matching (default DEFAULT_HISTORY)
-- Times passed to markSent/onPing must come from one clock, in seconds.
function M.newTracker(options)
  options = options or {}
  return setmetatable({
    history = options.history or M.DEFAULT_HISTORY,
    sentAt = {},          -- seq -> time sent
    sentOrder = {},       -- seqs in send order, for trimming
    matched = {},         -- seq -> { [kind] = true } once that app answered it
    rtts = {},            -- every matched round trip, ms
    rttsByKind = {},      -- kind code -> array of round trips, ms
    packetsSent = 0,
    pings = 0,            -- every ping received
    byKind = {},          -- kind code -> pings
    firstEchoByKind = {}, -- kind code -> seq echoed by that app's first matched ping
    unknownSeq = 0,       -- pings echoing a seq we never sent or already forgot
    duplicates = 0,       -- pings echoing a seq already matched
    lastRttMs = nil,
    firstPingAt = nil,
    lastPingAt = nil,
  }, Tracker)
end

-- Record that packet `seq` was sent at time `t` (seconds).
function Tracker:markSent(seq, t)
  self.packetsSent = self.packetsSent + 1
  self.sentAt[seq] = t
  self.sentOrder[#self.sentOrder + 1] = seq
  while #self.sentOrder > self.history do
    local old = table.remove(self.sentOrder, 1)
    self.sentAt[old] = nil
    self.matched[old] = nil
  end
end

-- Record a ping from an app.
--   kind    : app kind code (APP_KIND)
--   echoSeq : the packet seq the app is answering
--   t       : time the ping arrived (seconds, same clock as markSent)
-- Returns the round trip in ms if this ping was this app's first answer to a
-- packet we still remember, otherwise nil.
function Tracker:onPing(kind, echoSeq, t)
  self.pings = self.pings + 1
  self.byKind[kind] = (self.byKind[kind] or 0) + 1
  self.firstPingAt = self.firstPingAt or t
  self.lastPingAt = t
  local sent = self.sentAt[echoSeq]
  if sent == nil then
    self.unknownSeq = self.unknownSeq + 1
    return nil
  end
  -- Each app answers every packet; Vue and Angular apps answering the same
  -- packet are both valid, but one app answering twice is a duplicate.
  local answered = self.matched[echoSeq]
  if answered == nil then
    answered = {}
    self.matched[echoSeq] = answered
  end
  if answered[kind] then
    self.duplicates = self.duplicates + 1
    return nil
  end
  answered[kind] = true
  self.firstEchoByKind[kind] = self.firstEchoByKind[kind] or echoSeq
  local rtt = math.max(0, (t - sent) * 1000)
  self.rtts[#self.rtts + 1] = rtt
  local list = self.rttsByKind[kind]
  if list == nil then
    list = {}
    self.rttsByKind[kind] = list
  end
  list[#list + 1] = rtt
  self.lastRttMs = rtt
  return rtt
end

-- Pings received from one app kind.
function Tracker:pingsFor(kind)
  return self.byKind[kind] or 0
end

-- Share of packets one app answered since it first answered one, 0..1.
--   lastSeq : seq of the last packet sent
-- Returns nil if that app never answered. Packets sent before the app was
-- opened do not count against it.
function Tracker:answerRatio(kind, lastSeq)
  local first = self.firstEchoByKind[kind]
  local list = self.rttsByKind[kind]
  if first == nil or list == nil or lastSeq == nil or lastSeq < first then
    return nil
  end
  return math.min(1, #list / (lastSeq - first + 1))
end

-- Round-trip summary for one app kind (see summarize).
function Tracker:rttFor(kind)
  return M.summarize(self.rttsByKind[kind])
end

-- Everything worth writing to the result file.
function Tracker:report()
  local byKind = {}
  for code, count in pairs(self.byKind) do
    byKind[M.kindName(code)] = count
  end
  local rttByKind = {}
  for code, list in pairs(self.rttsByKind) do
    rttByKind[M.kindName(code)] = M.summarize(list)
  end
  return {
    packetsSent = self.packetsSent,
    pings = self.pings,
    pingsByApp = byKind,
    matched = #self.rtts,
    unknownSeq = self.unknownSeq,
    duplicates = self.duplicates,
    rttMs = M.summarize(self.rtts),
    rttMsByApp = rttByKind,
  }
end

-- Poll statistics ------------------------------------------------------------
-- The pull path: an app calls pog_spike_ui.pollState(kind, n, lastRttMs) through
-- engineLua(code, callback) and reads the return value in its callback. The app
-- times that itself (JS clock) and reports the previous poll's round trip in
-- the next call, so GE learns both that calls arrive and that return values
-- reach the app.

local PollStats = {}
PollStats.__index = PollStats

-- A round trip reported by an app, as a number in ms, or nil if it is not a
-- plausible measurement (missing, negative, not a number, NaN, too large).
function M.sanitizeReportedRtt(value)
  local n = tonumber(value)
  if n == nil or n ~= n or n < 0 or n > M.MAX_REPORTED_RTT_MS then
    return nil
  end
  return n
end

-- Create empty poll statistics.
function M.newPollStats()
  return setmetatable({
    polls = 0,          -- every poll received
    byKind = {},        -- kind code -> polls
    maxCounter = {},    -- kind code -> highest poll counter the app reported
    rttsByKind = {},    -- kind code -> array of app-reported round trips, ms
  }, PollStats)
end

-- Record one poll.
--   kind      : app kind code (APP_KIND)
--   n         : the app's own poll counter (number or nil)
--   reported  : the app's round trip for its previous poll, ms (or junk)
-- Returns the accepted round trip in ms, or nil if none was reported.
function PollStats:onPoll(kind, n, reported)
  self.polls = self.polls + 1
  self.byKind[kind] = (self.byKind[kind] or 0) + 1
  n = tonumber(n)
  if n and n > (self.maxCounter[kind] or 0) then
    self.maxCounter[kind] = n
  end
  local rtt = M.sanitizeReportedRtt(reported)
  if rtt then
    local list = self.rttsByKind[kind]
    if list == nil then
      list = {}
      self.rttsByKind[kind] = list
    end
    list[#list + 1] = rtt
  end
  return rtt
end

-- Polls received from one app kind.
function PollStats:pollsFor(kind)
  return self.byKind[kind] or 0
end

-- Round trips one app kind reported (count of accepted measurements).
function PollStats:repliesFor(kind)
  local list = self.rttsByKind[kind]
  return list and #list or 0
end

-- Everything worth writing to the result file, keyed by app kind name.
function PollStats:report()
  local byApp = {}
  for code, count in pairs(self.byKind) do
    byApp[M.kindName(code)] = {
      polls = count,
      appCounter = self.maxCounter[code],
      rttMs = M.summarize(self.rttsByKind[code]),
    }
  end
  return { polls = self.polls, byApp = byApp }
end

return M
