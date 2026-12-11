-- pog_spike_perf: what does each active police car cost per frame, and how many can we afford?
--
-- Console (GE), in a level, with the mod on:   pog_spike_runner.run("perf")
--   params: { maxCars = 8, settleS = 3, measureS = 6, budgetMs = 4 }
-- Instructions and how to read the result: docs/archive/run-sheets/m1.md.
--
-- Steps:
--   1. make sure the pool holds maxCars cars (temporarily raises pool.size, not saved)
--   2. baseline: frame times with no police car in the world
--   3. for k = 1..maxCars: materialize one more pool car on a road near the player, let it
--      drive under vanilla traffic AI, wait settleS, record frame times for measureS
--   4. fit the steady-state cost per car and recommend the unit cap (pog_spike_perf_analysis)
--   5. also records every placement error of the pool (the M1 check that cars now land
--      exactly where they are put; M0 saw 58-126 m off when moving inactive cars)
-- onFinish returns every car to the pool and restores pool.size.

local M = {}

M.dependencies = { "pog_spike_perf_analysis", "pog_spike_spawn_stats" }

M.spikeInfo = {
  description = "Frame cost per active police car (0-8) and the recommended unit cap; pool placement accuracy",
  timeout = 400,
}

local DEFAULTS = { maxCars = 8, settleS = 3, measureS = 6, budgetMs = 4 }
local NODE_MIN_M, NODE_MAX_M = 60, 400   -- spawn spots this far from the player
local NODE_SPACING_M = 25                -- and at least this far from each other
local POOL_READY_TIMEOUT_S = 60
local PLACEMENT_OK_M = 1.5

local function g(name) return rawget(_G, name) end

-- Road spots near the player, spread out, each with a direction along a road link.
local function chooseSpots(adapter, from, count)
  local graph = adapter.roadGraph()
  local spots = {}
  if not graph or type(graph.nodes) ~= "table" then
    return spots
  end
  local candidates = {}
  for name, node in pairs(graph.nodes) do
    local pos = type(node) == "table" and adapter.xyz(node.pos)
    if pos then
      local d = math.sqrt((pos.x - from.x) ^ 2 + (pos.y - from.y) ^ 2)
      if d >= NODE_MIN_M and d <= NODE_MAX_M then
        candidates[#candidates + 1] = { name = tostring(name), pos = pos, node = node, d = d }
      end
    end
  end
  table.sort(candidates, function(a, b)
    if a.d ~= b.d then return a.d < b.d end
    return a.name < b.name
  end)
  for _, c in ipairs(candidates) do
    local free = true
    for _, s in ipairs(spots) do
      if math.sqrt((s.pos.x - c.pos.x) ^ 2 + (s.pos.y - c.pos.y) ^ 2) < NODE_SPACING_M then
        free = false
        break
      end
    end
    local dir
    if free and type(c.node.links) == "table" then
      for other in pairs(c.node.links) do
        local o = graph.nodes[other]
        local op = o and adapter.xyz(o.pos)
        if op then
          local dx, dy = op.x - c.pos.x, op.y - c.pos.y
          local len = math.sqrt(dx * dx + dy * dy)
          if len > 1 then
            dir = { x = dx / len, y = dy / len, z = 0 }
            break
          end
        end
      end
    end
    if free and dir then
      spots[#spots + 1] = { pos = c.pos, dir = dir }
      if #spots >= count then
        break
      end
    end
  end
  return spots
end

function M.runSpike(ctx)
  local params = {}
  for k, v in pairs(DEFAULTS) do
    params[k] = (ctx.params and ctx.params[k] ~= nil) and ctx.params[k] or v
  end
  ctx.record("params", params)
  local adapter, pool, config = g("pog_adapter"), g("pog_police_pool"), g("pog_core_config")
  local main = g("pog_core_main")
  if not ctx.check("mod is running", main ~= nil and main.isRunning(), "turn the mod on in POG Control") then
    return ctx.finish("error")
  end
  if not ctx.check("in a level", adapter.levelName() ~= nil, "load a level first") then
    return ctx.finish("error")
  end
  local stats, analysis = g("pog_spike_spawn_stats"), g("pog_spike_perf_analysis")
  local playerId = adapter.playerVehicleId()
  local from = playerId and adapter.position(playerId)
  if not ctx.check("player car found", from ~= nil) then
    return ctx.finish("error")
  end

  local savedSize = config.get("pool.size")
  local materialized = {}
  ctx.onFinish(function()
    for _, slot in ipairs(materialized) do
      pool.dematerialize(slot)
    end
    if config.get("pool.size") ~= savedSize then
      config.set("pool.size", savedSize)
      config.save()
      pool.build()
    end
  end)

  local samples = {}
  local spots = chooseSpots(adapter, from, params.maxCars)
  ctx.record("spots", #spots)
  ctx.check("enough road spots near the player", #spots >= params.maxCars,
    string.format("%d of %d", #spots, params.maxCars))

  local function measure(cars, done)
    local frames = {}
    ctx.after(params.settleS, function()
      local t0 = ctx.elapsed()
      ctx.onFrame(function(dt)
        frames[#frames + 1] = dt
        if ctx.elapsed() - t0 >= params.measureS then
          local s = stats.frameStats(frames)
          samples[#samples + 1] = { cars = cars, meanMs = s.mean, p95Ms = s.p95, maxMs = s.max, frames = s.count }
          ctx.log(string.format("%d cars: mean %.2f ms, p95 %.2f ms", cars, s.mean, s.p95))
          done()
          return false
        end
      end)
    end)
  end

  local function finish()
    local result = analysis.analyse(samples, params.budgetMs)
    ctx.record("samples", samples)
    ctx.record("analysis", result)
    ctx.check("cost per car measured", result.costPerCarMs ~= nil,
      string.format("%.2f ms per car (r2 %.2f)", result.costPerCarMs or -1, result.r2 or -1))
    ctx.log(string.format("recommended unit cap: %s (measured %s) for a %.1f ms budget",
      tostring(result.recommendedCap), tostring(result.measuredCap), params.budgetMs))
    local status = pool.pogStatus()
    ctx.record("placementErrors", status.placementErrors)
    ctx.check("pool cars land where they are put", #status.placementErrors > 0 and
      status.worstPlacementErrorM <= PLACEMENT_OK_M,
      string.format("worst %.2f m over %d placements", status.worstPlacementErrorM, #status.placementErrors))
    ctx.finish("done")
  end

  local function addCar(k)
    if k > params.maxCars or k > #spots then
      return finish()
    end
    local spot = spots[k]
    local slot, why = pool.materialize(spot.pos, spot.dir, 0)
    if not slot then
      ctx.warn(string.format("car %d not placed: %s", k, tostring(why)))
      return finish()
    end
    materialized[#materialized + 1] = slot
    ctx.after(0.2, function()
      local vehId = pool.pogStatus().slots[slot].vehId
      local drivers = g("pog_police_drivers")
      if not (drivers and drivers.command and drivers.command(vehId, { mode = "aiTraffic" })) then
        adapter.queueLua(vehId, 'ai.setMode("traffic")')
      end
      measure(k, function() addCar(k + 1) end)
    end)
  end

  local function start()
    measure(0, function() addCar(1) end)
  end

  local counts = pool.counts()
  if (counts.parked or 0) >= params.maxCars then
    return start()
  end
  config.set("pool.size", math.max(savedSize, params.maxCars))
  local readyToken
  readyToken = g("pog_core_events").once("pool.ready", function(info)
    readyToken = nil
    ctx.record("poolBuild", info)
    start()
  end, "perf")
  pool.build()
  ctx.after(POOL_READY_TIMEOUT_S, function()
    if readyToken then
      ctx.check("pool built in time", false, "no pool.ready after " .. POOL_READY_TIMEOUT_S .. " s")
      ctx.finish("timeout")
    end
  end)
end

return M
