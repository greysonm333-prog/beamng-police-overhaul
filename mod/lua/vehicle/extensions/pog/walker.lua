-- pog_walker: an officer on foot (vehicle VM of the game's walking figure, the vehicle "unicycle").
--
-- Loaded on demand by the GE module pog_chase_dismount:
--   if not pog_walker then extensions.load("pog_walker") end
--   pog_walker.order({ points = { {x, y}, ... }, face = {x, y}, crouch = true, sprint = 0.6, seq = 1 })
--   pog_walker.face({ x, y })      -- look at another point (the suspect moved)
--   pog_walker.stop()
-- Each frame it reads the figure's position and tells the game's own on-foot controller which way to
-- walk (pog_lib/walker_steer decides).
--
-- Vanilla calls, all [verified in game Lua 0.40.6: lua/vehicle/controller/playerController.lua;
-- unverified in game: this extension has never run]:
--   controller.mainController.walkUpDownRaw(v) / walkLeftRightRaw(v)   walk input, -1..1
--   controller.mainController.setSpeedCoef(0..1)                       walk (1.8 m/s) .. sprint (5 m/s)
--   controller.mainController.crouch(-1 | 1)                           down | up
--   controller.mainController.setCameraControlData({ cameraRotation = quat })
--     The figure walks and turns in the frame of this rotation: forward is rotation * (0, 1, 0). With the
--     controller's start value quat(0, 0, 0, 0) that product is zero and the controller falls back to the
--     world axes (+y forward, +x right).
-- Facing: the rotation is built with quatFromDir or quatFromAxisAngle and checked (rotation * (0, 1, 0)
-- must point where asked) before it is used, so a helper that works differently than expected cannot
-- send the figure the wrong way. If no helper passes, the figure walks by the world axes with the zero
-- rotation: it gets there, but keeps facing north. `info()` says which way is in use.

-- luacheck: read globals controller obj vec3 quat quatFromDir quatFromAxisAngle

local W = require("pog_lib/walker_steer")

local M = {}

M.FACING_MIN_DOT = 0.98     -- how well a built rotation must point where asked

local state = { st = W.new(), active = false, crouched = false, method = nil, facing = nil, reported = false }

local function ctl()
  local c = type(controller) == "table" and controller.mainController or nil
  if type(c) == "table" and type(c.walkUpDownRaw) == "function" and type(c.walkLeftRightRaw) == "function" then
    return c
  end
  return nil
end

local function position()
  local ok, p = pcall(function() return obj:getPosition() end)
  if ok and p and type(p.x) == "number" then return { x = p.x, y = p.y } end
  return nil
end

-- A rotation whose forward axis points along (dx, dy), or nil when none of the helpers gives one.
local function rotationFor(dx, dy)
  local angle = math.atan2(-dx, dy) -- from +y, counter-clockwise seen from above
  local tries = {
    { "quatFromDir", function() return quatFromDir(vec3(dx, dy, 0), vec3(0, 0, 1)) end },
    { "quatFromAxisAngle", function() return quatFromAxisAngle(vec3(0, 0, 1), angle) end },
    { "quatFromAxisAngle (reversed)", function() return quatFromAxisAngle(vec3(0, 0, 1), -angle) end },
  }
  for _, try in ipairs(tries) do
    local ok, q = pcall(try[2])
    if ok and q then
      local ok2, f = pcall(function() return q * vec3(0, 1, 0) end)
      if ok2 and f and type(f.x) == "number" and f.x * dx + f.y * dy >= M.FACING_MIN_DOT then
        return q, try[1]
      end
    end
  end
  return nil, "world axes"
end

local function setRotation(c, q)
  if type(c.setCameraControlData) ~= "function" then return false end
  return pcall(c.setCameraControlData, { cameraRotation = q })
end

local function tell(text)
  pcall(function()
    obj:queueGameEngineLua(string.format("if pog_chase_dismount then pog_chase_dismount.walkerInfo(%d, %q) end",
      obj:getID(), text))
  end)
end

-- Walk along `dir` (unit, or nil: stand) with `input` 0..1, facing `look` (unit, or nil).
local function drive(c, dir, input, look)
  local q, method
  if look then q, method = rotationFor(look.x, look.y) end
  if method and method ~= state.method then
    state.method = method
    tell("steering by " .. method)
  end
  if q then
    setRotation(c, q)
    state.facing = { x = look.x, y = look.y }
    if dir then
      -- walk input is in the rotation's frame: forward is `look`
      local fwd = dir.x * look.x + dir.y * look.y
      local right = dir.x * look.y - dir.y * look.x
      c.walkUpDownRaw(fwd * input)
      c.walkLeftRightRaw(right * input)
    else
      c.walkUpDownRaw(0)
      c.walkLeftRightRaw(0)
    end
    return
  end
  if look then
    -- no usable rotation: the controller's zero rotation makes the walk input world axes
    pcall(function() setRotation(c, quat(0, 0, 0, 0)) end)
    state.facing = nil
  end
  c.walkUpDownRaw(dir and dir.y * input or 0)
  c.walkLeftRightRaw(dir and dir.x * input or 0)
end

local function setCrouch(c, down)
  if state.crouched == down or type(c.crouch) ~= "function" then return end
  state.crouched = down
  pcall(c.crouch, down and -1 or 1)
end

--- A walking order (see pog_lib/walker_steer.order). Returns true when it was taken.
function M.order(order)
  if not W.order(state.st, order) then return false end
  state.active = true
  local c = ctl()
  if c then
    if type(c.setSpeedCoef) == "function" then pcall(c.setSpeedCoef, state.st.sprint) end
    setCrouch(c, false) -- he walks upright
  elseif not state.reported then
    state.reported = true
    tell("no on-foot controller in this vehicle")
  end
  return true
end

--- Look at another point from where he stands.
function M.face(point)
  W.face(state.st, point)
end

--- Stand still and upright; forget the order.
function M.stop()
  state.active = false
  local c = ctl()
  if c then
    c.walkUpDownRaw(0)
    c.walkLeftRightRaw(0)
    setCrouch(c, false)
  end
end

--- For the GE side and tests: { active, there, seq, crouched, method, facing }.
function M.info()
  return { active = state.active, there = state.st.there, seq = state.st.seq, crouched = state.crouched,
    method = state.method, facing = state.facing }
end

function M.updateGFX()
  if not state.active then return end
  local c, pos = ctl(), position()
  if not c or not pos then return end
  local out = W.step(state.st, pos)
  drive(c, out.walk, out.input, out.look)
  if out.there then setCrouch(c, state.st.crouch) elseif state.crouched then setCrouch(c, false) end
end

function M.onReset()
  state.crouched = false -- the game's controller stands the figure up on a reset
end

return M
