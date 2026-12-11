-- pog_chase_firepos: where officers fire from, the angles they have, line safety, the pass alongside,
-- the way on foot round the car.

local load = require("modfile")
local Fp = load("lua/ge/extensions/pog/chase/firepos.lua")

-- A police car at the origin heading +x: its left is +y, its right is -y.
local function car(over)
  local c = { center = { x = 0, y = 0, z = 0.8 }, dir = { x = 1, y = 0 }, length = 5.0, width = 2.0 }
  for k, v in pairs(over or {}) do c[k] = v end
  return c
end
local function at(x, y) return { x = x, y = y, z = 0.8 } end

describe("firepos: the car's frame", function()
  it("locates a point ahead, to the right, with its bearing from the nose", function()
    local ahead, right, bearing = Fp.locate(car(), at(10, -10))
    expect(ahead).toBeNear(10, 1e-9)
    expect(right).toBeNear(10, 1e-9)
    expect(bearing).toBeNear(45, 1e-9)
    local _, _, left = Fp.locate(car(), at(0, 5))
    expect(left).toBeNear(-90, 1e-9)
    -- a car heading north: east is its right
    local _, r = Fp.locate(car({ dir = { x = 0, y = 1 } }), at(3, 0))
    expect(r).toBeNear(3, 1e-9)
  end)

  it("tells whether a segment passes through a rectangle, and where it enters", function()
    local rect = { center = at(10, 0), dir = { x = 1, y = 0 }, length = 4, width = 2 }
    local hit, frac = Fp.segmentHits(at(0, 0), at(20, 0), rect, 0)
    expect(hit).toBe(true)
    expect(frac).toBeNear(0.4, 1e-9)
    expect(Fp.segmentHits(at(0, 2), at(20, 2), rect, 0)).toBe(false)
    expect(Fp.segmentHits(at(0, 2), at(20, 2), rect, 1.5)).toBe(true)
    expect(Fp.segmentHits(at(0, 0), at(5, 0), rect, 0)).toBe(false) -- ends before it
    -- a turned rectangle
    local turned = { center = at(10, 0), dir = { x = 0, y = 1 }, length = 4, width = 2 }
    expect(Fp.segmentHits(at(0, 1.5), at(20, 1.5), turned, 0)).toBe(true)
  end)
end)

describe("firepos: who has a shot from a moving car", function()
  local moving = { moving = true, mode = "realistic" }

  it("the partner fires out of the right window at a car on his side", function()
    local shot = Fp.shot("passenger", car(), at(2, -4), moving)
    expect(shot.stance).toBe("window")
    expect(shot.factor).toBe(Fp.STANCE.window)
    expect(shot.muzzle.y).toBeNear(-(1.0 + Fp.ARM_OUT_M), 1e-9)
    expect(shot.muzzle.z).toBeNear(0.8 + Fp.WINDOW_UP_M, 1e-9)
  end)

  it("the partner leans out for a car nearly straight ahead, a worse hold", function()
    local shot = Fp.shot("passenger", car(), at(30, -3), moving)
    expect(shot.stance).toBe("lean")
    expect(shot.factor > Fp.STANCE.window).toBe(true)
  end)

  it("the partner has no shot across his own car or straight behind", function()
    local shot, why = Fp.shot("passenger", car(), at(2, 6), moving) -- on the driver's side
    expect(shot).toBeNil()
    expect(why).toBe("no angle")
    expect(Fp.shot("passenger", car(), at(-30, -1), moving)).toBeNil() -- behind, past the rear limit
    -- ahead on the driver's side the hood and windscreen are in the way; dead ahead he leans out
    expect(Fp.shot("passenger", car(), at(10, 6), moving)).toBeNil()
    expect(Fp.shot("passenger", car(), at(30, 0.5), moving).stance).toBe("lean")
  end)

  it("a driving officer never fires in realistic mode; in action mode one-handed, to his own side", function()
    expect(Fp.shot("driver", car(), at(2, 5), moving)).toBeNil()
    local action = { moving = true, mode = "action" }
    local shot = Fp.shot("driver", car(), at(2, 5), action)
    expect(shot.stance).toBe("driving")
    expect(shot.factor).toBe(Fp.STANCE.driving)
    expect(shot.muzzle.y).toBeNear(1.0 + Fp.ARM_OUT_M, 1e-9) -- at his window, not out in the air
    expect(Fp.shot("driver", car(), at(30, 2), action)).toBeNil()   -- ahead: he is driving
    expect(Fp.shot("driver", car(), at(2, -5), action)).toBeNil()   -- the partner's side
  end)

  it("does not know other seats", function()
    local shot, why = Fp.shot("trunk", car(), at(5, 5), moving)
    expect(shot).toBeNil()
    expect(why).toBe("no seat")
  end)
end)

describe("firepos: who has a shot from a stopped car", function()
  it("both fire from their own windows and cover ahead, their own side and across the hood", function()
    for seat, side in pairs(Fp.SEATS) do
      local ahead = Fp.shot(seat, car(), at(20, 0), {})
      expect(ahead.stance).toBe("door")
      -- the driver's door is on the left (+y), the partner's on the right (-y)
      expect(ahead.muzzle.y * -side).toBeNear(1.0 + Fp.ARM_OUT_M, 1e-9)
      expect(ahead.muzzle.x).toBeNear(Fp.SEAT_FWD_M, 1e-9) -- at the seat, as when moving
      expect(ahead.muzzle.z).toBeNear(0.8 + Fp.WINDOW_UP_M, 1e-9)
      expect(Fp.shot(seat, car(), at(3, -side * 10), {}) ~= nil).toBe(true)         -- own side
      expect(Fp.shot(seat, car(), at(10, side * 4), {}) ~= nil).toBe(true)          -- a little across the hood
      expect(Fp.shot(seat, car(), at(0, side * 10), {})).toBeNil()                  -- across the roof
      expect(Fp.shot(seat, car(), at(-20, -side * 2), {})).toBeNil()                -- straight behind
    end
  end)
end)

describe("firepos: cover on foot", function()
  it("is behind the engine block on the side away from the suspect, over the hood", function()
    local c = Fp.cover(car(), at(4, 12), "driver") -- suspect on the left
    expect(c.side).toBe(1)
    expect(c.stance).toBe("cover")
    expect(c.pos.y).toBeNear(-(1.0 + Fp.COVER_OUT_M), 1e-9)
    expect(c.pos.x).toBeNear(Fp.COVER_FWD * 2.5, 1e-9)
    expect(c.muzzle.z).toBeNear(0.8 + Fp.COVER_UP_M, 1e-9)
    expect(c.factor).toBe(Fp.STANCE.cover)
    expect(Fp.cover(car(), at(4, -12), "driver").side).toBe(-1)
  end)

  it("is behind his own open door when the suspect is straight ahead or behind", function()
    local c = Fp.cover(car(), at(25, 0.8), "driver")
    expect(c.stance).toBe("door")
    expect(c.side).toBe(-1)
    expect(c.pos.y > 1).toBe(true)
    expect(Fp.cover(car(), at(-25, 0), "passenger").side).toBe(1)
  end)

  it("gives an officer on foot the best hold from there, whatever the angle", function()
    local shot = Fp.shot("driver", car(), at(0, -15), { onFoot = true })
    expect(shot.stance).toBe("cover")
    expect(shot.factor < Fp.STANCE.door).toBe(true)
    expect(shot.pos.y > 1).toBe(true)
  end)
end)

describe("firepos: a safe line", function()
  local function other(id, kind, x, y)
    return { id = id, kind = kind, center = at(x, y), dir = { x = 1, y = 0 }, length = 4.6, width = 1.9 }
  end
  local from, to = at(0, 0), at(30, 0)

  it("is clear with nobody near it", function()
    expect(Fp.lineSafe(from, to, 1, { other(1, "civilian", 15, 12), other(2, "police", 15, -6) })).toBe(true)
    expect(Fp.lineSafe(from, to, 1, nil)).toBe(true)
  end)

  it("holds for a police car in the line, not for one behind the suspect", function()
    local ok, why, id = Fp.lineSafe(from, to, 1, { other(7, "police", 15, 0.5) })
    expect(ok).toBe(false)
    expect(why).toBe("officer in line")
    expect(id).toBe(7)
    expect(Fp.lineSafe(from, to, 1, { other(7, "police", 38, 0) })).toBe(true)
  end)

  it("holds for a bystander in the line or in the backdrop", function()
    local ok, why = Fp.lineSafe(from, to, 1, { other(3, "civilian", 12, -1) })
    expect(ok).toBe(false)
    expect(why).toBe("bystander in line")
    ok, why = Fp.lineSafe(from, to, 1, { other(3, "civilian", 45, 1) })
    expect(ok).toBe(false)
    expect(why).toBe("bystander behind")
    -- further behind than the backdrop
    expect(Fp.lineSafe(from, to, 1, { other(3, "civilian", 30 + Fp.BACKDROP_M + 8, 0) })).toBe(true)
  end)

  it("keeps more room to a bystander for a loose shot than for a settled one, up to a limit", function()
    local near = { other(3, "civilian", 25, 3.4) }
    expect(Fp.lineSafe(from, to, 0.8, near)).toBe(true)
    expect(Fp.lineSafe(from, to, 4, near)).toBe(false)
    expect(Fp.lineSafe(from, to, 12, { other(3, "civilian", 25, 6) })).toBe(true)
    -- a police car only counts where the line itself runs: police rounds pass police cars
    expect(Fp.lineSafe(from, to, 4, { other(3, "police", 25, 3.4) })).toBe(true)
  end)

  it("skips the shooter's own car and refuses a zero-length line", function()
    expect(Fp.lineSafe(from, to, 1, { other(9, "police", 1, 0) }, 9)).toBe(true)
    expect(Fp.lineSafe(from, from, 1, {})).toBe(false)
  end)
end)

describe("firepos: the pass alongside", function()
  local G = Fp.GUNNER
  local function unit(id, over)
    local u = { id = id, along = -12, lateral = 0, dist = 12, partner = true, busy = false, length = 5, width = 2 }
    for k, v in pairs(over or {}) do u[k] = v end
    return u
  end
  local function inp(t, units, over)
    local i = { t = t, free = true, enabled = true, mode = "realistic",
      suspect = { speed = 15, length = 4.6, width = 1.9 }, units = units }
    for k, v in pairs(over or {}) do i[k] = v end
    return i
  end
  -- where the unit's centre is when it sits in the slot on the suspect's left
  local function slotAlong(cmd) return cmd.along - 4.6 / 2 - 5 / 2 end
  local slotLateral = (1.9 + 2) / 2 + G.gapM

  it("sends the nearest free unit with a partner to the suspect's left: the partner's window faces it", function()
    local gs = Fp.newGunner()
    local slot = Fp.gunner(gs, inp(0, { unit(1, { dist = 30 }), unit(2, { dist = 14 }),
      unit(3, { dist = 9, partner = false }), unit(4, { dist = 8, busy = true }) }))
    expect(slot.id).toBe(2)
    expect(slot.side).toBe("left")
    expect(slot.started).toBe(true)
    expect(slot.command.mode).toBe("holdBeside")
    expect(slot.command.side).toBe("left")
    expect(slot.command.gap).toBe(G.gapM)
    -- the shooter's seat ends up level with the front part of the suspect's car
    expect(slot.command.along).toBeNear(G.targetFraction * 4.6 + G.seatBack * 5, 1e-9)
    expect(Fp.gunnerStatus(gs).passes).toBe(1)
  end)

  it("needs officers cleared to fire, the setting, a rolling chase and a unit near and not ahead", function()
    local units = { unit(1) }
    expect(Fp.gunner(Fp.newGunner(), inp(0, units, { free = false }))).toBeNil()
    expect(Fp.gunner(Fp.newGunner(), inp(0, units, { enabled = false }))).toBeNil()
    expect(Fp.gunner(Fp.newGunner(), inp(0, units, { suspect = { speed = 2, length = 4.6, width = 1.9 } })))
      .toBeNil()
    expect(Fp.gunner(Fp.newGunner(), inp(0, units, { suspect = { speed = 40, length = 4.6, width = 1.9 } })))
      .toBeNil()
    expect(Fp.gunner(Fp.newGunner(), inp(0, { unit(1, { dist = 80 }) }))).toBeNil()
    expect(Fp.gunner(Fp.newGunner(), inp(0, { unit(1, { along = 20 }) }))).toBeNil()
  end)

  it("needs room on that side; in action mode a driver can fire from the suspect's right instead", function()
    local units = { unit(1) }
    expect(Fp.gunner(Fp.newGunner(), inp(0, units, { roomLeft = 2 }))).toBeNil()
    local slot = Fp.gunner(Fp.newGunner(), inp(0, units, { roomLeft = 2, mode = "action" }))
    expect(slot.side).toBe("right")
    -- a car without a partner can only come up on the right, and only in action mode
    expect(Fp.gunner(Fp.newGunner(), inp(0, { unit(1, { partner = false }) }))).toBeNil()
    expect(Fp.gunner(Fp.newGunner(), inp(0, { unit(1, { partner = false }) }, { mode = "action" })).side)
      .toBe("right")
  end)

  it("holds the slot for a while, then drops back and waits before the next pass", function()
    local gs = Fp.newGunner()
    local slot = Fp.gunner(gs, inp(0, { unit(1) }))
    local inSlot = unit(1, { along = slotAlong(slot.command), lateral = slotLateral })
    slot = Fp.gunner(gs, inp(4, { inSlot }))
    expect(slot.inSlot).toBe(true)
    expect(slot.started).toBeNil()
    slot = Fp.gunner(gs, inp(4 + G.holdS - 0.1, { inSlot }))
    expect(slot.ended).toBeNil()
    slot = Fp.gunner(gs, inp(4 + G.holdS, { inSlot }))
    expect(slot.ended).toBe("pass done")
    expect(slot.id).toBe(1)
    expect(Fp.gunner(gs, inp(4 + G.holdS + G.cooldownS - 1, { unit(1) }))).toBeNil()
    expect(Fp.gunner(gs, inp(4 + G.holdS + G.cooldownS, { unit(1) })).started).toBe(true)
    expect(Fp.gunnerStatus(gs).passes).toBe(2)
  end)

  it("gives up when the unit cannot get there, is taken for another job, or the room closes", function()
    local gs = Fp.newGunner()
    Fp.gunner(gs, inp(0, { unit(1) }))
    expect(Fp.gunner(gs, inp(G.closeS - 1, { unit(1) })).ended).toBeNil()
    expect(Fp.gunner(gs, inp(G.closeS, { unit(1) })).ended).toBe("could not close")
    gs = Fp.newGunner()
    Fp.gunner(gs, inp(0, { unit(1) }))
    expect(Fp.gunner(gs, inp(1, { unit(1, { busy = true }) })).ended).toBe("unit taken")
    gs = Fp.newGunner()
    Fp.gunner(gs, inp(0, { unit(1) }))
    expect(Fp.gunner(gs, inp(1, {})).ended).toBe("unit taken")
    gs = Fp.newGunner()
    Fp.gunner(gs, inp(0, { unit(1) }))
    expect(Fp.gunner(gs, inp(1, { unit(1) }, { roomLeft = 1 })).ended).toBe("no room")
  end)

  it("ends when the suspect stops, runs too fast, or officers hold fire again", function()
    local function running()
      local gs = Fp.newGunner()
      Fp.gunner(gs, inp(0, { unit(1) }))
      return gs
    end
    expect(Fp.gunner(running(), inp(1, { unit(1) }, { suspect = { speed = 1, length = 4.6, width = 1.9 } })).ended)
      .toBe("stopped")
    expect(Fp.gunner(running(), inp(1, { unit(1) }, { suspect = { speed = 30, length = 4.6, width = 1.9 } })).ended)
      .toBe("too fast")
    expect(Fp.gunner(running(), inp(1, { unit(1) }, { free = false })).ended).toBe("hold fire")
    -- between the start and the abort speed a pass in progress carries on
    expect(Fp.gunner(running(), inp(1, { unit(1) }, { suspect = { speed = 26, length = 4.6, width = 1.9 } })).ended)
      .toBeNil()
  end)

  it("starts over on reset", function()
    local gs = Fp.newGunner()
    Fp.gunner(gs, inp(0, { unit(1) }))
    Fp.resetGunner(gs)
    local st = Fp.gunnerStatus(gs)
    expect(st.id).toBeNil()
    expect(st.passes).toBe(0)
  end)
end)

describe("firepos: the way on foot round the car", function()
  local function pathLen(from, path)
    local l, p = 0, from
    for _, q in ipairs(path) do
      l, p = l + math.sqrt((q.x - p.x) ^ 2 + (q.y - p.y) ^ 2), q
    end
    return l
  end
  local function clearOfBody(from, path, c)
    local p = from
    for _, q in ipairs(path) do
      if Fp.segmentHits(p, q, { center = c.center, dir = c.dir, length = c.length, width = c.width }, 0.2) then
        return false
      end
      p = q
    end
    return true
  end

  it("goes straight when the car is not in the way", function()
    local path, len = Fp.route(at(1, 2), at(-2, 2), car())
    expect(#path).toBe(1)
    expect(path[1].x).toBe(-2)
    expect(len).toBeNear(3, 1e-9)
  end)

  it("walks round the nose from the driver's door to cover on the far side", function()
    local c = car()
    local door = Fp.cover(c, at(30, 0), "driver").pos          -- standing in the open driver's door
    local cover = Fp.cover(c, at(4, 15), "driver").pos         -- suspect on the left: cover on the right
    local path, len = Fp.route(door, cover, c)
    expect(#path).toBe(3)
    expect(path[1].x > 2.5 and path[1].y > 1).toBe(true)       -- front left corner
    expect(path[2].x > 2.5 and path[2].y < -1).toBe(true)      -- front right corner
    expect(path[3].x).toBeNear(cover.x, 1e-9)
    expect(len).toBeNear(pathLen(door, path), 1e-9)
    expect(clearOfBody(door, path, c)).toBe(true)
  end)

  it("takes the tail when that is shorter, and works for a turned car", function()
    local c = car({ dir = { x = 0, y = 1 }, center = { x = 50, y = 20, z = 0 } })
    -- heading north: its left is west (-x). From the left rear to the right rear.
    local from, to = { x = 48.4, y = 18.5 }, { x = 51.6, y = 18.5 }
    local path = Fp.route(from, to, c)
    expect(#path).toBe(3)
    expect(path[1].y < 17.5 and path[2].y < 17.5).toBe(true)
    expect(clearOfBody(from, path, c)).toBe(true)
  end)
end)
