-- pog_selftest_carcheck: the car check. Each cop car of the pool is driven once flat out in game and timed,
-- so the order of the tiers (patrol < 3-star < 4-5-star) is measured instead of read from the files.
--
-- Greyson 2026-12-11: "A car check self-test row that spawns each pool config once and reports its 0-60 and top
-- speed in game, so the tier order is measured instead of read from files."
--
--   pog_selftest_carcheck.run()     -- POG Control > Tools > Cops > Car check (about a minute per car)
--   pog_selftest_carcheck.abort()
--   Report: settings/pog/selftest/carcheck.json and "carcheck" lines in beamng.log; the self-test shows the
--   last result as its police.carCheck row.
--
-- How:
--   1. The level's longest near-straight paved road is found on the road graph (pog_lib/car_check, in steps
--      over several frames): curves gentler than 800 m radius first, 350 m if that gives less than 1.5 km.
--      Every car runs the same road, start to end, so the numbers compare.
--   2. For each distinct model/config of the pool (fallback: the tier list of pog_police_configs): a fresh car
--      is spawned at the start of that road (the game freezes for about half a second per spawn), settles on
--      its brakes, then pog_carcheck (its VM) drives it at full throttle and brakes to a stop before the road
--      ends. Every frame its speed and distance go into a Dragy meter (the same timing rules as the player's
--      meter: 0-60 mph, 0-100 km/h, 1/4 mile); the run ends early once the speed stops rising at full throttle
--      (top speed reached). The car is then removed.
--   3. Top speed = the highest speed; "reached" when it stopped rising at full throttle, else a lower bound
--      ("still rising" when the road ran out). The tier order is then checked (pog_lib/car_check.tierOrder).
-- Traffic must be off (a car in the way ends a run) and no chase running.

local CC = require("pog_lib/car_check")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_chase_roads", "pog_dragy_meter", "pog_police_configs" }

M.REPORT_FILE = "settings/pog/selftest/carcheck.json"
M.VEHICLE_EXTENSION = "pog_carcheck"

local OWNER = "carcheck"
local TICK_HZ = 20
local SAMPLE_HZ = 240              -- the scheduler runs it at most once per frame, i.e. every frame
local SAMPLE_BUDGET_MS = 0.2
local INDEX_STEP_NODES = 1500      -- road nodes copied per tick
local SPAWN_LIFT_M = 0.3           -- m above the road the car is spawned (it drops onto its wheels)
local SETTLE_S = 2.5               -- s the car rests on its brakes before the run
local FIRST_REPORT_S = 3           -- s for the car's first report after the start
local RUN_MAX_S = 100              -- s; a run is stopped after this
local STUCK_S, STUCK_M = 8, 5      -- a car that covered less than STUCK_M in STUCK_S did not drive
local STOP_MAX_S = 15              -- s to come to a stop once stopped
local STOPPED_MPS = 1.0
local CRASH_DROP_MPS = 8           -- m/s lost within CRASH_WINDOW_S without braking = it hit something
local CRASH_WINDOW_S = 0.5
local MAX_SAMPLES = 20000          -- per run (100 s at 200 fps)
local CHASE_STATES = { pursuit = true, lost = true, search = true, stop = true } -- as pog_ui_devtools reads them

local state = { ctx = nil, job = nil, last = nil, lastLoaded = false, nextJob = 0 }

local function g(name) return rawget(_G, name) end
local function adapter() return g("pog_adapter") end
local function log() return state.ctx.log end
local function now() return state.ctx.scheduler.time() end
local function mph(mps) return mps and mps / CC.MPH or nil end

local function toast(text, seconds) adapter().uiMessage(text, seconds or 4, "pog_carcheck") end

-- Cars ----------------------------------------------------------------------------------------------------------

--- Distinct cars to check: the pool's slots (what the police really drive), else the tier list.
-- Returns { { model, config, tier, tierRank, label } }.
function M.carList()
  local rankOf = {}
  local configs = g("pog_police_configs")
  for i, t in ipairs(configs and configs.TIERS or {}) do rankOf[t.name] = i end
  local out, seen = {}, {}
  local function add(model, config, tier)
    local key = tostring(model) .. "/" .. tostring(config)
    if seen[key] or not model or not config then return end
    seen[key] = true
    out[#out + 1] = { model = model, config = config, tier = tier or "patrol", tierRank = rankOf[tier] or 1,
      label = key }
  end
  local pool = g("pog_police_pool")
  local st = pool and pool.pogStatus and pool.pogStatus()
  for _, s in ipairs(st and st.slots or {}) do
    if s.state ~= "failed" then add(s.model, s.config, s.tier) end
  end
  if #out == 0 then
    for _, t in ipairs(configs and configs.TIERS or {}) do
      for _, c in ipairs(t.cars) do add(c.model, c.config, t.name) end
    end
  end
  table.sort(out, function(a, b)
    if a.tierRank ~= b.tierRank then return a.tierRank < b.tierRank end
    return a.label < b.label
  end)
  return out
end

-- Job --------------------------------------------------------------------------------------------------------

local function setPhase(job, phase)
  job.phase, job.phaseAt = phase, now()
end

local function finishCar(job, reason)
  local car = job.cars[job.carIndex]
  local a = adapter()
  car.endReason = car.endReason or reason
  local slip
  for _, sl in ipairs(car.slips) do
    if sl.kind == "standing" then slip = sl end
  end
  local function res(id)
    for _, r in ipairs(slip and slip.results or {}) do
      if r.id == id then return r end
    end
    return nil
  end
  local r60, r100, rq = res("0-60mph"), res("0-100kmh"), res("quarter")
  car.zeroTo60 = r60 and r60.timeS or nil
  car.zeroTo60Valid = r60 and r60.valid or nil
  car.zeroTo100kmh = r100 and r100.timeS or nil
  car.quarterS = rq and rq.timeS or nil
  car.quarterTrapMph = rq and rq.trapMps and mph(rq.trapMps) or nil
  local top = CC.topSpeed(car.samples or {})
  car.topMps, car.topMph, car.topReached = top.mps, mph(top.mps), top.reached
  car.topGain, car.topLimitedBy = top.gain, top.limitedBy
  car.ok = car.zeroTo60 ~= nil and car.spawnError == nil
  car.samplesN = #car.samples
  car.samples = nil -- not written to the report
  car.slips = nil
  if car.vehId then a.deleteVehicle(car.vehId) end
  car.vehId = nil
  log().info(OWNER, "%s (%s): %s", car.label, car.tier, car.ok and string.format(
    "0-60 %.2f s, 0-100 km/h %s s, 1/4 mile %s s, top %.0f mph%s (%s, %.0f m, %.0f s)", car.zeroTo60,
    car.zeroTo100kmh and string.format("%.2f", car.zeroTo100kmh) or "-",
    car.quarterS and string.format("%.2f", car.quarterS) or "-", car.topMph or 0,
    car.topReached and "" or " still rising", car.endReason, car.distanceM or 0, car.durationS or 0)
    or ("no result: " .. tostring(car.spawnError or car.endReason)))
  job.carIndex = job.carIndex + 1
  setPhase(job, "spawn")
end

local function summaryOf(report)
  local measured = 0
  for _, c in ipairs(report.cars) do if c.ok then measured = measured + 1 end end
  local order = report.order or {}
  local line
  if report.aborted then
    line = string.format("stopped early; %d of %d cars measured", measured, report.planned)
  elseif not report.route then
    line = "no usable road: " .. tostring(report.error)
  else
    line = string.format("%d of %d cars measured; tier order %s", measured, report.planned,
      order.ok and "as intended" or (#(order.violations or {}) .. " problem(s)"))
  end
  return { time = report.time, ok = not report.aborted and report.route ~= nil and measured == report.planned
      and order.ok == true, aborted = report.aborted, measured = measured, cars = report.planned, line = line,
    violations = order.violations, unsure = order.unsure, by60 = order.by60, byTop = order.byTop,
    table = report.table }
end

local function finishJob(job, aborted, err)
  local a = adapter()
  state.ctx.scheduler.cancelOwner(OWNER)
  local cur = job.cars[job.carIndex]
  if cur and cur.vehId then a.deleteVehicle(cur.vehId) end
  local cars = {}
  for i, c in ipairs(job.cars) do
    if i < job.carIndex then
      cars[#cars + 1] = c
    end
  end
  local order = CC.tierOrder(cars)
  local rows = {}
  for _, c in ipairs(cars) do
    rows[#rows + 1] = string.format("%-8s %-28s 0-60 %s  top %s", c.tier, c.label,
      c.zeroTo60 and string.format("%5.2f s", c.zeroTo60) or "   -   ",
      c.topMph and string.format("%3.0f mph%s", c.topMph, c.topReached and "" or "+") or "-")
  end
  local report = {
    time = os.date("!%Y-%m-%d %H:%M UTC"), version = state.ctx.version, level = state.ctx.levelName,
    aborted = aborted or nil, error = err, cars = cars, planned = #job.cars, order = order, table = rows,
    route = job.route and { lengthM = job.route.length, minRadiusM = job.route.minRadius < math.huge
      and job.route.minRadius or nil, gradePct = job.routeGrade and job.routeGrade * 100,
      start = job.route.points[1], finish = job.route.points[#job.route.points], loose = job.routeLoose } or nil,
    notes = { "top speed with + = still rising when the road ran out (a lower bound)",
      "0-60 / 0-100 / 1/4 mile timed with the Dragy meter rules, no rollout, full-throttle launch" },
  }
  report.summary = summaryOf(report)
  state.last, state.job = report.summary, nil
  log().info(OWNER, "car check %s: %s", aborted and "stopped" or "done", report.summary.line)
  for _, line in ipairs(rows) do log().info(OWNER, "%s", line) end
  for _, v in ipairs(order.violations) do log().info(OWNER, "order: %s", v) end
  for _, v in ipairs(order.unsure) do log().info(OWNER, "order (unsure): %s", v) end
  local ok, werr = a.writeJson(M.REPORT_FILE, report)
  if not ok then log().warn(OWNER, "could not write %s: %s", M.REPORT_FILE, tostring(werr)) end
  toast("Car check: " .. report.summary.line, 10)
  state.ctx.events.emit("carcheck.done", { summary = report.summary })
  return report
end

-- Phases (scheduler tick) ----------------------------------------------------------------------------------------

local function startSearch(job, minRadius)
  job.search = CC.newSearch(job.index, { minRadius = minRadius })
  job.searchRadius = minRadius
  setPhase(job, "search")
end

local function spawnCar(job)
  local car = job.cars[job.carIndex]
  local a = adapter()
  local p1, p2 = job.route.points[1], job.route.points[2]
  local dir = { x = p2.x - p1.x, y = p2.y - p1.y, z = 0 }
  local z = a.groundZ(p1, 2, 6) or p1.z
  local id, err = a.spawnVehicle(car.model, car.config, { x = p1.x, y = p1.y, z = z + SPAWN_LIFT_M }, dir)
  if not id then
    car.spawnError = tostring(err)
    finishCar(job, "spawn failed")
    return
  end
  car.vehId = id
  a.markIgnoredByTraffic(id)
  a.callVehicleExtensionEnsure(id, M.VEHICLE_EXTENSION, "hold")
  -- the meter watches the car settle: a standing start needs STANDSTILL_HOLD_S at rest before the launch
  car.meter = g("pog_dragy_meter").new({ rollout = false, slopeLimitPct = 100 })
  car.samples, car.slips, car.dist, car.lastPos, car.maxLat = {}, {}, 0, nil, 0
  toast(string.format("Car check %d/%d: %s (%s)", job.carIndex, #job.cars, car.label, car.tier), 4)
  setPhase(job, "settle")
end

local function startRun(job)
  local car = job.cars[job.carIndex]
  car.startT, car.dist0 = now(), car.dist
  adapter().callVehicleExtension(car.vehId, M.VEHICLE_EXTENSION, "start", { route = job.flatRoute,
    report = "pog_selftest_carcheck.onTelemetry" })
  setPhase(job, "run")
end

local function stopRun(job, reason)
  local car = job.cars[job.carIndex]
  car.endReason = car.endReason or reason
  adapter().callVehicleExtension(car.vehId, M.VEHICLE_EXTENSION, "stop")
  setPhase(job, "stopping")
end

-- Crash: a big speed loss within CRASH_WINDOW_S while the driver was not braking.
local function crashed(car)
  local s, n = car.samples, #car.samples
  if n < 2 or (car.tele and car.tele.brk or 0) > 0.05 then return false end
  local last = s[n]
  local i = n
  while i > 1 and last.t - s[i - 1].t <= CRASH_WINDOW_S do i = i - 1 end
  local peak = 0
  for k = i, n do peak = math.max(peak, s[k].v) end
  return peak - last.v > CRASH_DROP_MPS
end

local function tick()
  local job = state.job
  if not job then return end
  local a = adapter()
  local elapsed = now() - job.phaseAt
  if job.phase == "index" then
    if g("pog_chase_roads").indexStep(job.index, job.graph.nodes, INDEX_STEP_NODES) then
      startSearch(job, CC.MIN_RADIUS_STRICT_M)
    end
  elseif job.phase == "search" then
    if CC.searchStep(job.search) then
      local best = job.search.best
      if job.searchRadius == CC.MIN_RADIUS_STRICT_M and (not best or best.length < CC.ROUTE_GOOD_M) then
        job.strictBest = best
        startSearch(job, CC.MIN_RADIUS_LOOSE_M)
        return
      end
      if job.strictBest and (not best or job.strictBest.length >= best.length) then
        best = job.strictBest
      else
        job.routeLoose = job.searchRadius ~= CC.MIN_RADIUS_STRICT_M
      end
      if not best or best.length < CC.ROUTE_MIN_M then
        finishJob(job, false, string.format("the longest near-straight road is %.0f m (needs %d m)",
          best and best.length or 0, CC.ROUTE_MIN_M))
        return
      end
      job.route, job.flatRoute = best, CC.flatten(best.points)
      job.routeGrade = CC.routeGrade(best.points)
      log().info(OWNER, "road: %.0f m from (%.0f, %.0f) to (%.0f, %.0f), tightest curve %s, grade %.1f %%",
        best.length, best.points[1].x, best.points[1].y, best.points[#best.points].x, best.points[#best.points].y,
        best.minRadius < math.huge and string.format("%.0f m", best.minRadius) or "none", job.routeGrade * 100)
      setPhase(job, "spawn")
    end
  elseif job.phase == "spawn" then
    if job.carIndex > #job.cars then
      finishJob(job, false)
    else
      spawnCar(job)
    end
  elseif job.phase == "settle" then
    if elapsed >= SETTLE_S then startRun(job) end
  elseif job.phase == "run" then
    local car = job.cars[job.carIndex]
    if not a.exists(car.vehId) then
      car.vehId = nil
      finishCar(job, "the car was removed")
    elseif not car.tele and elapsed > FIRST_REPORT_S then
      stopRun(job, "the car's Lua did not answer (pog_carcheck not loaded?)")
    elseif car.tele and car.tele.st ~= "run" then
      setPhase(job, "stopping")
      car.endReason = car.endReason or (car.tele.why ~= "" and car.tele.why) or "routeEnd"
    elseif CC.plateaued(car.samples) then
      stopRun(job, "topSpeed")
    elseif crashed(car) then
      stopRun(job, "crash")
    elseif elapsed > STUCK_S and car.dist - car.dist0 < STUCK_M then
      stopRun(job, "did not drive")
    elseif elapsed > RUN_MAX_S then
      stopRun(job, "timeout")
    end
  elseif job.phase == "stopping" then
    local car = job.cars[job.carIndex]
    local pose = a.exists(car.vehId) and a.pose(car.vehId)
    if not pose or (pose.speed or 0) < STOPPED_MPS or elapsed > STOP_MAX_S then
      car.durationS = now() - (car.startT or now())
      car.distanceM = car.dist - (car.dist0 or 0)
      finishCar(job, "stopped")
    end
  end
end

-- One frame: speed and distance of the car being run, into its Dragy meter and its sample list.
local function sample()
  local job = state.job
  if not job or (job.phase ~= "settle" and job.phase ~= "run" and job.phase ~= "stopping") then return end
  local car = job.cars[job.carIndex]
  local pose = car and car.vehId and adapter().pose(car.vehId)
  if not pose or not pose.valid then return end
  if car.lastPos then
    car.dist = car.dist + math.sqrt((pose.pos.x - car.lastPos.x) ^ 2 + (pose.pos.y - car.lastPos.y) ^ 2)
  end
  car.lastPos = pose.pos
  local t = now()
  local speed = math.sqrt(pose.vel.x * pose.vel.x + pose.vel.y * pose.vel.y)
  local out = car.meter:update({ t = t, speed = speed, dist = car.dist, z = pose.pos.z })
  for _, slip in ipairs(out.finished or {}) do car.slips[#car.slips + 1] = slip end
  if job.phase ~= "settle" and #car.samples < MAX_SAMPLES then
    car.samples[#car.samples + 1] = { t = t, v = speed, full = job.phase == "run" and car.tele ~= nil
      and car.tele.full == true }
  end
end

--- Report from the car's VM (pog_carcheck), about 10 times a second.
function M.onTelemetry(vehId, t)
  local job = state.job
  local car = job and job.cars[job.carIndex]
  if not car or car.vehId ~= vehId or type(t) ~= "table" then return end
  car.tele = t
  car.maxLat = math.max(car.maxLat or 0, math.abs(tonumber(t.lat) or 0))
  car.steerSignFlipped = t.flip == true or nil
  if t.err and t.err > 0 then car.inputErrors = t.err end
end

-- Public ----------------------------------------------------------------------------------------------------------

--- Start the car check. Returns true, or false and a reason.
function M.run()
  if not state.ctx then return false, "the mod is off" end
  if state.job then return false, "the car check is already running" end
  if not state.ctx.levelName then return false, "load a level first" end
  local selftest = g("pog_selftest_main")
  if selftest and selftest.pogStatus and selftest.pogStatus().running then return false, "the self-test is running" end
  local a = adapter()
  if a.trafficState() == "on" then return false, "switch traffic off first (a car in the way ends a run)" end
  local chase = g("pog_chase_main")
  local w = chase and type(chase.wanted) == "function" and chase.wanted() or nil
  if w and CHASE_STATES[w.state] then return false, "end the chase first (Reset chase)" end
  local graph = a.roadGraph()
  if not (graph and graph.nodes) then return false, "the level has no road graph" end
  local cars = M.carList()
  if #cars == 0 then return false, "no police cars to check" end
  state.nextJob = state.nextJob + 1
  local job = { serial = state.nextJob, cars = cars, carIndex = 1, graph = graph,
    index = g("pog_chase_roads").newIndex() }
  setPhase(job, "index")
  state.job = job
  local sch = state.ctx.scheduler
  sch.every("carcheck.tick", TICK_HZ, tick, { owner = OWNER })
  sch.every("carcheck.sample", SAMPLE_HZ, sample, { owner = OWNER, budgetMs = SAMPLE_BUDGET_MS })
  log().info(OWNER, "car check started: %d cars", #cars)
  toast(string.format("Car check: %d cars, about a minute each. Finding the longest straight road...", #cars), 6)
  return true, string.format("%d cars, about a minute each", #cars)
end

--- Stop early; what was measured so far is reported.
function M.abort()
  local job = state.job
  if not job then return false end
  finishJob(job, true)
  return true
end

--- Summary of the last finished check (also read back from REPORT_FILE once), or nil.
function M.lastSummary()
  if not state.last and not state.lastLoaded and state.ctx then
    state.lastLoaded = true
    local data = adapter().readJson(M.REPORT_FILE)
    if type(data) == "table" and type(data.summary) == "table" then state.last = data.summary end
  end
  return state.last
end

-- Subsystem contract ------------------------------------------------------------------------------------------------

function M.pogStart(ctx)
  state.ctx = ctx
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  if state.job then M.abort() end
end

function M.pogStop(ctx)
  if not state.ctx then return end
  if state.job then M.abort() end
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  state.ctx = nil
end

function M.pogStatus()
  local job = state.job
  local car = job and job.cars[job.carIndex]
  return { running = job ~= nil, phase = job and job.phase or nil, car = car and car.label or nil,
    carIndex = job and job.carIndex or nil, cars = job and #job.cars or nil,
    routeM = job and job.route and job.route.length or nil, last = state.last }
end

function M._state() return state end

return M
