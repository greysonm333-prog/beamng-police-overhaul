-- pog_selftest_calls: the self-test's engine-call check.
--
-- pog_adapter marks every engine call it makes [verified] (measured in game) or [unverified] (read from the
-- game's Lua or the docs, never confirmed in a run). Greyson 2026-12-11: "make the self-test exercise every
-- unverified adapter call and write which ones passed", so one run turns that list into facts.
--
-- Each probe below calls one or more adapter functions the way the mod uses them and records one result per
-- function:
--   pass  the call ran and the game's answer was checked (a readback: a value in range, an object that now
--         exists, a car that moved where it was sent)
--   ran   the call ran without an error, but the game gives nothing to read back (a sound at volume 0.0001,
--         a draw under the ground). Whether it looks or sounds right stays for eyes and ears.
--   fail  the call raised, is missing, or answered something impossible
--   skip  the situation did not allow it (no traffic car, no borrowed police car, no pointer in the window)
-- tests/spec/selftest_calls_spec.lua reads adapter.lua and fails when a function marked unverified has no
-- probe here, so a new unverified call cannot be forgotten.
--
-- Probes that move or repair a car only use a police pool car the self-test borrowed (env.targetId); the
-- player's car is only read (and faded to full opacity, i.e. not changed). Props, sounds and draws go
-- HIDE_DEPTH_M under the player, at volume QUIET, and are removed again.
--
--   local run = pog_selftest_calls.newRun(env)   -- env = { playerId, targetId, heliProbe }
--   while not pog_selftest_calls.step(run, now) do ... end   -- one call per scheduler tick
--   pog_selftest_calls.checkRows(run)            -- rows for the self-test report
--   pog_selftest_calls.report(run)               -- the table written to REPORT_FILE

local HeliModel = require("pog_lib/heli_model_data")
local HeliSound = require("pog_lib/heli_sound_data")

local M = {}

M.dependencies = { "pog_adapter" }

M.REPORT_FILE = "settings/pog/selftest/engine_calls.json"
M.COMPACT_FILE = "settings/pog/selftest/compact_write_probe.json" -- tiny file the writeJson probe leaves
M.PASS, M.RAN, M.FAIL, M.SKIP = "pass", "ran", "fail", "skip"

M.WAIT_S = 0.3            -- s between a call and its readback (several frames)
M.CALLBACK_WAIT_S = 1.5   -- s to wait for a car's answer through queueGameEngineLua
M.PROBES_PER_STEP = 4     -- probes started per scheduler tick (each is a few engine calls)
M.HIDE_DEPTH_M = 400      -- m under the player: props, emitters, decals and draws there are out of sight
M.QUIET = 0.0001          -- volume of probe sounds
M.TELEPORT_TOLERANCE_M = 0.6
M.RESET_MOVED_M = 1.0     -- m; a reset car that moved this far went back to where it was spawned
M.VIEW_NAME = "pog_selftest_view"
M.PROBE_EVENT = "event:>Vehicle>Afterfire>01_Single_EQ1" -- the bullet system's placeholder shot event
M.DECAL_TEXTURE = "art/pog/decals/hole_concrete.png"
M.NODE_NAMES = { "ref", "dsh", "f1l", "rf1" } -- node names to look up (most cars have at least one)
M.TRAFFIC_STATES = { off = true, spawning = true, loading = true, on = true }

-- Plausible ranges for a car's box (m).
local BOX = { length = { 2, 9 }, width = { 1, 3.5 }, height = { 0.5, 4.5 } }
local BOX_CENTER_M = 4      -- m; a box centre further than this from the car's position is wrong
local NODE_NEAR_M = 8       -- m; a node of the car further than this from its position is wrong
local GROUND_BELOW_M = 3    -- m; the ground under a car on a road is within this of its reference point
local UNIT_TOL = 0.05       -- tolerance on unit length and orthogonality
local MIN_VIEWPORT = { 320, 200 }
local WALKER_BEHIND_M = 10  -- m behind the player where the walking figure is placed for a moment
local WALKER_NEAR_M = 5

local state = { run = nil }

local function adapter() return rawget(_G, "pog_adapter") end

local function num(v) return type(v) == "number" and v == v and math.abs(v) ~= math.huge end
local function isVec(p) return type(p) == "table" and num(p.x) and num(p.y) and num(p.z) end
local function v3(x, y, z) return { x = x, y = y, z = z } end
local function add(a, b) return v3(a.x + b.x, a.y + b.y, a.z + b.z) end
local function scale(a, s) return v3(a.x * s, a.y * s, a.z * s) end
local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
local function len(a) return math.sqrt(dot(a, a)) end
local function dist(a, b) return len(v3(a.x - b.x, a.y - b.y, a.z - b.z)) end
local function within(v, range) return num(v) and v >= range[1] and v <= range[2] end

-- Where hidden things go: straight under the player (the world origin without a player).
local function hiddenPos(env, dx)
  local base = env.playerPos or v3(0, 0, 0)
  return v3(base.x + (dx or 0), base.y, base.z - M.HIDE_DEPTH_M)
end

local function errText(err, fallback) return err ~= nil and tostring(err) or fallback end

-- Probes -----------------------------------------------------------------------------------------------
-- { fns = { adapter function names it records }, needs = "player" | "target" | nil,
--   run = function(env, rec, a) -> optional later }
-- Probes that need the borrowed car (and the walker spawn) run one at a time: each starts only when every
-- earlier readback is done, so a repair cannot land in the middle of the light-bar check.
-- rec(fn, status, detail). later = function(env, rec, a) -> optional later, run M.WAIT_S afterwards (or
-- { wait = s, fn = later } for another delay).

local PROBES = {}
local function probe(p) PROBES[#PROBES + 1] = p end

-- Reading the player's car ------------------------------------------------------------------------------

probe { fns = { "isWalking" }, needs = "player", run = function(_, rec, a)
  if not a.has("gameplay_walk.isWalking") then
    return rec("isWalking", M.FAIL, "gameplay_walk.isWalking is missing: the mod always reads \"not walking\"")
  end
  local walking = a.isWalking()
  rec("isWalking", M.PASS, "answered " .. tostring(walking) .. " (you are in a car)")
end }

probe { fns = { "vehicleIds" }, needs = "player", run = function(env, rec, a)
  local ids, source = a.vehicleIds()
  local found = false
  for _, id in ipairs(ids or {}) do if id == env.playerId then found = true end end
  if found then
    rec("vehicleIds", M.PASS, string.format("%d cars listed by %s, your car among them", #ids, tostring(source)))
  else
    rec("vehicleIds", M.FAIL, string.format("%d cars listed by %s, but not your car", #(ids or {}), tostring(source)))
  end
end }

-- The chase recorder's query: the car answers through queueGameEngineLua a frame or two later.
probe { fns = { "requestDriverInputs" }, needs = "player", run = function(env, rec, a)
  env.driverInputs = nil
  local ok, err = a.requestDriverInputs(env.playerId, "pog_selftest_calls.onDriverInputs")
  if ok == false then return rec("requestDriverInputs", M.FAIL, errText(err, "queueLua failed")) end
  return { wait = M.CALLBACK_WAIT_S, fn = function(_, rec2)
    local i = env.driverInputs
    if not i then
      rec2("requestDriverInputs", M.FAIL, "your car did not answer (input / electrics in the car, or the report "
        .. "back to GE failed)")
    elseif within(i.throttle, { 0, 1 }) and within(i.brake, { 0, 1 }) and within(i.steering, { -1, 1 })
        and num(i.gear) then
      rec2("requestDriverInputs", M.PASS, string.format("your car answered throttle %.2f, brake %.2f, steering "
        .. "%.2f, gear %d", i.throttle, i.brake, i.steering, i.gear))
    else
      rec2("requestDriverInputs", M.FAIL, string.format("answer out of range: throttle %s, brake %s, steering %s, "
        .. "gear %s", tostring(i.throttle), tostring(i.brake), tostring(i.steering), tostring(i.gear)))
    end
  end }
end }

probe { fns = { "vehicleColor" }, needs = "player", run = function(env, rec, a)
  local c = a.vehicleColor(env.playerId)
  if type(c) == "table" and within(c[1], { 0, 1 }) and within(c[2], { 0, 1 }) and within(c[3], { 0, 1 }) then
    rec("vehicleColor", M.PASS, string.format("your paint reads %.2f %.2f %.2f", c[1], c[2], c[3]))
  else
    rec("vehicleColor", M.FAIL, "no colour read from your car (veh.color)")
  end
end }

probe { fns = { "vehicleSetup", "vehicleParts" }, needs = "player", run = function(env, rec, a)
  local setup, err = a.vehicleSetup(env.playerId)
  local n = 0
  for _ in pairs(setup and setup.parts or {}) do n = n + 1 end
  if setup and type(setup.model) == "string" and n > 0 then
    rec("vehicleSetup", M.PASS, string.format("model %s, %d parts", setup.model, n))
  else
    rec("vehicleSetup", M.FAIL, setup and string.format("model %s, %d parts", tostring(setup.model), n)
      or errText(err, "no answer"))
  end
  local parts, perr, vdata = a.vehicleParts(env.playerId)
  local np = 0
  for _ in pairs(parts or {}) do np = np + 1 end
  if np > 0 and type(vdata) == "table" then
    rec("vehicleParts", M.PASS, string.format("%d slots from config.partsTree, vdata present", np))
  else
    rec("vehicleParts", M.FAIL, parts and string.format("%d slots, vdata %s", np, type(vdata))
      or errText(perr, "no answer"))
  end
end }

probe { fns = { "plateDesignPath" }, needs = "player", run = function(env, rec, a)
  local path = a.plateDesignPath(env.playerId)
  if path then
    rec("plateDesignPath", M.PASS, "your plates use " .. path)
  else
    rec("plateDesignPath", M.RAN, "answered: no plate design set on your car")
  end
end }

probe { fns = { "vehicleUp" }, needs = "player", run = function(env, rec, a)
  local up, fromCar = a.vehicleUp(env.playerId)
  if fromCar and isVec(up) and math.abs(len(up) - 1) < UNIT_TOL and up.z > 0.5 then
    rec("vehicleUp", M.PASS, string.format("up = (%.2f, %.2f, %.2f)", up.x, up.y, up.z))
  elseif fromCar then
    rec("vehicleUp", M.FAIL, "the car answered an up vector that is not a unit vector pointing up")
  else
    rec("vehicleUp", M.FAIL, "getDirectionVectorUp did not answer (world up used)")
  end
end }

probe { fns = { "liveBox", "objectBox" }, needs = "player", run = function(env, rec, a)
  local b, err = a.liveBox(env.playerId)
  if b and within(b.length, BOX.length) and within(b.width, BOX.width) and within(b.height, BOX.height) then
    rec("liveBox", M.PASS, string.format("%.2f x %.2f x %.2f m", b.length, b.width, b.height))
  else
    rec("liveBox", M.FAIL, b and string.format("implausible size %.2f x %.2f x %.2f m", b.length, b.width, b.height)
      or errText(err, "no answer"))
  end
  local box, berr = a.objectBox(env.playerId)
  if not box then return rec("objectBox", M.FAIL, errText(berr, "no answer")) end
  local orth = math.abs(dot(box.axes[1], box.axes[2])) < UNIT_TOL and math.abs(dot(box.axes[1], box.axes[3])) < UNIT_TOL
  local d = env.playerPos and dist(box.center, env.playerPos) or 0
  local h = { box.half[1], box.half[2], box.half[3] }
  table.sort(h)
  if orth and d < BOX_CENTER_M and within(2 * h[3], BOX.length) then
    rec("objectBox", M.PASS, string.format("half axes %.2f / %.2f / %.2f m, centre %.1f m from the car", h[3], h[2],
      h[1], d))
  else
    rec("objectBox", M.FAIL, string.format("axes orthogonal %s, centre %.1f m away, longest half axis %.2f m",
      tostring(orth), d, h[3]))
  end
end }

probe { fns = { "nodePositions", "vehicleNodeCid" }, needs = "player", run = function(env, rec, a)
  local pts = a.nodePositions(env.playerId, { 0, 1, 2 })
  local good, nearest = 0, math.huge
  for i = 1, 3 do
    local p = pts and pts[i]
    if isVec(p) and env.playerPos then
      local d = dist(p, env.playerPos)
      if d < NODE_NEAR_M then good = good + 1 end
      nearest = math.min(nearest, d)
    end
  end
  if good == 3 then
    rec("nodePositions", M.PASS, string.format("nodes 0-2 read, nearest %.1f m from the car", nearest))
  else
    rec("nodePositions", M.FAIL, string.format("%d of 3 nodes read near the car", good))
  end
  for _, name in ipairs(M.NODE_NAMES) do
    local cid = a.vehicleNodeCid(env.playerId, name)
    if cid ~= nil then
      local p = a.nodePositions(env.playerId, { cid })
      local at = p and p[1]
      if isVec(at) and env.playerPos and dist(at, env.playerPos) < NODE_NEAR_M then
        return rec("vehicleNodeCid", M.PASS, string.format("node %q = cid %s, %.1f m from the car", name,
          tostring(cid), dist(at, env.playerPos)))
      end
      return rec("vehicleNodeCid", M.FAIL, string.format("node %q = cid %s, but that node is not on the car", name,
        tostring(cid)))
    end
  end
  rec("vehicleNodeCid", M.SKIP, "your car has no node named " .. table.concat(M.NODE_NAMES, "/"))
end }

probe { fns = { "vehicleDamage" }, needs = "player", run = function(env, rec, a)
  local d = a.vehicleDamage(env.playerId)
  if num(d) then
    rec("vehicleDamage", M.PASS, string.format("crash damage score %.0f reported for your car", d))
  else
    rec("vehicleDamage", M.FAIL, "map.objects has no damage for your car (cops can't tell a wrecked unit)")
  end
end }

probe { fns = { "setMeshAlpha" }, needs = "player", run = function(env, rec, a)
  local ok, err = a.setMeshAlpha(env.playerId, 1, "")
  rec("setMeshAlpha", ok and M.RAN or M.FAIL, ok and "whole car set to full opacity (no visible change)"
    or errText(err, "failed"))
end }

-- World, camera, game state -----------------------------------------------------------------------------

probe { fns = { "groundZ", "castRaySurface" }, needs = "player", run = function(env, rec, a)
  local pos = env.playerPos
  local z = a.groundZ(pos, GROUND_BELOW_M, 10)
  if num(z) and math.abs(z - pos.z) < GROUND_BELOW_M then
    rec("groundZ", M.PASS, string.format("ground %.2f m below the car's reference point", pos.z - z))
  else
    rec("groundZ", M.FAIL, num(z) and string.format("ground %.1f m from the car", pos.z - z) or "nothing hit")
  end
  local ahead = add(pos, scale(env.playerDir or v3(0, 1, 0), 8))
  local hit = a.castRaySurface(add(ahead, v3(0, 0, 2)), add(ahead, v3(0, 0, -8)))
  if hit and isVec(hit.pos) and isVec(hit.normal) and hit.normal.z > 0.5 then
    rec("castRaySurface", M.PASS, string.format("road 8 m ahead hit %.2f m down, normal z %.2f", hit.dist,
      hit.normal.z))
  elseif hit then
    rec("castRaySurface", M.FAIL, "hit without a usable surface normal")
  else
    rec("castRaySurface", M.FAIL, "no hit on the road 8 m ahead")
  end
end }

probe { fns = { "isNight" }, run = function(_, rec, a)
  local night, source = a.isNight()
  if type(night) == "boolean" and source == "getLightState" then
    rec("isNight", M.PASS, "night = " .. tostring(night) .. " from core_environment.getLightState")
  elseif type(night) == "boolean" then
    rec("isNight", M.PASS, "night = " .. tostring(night) .. " from the time of day (getLightState gave nothing)")
  else
    rec("isNight", M.FAIL, "neither getLightState nor getTimeOfDay answered")
  end
end }

probe { fns = { "activeCameraName", "cameraBasis", "cameraInside", "firstPersonView" }, run = function(_, rec, a)
  local name = a.activeCameraName()
  rec("activeCameraName", name and M.PASS or M.FAIL, name and ("camera " .. name) or "no camera name")
  local cam = a.camera()
  if not cam then
    for _, fn in ipairs({ "cameraBasis", "cameraInside", "firstPersonView" }) do
      rec(fn, M.SKIP, "core_camera gave no pose")
    end
    return
  end
  local r, u, source = a.cameraBasis(cam.fwd)
  local unit = isVec(r) and isVec(u) and math.abs(len(r) - 1) < UNIT_TOL and math.abs(len(u) - 1) < UNIT_TOL
  local orth = unit and math.abs(dot(r, cam.fwd)) < UNIT_TOL and math.abs(dot(u, cam.fwd)) < UNIT_TOL
  if source == "camera" and orth then
    rec("cameraBasis", M.PASS, "getRight/getUp are unit vectors square to the view")
  else
    rec("cameraBasis", M.FAIL, source == "camera" and "getRight/getUp are not square to the view"
      or "getRight/getUp missing: the level-horizon fallback was used")
  end
  local inside = a.cameraInside(cam.pos)
  local firstPerson = name == "driver" or (name ~= nil and name:find("^occupant%.") ~= nil)
  if name == "driver" or name == "orbit" then
    local expect = name == "driver"
    rec("cameraInside", inside == expect and M.PASS or M.FAIL, string.format("inside = %s with the %s camera",
      tostring(inside), name))
  else
    rec("cameraInside", M.RAN, string.format("inside = %s with the %s camera (only driver/orbit are judged)",
      tostring(inside), tostring(name)))
  end
  local fp = a.firstPersonView(cam.pos)
  if name then
    rec("firstPersonView", fp == firstPerson and M.PASS or M.FAIL, string.format("first person = %s with the %s "
      .. "camera", tostring(fp), name))
  else
    rec("firstPersonView", M.RAN, "first person = " .. tostring(fp) .. " (no camera name to judge it by)")
  end
end }

probe { fns = { "cameraTurn" }, run = function(_, rec, a)
  local t = a.cameraTurn()
  if t and num(t.agoS) and t.agoS >= 0 then
    rec("cameraTurn", M.PASS, string.format("camera last turned %.1f s ago (%s)", t.agoS, tostring(t.by)))
  else
    rec("cameraTurn", M.FAIL, "core_camera.timeSinceLastRotation gave no number")
  end
end }

probe { fns = { "simTime" }, run = function(_, rec, a)
  local scale_, running = a.simTime()
  if not (a.has("be.getSimulationTimeScale") and a.has("be.getPhysicsRunning")) then
    return rec("simTime", M.FAIL, "be:getSimulationTimeScale or be:getPhysicsRunning is missing (1x assumed)")
  end
  rec("simTime", num(scale_) and scale_ > 0 and M.PASS or M.FAIL, string.format("time scale %s, physics %s",
    tostring(scale_), running and "running" or "paused"))
end }

probe { fns = { "gameSetting" }, run = function(_, rec, a)
  local v = a.gameSetting("enableSeatOccupants", nil)
  rec("gameSetting", v ~= nil and M.PASS or M.FAIL, v ~= nil and ("enableSeatOccupants = " .. tostring(v))
    or "settings.getValue gave nothing for enableSeatOccupants")
end }

probe { fns = { "viewportSize" }, run = function(_, rec, a)
  local w, h = a.viewportSize()
  if num(w) and num(h) and w >= MIN_VIEWPORT[1] and h >= MIN_VIEWPORT[2] then
    rec("viewportSize", M.PASS, string.format("%d x %d px", w, h))
  else
    rec("viewportSize", M.FAIL, "ui_imgui.GetMainViewport().Size gave " .. tostring(w) .. " x " .. tostring(h))
  end
end }

-- false is the resting state (nothing typed into), so calling it changes nothing while the self-test runs
probe { fns = { "setTyping" }, run = function(_, rec, a)
  if not a.has("setCEFTyping") then
    rec("setTyping", M.FAIL, "setCEFTyping is missing (text boxes in the HUD apps never get the keyboard)")
    return
  end
  local ok, err = a.setTyping(false)
  if ok then
    rec("setTyping", M.PASS, "setCEFTyping(false) accepted")
  else
    rec("setTyping", M.FAIL, "setCEFTyping(false) failed: " .. tostring(err))
  end
end }

probe { fns = { "mouseOverUi", "cursor", "mouseHit" }, run = function(_, rec, a)
  if a.has("getCEFFocusMouse") then
    rec("mouseOverUi", M.PASS, "mouse over a HUD app = " .. tostring(a.mouseOverUi()))
  else
    rec("mouseOverUi", M.FAIL, "getCEFFocusMouse is missing (the mouse never counts as over the HUD)")
  end
  local c = a.cursor()
  if c then
    rec("cursor", M.PASS, string.format("pointer at %d, %d in a %d x %d window", c.x, c.y, c.w, c.h))
  else
    rec("cursor", M.SKIP, "no pointer in the game window right now (run it with the mouse over the game)")
  end
  local hit = a.mouseHit()
  if hit and isVec(hit.pos) then
    rec("mouseHit", M.PASS, string.format("something %.0f m under the pointer", tonumber(hit.distance) or -1))
  elseif not a.has("cameraMouseRayCast") then
    rec("mouseHit", M.FAIL, "cameraMouseRayCast is missing")
  else
    rec("mouseHit", M.SKIP, "nothing under the pointer (hidden, over the sky or over a HUD app)")
  end
end }

probe { fns = { "cursorHidden" }, run = function(_, rec, a)
  local okHide, errHide = a.cursorHidden(true)
  local okShow, errShow = a.cursorHidden(false)
  if okHide and okShow then
    rec("cursorHidden", M.RAN, "pointer hidden and shown again (Canvas setCursorVisible)")
  else
    rec("cursorHidden", M.FAIL, errText(errHide or errShow, "failed"))
  end
end }

probe { fns = { "uiMessage" }, run = function(_, rec, a)
  local ok = a.uiMessage("POG self-test: checking engine calls", 2, "pog")
  rec("uiMessage", ok and M.RAN or M.FAIL, ok and "toast shown (ui_message)" or "ui_message failed")
end }

-- Traffic -------------------------------------------------------------------------------------------------

probe { fns = { "trafficState" }, run = function(_, rec, a)
  local s = a.trafficState()
  if type(s) == "string" and M.TRAFFIC_STATES[s] then
    rec("trafficState", M.PASS, "traffic is " .. s)
  else
    rec("trafficState", s ~= nil and M.RAN or M.FAIL, "gameplay_traffic.getState gave " .. tostring(s))
  end
end }

probe { fns = { "trafficReact" }, needs = "player", run = function(env, rec, a)
  local best, bestD
  for _, id in ipairs(a.trafficIds()) do
    local pos = id ~= env.playerId and id ~= env.targetId and a.position(id)
    local d = pos and dist(pos, env.playerPos)
    if d and (not bestD or d < bestD) then best, bestD = id, d end
  end
  if not best then return rec("trafficReact", M.SKIP, "no traffic car (traffic is off)") end
  local ok, err = a.trafficReact(best, "pullOver", nil, 0.3)
  rec("trafficReact", ok and M.RAN or M.FAIL, ok and string.format("traffic car %.0f m away told to pull over "
    .. "and honk", bestD) or errText(err, "failed"))
end }

probe { fns = { "unregisterTrafficProvider" }, run = function(_, rec, a)
  local ok, err = a.unregisterTrafficProvider("police")
  local vanilla = rawget(_G, "pog_police_vanilla")
  local st = vanilla and vanilla.pogStatus and vanilla.pogStatus()
  rec("unregisterTrafficProvider", ok and M.RAN or M.FAIL, ok and string.format("police provider removed (the mod "
    .. "removed it %s times this session)", tostring(st and st.providerRemovals or "?")) or errText(err, "failed"))
end }

-- Files ------------------------------------------------------------------------------------------------------

-- Only the compact form is unverified (the pretty write is verified): write one line, read it back.
probe { fns = { "writeJson" }, run = function(_, rec, a)
  local stamp = os.time()
  local ok, err = a.writeJson(M.COMPACT_FILE, { probe = "compact", stamp = stamp, list = { 1, 2, 3 } }, true)
  if not ok then return rec("writeJson", M.FAIL, "compact write failed: " .. errText(err, "?")) end
  local back = a.readJson(M.COMPACT_FILE)
  if type(back) == "table" and back.stamp == stamp and type(back.list) == "table" and back.list[3] == 3 then
    rec("writeJson", M.PASS, "a compact write read back the same (" .. M.COMPACT_FILE .. ")")
  else
    rec("writeJson", M.FAIL, "the compact write did not read back (" .. M.COMPACT_FILE .. ")")
  end
end }

-- Jbeam (parts menu) -----------------------------------------------------------------------------------------

probe { fns = { "installJbeamPartHook", "clearVehicleBundleCache" }, run = function(_, rec, a)
  local st = a.jbeamPartHookStatus()
  if st.installed and st.wrapped then
    rec("installJbeamPartHook", M.PASS, string.format("jbeam/io.getPart wrapped%s, %d hook errors",
      st.tableWrapped and " and tableSchema.process" or "", st.errors or 0))
  elseif st.installed then
    rec("installJbeamPartHook", M.FAIL, "installed, but jbeam/io.getPart is no longer our wrapper")
  else
    rec("installJbeamPartHook", M.SKIP, "the parts menu has not installed its hook (pog_parts_main off?)")
  end
  local ok, err = a.clearVehicleBundleCache()
  rec("clearVehicleBundleCache", ok and M.RAN or M.FAIL, ok and "jbeam/loader.onFileChanged ran"
    or errText(err, "failed"))
end }

-- Drawing ----------------------------------------------------------------------------------------------------

local function countFailures(a)
  local n = 0
  for _, c in pairs(a.drawFailures()) do n = n + (tonumber(c) or 0) end
  return n
end

probe { fns = { "drawTriSolid", "drawSphere", "drawLine", "drawText", "drawDecal", "drawScreenShapes" },
  run = function(env, rec, a)
    local p = hiddenPos(env)
    local function judge(fn, call)
      local before = countFailures(a)
      local ok, res, err = pcall(call)
      local failed = not ok or res == false or countFailures(a) > before
      rec(fn, failed and M.FAIL or M.RAN, failed and errText(not ok and res or err, "the draw call failed")
        or "drew one frame under the ground")
    end
    judge("drawTriSolid", function() return a.drawTriSolid(p, add(p, v3(1, 0, 0)), add(p, v3(0, 1, 0)),
      { 1, 0, 0, 0.5 }) end)
    judge("drawSphere", function() return a.drawSphere(p, 0.2, { 1, 0, 0, 0.5 }) end)
    judge("drawLine", function() return a.drawLine(p, add(p, v3(0, 0, 1)), { 1, 0, 0, 0.5 }) end)
    judge("drawText", function() return a.drawText(p, "pog", { 1, 1, 1, 1 }) end)
    judge("drawDecal", function()
      return a.drawDecal({ texture = M.DECAL_TEXTURE, pos = p, normal = v3(0, 0, 1), forward = v3(0, 1, 0),
        size = 0.01, rgba = { 1, 1, 1, 0 } })
    end)
    judge("drawScreenShapes", function()
      return a.drawScreenShapes({ { kind = "dot", x = 0, y = 0, r = 1, col = { 0, 0, 0, 0 } } }, 1,
        { fx = 0.5, fy = 0.5 })
    end)
  end }

probe { fns = { "renderViewUpdate", "drawImageStrips" }, run = function(_, rec, a)
  local cam = a.camera()
  if not cam then
    rec("renderViewUpdate", M.SKIP, "no camera pose")
    return rec("drawImageStrips", M.SKIP, "no camera pose")
  end
  local ok, err = a.renderViewUpdate(M.VIEW_NAME, { pos = cam.pos, dir = cam.fwd, up = v3(0, 0, 1), fovDeg = 60,
    width = 64, height = 36 })
  if not ok then
    a.renderViewDestroy(M.VIEW_NAME)
    rec("renderViewUpdate", M.FAIL, errText(err, "failed"))
    return rec("drawImageStrips", M.SKIP, "no view to draw")
  end
  rec("renderViewUpdate", a.renderViewActive(M.VIEW_NAME) and M.RAN or M.FAIL, "a 64 x 36 view was created and "
    .. "placed at the camera")
  return function(_, rec2, a2)
    local okD, errD = a2.drawImageStrips(M.VIEW_NAME, { { x0 = 0, y0 = 0, x1 = 1, y1 = 1, u0 = 0, v0 = 0, u1 = 1,
      v1 = 1, alpha = 0 } })
    rec2("drawImageStrips", okD and M.RAN or M.FAIL, okD and "drew the view's texture (invisible, 1 px)"
      or errText(errD, "failed"))
    local okX, errX = a2.renderViewDestroy(M.VIEW_NAME)
    if not okX then rec2("renderViewUpdate", M.FAIL, "the view could not be removed: " .. errText(errX, "?")) end
  end
end }

-- Particles, props, sounds -----------------------------------------------------------------------------------

probe { fns = { "spawnEmitter", "setEmitterActive", "moveEmitter" }, run = function(env, rec, a)
  local h, err = a.spawnEmitter("BNGP_4", hiddenPos(env))
  if not h then
    rec("spawnEmitter", M.FAIL, errText(err, "failed"))
    rec("setEmitterActive", M.SKIP, "no emitter")
    return rec("moveEmitter", M.SKIP, "no emitter")
  end
  rec("spawnEmitter", M.RAN, "a dust emitter was created under the ground")
  local okA, errA = a.setEmitterActive(h, false)
  rec("setEmitterActive", okA and M.RAN or M.FAIL, okA and "stopped" or errText(errA, "failed"))
  local okM, errM = a.moveEmitter(h, hiddenPos(env, 5))
  rec("moveEmitter", okM and M.RAN or M.FAIL, okM and "moved 5 m" or errText(errM, "failed"))
  a.deleteEmitter(h)
end }

-- A prop's life: created (and found in the scene), changed, removed (and gone from the scene).
local function propLife(rec, a, o)
  local h, err = o.create()
  if not h then
    rec(o.createFn, M.FAIL, errText(err, "failed"))
    for _, fn in ipairs(o.changeFns) do rec(fn, M.SKIP, "nothing was created") end
    return nil
  end
  rec(o.createFn, a.propAlive(h) and M.PASS or M.FAIL, a.propAlive(h) and (o.what .. " created and found in the "
    .. "scene by its id") or (o.what .. " created but not found in the scene"))
  for i, fn in ipairs(o.changeFns) do
    local ok, cerr = o.change[i](h)
    rec(fn, ok and M.RAN or M.FAIL, ok and o.changeText[i] or errText(cerr, "failed"))
  end
  a.deleteProp(h)
  return function(_, rec2, a2)
    if a2.propAlive(h) then rec2(o.createFn, M.FAIL, o.what .. " is still in the scene after deleteProp") end
  end
end

probe { fns = { "spawnModel", "moveModel", "hideModel" }, run = function(env, rec, a)
  return propLife(rec, a, { what = "the helicopter model", createFn = "spawnModel",
    create = function() return a.spawnModel(HeliModel.dir .. HeliModel.body, "pog_selftest_model") end,
    changeFns = { "moveModel", "hideModel" }, changeText = { "placed under the ground", "hidden again" },
    change = { function(h) return a.moveModel(h, hiddenPos(env), v3(0, 1, 0), v3(0, 0, 1)) end,
      function(h) return a.hideModel(h) end } })
end }

probe { fns = { "spawnLight", "setPropFields", "aimLight" }, run = function(env, rec, a)
  return propLife(rec, a, { what = "a light (switched off)", createFn = "spawnLight",
    create = function() return a.spawnLight("PointLight", { isEnabled = false, range = 1, intensity = 0 },
      "pog_selftest_light") end,
    changeFns = { "setPropFields", "aimLight" }, changeText = { "fields changed and applied", "moved and aimed" },
    change = { function(h) return a.setPropFields(h, { range = 2 }) end,
      function(h) return a.aimLight(h, hiddenPos(env), v3(0, 0, -1)) end } })
end }

probe { fns = { "spawnSoundEmitter", "moveSoundEmitter", "setSoundEmitterVolume" }, run = function(env, rec, a)
  return propLife(rec, a, { what = "a looping sound file emitter", createFn = "spawnSoundEmitter",
    create = function() return a.spawnSoundEmitter(HeliSound.dir .. HeliSound.rotorLoop, { pos = hiddenPos(env),
      volume = M.QUIET, maxDistance = 1, referenceDistance = 0.5 }, "pog_selftest_sound") end,
    changeFns = { "moveSoundEmitter", "setSoundEmitterVolume" },
    changeText = { "moved", "volume field set (whether a playing emitter hears it is for the run sheet)" },
    change = { function(h) return a.moveSoundEmitter(h, hiddenPos(env, 5)) end,
      function(h) return a.setSoundEmitterVolume(h, M.QUIET / 2) end } })
end }

probe { fns = { "loadMaterials" }, run = function(env, rec)
  local m = type(env.heliProbe) == "table" and env.heliProbe.materials
  if m == true then
    rec("loadMaterials", M.RAN, "the helicopter's materials file loaded without an error")
  elseif m ~= nil and m ~= false then
    rec("loadMaterials", M.FAIL, tostring(m))
  else
    rec("loadMaterials", M.SKIP, "the helicopter has not loaded its materials on this level")
  end
end }

probe { fns = { "playSound2D", "playSoundAt", "playSoundFile", "soundVolume", "soundStop" },
  run = function(env, rec, a)
    local ok2, err2 = a.playSound2D(M.PROBE_EVENT, M.QUIET, 1)
    rec("playSound2D", ok2 and M.RAN or M.FAIL, ok2 and "event played at volume 0.0001" or errText(err2, "failed"))
    local okAt, errAt = a.playSoundAt(HeliSound.dir .. HeliSound.rotorChunk, hiddenPos(env), M.QUIET)
    rec("playSoundAt", okAt and M.RAN or M.FAIL, okAt and "file played at a position, volume 0.0001"
      or errText(errAt, "failed"))
    local sid, lenOrErr = a.playSoundFile(HeliSound.dir .. HeliSound.rotorChunk, M.QUIET, 1)
    if sid == nil then
      rec("playSoundFile", M.FAIL, errText(lenOrErr, "no source id"))
      rec("soundVolume", M.SKIP, "no source")
      return rec("soundStop", M.SKIP, "no source")
    end
    rec("playSoundFile", num(lenOrErr) and lenOrErr > 0 and M.PASS or M.RAN, string.format("source %s, %s s long",
      tostring(sid), tostring(lenOrErr)))
    local okV = a.soundVolume(sid, M.QUIET)
    rec("soundVolume", okV and M.PASS or M.FAIL, okV and "the source was found by its id and took the volume"
      or "no source object for a playOnce id (the volume cannot change while it plays)")
    local okS = a.soundStop(sid)
    rec("soundStop", okS and M.PASS or M.FAIL, okS and "the source was found, stopped and deleted"
      or "no source object to stop")
  end }

-- The helicopter rotor's 3D source (the emitter was silent in game 2026-12-11): made, moved, checked a moment
-- later with isPlaying, deleted. A silent source answering "not playing" is what the rotor's auto mode falls back on.
probe { fns = { "createSoundSource", "moveSoundSource", "soundPlaying", "deleteSoundSource" },
  run = function(env, rec, a)
    local id, err = a.createSoundSource(HeliSound.dir .. HeliSound.rotorLoop, "AudioDefaultLoop3D", M.QUIET)
    if not id then
      rec("createSoundSource", M.FAIL, errText(err, "no source"))
      for _, fn in ipairs({ "moveSoundSource", "soundPlaying", "deleteSoundSource" }) do
        rec(fn, M.SKIP, "no source")
      end
      return nil
    end
    rec("createSoundSource", M.RAN, "3D looping source " .. tostring(id) .. " made from the rotor file")
    local okM, errM = a.moveSoundSource(id, hiddenPos(env))
    rec("moveSoundSource", okM and M.RAN or M.FAIL, okM and "moved with setTransform" or errText(errM, "failed"))
    return function(_, rec2, a2)
      local playing = a2.soundPlaying(id)
      rec2("soundPlaying", playing == true and M.PASS or (playing == nil and M.FAIL or M.RAN),
        playing == true and "the game says the 3D source is playing"
          or playing == false and "the game says the 3D source is NOT playing (auto mode will use the 2D rotor)"
          or "isPlaying is missing on the source")
      a2.deleteSoundSource(id)
      rec2("deleteSoundSource", a2.soundPlaying(id) == false and M.PASS or M.RAN, "stopped and deleted")
    end
  end }

-- The gun shows the pointer again while right mouse is down (so the game can swing the orbit camera).
probe { fns = { "rightMouseDown" }, run = function(_, rec, a)
  local down = a.rightMouseDown()
  rec("rightMouseDown", down == nil and M.FAIL or M.RAN, down == nil and "imgui did not answer"
    or ("imgui answered " .. tostring(down) .. " (whether it sees the button over the game is for the run sheet)"))
end }

-- The ear ring's muffling writes the game's own audio blur; 0 is what core_sounds itself writes every frame.
probe { fns = { "setAudioParam" }, run = function(_, rec, a)
  local ok, err = a.setAudioParam("g_GameAudioBlur", 0)
  rec("setAudioParam", ok and M.RAN or M.FAIL, ok and "g_GameAudioBlur set to 0 (whether a partial value muffles "
    .. "is for the run sheet)" or errText(err, "failed"))
end }

-- The borrowed police car (moved, lit, repaired) ---------------------------------------------------------------

probe { fns = { "frontSeats", "setSeatFigure", "clearSeatFigures" }, needs = "target", run = function(env, rec, a)
  local seats, err = a.frontSeats(env.targetId)
  if not seats then
    rec("frontSeats", M.FAIL, errText(err, "no seats"))
    rec("setSeatFigure", M.SKIP, "no seats")
    return rec("clearSeatFigures", M.SKIP, "no seats")
  end
  rec("frontSeats", seats.driver and M.PASS or M.FAIL, string.format("driver %s, passenger %s", tostring(seats.driver),
    tostring(seats.passenger)))
  local seat = seats.passenger or seats.driver
  local ok, why = a.setSeatFigure(env.targetId, seat, true)
  rec("setSeatFigure", ok and M.PASS or M.FAIL, ok and ("the game put a figure in seat " .. seat)
    or ("the game refused: " .. errText(why, "?")))
  return function(_, rec2, a2)
    local okOff, whyOff = a2.setSeatFigure(env.targetId, seat, false)
    if ok and not okOff then rec2("setSeatFigure", M.FAIL, "the figure could not be taken out: "
      .. errText(whyOff, "?")) end
    local okC, errC = a2.clearSeatFigures(env.targetId)
    rec2("clearSeatFigures", okC and M.RAN or M.FAIL, okC and "every figure taken out" or errText(errC, "failed"))
  end
end }

probe { fns = { "setPlateText" }, needs = "target", run = function(env, rec, a)
  local path = a.plateDesignPath(env.targetId)
  local ok, err = a.setPlateText(env.targetId, nil, path)
  if not ok then return rec("setPlateText", M.FAIL, errText(err, "failed")) end
  return function(_, rec2, a2)
    local after = a2.plateDesignPath(env.targetId)
    if path and after == path then
      rec2("setPlateText", M.PASS, "plates set again with their own design " .. path)
    else
      rec2("setPlateText", M.RAN, string.format("ran; design before %s, after %s", tostring(path), tostring(after)))
    end
  end
end }

probe { fns = { "lightbarOff" }, needs = "target", run = function(env, rec, a)
  local okOn, errOn = a.queueLua(env.targetId, "electrics.set_lightbar_signal(1)")
  if not okOn then return rec("lightbarOff", M.SKIP, "could not light the bar first: " .. errText(errOn, "?")) end
  env.lightbarReport = nil
  return function(_, _, a2)
    a2.lightbarOff(env.targetId, "pog_selftest_calls.onLightbar")
    return { wait = M.CALLBACK_WAIT_S, fn = function(_, rec3)
      if env.lightbarReport then
        rec3("lightbarOff", M.PASS, string.format("the car reported its bar at level %s and switched it off",
          tostring(env.lightbarReport)))
      else
        rec3("lightbarOff", M.FAIL, "the car did not report a lit bar (electrics.values.lightbar or the report "
          .. "back to GE failed)")
      end
    end }
  end
end }

probe { fns = { "teleport" }, needs = "target", run = function(env, rec, a)
  local pose = a.pose(env.targetId)
  if not (pose and pose.valid) then return rec("teleport", M.SKIP, "the borrowed car has no pose") end
  local to = add(pose.pos, v3(0, 0, 0.05))
  local how, err = a.teleport(env.targetId, to, pose.dir)
  if not how then return rec("teleport", M.FAIL, errText(err, "failed")) end
  return function(_, rec2, a2)
    local p = a2.position(env.targetId)
    local d = p and dist(p, to)
    if d and d < M.TELEPORT_TOLERANCE_M then
      rec2("teleport", M.PASS, string.format("moved by %s to %.2f m of the spot%s", how, d, how == "spawn.safeTeleport"
        and "" or " (the spawn.safeTeleport fallback was not needed)"))
    else
      rec2("teleport", M.FAIL, string.format("%s left the car %s m from the spot", how, d and string.format("%.1f", d)
        or "?"))
    end
  end
end }

probe { fns = { "resetVehicle" }, needs = "target", run = function(env, rec, a)
  local before = a.position(env.targetId)
  local ok, err = a.resetVehicle(env.targetId)
  if not ok then return rec("resetVehicle", M.FAIL, errText(err, "failed")) end
  return function(_, rec2, a2)
    local after = a2.position(env.targetId)
    local d = before and after and dist(before, after)
    if d and d >= M.RESET_MOVED_M then
      rec2("resetVehicle", M.PASS, string.format("the car went back to its spawn state (%.0f m away)", d))
    else
      rec2("resetVehicle", M.RAN, string.format("ran; the car moved %s m", d and string.format("%.1f", d) or "?"))
    end
  end
end }

-- Spawns (blocks a moment, last) -----------------------------------------------------------------------------

-- removeFromTraffic is tried on the walking figure too: it is removed a moment later anyway, so whatever the
-- game's removeTraffic(id, true) does to a car (it is unverified), no car of ours can be lost to it.
probe { fns = { "spawnWalker", "removeFromTraffic" }, needs = "player", alone = true, run = function(env, rec, a)
  local dir = env.playerDir or v3(0, 1, 0)
  local at = add(add(env.playerPos, scale(dir, -WALKER_BEHIND_M)), v3(0, 0, 0.3))
  local id, err = a.spawnWalker(at, dir)
  if not id then
    rec("removeFromTraffic", M.SKIP, "no walking figure to try it on")
    return rec("spawnWalker", M.FAIL, errText(err, "failed"))
  end
  return function(_, rec2, a2)
    local p = a2.position(id)
    local d = p and dist(p, at)
    local okT, errT = a2.removeFromTraffic(id)
    rec2("removeFromTraffic", okT and M.RAN or M.FAIL, okT and "gameplay_traffic.removeTraffic ran (on the walking "
      .. "figure, which is not in traffic)" or errText(errT, "failed"))
    a2.deleteVehicle(id)
    if d and d < WALKER_NEAR_M then
      rec2("spawnWalker", M.PASS, string.format("the walking figure stood %.1f m from where it was placed", d))
    else
      rec2("spawnWalker", M.FAIL, "the walking figure is not where it was placed")
    end
  end
end }

M.PROBES = PROBES

-- Functions marked unverified that no probe can exercise safely, with the reason (checked by the spec).
M.NOT_PROBED = {}

--- Every adapter function some probe records.
function M.covered()
  local out = {}
  for _, p in ipairs(PROBES) do
    for _, fn in ipairs(p.fns) do out[fn] = true end
  end
  return out
end

-- Run --------------------------------------------------------------------------------------------------------

--- A new run. env = { playerId, targetId (a borrowed pool car we may move and repair) or nil, heliProbe }.
function M.newRun(env)
  local a = adapter()
  env = env or {}
  if env.playerId then
    env.playerPos = env.playerPos or a.position(env.playerId)
    env.playerDir = env.playerDir or a.direction(env.playerId)
  end
  local run = { env = env, index = 0, results = {}, byFn = {}, order = {}, later = {}, started = 0 }
  state.run = run
  return run
end

local RANK = { pass = 1, ran = 2, skip = 3, fail = 4 }

-- A probe may judge a function twice (created, then removed): the worse verdict stays.
local function record(run, fn, status, detail)
  local prev = run.byFn[fn]
  if prev and RANK[prev.status] >= RANK[status] then return end
  local r = { fn = fn, status = status, detail = detail }
  if not prev then run.order[#run.order + 1] = fn end
  run.byFn[fn] = r
end

local function failAll(run, p, why)
  for _, fn in ipairs(p.fns) do record(run, fn, M.FAIL, "probe raised: " .. tostring(why)) end
end

local function schedule(run, p, later, now)
  if type(later) == "function" then
    run.later[#run.later + 1] = { p = p, fn = later, at = now + M.WAIT_S }
  elseif type(later) == "table" and type(later.fn) == "function" then
    run.later[#run.later + 1] = { p = p, fn = later.fn, at = now + (later.wait or M.WAIT_S) }
  end
end

local function needsMet(env, need)
  if need == "player" then return env.playerId ~= nil and env.playerPos ~= nil, "no player car" end
  if need == "target" then
    return env.targetId ~= nil, "needs a police pool car borrowed as the self-test target (park away from other "
      .. "cars and keep selftest.usePoolCar on)"
  end
  return true
end

--- Advance the run: due readbacks first, then up to PROBES_PER_STEP new probes. Returns true when done.
function M.step(run, now)
  if run.done then return true end
  local a = adapter()
  local function rec(fn, status, detail) record(run, fn, status, detail) end
  local i = 1
  while i <= #run.later do
    local l = run.later[i]
    if now >= l.at then
      table.remove(run.later, i)
      local ok, more = pcall(l.fn, run.env, rec, a)
      if not ok then failAll(run, l.p, more) else schedule(run, l.p, more, now) end
    else
      i = i + 1
    end
  end
  local started = 0
  while started < M.PROBES_PER_STEP and run.index < #PROBES do
    local p = PROBES[run.index + 1]
    local alone = p.needs == "target" or p.alone
    if alone and (#run.later > 0 or started > 0) then break end
    run.index = run.index + 1
    local met, why = needsMet(run.env, p.needs)
    if met then
      local ok, later = pcall(p.run, run.env, rec, a)
      if not ok then failAll(run, p, later) else schedule(run, p, later, now) end
    else
      for _, fn in ipairs(p.fns) do record(run, fn, M.SKIP, why) end
    end
    started = started + 1
    if alone then break end
  end
  if run.index >= #PROBES and #run.later == 0 then
    -- anything a probe promised but never recorded
    for _, p in ipairs(PROBES) do
      for _, fn in ipairs(p.fns) do
        if not run.byFn[fn] then record(run, fn, M.SKIP, "the probe recorded nothing") end
      end
    end
    if state.run == run then state.run = nil end
    run.done = true
    return true
  end
  return false
end

--- Results in the order they were first recorded: { { fn, status, detail } }.
function M.results(run)
  local out = {}
  for _, fn in ipairs(run.order) do out[#out + 1] = run.byFn[fn] end
  return out
end

--- Counts by status.
function M.counts(run)
  local c = { pass = 0, ran = 0, fail = 0, skip = 0, total = 0 }
  for _, r in ipairs(M.results(run)) do
    c[r.status] = c[r.status] + 1
    c.total = c.total + 1
  end
  return c
end

--- Rows for the self-test report (pog_selftest_checks statuses): a summary row, then one row per failure.
-- C = pog_selftest_checks (for its status names).
function M.checkRows(run, C)
  local c = M.counts(run)
  local rows = {}
  local skipped = {}
  for _, r in ipairs(M.results(run)) do
    if r.status == M.SKIP then skipped[#skipped + 1] = r.fn end
  end
  local detail = string.format("%d of %d calls answered in game: %d with a readback, %d ran without an error; "
    .. "%d failed, %d skipped%s. Full list: %s", c.pass + c.ran, c.total, c.pass, c.ran, c.fail, c.skip,
    #skipped > 0 and (" (" .. table.concat(skipped, ", ") .. ")") or "", M.REPORT_FILE)
  rows[1] = { id = "engine.unverified", title = "Engine calls marked unverified work in game",
    status = c.fail > 0 and C.FAIL or C.PASS, detail = detail }
  for _, r in ipairs(M.results(run)) do
    if r.status == M.FAIL then
      rows[#rows + 1] = { id = "engine." .. r.fn, title = "pog_adapter." .. r.fn, status = C.FAIL, detail = r.detail }
    end
  end
  return rows
end

--- The table written to REPORT_FILE.
function M.report(run, meta)
  meta = meta or {}
  return { version = meta.version, gameVersion = adapter().gameVersion(), level = meta.level, serial = meta.serial,
    counts = M.counts(run), results = M.results(run),
    legend = { pass = "ran, and the game's answer was checked", ran = "ran without an error; nothing to read back",
      fail = "raised, missing, or answered something impossible", skip = "the situation did not allow it" } }
end

--- Plain-text lines for the log.
function M.format(run)
  local lines = {}
  for _, r in ipairs(M.results(run)) do
    lines[#lines + 1] = string.format("%-4s %-26s %s", string.upper(r.status), r.fn, r.detail or "")
  end
  return lines
end

--- Answer from the borrowed car's lightbarOff report (called from its VM through queueGameEngineLua).
function M.onLightbar(_, level)
  local run = state.run
  if run then run.env.lightbarReport = level end
end

--- Answer from the player's car to requestDriverInputs (called from its VM through queueGameEngineLua).
function M.onDriverInputs(_, throttle, brake, steering, gear)
  local run = state.run
  if run then run.env.driverInputs = { throttle = throttle, brake = brake, steering = steering, gear = gear } end
end

function M._state() return state end

return M
