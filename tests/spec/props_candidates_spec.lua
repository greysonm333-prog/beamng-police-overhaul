local C = require("modfile")("lua/ge/extensions/pog/spike/props/candidates.lua")

describe("props candidates: names", function()
  it("tokenises camelCase and snake_case", function()
    expect(C.tokenize("toggleSpike_strip2")).toEqual({ "toggle", "spike", "strip2" })
    expect(C.tokenize("deployHTTPStrip")).toEqual({ "deploy", "http", "strip" })
    expect(C.tokenize(nil)).toEqual({})
  end)

  it("classifies verbs, retract winning over deploy", function()
    expect(C.classify("deploySpikes")).toBe("deploy")
    expect(C.classify("disarmLauncher")).toBe("retract")
    expect(C.classify("toggleStrip")).toBe("toggle")
    expect(C.classify("armLauncher")).toBe("deploy")
    expect(C.classify("updateGFX")).toBeNil()
    expect(C.isRelevant("spikeStripController")).toBe(true)
    expect(C.isRelevant("engine")).toBe(false)
  end)

  it("accepts only identifiers", function()
    expect(C.isIdentifier("spike_1")).toBe(true)
    expect(C.isIdentifier("1spike")).toBe(false)
    expect(C.isIdentifier("a.b")).toBe(false)
    expect(C.isIdentifier("x]] os.exit() --")).toBe(false)
  end)
end)

describe("props candidates: action code", function()
  it("parses literal argument lists", function()
    expect(C.parseArgs("1, true, 'on', \"x_y\", -2.5")).toEqual({ 1, true, "on", "x_y", -2.5 })
    expect(C.parseArgs("")).toEqual({})
    local args, err = C.parseArgs("os.exit()")
    expect(args).toBeNil()
    expect(err).toContain("non-literal")
  end)

  it("parses controller calls and electrics writes", function()
    expect(C.parseActionCode('controller.getControllerSafe("spikeStrip").toggle()'))
      .toEqual({ kind = "controller", controller = "spikeStrip", fn = "toggle", args = {} })
    expect(C.parseActionCode("controller.getController('launcher'):setMode(2, true)"))
      .toEqual({ kind = "controller", controller = "launcher", fn = "setMode", args = { 2, true } })
    expect(C.parseActionCode("electrics.values.spikeDeploy = 1"))
      .toEqual({ kind = "electrics", key = "spikeDeploy", value = 1 })
    expect(C.parseActionCode('electrics.values["armed"] = 0'))
      .toEqual({ kind = "electrics", key = "armed", value = 0 })
    expect(C.parseActionCode("print('hi')")).toBeNil()
    expect(C.parseActionCode(nil)).toBeNil()
  end)
end)

describe("props candidates: specs", function()
  it("validates specs and rejects unsafe values", function()
    expect(C.validateSpec({ kind = "electrics", key = "a", value = 1 })).toBe(true)
    expect(C.validateSpec({ kind = "electrics", key = "a b", value = 1 })).toBe(false)
    expect(C.validateSpec({ kind = "electrics", key = "a", value = 0 / 0 })).toBe(false)
    expect(C.validateSpec({ kind = "controller", controller = "c", fn = "f", args = { "x\"y" } })).toBe(false)
    expect(C.validateSpec({ kind = "controller", controller = "c", fn = "f", args = { {} } })).toBe(false)
    expect(C.validateSpec({ kind = "other" })).toBe(false)
    expect(C.validateSpec(nil)).toBe(false)
  end)

  it("renders specs as Lua that evaluates back to the same table", function()
    for _, spec in ipairs({
      { kind = "electrics", key = "spikeDeploy", value = 0.5 },
      { kind = "controller", controller = "strip", fn = "setMode", args = { 2, false, "auto" } },
    }) do
      local lua = C.specToLua(spec)
      local back = loadstring("return " .. lua)()
      expect(back).toEqual(spec.args and spec or { kind = spec.kind, key = spec.key, value = spec.value })
    end
    expect(C.specToLua({ kind = "electrics", key = "bad key", value = 1 })).toBeNil()
  end)

  it("gives stable keys", function()
    expect(C.specKey({ kind = "electrics", key = "a", value = 1 })).toBe("electrics.a=1")
    expect(C.specKey({ kind = "controller", controller = "c", fn = "f", args = { 1, "x" } })).toBe("c.f(1,x)")
    expect(C.specKey(nil)).toBe("none")
  end)
end)

describe("props candidates: plan", function()
  it("pairs input-action deploy and retract by shared words", function()
    local plan = C.fromInputActions({
      deploySpikes = { onDown = 'controller.getControllerSafe("spikes").deploy()' },
      retractSpikes = { onDown = 'controller.getControllerSafe("spikes").retract()' },
      unrelated = { onDown = "electrics.values.horn = 1" },
    })
    expect(#plan).toBe(1)
    expect(plan[1].deploy.fn).toBe("deploy")
    expect(plan[1].retract.fn).toBe("retract")
    expect(plan[1].source).toBe("inputAction")
  end)

  it("uses toggles for both directions and keeps retract-only actions", function()
    local plan = C.fromControllers({
      { name = "spikeStrip", functions = { "toggle", "init", "reset" } },
      { name = "launcher", functions = { "disarm" } },
    })
    expect(#plan).toBe(2)
    expect(plan[1].deploy).toEqual(plan[1].retract)
    expect(plan[2].deploy).toBeNil()
    expect(plan[2].retract.fn).toBe("disarm")
  end)

  it("skips lifecycle hooks on unrelated controllers", function()
    local plan = C.fromControllers({ { name = "engine", functions = { "onReset", "openThrottle" } } })
    expect(#plan).toBe(1)
    expect(plan[1].deploy.fn).toBe("openThrottle")
  end)

  it("builds electrics candidates only for relevant keys", function()
    local plan = C.fromElectrics({ "rpm", "spikeArmed", "bad key" })
    expect(#plan).toBe(1)
    expect(plan[1].deploy.value).toBe(1)
    expect(plan[1].retract.value).toBe(0)
  end)

  it("merges sources in priority order, de-duplicates and caps", function()
    local actions = { toggleStrip = { onDown = 'controller.getControllerSafe("strip").toggle()' } }
    local controllers = { { name = "strip", functions = { "toggle", "deploy", "retract" } } }
    local plan, skipped = C.buildPlan(actions, controllers, { "stripDeploy", "spikeA", "spikeB" }, 3)
    expect(#plan).toBe(3)
    expect(plan[1].source).toBe("inputAction")
    expect(plan[2].label).toBe("controller:strip.deploy")
    expect(plan[3].source).toBe("electrics")
    expect(skipped).toBe(2)
  end)
end)
