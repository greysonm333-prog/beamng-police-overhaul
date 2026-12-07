-- pog_debug_overlay: developer view of what the mod is doing. Off by default.
--
-- Switched by the "debug.overlay" setting (control panel, or
-- pog_core_main.setDebugOverlay(true) in the console). While on:
--   * every frame: a marker and a label over each pool car that is in the world
--     (slot, model, pool state, driver mode and errors) and a line to its target;
--   * twice a second: a "PogDebug" UI event for the PogDebug app with frame time, the
--     costliest scheduler tasks, pool and driver state, and recent warnings/errors.
-- Costs nothing while off: no tasks are scheduled.

local M = {}

M.dependencies = { "pog_core_log", "pog_adapter" }

M.UI_EVENT = "PogDebug"
local PANEL_HZ = 2
local DRAW_HZ = 240               -- scheduler runs it at most once per frame, i.e. every frame
local DRAW_BUDGET_MS = 0.5
local MARKER_HEIGHT_M = 2.2
local MARKER_RADIUS_M = 0.35
local TOP_TASKS = 8
local RECENT_LOG = 6
local FRAME_WINDOW = 120          -- frames averaged for the frame-time readout

local STATE_COLOURS = {
  active = { 0.1, 0.9, 0.2, 0.8 },
  materializing = { 1.0, 0.8, 0.1, 0.8 },
  failed = { 1.0, 0.1, 0.1, 0.8 },
}
local LINE_COLOUR = { 0.2, 0.6, 1.0, 0.8 }
local TEXT_COLOUR = { 1, 1, 1, 1 }

local state = { ctx = nil, on = false, frames = {}, frameIndex = 0 }

local function adapter() return rawget(_G, "pog_adapter") end

local function status(name)
  local sub = rawget(_G, name)
  if type(sub) == "table" and type(sub.pogStatus) == "function" then
    local ok, s = pcall(sub.pogStatus)
    if ok and type(s) == "table" then
      return s
    end
  end
  return nil
end

local function recordFrame(dt)
  state.frameIndex = state.frameIndex % FRAME_WINDOW + 1
  state.frames[state.frameIndex] = dt
end

local function frameStats()
  local n, sum, worst = 0, 0, 0
  for _, dt in pairs(state.frames) do
    n, sum, worst = n + 1, sum + dt, math.max(worst, dt)
  end
  if n == 0 then
    return nil
  end
  return { avgMs = sum / n * 1000, worstMs = worst * 1000, fps = sum > 0 and n / sum or 0 }
end

local function label(slot, unit)
  local text = string.format("#%d %s [%s]", slot.slot, tostring(slot.model), slot.state)
  if unit then
    text = text .. " " .. tostring(unit.mode)
    if type(unit.gapError) == "number" then
      text = text .. string.format(" gap %+.2f", unit.gapError)
    end
    if type(unit.lateralError) == "number" then
      text = text .. string.format(" lat %+.2f", unit.lateralError)
    end
    if unit.aborted then
      text = text .. " ABORT " .. tostring(unit.abortReason)
    end
  end
  return text
end

-- Draw markers for every pool car in the world. Returns how many were drawn.
function M.draw(dt)
  recordFrame(dt or 0)
  local pool = status("pog_police_pool")
  if not pool or type(pool.slots) ~= "table" then
    return 0
  end
  local drivers = status("pog_police_drivers")
  local units = drivers and drivers.units or {}
  local chase = status("pog_chase_main")
  local a = adapter()
  local drawn = 0
  for _, slot in ipairs(pool.slots) do
    if slot.vehId and (slot.state == "active" or slot.state == "materializing") then
      local pos = a.position(slot.vehId)
      if pos then
        local top = { x = pos.x, y = pos.y, z = pos.z + MARKER_HEIGHT_M }
        a.drawSphere(top, MARKER_RADIUS_M, STATE_COLOURS[slot.state] or STATE_COLOURS.failed)
        local unit = units[slot.vehId]
        local text = label(slot, unit)
        if chase and chase.unitVehId == slot.vehId then
          text = string.format("%s | %s %s, level %d, %s", text, tostring(chase.callsign), tostring(chase.state),
            chase.level or 0, chase.seen and "eyes on" or ("picture " .. tostring(chase.picture)))
        end
        a.drawText({ x = top.x, y = top.y, z = top.z + 0.5 }, text, TEXT_COLOUR)
        local target = unit and unit.targetId and a.position(unit.targetId)
        if target then
          a.drawLine(top, { x = target.x, y = target.y, z = target.z + MARKER_HEIGHT_M }, LINE_COLOUR)
        end
        drawn = drawn + 1
      end
    end
  end
  return drawn
end

-- Data for the PogDebug app.
function M.panel()
  local ctx = state.ctx
  local tasks = {}
  for i, t in ipairs(ctx.scheduler.stats()) do
    if i > TOP_TASKS then break end
    tasks[i] = { name = t.name, avgMs = t.avgMs, maxMs = t.maxMs, hz = t.hz, overBudget = t.overBudget,
      errors = t.errors }
  end
  local recent = {}
  for _, e in ipairs(ctx.log.recent()) do
    if e.level == "warn" or e.level == "error" then
      recent[#recent + 1] = e
    end
  end
  while #recent > RECENT_LOG do
    table.remove(recent, 1)
  end
  local pool = status("pog_police_pool")
  return {
    frame = frameStats(), tasks = tasks, log = recent,
    pool = pool and { counts = pool.counts, wanted = pool.wanted, building = pool.building,
      failedSpawns = pool.failedSpawns, worstPlacementErrorM = pool.worstPlacementErrorM } or nil,
    drivers = status("pog_police_drivers"), vanilla = status("pog_police_vanilla"),
    drawFailures = adapter().drawFailures(),
  }
end

function M.pushPanel()
  adapter().uiTrigger(M.UI_EVENT, M.panel())
end

local function apply()
  local ctx = state.ctx
  if not ctx then
    return
  end
  local want = ctx.config.get("debug.overlay")
  if want == state.on then
    return
  end
  state.on = want
  ctx.scheduler.cancelOwner("overlay")
  if want then
    state.frames, state.frameIndex = {}, 0
    ctx.scheduler.every("overlay.draw", DRAW_HZ, M.draw, { owner = "overlay", budgetMs = DRAW_BUDGET_MS })
    ctx.scheduler.every("overlay.panel", PANEL_HZ, M.pushPanel, { owner = "overlay", immediate = true })
  else
    adapter().uiTrigger(M.UI_EVENT, { off = true })
  end
end

function M.pogStart(ctx)
  state.ctx, state.on = ctx, false
  ctx.events.on("config.changed", function(change)
    if change.key == "debug.overlay" then
      apply()
    end
  end, "overlay")
  apply()
end

function M.pogStop(ctx)
  ctx.scheduler.cancelOwner("overlay")
  ctx.events.offOwner("overlay")
  if state.on then
    adapter().uiTrigger(M.UI_EVENT, { off = true })
  end
  state.on, state.ctx = false, nil
end

function M.pogStatus()
  return { on = state.on, frame = frameStats() }
end

return M
