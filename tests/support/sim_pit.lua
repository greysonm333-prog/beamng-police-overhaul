-- Closed-loop PIT run for tests: the production police driver (driver/control.lua, mode "pit") on one
-- simulated car (sim_car) against a second car whose driver holds its lane and speed like a player
-- (counter-steers after a reaction delay), with the two bodies touching through sim_contact.
--
--   local Pit = require("sim_pit")
--   local r = Pit.run(C, { speed = 25, side = 1 })
--   r.result ("spun" | "pushed" | ...), r.turned (rad the pushed car turned at most), r.firstAlong (m from its
--   rear axle where the bodies first touched, + = ahead), r.policeSlip (rad, the unit's own slide in the push),
--   r.past (m the unit's front ran past its slot at most in the push), r.contactS (s of the push)

local Sim = require("sim_car")
local Contact = require("sim_contact")

local M = {}

M.FRAME_S = 1 / 60
M.SUBSTEP_S = 0.001

-- opts: speed (m/s), side (+1 = the unit on the car's left), brake (m/s^2 the player brakes once the unit is
-- beside him, default 0), reaction (s, default 0.3), gain (counter-steer per rad of heading, default 0.6),
-- startBack (m behind, default 15), closing (m/s faster at the start, default 2), seconds (default 14),
-- overrides (control cfg)
function M.run(C, opts)
  local v0, side = opts.speed, opts.side or 1
  local target = Sim.new({ x = 0, y = 0, heading = 0, speed = v0 })
  local tLen = target.cgToFront + target.cgToRear + target.frontOverhang + target.rearOverhang
  local police = Sim.new({ x = -tLen - (opts.startBack or 15), y = side * 2.4, heading = 0,
    speed = v0 + (opts.closing or 2), mass = 2000 })
  local pLen = police.cgToFront + police.cgToRear + police.frontOverhang + police.rearOverhang
  local ctl = C.new(opts.overrides)
  C.setOwnDims(ctl, { length = pLen, width = police.width, front = police.cgToFront + police.frontOverhang })
  C.setSteerSign(ctl, -1)
  assert(C.setMode(ctl, { mode = "pit", side = side }))
  local delayN = math.floor((opts.reaction or 0.3) / M.FRAME_S + 0.5)
  local gain = opts.gain or 0.6
  local wants, braking = {}, false
  local r = { turned = 0, policeSlip = 0, past = 0, contactS = 0, aborted = false }
  local t = 0
  for _ = 1, math.floor((opts.seconds or 14) / M.FRAME_S) do
    local pp, tr = Sim.pose(police), Sim.rear(target)
    tr.rearX, tr.rearY, tr.yawRate, tr.t = tr.x, tr.y, target.r, t
    local out = C.update(ctl, { police = pp, target = tr, targetAge = 0 }, M.FRAME_S)
    if out.drive == false then r.aborted = true break end
    r.result = out.pitResult or r.result
    local pushing = out.pitPhase == "contact"
    if pushing then
      r.contactS = r.contactS + M.FRAME_S
      r.policeSlip = math.max(r.policeSlip, math.abs(Sim.slip(police)))
      r.past = math.max(r.past, -(out.gapError or 0))
    end
    if (opts.brake or 0) > 0 and police.x - target.x > -4 then braking = true end
    wants[#wants + 1] = math.max(-1, math.min(1, -0.08 * target.y - gain * target.heading - 0.15 * target.r))
    local steer = wants[math.max(1, #wants - delayN)]
    local thr, brk = 0, 0
    if braking then
      brk = opts.brake / 12
    else
      local e = v0 - target.vx
      if e > 0 then thr = math.min(1, e * 0.5) else brk = math.min(1, -e * 0.1) end
    end
    for _ = 1, math.floor(M.FRAME_S / M.SUBSTEP_S + 0.5) do
      local hit = Contact.step(police, target)
      if hit and not r.firstAlong then
        local fx, fy = math.cos(target.heading), math.sin(target.heading)
        local ax, ay = target.x - fx * target.cgToRear, target.y - fy * target.cgToRear
        r.firstAlong = (hit.x - ax) * fx + (hit.y - ay) * fy
      end
      Sim.step(police, -out.steer, out.throttle, out.brake, M.SUBSTEP_S)
      Sim.step(target, steer, thr, brk, M.SUBSTEP_S)
    end
    r.turned = math.max(r.turned, math.abs(target.heading))
    t = t + M.FRAME_S
  end
  return r
end

return M
