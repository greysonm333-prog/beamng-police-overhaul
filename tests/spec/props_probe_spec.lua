-- Vehicle-side probe of the props spike, run against fake vehicle globals.
local P = require("modfile")("lua/vehicle/extensions/pog/spike/propsProbe.lua")

local sent, env

local function install()
  sent, env = {}, {}
  P.engine = {
    globals = function(name) return env[name] end,
    send = function(code) sent[#sent + 1] = code return true end,
    nodePosition = function(cid) return env.nodePos[cid] end,
  }
end

-- Run the GE-bound report string with a fake pog_spike_props that captures the arguments.
local function lastReport()
  local captured
  local chunk = loadstring(sent[#sent])
  setfenv(chunk, { pog_spike_props = { onProbeReport = function(id, tag, json)
    captured = { id = id, tag = tag, json = json }
  end } })
  chunk()
  return captured
end

describe("props probe: JSON", function()
  it("encodes objects, arrays, escapes and non-finite numbers", function()
    expect(P.encode({ b = { 1, 2 }, a = "x\"y\n", n = 0 / 0, t = true }))
      .toBe('{"a":"x\\"y\\n","b":[1,2],"n":null,"t":true}')
    expect(P.encode({})).toBe("{}")
    local cyc = {}
    cyc.self = cyc
    expect(P.encode(cyc)).toBe('{"self":"<cut>"}')
  end)
end)

describe("props probe: requests", function()
  before_each(install)

  it("reports through a valid GE command", function()
    P.report(7, "t1", { ok = true })
    local r = lastReport()
    expect(r.id).toBe(7)
    expect(r.tag).toBe("t1")
    expect(r.json).toBe('{"ok":true}')
  end)

  it("collects electrics, controllers, shape and tires, noting missing APIs", function()
    env.electrics = { values = { spikeArmed = 0, name = "x", on = true } }
    env.controller = { getAllControllers = function()
      return { strip = { typeName = "spikeStrip", deploy = function() end, value = 3 } }
    end }
    env.v = { data = { nodes = { [0] = { cid = 0 }, { cid = 1 }, { cid = 2 } } } }
    env.nodePos = { [0] = { x = -2, y = 0, z = 0 }, [1] = { x = 0, y = 0.1, z = 0 }, [2] = { x = 2, y = 0, z = 0.2 } }
    env.wheels = { wheelRotators = { [0] = { name = "FL", isTireDeflated = false, pressure = 30, speed = 1 } } }
    local d = P.snapshot(1, "t2", { controllers = true, shape = true, tires = true })
    expect(d.electrics).toEqual({ spikeArmed = 0, on = true })
    expect(d.controllers[1].functions).toEqual({ "deploy" })
    expect(d.shape.nodeCount).toBe(3)
    expect(d.shape.extents.max.x).toBe(2)
    expect(#d.shape.points).toBe(3)
    expect(d.tires.source).toBe("wheels.wheelRotators")
    expect(d.tires.wheels[1].fields).toEqual({ isTireDeflated = false, pressure = 30 })
    expect(d.tires.fieldNames).toEqual({ "isTireDeflated", "pressure", "speed" })
    expect(#d.errors).toBe(0)

    env = {}
    local empty = P.snapshot(1, "t3", { controllers = true, shape = true, tires = true })
    expect(#empty.errors).toBe(4)
    expect(lastReport().tag).toBe("t3")
  end)

  it("applies electrics and controller actions and reports failures", function()
    local called
    env.electrics = { values = {} }
    env.controller = { getControllerSafe = function(name)
      if name == "strip" then return { deploy = function(a) called = a end } end
    end }
    expect(P.apply(1, "a", { kind = "electrics", key = "spikeArmed", value = 1 }).ok).toBe(true)
    expect(env.electrics.values.spikeArmed).toBe(1)
    local r = P.apply(1, "b", { kind = "controller", controller = "strip", fn = "deploy", args = { 2 } })
    expect(r.ok).toBe(true)
    expect(r.how).toBe("controller.getControllerSafe")
    expect(called).toBe(2)
    expect(P.apply(1, "c", { kind = "controller", controller = "strip", fn = "nope" }).error).toContain("not found")
    expect(P.apply(1, "d", { kind = "electrics", key = "bad key", value = 1 }).ok).toBe(false)
    expect(P.apply(1, "e", nil).ok).toBe(false)
  end)

  it("pings with a node count", function()
    env.v = { data = { nodes = { {}, {} } } }
    P.ping(3, "p")
    expect(lastReport().json).toBe('{"nodes":2}')
  end)
end)
