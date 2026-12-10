-- pog_lib/walker_steer (where a figure on foot walks next) and the vehicle extension pog_walker.

local W = require("pog_lib/walker_steer")
local load = require("modfile")

describe("walker steering", function()
  local function order(over)
    local st = W.new()
    local o = { points = { { x = 10, y = 0 }, { x = 10, y = 10 } }, face = { x = 30, y = 10 }, crouch = true,
      sprint = 0.5, seq = 7 }
    for k, v in pairs(over or {}) do o[k] = v end
    expect(W.order(st, o)).toBe(true)
    return st
  end

  it("walks to each point in turn at full input, facing where it goes", function()
    local st = order()
    local out = W.step(st, { x = 0, y = 0 })
    expect(out.walk.x).toBeNear(1, 1e-9)
    expect(out.input).toBe(1)
    expect(out.look.x).toBeNear(1, 1e-9)
    expect(out.there).toBe(false)
    -- within reach of the first point: on to the second
    out = W.step(st, { x = 9.7, y = 0 })
    expect(out.walk.y > 0.99).toBe(true)
  end)

  it("slows down before the last point, arrives once and then faces the point it was given", function()
    local st = order()
    W.step(st, { x = 10, y = 0.1 })
    local out = W.step(st, { x = 10, y = 9.25 })
    expect(out.input).toBeNear(0.5, 1e-9)
    out = W.step(st, { x = 10, y = 9.6 })
    expect(out.input).toBe(W.MIN_INPUT)
    out = W.step(st, { x = 10, y = 9.8 })
    expect(out.arrived).toBe(true)
    expect(out.there).toBe(true)
    expect(out.walk).toBeNil()
    expect(out.look.x).toBeNear(1, 1e-3)
    out = W.step(st, { x = 10, y = 9.8 })
    expect(out.arrived).toBe(false) -- only on the frame he gets there
    expect(out.there).toBe(true)
  end)

  it("walks back when he is pushed off his spot", function()
    local st = order()
    W.step(st, { x = 10, y = 0 })
    W.step(st, { x = 10, y = 10 })
    expect(st.there).toBe(true)
    local out = W.step(st, { x = 10, y = 10.5 }) -- a nudge is not worth a step
    expect(out.walk).toBeNil()
    out = W.step(st, { x = 11, y = 10.5 })
    expect(out.there).toBe(false)
    expect(out.walk.x < 0).toBe(true)
  end)

  it("looks somewhere else when told, stays put on an order without points, refuses nonsense", function()
    local st = order()
    W.step(st, { x = 10, y = 0 })
    W.step(st, { x = 10, y = 10 })
    W.face(st, { x = 10, y = 50 })
    expect(W.step(st, { x = 10, y = 10 }).look.y).toBeNear(1, 1e-9)
    local stay = order({ points = {} })
    local out = W.step(stay, { x = 3, y = 3 })
    expect(out.there).toBe(true)
    expect(out.walk).toBeNil()
    expect(W.order(W.new(), "walk")).toBe(false)
    local odd = order({ points = { { x = 1 }, "x", { x = 2, y = 2 } }, sprint = 7 })
    expect(#odd.points).toBe(1)
    expect(odd.sprint).toBe(1)
  end)
end)

describe("vehicle extension pog_walker", function()
  local ext, calls, pos, told, helpers

  -- Minimal vectors and rotations: a rotation is a yaw; rotation * vector turns the vector by it.
  local function vec(x, y, z) return { x = x, y = y, z = z or 0 } end
  local rotMt = {}
  rotMt.__mul = function(q, v)
    local c, s = math.cos(q.yaw), math.sin(q.yaw)
    return vec(v.x * c - v.y * s, v.x * s + v.y * c, v.z)
  end
  local function rot(yaw) return setmetatable({ yaw = yaw }, rotMt) end

  local function install(opts)
    opts = opts or {}
    calls, told, pos = { fwd = 0, right = 0 }, {}, { x = 0, y = 0 }
    helpers = opts
    _G.vec3 = vec
    -- the controller's start value: a zero rotation, whose product with a vector is zero
    _G.quat = function() return setmetatable({ zero = true }, { __mul = function() return vec(0, 0, 0) end }) end
    _G.quatFromDir, _G.quatFromAxisAngle = nil, nil
    if not opts.noFromDir then
      _G.quatFromDir = function(dir)
        if opts.badFromDir then return rot(0) end -- a helper that works differently than expected
        return rot(math.atan2(-dir.x, dir.y))
      end
    end
    if not opts.noAxisAngle then
      _G.quatFromAxisAngle = function(_, angle) return rot(opts.reversedAxisAngle and -angle or angle) end
    end
    _G.controller = opts.noController and {} or { mainController = {
      walkUpDownRaw = function(v) calls.fwd = v end,
      walkLeftRightRaw = function(v) calls.right = v end,
      setSpeedCoef = function(v) calls.sprint = v end,
      crouch = function(v) calls.crouch = v end,
      setCameraControlData = function(d) calls.rotation = d.cameraRotation end,
    } }
    _G.obj = {
      getPosition = function() return vec(pos.x, pos.y, 0.9) end,
      getID = function() return 4242 end,
      queueGameEngineLua = function(_, chunk) told[#told + 1] = chunk end,
    }
    ext = load("lua/vehicle/extensions/pog/walker.lua")
  end

  local function facing()
    local f = calls.rotation * vec(0, 1, 0)
    return f
  end

  it("turns the figure the way it walks and walks forward in that frame", function()
    install()
    expect(ext.order({ points = { { x = 10, y = 0 } }, face = { x = 10, y = 30 }, crouch = true, sprint = 0.6 }))
      .toBe(true)
    expect(calls.sprint).toBe(0.6)
    ext.updateGFX(0.02)
    expect(facing().x).toBeNear(1, 1e-9)
    expect(calls.fwd).toBeNear(1, 1e-9)
    expect(calls.right).toBeNear(0, 1e-9)
    expect(ext.info().method).toBe("quatFromDir")
    expect(told[1]).toContain("pog_chase_dismount.walkerInfo(4242")
    expect(#told).toBe(1)
  end)

  it("stops at the end, turns to the point it was given and crouches; stands up to walk again", function()
    install()
    ext.order({ points = { { x = 10, y = 0 } }, face = { x = 10, y = 30 }, crouch = true })
    pos = { x = 9.9, y = 0 }
    ext.updateGFX(0.02)
    expect(calls.fwd).toBe(0)
    expect(calls.right).toBe(0)
    expect(facing().y).toBeNear(1, 1e-3)
    expect(calls.crouch).toBe(-1)
    expect(ext.info().there).toBe(true)
    ext.face({ x = -20, y = 0 })
    ext.updateGFX(0.02)
    expect(facing().x).toBeNear(-1, 1e-3)
    ext.order({ points = { { x = 0, y = 0 } } })
    expect(calls.crouch).toBe(1)
  end)

  it("uses another helper when quatFromDir is missing or points the wrong way", function()
    install({ noFromDir = true })
    ext.order({ points = { { x = 0, y = -10 } } })
    ext.updateGFX(0.02)
    expect(ext.info().method).toBe("quatFromAxisAngle")
    expect(facing().y).toBeNear(-1, 1e-9)
    install({ badFromDir = true, reversedAxisAngle = true })
    ext.order({ points = { { x = 10, y = 0 } } })
    ext.updateGFX(0.02)
    expect(ext.info().method).toBe("quatFromAxisAngle (reversed)")
    expect(facing().x).toBeNear(1, 1e-9)
  end)

  it("walks by the world axes when no helper gives a usable rotation", function()
    install({ noFromDir = true, noAxisAngle = true })
    ext.order({ points = { { x = 6, y = 8 } } })
    ext.updateGFX(0.02)
    expect(ext.info().method).toBe("world axes")
    expect(calls.right).toBeNear(0.6, 1e-9) -- +x is the controller's "right" with its zero rotation
    expect(calls.fwd).toBeNear(0.8, 1e-9)
    expect(calls.rotation.zero).toBe(true)
  end)

  it("stands still on stop, and does nothing in a vehicle without the on-foot controller", function()
    install()
    ext.order({ points = { { x = 10, y = 0 } } })
    ext.updateGFX(0.02)
    ext.stop()
    expect(calls.fwd).toBe(0)
    calls.fwd = 5
    ext.updateGFX(0.02)
    expect(calls.fwd).toBe(5) -- no order: hands off
    install({ noController = true })
    expect(ext.order({ points = { { x = 10, y = 0 } } })).toBe(true)
    ext.updateGFX(0.02)
    expect(told[1]).toContain("no on-foot controller")
    expect(helpers.noController).toBe(true)
  end)
end)
