-- pog_selftest_main: one-button self-test of the mod, in game.
--
-- Greyson's run sheets had 20+ manual steps ("fire at a side window, then again, look for ..."). This
-- subsystem does the mechanical ones by itself: it checks the mod's own health, puts a target car next
-- to the player (a police pool car, or a car already parked nearby), asks that car where its door, glass,
-- tyre, light, radiator, tank and engine can be hit (pog_ballistics.selfTestPlan, confirmed by dry traces),
-- fires real rounds along those rays, and compares what the game reports before and after (tyre
-- pressure, broken glass beams, triggered deform groups). Every check ends as pass / fail / skip with the
-- numbers behind it (pog_selftest_checks). What only eyes and ears can judge stays on a short list.
--
--   pog_selftest_main.run()      -- start (also the "Self-test" button in POG Control)
--   pog_selftest_main.run({ only = "calls" })  -- only the engine-call check (POG Control > Tools)
--   pog_selftest_main.abort()    -- stop early; the report is still written
--   Report: settings/pog/selftest/report.json and "selftest" lines in beamng.log; the engine-call check also
--   writes settings/pog/selftest/engine_calls.json (pog_selftest_calls).
--
-- A pass means the game answered as expected. It does not replace looking at it once: see M.EYES in the
-- checks module.

local B = require("pog_lib/ballistics")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_selftest_checks", "pog_selftest_calls" }

M.UI_EVENT = "PogSelfTest"
M.REPORT_FILE = "settings/pog/selftest/report.json"

M.SETTINGS = {
  ["selftest.targetDistance"] = { type = "number", default = 9, min = 6, max = 30,
    description = "How far to the side of your car (m) the self-test places its target car." },
  ["selftest.usePoolCar"] = { type = "boolean", default = true,
    description = "Self-test may borrow a parked police pool car as its target when no other car stands nearby." },
}

local OWNER = "selftest"
local TICK_HZ = 20
local CALLS_TIMEOUT_S = 30        -- s for the engine-call check (about 40 probes, a few readbacks of 0.3-1.5 s)
local CALLS_SETTLE_STEPS = 100    -- steps at most to settle a timed-out engine-call check
local NEARBY_TARGET_M = 40        -- a parked car within this distance is used as the target
local NEARBY_MAX_SPEED = 1.0      -- m/s; a moving car is not a target
local POOL_WAIT_S = 4             -- s to wait for a pool car to appear
local SETTLE_TARGET_S = 2.5       -- s the target rests on its wheels before rays are planned
local PLAN_TIMEOUT_S = 8          -- s for the car to load its hit model and answer (first use builds it)
local STATE_TIMEOUT_S = 3         -- s for a state reading
local SHOT_GAP_S = 0.25           -- s between rounds at the same part
local HIT_TIMEOUT_S = 1.5         -- s to wait for a round's hit event
local READBACK_SETTLE_S = 5       -- s between the last round and the "after" reading (slow tyre leak)
local WORLD_SHOT_START_M = 8      -- m in front of the player where the world-hit round starts (clear of the
                                  -- player's own car, whatever its length)
local WORLD_SHOT_AHEAD_M = 16     -- m in front of the player where the world-hit round meets the road
local WORLD_SHOT_HEIGHT_M = 2     -- m above the player's position the world-hit round starts
local CLEAR_MARGIN_M = 0.3        -- m; static geometry this far before the aim point blocks a ray
local OWN_CAR_MARGIN_M = 0.4      -- m; a ray passing this close to the player's car is not fired

local state = {
  ctx = nil,
  run = nil,        -- the active run (see newRun) or nil
  last = nil,       -- report of the last finished run
  runs = 0,
  nextReq = 0,
}

local function g(name) return rawget(_G, name) end
local function adapter() return g("pog_adapter") end
local function checks() return g("pog_selftest_checks") end
local function calls() return g("pog_selftest_calls") end
local function weapons() return g("pog_weapons_main") end
local function pool() return g("pog_police_pool") end
local function cfg(key) return state.ctx.config.get(key) end
local function now() return state.ctx.scheduler.time() end

local function v3(x, y, z) return { x = x, y = y, z = z } end
local function add(a, b) return v3(a.x + b.x, a.y + b.y, a.z + b.z) end
local function sub(a, b) return v3(a.x - b.x, a.y - b.y, a.z - b.z) end
local function scale(a, s) return v3(a.x * s, a.y * s, a.z * s) end
local function len(a) return math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z) end

--- Unit vector to the right of a forward direction, in the ground plane (nil for a vertical direction).
local function rightOf(dir)
  local l = math.sqrt(dir.x * dir.x + dir.y * dir.y)
  if l < 1e-6 then return nil end
  return v3(dir.y / l, -dir.x / l, 0)
end

local function result(id, title, status, detail)
  return { id = id, title = title, status = status, detail = detail }
end

local function push(run, r)
  if r then run.results[#run.results + 1] = r end
end

local function pushUi()
  local a = adapter()
  if a and state.ctx then a.uiTrigger(M.UI_EVENT, M.uiState()) end
end

-- Steps ----------------------------------------------------------------------------------------------
-- A run is a queue of steps. Each step: { name, enter = fn(run), poll = fn(run, elapsed) -> true when
-- done, timeout (s), onTimeout = fn(run) }. Steps append results to run.results and may queue more steps.

local function queue(run, step) run.steps[#run.steps + 1] = step end

-- What the chase can report about the officers in the police cars (checks.evalOfficers).
local function officersInput()
  local chase, gunfight = g("pog_chase_main"), g("pog_chase_gunfight")
  local cstate = chase and chase._state and chase._state()
  local gf = cstate and cstate.gunfight
  if not gf or not gunfight then return { running = false } end
  local out = gunfight.figureStatus(gf)
  out.running = true
  local okSetting, on = pcall(cfg, "chase.officerFigures") -- an unknown setting raises
  out.settingOn = okSetting and on == true
  out.gameOption = adapter().gameSetting("enableSeatOccupants", true)
  return out
end

local function preflightStep()
  return { name = "Checking the mod", enter = function(run)
    local C, a = checks(), adapter()
    local main, sched = g("pog_core_main"), state.ctx.scheduler
    local status = main and main.status and main.status() or {}
    local subs = {}
    for name, s in pairs(status.subsystems or {}) do subs[name] = { loaded = s.loaded, failure = s.failure } end
    run.playerId = a.playerVehicleId()
    for _, r in ipairs(C.evalPreflight({
      subsystems = subs, tasks = sched.stats(), capabilities = a.capabilities(),
      drawFailures = a.drawFailures(), hasPlayer = run.playerId ~= nil,
    })) do push(run, r) end
    push(run, C.evalOfficers(officersInput()))
    local poolStatus = pool() and pool().pogStatus and pool().pogStatus()
    push(run, C.evalFleet(poolStatus and poolStatus.slots))
    push(run, C.evalCrashDamage({ hasPlayer = run.playerId ~= nil,
      damage = run.playerId and a.vehicleDamage and a.vehicleDamage(run.playerId) or nil }))
    local okAim, cursorAim = pcall(cfg, "gun.cursorAim") -- an unknown setting raises
    push(run, C.evalCursorAim({ cursorAim = okAim and cursorAim == true, cursor = a.cursor(),
      turn = a.cameraTurn() }))
    local gunExt = rawget(_G, "pog_weapons_gun")
    push(run, C.evalGunEye(gunExt and gunExt.pogStatus and gunExt.pogStatus() or nil))
    local heli = rawget(_G, "pog_police_heli")
    run.heliProbe = heli and heli.probe and heli.probe() or nil
    push(run, C.evalHeli(run.heliProbe))
    push(run, C.evalCarCheck(g("pog_selftest_carcheck") and g("pog_selftest_carcheck").lastSummary()))
    if not weapons() or not weapons().fire then
      push(run, result("weapons", "Bullet system is running", C.FAIL, "pog_weapons_main is not loaded"))
      run.noWeapons = true
    elseif weapons().clearStats then
      weapons().clearStats() -- the timing check at the end is about this run only
    end
  end }
end

--- A parked car near the player that is not ours to drive: the nearest one wins.
local function nearbyTarget(playerId, playerPos)
  local a, p = adapter(), pool()
  local best, bestD
  for _, id in ipairs(a.vehicleIds() or {}) do
    if id ~= playerId and not (p and p.isPoolVehicle and p.isPoolVehicle(id)) then
      local pos, vel = a.position(id), a.velocity(id)
      local d = pos and len(sub(pos, playerPos))
      if d and d <= NEARBY_TARGET_M and (not vel or len(vel) <= NEARBY_MAX_SPEED) and (not bestD or d < bestD) then
        best, bestD = id, d
      end
    end
  end
  return best, bestD
end

local function targetStep()
  local waiting
  return { name = "Getting a target car", timeout = POOL_WAIT_S + SETTLE_TARGET_S + 1,
    enter = function(run)
      local C, a = checks(), adapter()
      -- the engine-call check borrows the car too (it moves and repairs it), even without the bullet system
      if (run.noWeapons and run.only ~= "calls") or not run.playerId then return end
      local pos, dir = a.position(run.playerId), a.direction(run.playerId)
      if not (pos and dir) then return end
      run.playerPos, run.playerDir = pos, dir
      local id, d = nearbyTarget(run.playerId, pos)
      if id then
        run.target = { id = id, source = "nearby", readyAt = now() }
        push(run, result("target", "A target car is available", C.PASS,
          string.format("using the parked car %.0f m away", d)))
        return
      end
      local p, right = pool(), rightOf(dir)
      if not (cfg("selftest.usePoolCar") and p and p.materialize and right) then return end
      local dist = cfg("selftest.targetDistance")
      local reasons = {}
      for _, side in ipairs({ 1, -1 }) do
        local slot, why = p.materialize(add(pos, scale(right, side * dist)), dir, 0)
        if slot then
          waiting = slot
          return
        end
        reasons[#reasons + 1] = tostring(why)
      end
      run.targetReason = "no police pool car could be placed (" .. table.concat(reasons, "; ") .. ")"
    end,
    poll = function(run)
      if run.target then return now() - run.target.readyAt >= (run.target.source == "pool" and SETTLE_TARGET_S or 0) end
      return waiting == nil
    end,
    onEvent = function(run, name, payload)
      if name == "pool.materialized" and waiting and payload.slot == waiting then
        run.target = { id = payload.vehId, source = "pool", slot = waiting, readyAt = now() }
        waiting = nil
        push(run, result("target", "A target car is available", checks().PASS,
          "borrowed a police pool car, placed beside you"))
      end
    end,
    leave = function(run)
      if run.target then return end
      push(run, result("target", "A target car is available", checks().SKIP,
        (run.targetReason or "no car is parked within 40 m and no police pool car is free")
          .. ". Park a second car next to yours and run the test again"))
    end,
  }
end

local function request(run, fnName, key, ...)
  state.nextReq = state.nextReq + 1
  run.waiting = { key = key, reqId = state.nextReq }
  local ok, err = adapter().callVehicleExtensionEnsure(run.target.id, "pog_ballistics", fnName, state.nextReq, ...)
  if not ok then
    run.waiting = nil
    return false, err
  end
  return true
end

local function planStep()
  return { name = "Asking the car where to aim", timeout = PLAN_TIMEOUT_S,
    enter = function(run)
      if not run.target then return end
      local ok, err = request(run, "selfTestPlan", "plan")
      if not ok then run.planError = tostring(err) end
    end,
    poll = function(run) return not run.target or run.plan ~= nil or run.planError ~= nil end,
    leave = function(run)
      if not run.target then return end
      local C = checks()
      if not run.plan then
        push(run, result("plan", "The target car answers with its hit model", C.FAIL,
          run.planError or "no answer from the car (vehicle Lua did not load pog_ballistics?)"))
        return
      end
      local found = 0
      for _, t in ipairs(run.plan.targets or {}) do
        if t.found then found = found + 1 end
      end
      push(run, result("plan", "The target car answers with its hit model", C.PASS,
        string.format("%d of %d parts have a confirmed ray (%.0f ms in the car)", found,
          #(run.plan.targets or {}), run.plan.ms or 0)))
      run.shots = C.shotPlan(run.plan.targets, { sideGlassJ = cfg("weapons.sideGlassJ"),
        sideGlassHits = cfg("weapons.sideGlassHits"), windshieldJ = cfg("weapons.windshieldJ") })
      run.watch = C.groupsToWatch(run.plan.targets)
    end,
  }
end

local function stateStep(key, title, settle)
  local askedAt
  return { name = title, timeout = (settle or 0) + STATE_TIMEOUT_S,
    enter = function(run)
      if not run.plan then return end
      askedAt = nil
    end,
    poll = function(run, elapsed)
      if not run.plan then return true end
      if not askedAt then
        if elapsed < (settle or 0) then return false end
        askedAt = now()
        request(run, "selfTestState", key, run.watch or {})
        return false
      end
      return run[key] ~= nil
    end,
  }
end

--- What stands in the straight line of a shot, or nil: static geometry (walls, terrain) or the player's
-- own car (a parked target can stand so close that a ray would start behind the player).
local function lineBlocked(run, step)
  local a = adapter()
  local hit, length = a.castRay(step.from, step.to)
  if hit and hit < length - CLEAR_MARGIN_M then return string.format("static geometry at %.1f m", hit) end
  local box = run.playerId and a.objectBox(run.playerId)
  if box and length > 0 then
    local dir = scale(sub(step.to, step.from), 1 / length)
    if B.rayBox(step.from, dir, length, box, OWN_CAR_MARGIN_M) then return "your own car" end
  end
  return nil
end

local function shotStep(step)
  local fired, hits, lastShotAt, waitingTag = 0, {}, nil, nil
  return { name = "Shooting: " .. step.title,
    timeout = step.maxShots * (HIT_TIMEOUT_S + SHOT_GAP_S) + 1,
    enter = function(run)
      if step.found then step.blocked = lineBlocked(run, step) end
    end,
    poll = function(run)
      local C = checks()
      if not step.found or step.blocked then return true end
      if waitingTag then
        if now() - lastShotAt < HIT_TIMEOUT_S then return false end
        waitingTag = nil -- this round never reported: stop here, evalShots counts what came back
        return true
      end
      if fired > 0 and (C.stepDone(step, hits) or fired >= step.maxShots) then return true end
      if lastShotAt and now() - lastShotAt < SHOT_GAP_S then return false end
      fired = fired + 1
      lastShotAt = now()
      waitingTag = string.format("selftest:%d:%s:%d", run.serial, step.id, fired)
      local shot, err = weapons().fire({ origin = step.from, dir = sub(step.to, step.from), weapon = step.weapon,
        spreadDeg = 0, tag = waitingTag })
      if not shot then
        step.fireError = tostring(err)
        waitingTag = nil
        return true
      end
      return false
    end,
    onEvent = function(run, name, payload)
      if name == "weapons.hit" and waitingTag and payload.tag == waitingTag and payload.kind == "vehicle"
        and payload.vehId == run.target.id then
        hits[#hits + 1] = payload
        waitingTag = nil
      end
    end,
    leave = function(run)
      local C = checks()
      local r = C.evalShots(step, hits, fired)
      if step.fireError then r.status, r.detail = C.FAIL, "could not fire: " .. step.fireError end
      push(run, r)
      run.shotResults[step.id] = r
    end,
  }
end

local function shotsStep()
  return { name = "Planning the shots", enter = function(run)
    if not run.shots then return end
    -- queued behind this step, in front of the readback steps already waiting
    local insertAt = run.index + 1
    for i, step in ipairs(run.shots) do table.insert(run.steps, insertAt + i - 1, shotStep(step)) end
  end }
end

local function readbackStep()
  return { name = "Comparing the car before and after", enter = function(run)
    if not run.shots then return end
    local C = checks()
    for _, step in ipairs(run.shots) do
      push(run, C.evalReadback(step, run.shotResults[step.id], run.before, run.after, cfg("weapons.applyDamage")))
    end
    push(run, C.evalErrors(run.before, run.after))
    push(run, C.evalImpactSounds(run.before, run.after, true))
  end }
end

local function worldStep()
  local tag, firedAt, hit
  return { name = "Shooting the road", timeout = HIT_TIMEOUT_S + 1,
    enter = function(run)
      if run.noWeapons or not run.playerPos then return end
      local a = adapter()
      local pos, dir = a.position(run.playerId) or run.playerPos, a.direction(run.playerId) or run.playerDir
      local from = add(add(pos, scale(dir, WORLD_SHOT_START_M)), v3(0, 0, WORLD_SHOT_HEIGHT_M))
      -- aimed well below the road so the round still meets it on a slope
      local to = add(add(pos, scale(dir, WORLD_SHOT_AHEAD_M)), v3(0, 0, -WORLD_SHOT_HEIGHT_M))
      tag = string.format("selftest:%d:world", run.serial)
      firedAt = now()
      local shot, err = weapons().fire({ origin = from, dir = sub(to, from), weapon = "pistol", spreadDeg = 0,
        tag = tag })
      if not shot then
        push(run, result("world", "A round hits the road", checks().FAIL, "could not fire: " .. tostring(err)))
        tag = nil
      end
    end,
    poll = function() return tag == nil or hit ~= nil or now() - firedAt >= HIT_TIMEOUT_S end,
    onEvent = function(_, name, payload)
      if name == "weapons.hit" and tag and payload.tag == tag then hit = payload end
    end,
    leave = function(run)
      if not tag then return end
      local C = checks()
      if hit and hit.kind == "world" then
        push(run, result("world", "A round hits the road", C.PASS,
          string.format("%s, %s", tostring(hit.material), tostring(hit.result))))
      elseif hit then
        push(run, result("world", "A round hits the road", C.SKIP, "the round hit a car on its way to the road"))
      else
        push(run, result("world", "A round hits the road", C.FAIL, "no world hit within the time limit"))
      end
    end,
  }
end

local function perfStep()
  return { name = "Reading the timing numbers", enter = function(run)
    local w = weapons()
    local st = w and w.pogStatus and w.pogStatus()
    if st and st.stats and not run.noWeapons then push(run, checks().evalPerf(st.stats)) end
  end }
end

--- Every adapter call still marked unverified, run once and judged (pog_selftest_calls).
local function callsStep()
  local cr
  return { name = "Checking engine calls", timeout = CALLS_TIMEOUT_S,
    enter = function(run)
      if not calls() then return end
      local t = run.target
      cr = calls().newRun({ playerId = run.playerId, targetId = t and t.source == "pool" and t.id or nil,
        heliProbe = run.heliProbe })
    end,
    poll = function() return cr == nil or calls().step(cr, now()) end,
    leave = function(run)
      local C, log = checks(), state.ctx.log
      if not cr then
        push(run, result("engine.unverified", "Engine calls marked unverified work in game", C.SKIP,
          "pog_selftest_calls is not loaded"))
        return
      end
      -- timed out: settle what is left now (readbacks that were still waiting are judged as they stand)
      local guard = 0
      while not cr.done and guard < CALLS_SETTLE_STEPS do
        calls().step(cr, math.huge)
        guard = guard + 1
      end
      for _, r in ipairs(calls().checkRows(cr, C)) do push(run, r) end
      for _, line in ipairs(calls().format(cr)) do log.info(OWNER, "calls %s", line) end
      local report = calls().report(cr, { version = state.ctx.version, level = state.ctx.levelName,
        serial = run.serial })
      local ok, err = adapter().writeJson(calls().REPORT_FILE, report)
      if not ok then log.warn(OWNER, "could not write %s: %s", calls().REPORT_FILE, tostring(err)) end
      run.calls = report.counts
    end,
  }
end

local function cleanupStep()
  local parkAt
  return { name = "Putting the target car back", timeout = 2,
    enter = function(run)
      local t = run.target
      if not t or t.source ~= "pool" then return end
      -- repair before parking: a pool car is reused by the police
      local ok, err = adapter().resetVehicle(t.id)
      t.resetOk, t.resetError = ok, err
      parkAt = now() + 0.2
    end,
    poll = function(run)
      if not parkAt then return true end
      if now() < parkAt then return false end
      local p = pool()
      if p and p.dematerialize then p.dematerialize(run.target.id) end
      return true
    end,
  }
end

-- Run ------------------------------------------------------------------------------------------------

local function finish(run, aborted)
  local C, a = checks(), adapter()
  local summary = C.summarize(run.results)
  local report = {
    version = state.ctx.version, level = state.ctx.levelName, serial = run.serial, aborted = aborted or nil,
    seconds = now() - run.startedAt, summary = summary, results = run.results, eyes = C.EYES,
    target = run.target and { id = run.target.id, source = run.target.source, resetOk = run.target.resetOk,
      resetError = run.target.resetError } or nil,
    plan = run.plan and run.plan.targets or nil, before = run.before, after = run.after,
    settings = state.ctx.config.overrides(), calls = run.calls, only = run.only,
  }
  state.last, state.run = report, nil
  state.ctx.scheduler.cancelOwner(OWNER)
  state.ctx.events.offOwner(OWNER)
  local log = state.ctx.log
  log.info(OWNER, "self-test %s: %s (%.0f s)", aborted and "aborted" or "done", summary.line, report.seconds)
  for _, line in ipairs(C.format(run.results)) do log.info(OWNER, "%s", line) end
  local ok, err = a.writeJson(M.REPORT_FILE, report)
  if not ok then log.warn(OWNER, "could not write %s: %s", M.REPORT_FILE, tostring(err)) end
  a.uiMessage("Self-test: " .. summary.line, 8, "pog")
  pushUi()
  state.ctx.events.emit("selftest.done", { summary = summary, aborted = aborted or false })
  return report
end

local function leaveStep(run, step)
  if step and step.leave then
    local ok, err = pcall(step.leave, run)
    if not ok then
      push(run, result("selftest." .. run.index, step.name, checks().FAIL, "check raised: " .. tostring(err)))
    end
  end
end

local function enterNext(run)
  while true do
    run.index = run.index + 1
    local step = run.steps[run.index]
    if not step then
      finish(run)
      return
    end
    run.stepStartedAt = now()
    if step.enter then
      local ok, err = pcall(step.enter, run)
      if not ok then
        push(run, result("selftest." .. run.index, step.name, checks().FAIL, "step raised: " .. tostring(err)))
        step.poll = nil
      end
    end
    if step.poll then return end
    leaveStep(run, step)
  end
end

--- Advance the active run (scheduler task).
function M.tick()
  local run = state.run
  if not run then return end
  local step = run.steps[run.index]
  if not step then return end
  local elapsed = now() - run.stepStartedAt
  local ok, done = pcall(step.poll, run, elapsed)
  if not ok then
    push(run, result("selftest." .. run.index, step.name, checks().FAIL, "step raised: " .. tostring(done)))
    done = true
  elseif not done and step.timeout and elapsed > step.timeout then
    done = true
  end
  if done then
    leaveStep(run, step)
    enterNext(run)
  end
  pushUi()
end

local function onEvent(name)
  return function(payload)
    local run = state.run
    local step = run and run.steps[run.index]
    if step and step.onEvent and type(payload) == "table" then pcall(step.onEvent, run, name, payload) end
  end
end

--- Start a self-test. opts.only = "calls": only the mod check, the target car and the engine-call check.
-- Returns true, or false and a reason.
function M.run(opts)
  if not state.ctx then return false, "the mod is off" end
  if state.run then return false, "a self-test is already running" end
  if not state.ctx.levelName then return false, "load a level first" end
  local carCheck = g("pog_selftest_carcheck")
  if carCheck and carCheck.pogStatus and carCheck.pogStatus().running then
    return false, "the car check is running"
  end
  local only = type(opts) == "table" and opts.only or nil
  state.runs = state.runs + 1
  local run = { serial = state.runs, startedAt = now(), results = {}, steps = {}, index = 0, shotResults = {},
    only = only }
  queue(run, preflightStep())
  queue(run, targetStep())
  if only ~= "calls" then
    queue(run, planStep())
    queue(run, stateStep("before", "Reading the car before the shots"))
    queue(run, shotsStep())
    queue(run, stateStep("after", "Waiting for the tyre to leak, then reading the car again", READBACK_SETTLE_S))
    queue(run, readbackStep())
    queue(run, worldStep())
    queue(run, perfStep())
  end
  queue(run, callsStep())
  queue(run, cleanupStep())
  state.run = run
  local ev = state.ctx.events
  ev.on("weapons.hit", onEvent("weapons.hit"), OWNER)
  ev.on("pool.materialized", onEvent("pool.materialized"), OWNER)
  state.ctx.scheduler.every("selftest.tick", TICK_HZ, M.tick, { owner = OWNER })
  state.ctx.log.info(OWNER, "self-test %d started", run.serial)
  enterNext(run)
  pushUi()
  return true
end

--- Stop the active run; what was checked so far is reported.
function M.abort()
  local run = state.run
  if not run then return false end
  local t = run.target
  if t and t.source == "pool" and pool() and pool().dematerialize then pool().dematerialize(t.id) end
  finish(run, true)
  return true
end

--- Reply from the target car's pog_ballistics.selfTestPlan.
function M.onPlan(r)
  local run = state.run
  if not run or type(r) ~= "table" or not run.waiting or run.waiting.reqId ~= r.reqId then return end
  run.waiting = nil
  if r.ok then run.plan = r else run.planError = tostring(r.error) end
end

--- Reply from the target car's pog_ballistics.selfTestState.
function M.onState(r)
  local run = state.run
  if not run or type(r) ~= "table" or not run.waiting or run.waiting.reqId ~= r.reqId then return end
  local key = run.waiting.key
  run.waiting = nil
  if r.ok then run[key] = r else run[key .. "Error"] = tostring(r.error) end
end

--- State for the POG Control app: { running, step, progress, summary, failed = { {id, title, detail} },
-- skipped = n, eyes, report }.
function M.uiState()
  local run, C = state.run, checks()
  local out = { running = run ~= nil, report = M.REPORT_FILE }
  if run then
    local step = run.steps[run.index]
    out.step = step and step.name or nil
    out.progress = #run.steps > 0 and (run.index - 1) / #run.steps or 0
  end
  local results = run and run.results or (state.last and state.last.results)
  if results and C then
    local s = C.summarize(results)
    out.summary, out.ok = s.line, s.ok
    out.failed = {}
    for _, r in ipairs(results) do
      if r.status == C.FAIL then out.failed[#out.failed + 1] = { id = r.id, title = r.title, detail = r.detail } end
    end
    out.eyes = C.EYES
  end
  return out
end

--- Push the current state to the UI (the POG Control app calls this when it opens).
function M.pushUi() pushUi() end

--- Report of the last finished run (also in M.REPORT_FILE), or nil.
function M.lastReport() return state.last end

-- Subsystem contract ---------------------------------------------------------------------------------

function M.pogStart(ctx)
  state.ctx = ctx
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  if state.run then M.abort() end
end

function M.pogStop(ctx)
  if not state.ctx then return end
  if state.run then M.abort() end
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  ctx.events.offOwner(OWNER)
  state.ctx = nil
end

function M.pogStatus()
  return { running = state.run ~= nil, runs = state.runs, last = state.last and state.last.summary or nil }
end

function M.onExtensionLoaded()
  local config = g("pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

function M._state() return state end

return M
