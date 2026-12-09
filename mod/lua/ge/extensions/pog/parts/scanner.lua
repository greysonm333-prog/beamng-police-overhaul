-- pog_parts_scanner: the police scanner POG item.
--
-- With "Police scanner" fitted in Ctrl+W > POG, every police radio call (event "chase.radio" from
-- pog_chase_main) goes to the POG Police Scanner app, which shows the channel like a handheld
-- scanner: frequency, the last calls with who said them, urgent calls in red.
-- Without the item the app says to fit one. The chase's on-screen radio messages
-- (chase.radioToasts) also need the scanner, unless the testing switch chase.radioWithoutScanner is on
-- (POG Control: "Radio without scanner (test)").
--
-- Listens: "parts.loadoutChanged", "chase.radio". Pushes UI event "PogScanner"
-- { fitted, mhz, lines = { { speaker, text, urgent, ageS } } } (newest first), or { fitted = false }.

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_scheduler", "pog_adapter", "pog_parts_main" }

M.UI_EVENT = "PogScanner"
M.ITEM = "scanner"
M.RADIO_EVENT = "chase.radio"
M.MAX_LINES = 6
M.MHZ = "155.475"          -- shown frequency (a common US police mutual-aid channel)
M.URGENT_PRIORITY = 3      -- pog_chase_radio priority at or above this shows red

local AGE_PUSH_HZ = 1      -- refresh the "x s ago" labels while fitted
local OWNER = "parts.scanner"

local state = { ctx = nil, fitted = false, lines = {}, heard = 0, clock = 0 }

local function adapter() return rawget(_G, "pog_adapter") end

local function payload()
  local lines = {}
  for i = #state.lines, 1, -1 do
    local l = state.lines[i]
    lines[#lines + 1] = { speaker = l.speaker, text = l.text, urgent = l.urgent,
      ageS = math.floor(state.clock - l.at + 0.5) }
  end
  return { fitted = true, mhz = M.MHZ, lines = lines }
end

local function push()
  adapter().uiTrigger(M.UI_EVENT, state.fitted and payload() or { fitted = false })
end

local function onRadio(msg)
  if not state.fitted or type(msg) ~= "table" then return end
  state.heard = state.heard + 1
  state.lines[#state.lines + 1] = { speaker = tostring(msg.speaker or "Dispatch"), text = tostring(msg.text or ""),
    urgent = (tonumber(msg.priority) or 0) >= M.URGENT_PRIORITY, at = state.clock }
  while #state.lines > M.MAX_LINES do table.remove(state.lines, 1) end
  push()
end

local function onLoadout(e)
  if type(e) ~= "table" then return end
  local fitted = type(e.loadout) == "table" and e.loadout[M.ITEM] ~= nil
  if fitted ~= state.fitted then
    state.fitted = fitted
    if not fitted then state.lines = {} end
    push()
  end
end

local function tick(dt)
  state.clock = state.clock + (dt or 1 / AGE_PUSH_HZ)
  if state.fitted and #state.lines > 0 then push() end
end

function M.requestState()
  push()
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.fitted, state.lines, state.clock = false, {}, 0
  local main = rawget(_G, "pog_parts_main")
  ctx.events.on(main.LOADOUT_EVENT, onLoadout, OWNER)
  ctx.events.on(M.RADIO_EVENT, onRadio, OWNER)
  local current = main.loadout()
  if current then onLoadout({ loadout = current }) end
  ctx.scheduler.every("parts.scanner.age", AGE_PUSH_HZ, tick, { owner = OWNER, budgetMs = 0.2 })
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  state.lines = {}
end

function M.pogStop(ctx)
  if not state.ctx then return end
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  ctx.events.offOwner(OWNER)
  if state.fitted then
    state.fitted = false
    push()
  end
  state.ctx, state.lines = nil, {}
end

function M.pogStatus()
  return { running = state.ctx ~= nil, fitted = state.fitted, heard = state.heard, lines = #state.lines }
end

return M
