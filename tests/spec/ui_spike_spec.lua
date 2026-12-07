-- Drives pog_spike_ui through a real session with fake engine globals.
local load = require("modfile")
local Session = load("lua/ge/extensions/pog/spike/session.lua")
local probe = load("lua/ge/extensions/pog/core/probe.lua")
local logic = load("lua/ge/extensions/pog/spike/ui/logic.lua")

local K = logic.APP_KIND
local FRAME = 1 / 60

local spike, session, sent, now, realEngine

local function freshSpike()
  local s = load("lua/ge/extensions/pog/spike/ui.lua")
  realEngine = {}
  for k, v in pairs(s.engine) do realEngine[k] = v end
  s.engine.clock = function() return now end
  s.engine.log = function() end
  s.engine.playerVehicle = function()
    return { getVelocity = function() return { x = 3, y = 4, z = 0 } end }, "fake"
  end
  return s
end

local function installGlobals()
  sent = {}
  now = 0
  _G.pog_core_probe = probe
  _G.pog_spike_ui_logic = logic
  _G.guihooks = {
    trigger = function(name, data) sent[#sent + 1] = { name = name, data = data } end,
  }
end

local function clearGlobals()
  _G.pog_core_probe = nil
  _G.pog_spike_ui_logic = nil
  _G.guihooks = nil
end

-- Advance the session; the fake app answers every packet `appDelay` s later.
local function run(seconds, appKind, appDelay)
  local pending = {}
  local seen = #sent
  local steps = math.floor(seconds / FRAME + 0.5)
  for _ = 1, steps do
    now = now + FRAME
    session:step(FRAME)
    for i = seen + 1, #sent do
      if appKind and sent[i].name == spike.PACKET_HOOK then
        pending[#pending + 1] = { at = now + appDelay, seq = sent[i].data.seq }
      end
    end
    seen = #sent
    local keep = {}
    for _, p in ipairs(pending) do
      if p.at <= now then spike.onAppPing(appKind, p.seq, p.seq) else keep[#keep + 1] = p end
    end
    pending = keep
  end
end

local function check(name)
  for _, c in ipairs(session.result.checks) do
    if c.name == name then return c end
  end
  error("no check named " .. name)
end

local function start(params, customize)
  installGlobals()
  spike = freshSpike()
  if customize then customize(spike) end
  session = Session.new("ui", spike, { params = params })
  session:start()
end

describe("ui spike", function()
  before_each(clearGlobals)

  it("streams packets at 10 Hz and measures Vue round trips", function()
    start({ duration = 10 })
    run(10.5, K.vueBridge, 0.05)
    expect(session.result.status).toBe("done")
    expect(spike.isRunning()).toBe(false)
    local packets = 0
    for _, s in ipairs(sent) do
      if s.name == spike.PACKET_HOOK then packets = packets + 1 end
    end
    expect(packets >= 100).toBeTruthy()
    expect(sent[1].data.speedKmh).toBe(18)
    expect(sent[#sent].data.state).toBe("finished")
    expect(check("guihooks.trigger available").ok).toBe(true)
    expect(check("player vehicle speed readable").ok).toBe(true)
    expect(check("packets sent at 10 Hz").ok).toBe(true)
    expect(check("Vue app round trip").ok).toBe(true)
    expect(check("Angular app round trip").ok).toBe(false)
    expect(check("round-trip p95 under 200 ms").ok).toBe(true)
    expect(check("an open app answered at least 90% of packets").ok).toBe(true)
    expect(session.result.records.workingApps).toBe("vue")
    local rtt = session.result.records.roundTrips.rttMs
    expect(rtt.p50 >= 50 and rtt.p50 <= 70).toBeTruthy()
    clearGlobals()
  end)

  it("fails the round-trip checks cleanly when no app answers", function()
    start({ duration = 10 })
    run(10.5)
    expect(session.result.status).toBe("done")
    expect(check("Vue app round trip").ok).toBe(false)
    expect(check("round-trip p95 under 200 ms").detail).toBe("no round trips measured")
    expect(session.result.records.workingApps).toBe("none")
    clearGlobals()
  end)

  it("stops early with a failed check when guihooks is missing", function()
    installGlobals()
    _G.guihooks = nil
    spike = freshSpike()
    session = Session.new("ui", spike, {})
    session:start()
    expect(session.finished).toBe(true)
    expect(check("guihooks.trigger available").ok).toBe(false)
    clearGlobals()
  end)

  it("keeps running without a vehicle and reports why speed is unknown", function()
    start({ duration = 10 }, function(s)
      s.engine.playerVehicle = function() return nil, "no player vehicle" end
    end)
    run(10.5, K.angular, 0.02)
    expect(check("player vehicle speed readable").ok).toBe(false)
    expect(check("player vehicle speed readable").detail).toBe("no player vehicle")
    expect(check("Angular app round trip").ok).toBe(true)
    clearGlobals()
  end)

  it("reports on abort and ignores app calls once idle", function()
    start({ duration = 10 })
    run(2, K.vueWindow, 0.03)
    session:finish("aborted")
    expect(check("Vue app round trip").detail).toContain("window.bngApi.engineLua")
    expect(check("packets sent at 10 Hz").ok).toBe(true)
    spike.onAppPing(K.vueBridge, 1, 1) -- must not raise
    spike.onAppCommand(K.vueBridge, 1)
    clearGlobals()
  end)

  it("acknowledges button presses and tolerates junk arguments", function()
    start({ duration = 10 })
    spike.onAppCommand(K.angular, 1)
    spike.onAppPing("junk", nil, nil)
    expect(sent[#sent].name).toBe(spike.COMMAND_ACK_HOOK)
    expect(sent[#sent].data.count).toBe(1)
    session:finish("aborted")
    expect(session.result.records.commands).toEqual({ angular = 1 })
    clearGlobals()
  end)

  it("serves polls, records reported round trips and explains missing events", function()
    start({ duration = 10 })
    run(1)
    local reply = spike.pollState(K.vueBridge, 1, -1)
    expect(reply.state).toBe("running")
    expect(reply.seq >= 10).toBeTruthy()
    spike.pollState(K.vueBridge, 2, 30)
    spike.pollState(K.vueBridge, 3, 50)
    spike.pollState("junk", nil, "x") -- must not raise
    session:finish("aborted")
    local c = check("Lua return values reach an app (engineLua callback)")
    expect(c.ok).toBe(true)
    expect(c.detail).toContain("vueBridge: 2 replies")
    expect(check("Vue app round trip").detail).toContain("3 polls arrived")
    expect(session.result.records.workingAppsPollPath).toBe("vue")
    expect(session.result.records.workingApps).toBe("none")
    expect(spike.pollState(K.vueBridge, 4, 10).state).toBe("idle")
    clearGlobals()
  end)

  it("fails the poll check cleanly when nobody polls", function()
    start({ duration = 10 })
    run(1)
    session:finish("aborted")
    local c = check("Lua return values reach an app (engineLua callback)")
    expect(c.ok).toBe(false)
    expect(c.detail).toBe("0 polls arrived but no app reported a reply")
    clearGlobals()
  end)

  it("clamps the duration parameter", function()
    start({ duration = 999 })
    run(0.1)
    session:finish("aborted")
    expect(session.result.records.durationTarget).toBe(50)
    clearGlobals()
  end)
end)

describe("ui spike velocity adapter", function()
  before_each(function()
    spike = freshSpike()
  end)

  it("reads getVelocity() vectors", function()
    local x, y, z, how = realEngine.velocity({ getVelocity = function() return { x = 1, y = 2, z = 3 } end })
    expect({ x, y, z, how }).toEqual({ 1, 2, 3, "getVelocity" })
  end)

  it("falls back to getVelocityXYZ()", function()
    local veh = { getVelocityXYZ = function() return 4, 5, 6 end }
    local x, _, _, how = realEngine.velocity(veh)
    expect(x).toBe(4)
    expect(how).toBe("getVelocityXYZ")
  end)

  it("returns nil and a reason when neither works", function()
    local x, reason = realEngine.velocity({})
    expect(x).toBeNil()
    expect(reason).toContain("getVelocity")
  end)
end)
