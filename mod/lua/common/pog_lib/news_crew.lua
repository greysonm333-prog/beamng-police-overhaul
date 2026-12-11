--- The TV news helicopter's decisions (pure, unit-tested). Atmosphere only: it never tells the police anything.
--
-- Greyson 2026-12-11: "A news helicopter at high heat that never helps the police, just for atmosphere."
-- Real news crews hear about a long pursuit on the scanner and get there later than the police unit, then
-- circle high and wide so the camera has the whole scene; they stay as long as the story lasts.
--
-- Phases: idle -> waiting (the heat has to stay high for holdS) -> inbound (it appears out of view some way off)
-- -> filming (circles the car) -> leaving (the chase is over) -> idle. Once per chase: after it leaves it does not
-- come back until there has been no chase for a while (the same "over" rule as the police helicopter).
--
--   local crew = NC.new(opts, rand)
--   local out = NC.tick(crew, { t, wanted, heliPos, spawned, outOfView, playerPos })
--   -- out.events: { kind = "spawn" | "despawn" | "radio", key }; out.fly = "follow" | "leave" | "none"
local M = {}

M.CALLSIGN = "Sky 24"

M.DEFAULTS = {
  launchLevel = 5,           -- heat level that brings the news helicopter (Greyson: "at high heat")
  holdS = 15,                -- s the heat must stay at that level first (a story, not a blip)
  etaMinS = 50, etaMaxS = 90, -- s from then until it is over the car: slower than the police unit
  approachS = 18,            -- s of that spent flying in, visible
  onSceneM = 500,            -- m from the car: it is filming
  endGraceS = 8,             -- s with no chase before it goes (test buttons and state blips must not send it off)
  leaveTimeoutS = 60,        -- s: a leaving helicopter is removed after this even if still in view
}

-- Chase states in which the story goes on (the brain states of pog_chase_brain).
local ACTIVE = { pursuit = true, lost = true, search = true, stop = true, disabled = true }

local function between(rand, lo, hi) return lo + (hi - lo) * rand() end
local function dist2(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end

function M.new(opts, rand)
  local o = {}
  for k, v in pairs(M.DEFAULTS) do o[k] = v end
  for k, v in pairs(opts or {}) do o[k] = v end
  return { opts = o, rand = rand or math.random, phase = "idle", covered = false, history = {} }
end

local function setPhase(crew, phase, t, why)
  if crew.phase == phase then return end
  crew.history[#crew.history + 1] = { from = crew.phase, to = phase, t = t, why = why }
  if #crew.history > 20 then table.remove(crew.history, 1) end
  crew.phase, crew.phaseT = phase, t
end

--- One tick. inp = { t, wanted (pog_chase_main.wanted() or nil), playerPos, heliPos (nil until spawned),
-- spawned, outOfView (a leaving helicopter may be removed) }. Returns { events, fly }.
function M.tick(crew, inp)
  local o, t = crew.opts, inp.t
  local out = { events = {}, fly = "none" }
  local w = inp.wanted
  local active = type(w) == "table" and ACTIVE[w.state] == true
  local hot = active and (w.level or 0) >= o.launchLevel
  if active or crew.activeT == nil then crew.activeT = t end
  local over = not active and t - crew.activeT >= o.endGraceS
  if over then crew.covered = false end
  if hot then crew.hotSince = crew.hotSince or t else crew.hotSince = nil end
  local phase = crew.phase
  if phase == "idle" then
    if hot and not crew.covered and t - crew.hotSince >= o.holdS then
      crew.eta = between(crew.rand, o.etaMinS, o.etaMaxS)
      crew.spawnT = t + math.max(0, crew.eta - o.approachS)
      setPhase(crew, "waiting", t, "heat " .. tostring(w.level))
    end
  elseif phase == "waiting" then
    if over then
      setPhase(crew, "idle", t, "chase over")
    elseif active and t >= crew.spawnT then
      out.events[#out.events + 1] = { kind = "spawn" }
      crew.covered = true
      setPhase(crew, "inbound", t, "airborne")
    end
  elseif phase == "inbound" or phase == "filming" then
    out.fly = "follow"
    if over then
      setPhase(crew, "leaving", t, "chase over")
      out.fly = "leave"
    elseif phase == "inbound" and inp.heliPos and inp.playerPos and dist2(inp.heliPos, inp.playerPos) <= o.onSceneM
    then
      setPhase(crew, "filming", t, "on scene")
      out.events[#out.events + 1] = { kind = "radio", key = "newsOverhead" }
    end
  elseif phase == "leaving" then
    out.fly = "leave"
    if not inp.spawned or inp.outOfView or t - (crew.phaseT or t) >= o.leaveTimeoutS then
      if inp.spawned then out.events[#out.events + 1] = { kind = "despawn" } end
      setPhase(crew, "idle", t, "gone")
    end
  end
  return out
end

--- Plain status for pogStatus / the HUD.
function M.status(crew)
  return { phase = crew.phase, eta = crew.eta, covered = crew.covered, lastChange = crew.history[#crew.history] }
end

return M
