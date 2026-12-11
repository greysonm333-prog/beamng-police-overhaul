-- The chase recorder (pog_chase_recorder) and the replay of its tapes through the chase code
-- (tests/support/chase_replay.lua), on a made-up tape: a straight road, the player at 25 m/s, one cop behind.

local Tape = require("pog_lib/chase_tape")
local Replay = require("chase_replay")
local json = require("json")

local TAPE_DIR = "settings/pog/chase/tapes/"

-- Straight east-west road, a node every 50 m from x = -1000 to 3000.
local function roadList()
  local list = {}
  for i = -20, 60 do
    local links = {}
    if i < 60 then links[1] = { to = "n" .. (i + 1), speedLimit = 20, drivability = 1, oneWay = false } end
    list[#list + 1] = { name = "n" .. i, x = i * 50, y = 0, z = 0, radius = 6, links = links }
  end
  return list
end

-- seconds of chase: the player from x = 0 east at `speed`, cop 7 `gap` m behind, cop 9 parked ahead from t = 10.
local function madeUpTape(seconds, speed, gap)
  speed, gap = speed or 25, gap or 50
  local tape = Tape.new({ level = "west_coast_usa", hz = 5, settings = { ["chase.maxBackups"] = 1 } })
  for i = 0, seconds * 5 do
    local t = 100 + i * 0.2
    local x = speed * (t - 100)
    local units = { { vehId = 7, pos = { x = x - gap, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 },
      vel = { x = speed, y = 0, z = 0 }, role = "primary", mode = "race", callsign = "Adam-17" } }
    if t >= 110 then
      units[2] = { vehId = 9, pos = { x = 900, y = 0, z = 0 }, dir = { x = -1, y = 0, z = 0 },
        vel = { x = 0, y = 0, z = 0 }, role = "cutoff", mode = "aiGoto", callsign = "Lincoln-22" }
    end
    Tape.frame(tape, t, { player = { pos = { x = x, y = 0, z = 0 }, dir = { x = 1, y = 0, z = 0 },
      vel = { x = speed, y = 0, z = 0 }, thr = 1, brk = 0, str = 0, gear = 4 }, units = units,
      chase = { state = "pursuit", level = 3, seen = true } })
  end
  Tape.finish(tape, 100 + seconds, nil, Tape.roadNear(roadList(), Tape.path(tape), Tape.ROAD_RADIUS_M))
  return json.decode(json.encode(Tape.export(tape))) -- as it comes back from a file
end

describe("chase replay", function()
  it("plays a tape through the chase: the cop follows its recorded path and the chase is a pursuit", function()
    local tape = madeUpTape(20)
    local seen = {}
    local r = Replay.run(tape, { onStep = function(h, t)
      for vehId, idx in pairs(h.map) do
        if idx == 1 and t >= 105 then seen[#seen + 1] = h.engine.vehicle(vehId).pos.x end
      end
    end })
    expect(r.mapped >= 1).toBeTruthy()
    expect(#seen > 0).toBeTruthy()
    expect(math.abs(seen[1] - (25 * 5 - 50)) < 3).toBeTruthy() -- on its recorded line at t = 105
    expect(r.status.state).toBe("pursuit")
    expect(r.recorded.durationS).toBe(20)
    expect(r.count("role:") >= 1).toBeTruthy()
    expect(type(r.roleChanges)).toBe("table")
  end)

  it("records the replayed chase again: the new tape has the same path", function()
    local tape = madeUpTape(12)
    local r = Replay.run(tape)
    local again = r.h.engine.files[TAPE_DIR .. "chase_01.json"]
    expect(again ~= nil).toBeTruthy()
    expect((Tape.validate(again))).toBe(true)
    local mid = again.frames[math.floor(#again.frames / 2)]
    expect(math.abs(Tape.at(tape, mid.t - r.offset).player.pos.x - mid.p[1]) < 3).toBeTruthy()
    expect(#again.road > 0).toBeTruthy()
    expect(again.meta.closedBy).toBe("level ended")
    expect(again.meta.settings["chase.maxBackups"]).toBe(1)
  end)

  it("loads a tape from a JSON file", function()
    local path = os.tmpname()
    local f = io.open(path, "w")
    f:write(json.encode(madeUpTape(6)))
    f:close()
    local tape = Replay.load(path)
    os.remove(path)
    expect(#tape.frames).toBe(31)
    expect(#tape.units).toBe(1)
  end)
end)

describe("chase recorder", function()
  it("asks the player's car for its inputs and puts them in the tape", function()
    local tape = madeUpTape(8)
    local r = Replay.run(tape, { onStep = function(h)
      _G.pog_chase_recorder.driverInputs(h.player, 0.7, 0.1, -0.25, 4)
    end })
    local h = r.h
    local asked = false
    for _, chunk in ipairs(h.engine.lua[h.player] or {}) do
      if chunk:find("pog_chase_recorder.driverInputs(" .. h.player, 1, true) then asked = true end
    end
    expect(asked).toBe(true)
    local again = h.engine.files[TAPE_DIR .. "chase_01.json"]
    local row = again.frames[#again.frames].p
    expect(row[9]).toBe(0.7)
    expect(row[11]).toBe(-0.25)
    expect(row[12]).toBe(4)
    expect(again.units[1].callsign ~= nil).toBeTruthy()
  end)

  it("keeps chase.tapeKeep tapes, the oldest overwritten, listed in index.json", function()
    local tape = madeUpTape(30)
    local saves = {}
    Replay.run(tape, { config = { ["chase.tapeKeep"] = 2 }, onStep = function(_, t)
      if math.abs(t - 108) < 0.05 or math.abs(t - 116) < 0.05 or math.abs(t - 124) < 0.05 then
        saves[#saves + 1] = _G.pog_chase_recorder.saveNow()
      end
    end })
    expect(saves[1]).toBe(TAPE_DIR .. "chase_01.json")
    expect(saves[2]).toBe(TAPE_DIR .. "chase_02.json")
    expect(saves[3]).toBe(TAPE_DIR .. "chase_01.json")
    local index = _G.pog_adapter.readJson(TAPE_DIR .. "index.json")
    expect(#index.tapes).toBe(2)
    expect(index.count).toBe(4) -- three by hand and the rest when the level ended
  end)

  it("writes nothing when chase.recordTapes is off", function()
    local r = Replay.run(madeUpTape(8), { config = { ["chase.recordTapes"] = false } })
    expect(r.h.engine.files[TAPE_DIR .. "chase_01.json"]).toBe(nil)
  end)

  it("does not write a tape shorter than 5 s", function()
    local first, saved, why
    Replay.run(madeUpTape(8), { onStep = function(_, t)
      if math.abs(t - 106) < 0.05 then
        first = _G.pog_chase_recorder.saveNow()
        saved, why = _G.pog_chase_recorder.saveNow() -- the new tape has just begun
      end
    end })
    expect(first).toBe(TAPE_DIR .. "chase_01.json")
    expect(saved).toBe(nil)
    expect(why).toBe("too short")
  end)
end)
