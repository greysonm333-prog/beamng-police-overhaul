-- Replay a chase tape (pog_lib/chase_tape, written in game by pog_chase_recorder) through today's chase code on
-- the fake engine. Open loop: the player's car and every police car move exactly as they did in game (poses
-- interpolated between samples); the police decisions (brain, commander roles, tactics, PIT, box, backup,
-- stragglers, radio, outcomes) are made again by the current code on those positions and reported. So a bug seen
-- in game becomes a test: save the tape, put it in tests/fixtures/chases/, assert on the report.
--
--   local Replay = require("chase_replay")
--   local tape = Replay.load("tests/fixtures/chases/role_flapping.json")
--   local r = Replay.run(tape, { config = { ["chase.maxBackups"] = 3 } })
--   r.states       { { t, from, to, why } }        brain state changes in the replay
--   r.roleChanges  { [callsign] = n }               commander role changes per unit
--   r.outcomes     { scorecard, ... }
--   r.log          { "chase: ...", ... }            every chase log line
--   r.count("no race corridor")                     log lines containing a text
--   r.recorded     Tape.summary(tape)              what the game did, to compare
--   r.offset       scheduler time - tape time      (a tape the replay records itself is in scheduler time)
--
-- Police cars: the replayed chase asks the pool for cars as it would in game; each car the pool brings is tied to
-- the next recorded police car (in order of first appearance) and follows its recorded poses from then on. A car
-- the replay asks for beyond those recorded stays where the pool put it. Line of sight: the fake world has no
-- buildings, so units see further than they did in game unless opts.sees says otherwise.

local Fake = require("fake_engine")
local load = require("modfile")
local json = require("json")
local Tape = require("pog_lib/chase_tape")

local M = {}

M.STEP_S = 0.1               -- s per scheduler step (the chase ticks at 10 Hz)
M.WARMUP_S = 6               -- s at the first pose for the road index and the first unit
M.CAMERA_BACK_M = 8          -- m behind the player's car

M.CHASE_MODULES = { "knowledge", "heat", "perception", "radio", "brain", "roads", "predict", "tactics", "squad",
  "command", "gunfire", "lightbar", "profile", "shooting", "witness", "corridor", "racing", "contain", "blockade",
  "pit", "force", "marksman", "firepos", "gunfight", "dismount", "straggler", "ctx", "fleet", "drive", "team",
  "shots", "report", "recorder" }

--- Read a tape from a JSON file (as the game wrote it). Errors when it is not a readable tape.
function M.load(path)
  local f = assert(io.open(path, "r"), "cannot open " .. path)
  local tape = json.decode(f:read("*a"))
  f:close()
  local ok, why = Tape.validate(tape)
  assert(ok, path .. ": " .. tostring(why))
  return tape
end

local function setPose(veh, p)
  veh.pos = { x = p.pos.x, y = p.pos.y, z = p.pos.z }
  veh.dir = { x = p.dir.x, y = p.dir.y, z = 0 }
  veh.vel = { x = p.vel.x, y = p.vel.y, z = p.vel.z }
end

--- Boot the chase on the fake engine with the tape's roads and settings. Returns the harness h:
-- { engine, core, ctx, chase, pool, drivers, player, map = { [vehId] = unitIndex } }.
function M.boot(tape, opts)
  opts = opts or {}
  Fake.uninstall()
  local engine = Fake.install({ roadNodes = Tape.roadGraph(tape) })
  local core = Fake.loadCore()
  _G.pog_police_configs = load("lua/ge/extensions/pog/police/configs.lua")
  local pool = load("lua/ge/extensions/pog/police/pool.lua")
  local drivers = load("lua/ge/extensions/pog/police/drivers.lua")
  _G.pog_police_pool, _G.pog_police_drivers = pool, drivers
  for _, name in ipairs(M.CHASE_MODULES) do
    _G["pog_chase_" .. name] = load("lua/ge/extensions/pog/chase/" .. name .. ".lua")
  end
  local chase = load("lua/ge/extensions/pog/chase/main.lua")
  _G.pog_chase_main = chase
  pool.onExtensionLoaded()
  drivers.onExtensionLoaded()
  chase.onExtensionLoaded()
  _G.pog_chase_recorder.onExtensionLoaded()
  core.config.set("pool.size", math.max(2, math.min(9, #tape.units)))
  for k, v in pairs(tape.meta and tape.meta.settings or {}) do
    if core.config.isDefined(k) then pcall(core.config.set, k, v) end
  end
  for k, v in pairs(opts.config or {}) do core.config.set(k, v) end
  local first = Tape.at(tape, tape.frames[1].t)
  local player = engine.addVehicle({ pos = first.player.pos, dir = first.player.dir, model = "replay" })
  engine.playerId = player
  local h = { engine = engine, core = core, chase = chase, pool = pool, drivers = drivers, player = player, map = {},
    log = {}, states = {}, outcomes = {} }
  core.log.setSink(function(level, tag, message) h.log[#h.log + 1] = tag .. ": " .. message .. " [" .. level .. "]" end)
  h.ctx = Fake.context(core)
  core.events.on("chase.stateChanged", function(p)
    h.states[#h.states + 1] = { t = h.t, from = p.from, to = p.to, why = p.why }
  end)
  core.events.on("chase.outcome", function(card) h.outcomes[#h.outcomes + 1] = card end)
  -- Each car the pool brings follows the next recorded police car.
  h.nextUnit = 1
  core.events.on("pool.materialized", function(p)
    if h.map[p.vehId] then return end
    if h.nextUnit <= #tape.units then
      h.map[p.vehId] = h.nextUnit
      h.nextUnit = h.nextUnit + 1
    end
  end)
  pool.pogStart(h.ctx)
  drivers.pogStart(h.ctx)
  chase.pogStart(h.ctx)
  pool.pogLevelReady(h.ctx)
  chase.pogLevelReady(h.ctx)
  return h
end

-- Player, camera and mapped police cars to their poses at tape time t.
local function place(h, tape, t, opts)
  local at = Tape.at(tape, t)
  local veh = h.engine.vehicle(h.player)
  setPose(veh, at.player)
  local d = at.player.dir
  h.engine.camera = { pos = { x = veh.pos.x - d.x * M.CAMERA_BACK_M, y = veh.pos.y - d.y * M.CAMERA_BACK_M,
    z = veh.pos.z + 2 }, fwd = { x = d.x, y = d.y, z = 0 }, fov = 65 }
  for vehId, idx in pairs(h.map) do
    local p = at.units[idx]
    local car = h.engine.vehicle(vehId)
    if p and car then setPose(car, p) end
  end
  if opts.onStep then opts.onStep(h, t, at) end
end

local function count(lines, text)
  local n = 0
  for _, l in ipairs(lines) do
    if l:find(text, 1, true) then n = n + 1 end
  end
  return n
end

--- Replay the whole tape (or opts.from .. opts.to, tape seconds). opts.config: settings over the tape's;
-- opts.onStep(h, t, at): called after each placement (extra checks, poking the chase).
-- Returns the report described at the top.
function M.run(tape, opts)
  opts = opts or {}
  local h = M.boot(tape, opts)
  local frames = tape.frames
  local t0 = opts.from or frames[1].t
  local t1 = opts.to or frames[#frames].t
  -- Warm-up at the first pose: road index, the first unit placed, then the chase put in its recorded state.
  h.t = t0
  for _ = 1, math.floor(M.WARMUP_S / M.STEP_S) do
    place(h, tape, t0, opts)
    h.core.scheduler.update(M.STEP_S)
  end
  local level = Tape.valueAt(tape, "chase", "level", t0) or 0
  local bstate = Tape.valueAt(tape, "chase", "state", t0)
  if level > 0 then h.chase.setStars(level) end
  if bstate and bstate ~= "pursuit" then h.chase.force(bstate) end
  local warmStates = #h.states
  h.offset = h.core.scheduler.time() - t0 -- scheduler time = tape time + offset (tapes the replay writes use it)
  local t = t0
  while t <= t1 + 1e-6 do
    h.t = t
    place(h, tape, t, opts)
    h.core.scheduler.update(M.STEP_S)
    t = t + M.STEP_S
  end
  local roles = {}
  for _, line in ipairs(h.log) do
    local who = line:match("^chase: (%S+) role: ")
    if who then roles[who] = (roles[who] or 0) + 1 end
  end
  local states = {}
  for i = warmStates + 1, #h.states do states[#states + 1] = h.states[i] end
  local report = { states = states, outcomes = h.outcomes, roleChanges = roles, log = h.log, h = h,
    recorded = Tape.summary(tape), status = h.chase.pogStatus(), mapped = h.nextUnit - 1, offset = h.offset }
  function report.count(text) return count(h.log, text) end
  h.chase.pogStop(h.ctx)
  return report
end

return M
