-- pog_chase_pit: when a PIT is realistic, and from which side.
local P = require("modfile")("lua/ge/extensions/pog/chase/pit.lua")

-- A serious chase at 15 m/s (~34 mph) on an open road, the unit right behind, a backup close.
local function inp(over)
  local base = {
    t = 100, enabled = true, heatLevel = 3, pursuitAge = 90, violent = false, suspectSpeed = 15,
    suspect = { length = 4.6, width = 1.9 }, suspectYawRate = 0, lateral = 0.2,
    roomLeft = nil, roomRight = nil, bystanders = 0, backupDist = 60,
    boxActive = false, containActive = false, activeSide = nil,
  }
  for k, v in pairs(over or {}) do
    if v == "nil" then base[k] = nil else base[k] = v end
  end
  return base
end

describe("pog_chase_pit", function()
  describe("when a PIT is allowed", function()
    it("allows it in a serious chase at moderate speed, with room and a backup close", function()
      local a = P.assess(P.new(), inp())
      expect(a.allowed).toBe(true)
      expect(a.level).toBe("standard")
      expect(a.maxSpeed).toBeNear(40.3, 1e-9) -- 90 mph (Greyson, 2026-12-09: "allow pitting up to 90 mph")
      expect(a.why).toBeNil()
    end)

    it("refuses when it is switched off or a box is being built", function()
      expect(P.assess(P.new(), inp({ enabled = false })).why).toBe("disabled")
      expect(P.assess(P.new(), inp({ boxActive = true })).why).toBe("boxing")
      expect(P.assess(P.new(), inp({ containActive = true })).why).toBe("boxing")
    end)

    it("refuses above the speed its justification allows, and at a crawl", function()
      expect(P.assess(P.new(), inp({ suspectSpeed = 41 })).why).toBe("too fast")
      expect(P.assess(P.new(), inp({ suspectSpeed = 6 })).why).toBe("too slow")
      expect(P.assess(P.new(), inp({ suspectSpeed = 38 })).allowed).toBe(true) -- 85 mph
    end)

    it("goes faster against a suspect who has been shooting (deadly force is justified)", function()
      local a = P.assess(P.new(), inp({ violent = true, suspectSpeed = 43 }))
      expect(a.allowed).toBe(true)
      expect(a.level).toBe("forced")
      expect(a.maxSpeed).toBeNear(45, 1e-9)
      expect(P.assess(P.new(), inp({ violent = true, suspectSpeed = 46 })).why).toBe("too fast")
    end)

    it("refuses with bystanders close, shooting suspect or not", function()
      expect(P.assess(P.new(), inp({ bystanders = 1 })).why).toBe("bystanders")
      expect(P.assess(P.new(), inp({ bystanders = 2, violent = true })).why).toBe("bystanders")
    end)

    it("refuses on a vehicle too big to spin with a patrol car", function()
      expect(P.assess(P.new(), inp({ suspect = { length = 9.5, width = 2.5 } })).why).toBe("too big")
      expect(P.assess(P.new(), inp({ suspect = { length = 5.6, width = 2.1 } })).allowed).toBe(true)
    end)

    it("waits while the suspect is weaving or turning", function()
      expect(P.assess(P.new(), inp({ suspectYawRate = 0.3 })).why).toBe("swerving")
      expect(P.assess(P.new(), inp({ suspectYawRate = -0.3 })).why).toBe("swerving")
      expect(P.assess(P.new(), inp({ suspectYawRate = 0.1 })).allowed).toBe(true)
    end)

    it("wants a second unit close enough to pin the car, unless the chase has gone on long", function()
      expect(P.assess(P.new(), inp({ backupDist = "nil" })).why).toBe("no backup")
      expect(P.assess(P.new(), inp({ backupDist = 400 })).why).toBe("no backup")
      expect(P.assess(P.new(), inp({ backupDist = "nil", pursuitAge = 130 })).allowed).toBe(true)
      expect(P.assess(P.new(), inp({ backupDist = "nil", violent = true })).allowed).toBe(true)
      expect(P.assess(P.new(), inp({ backupDist = "nil", needsBackup = false })).allowed).toBe(true)
    end)
  end)

  describe("the side", function()
    it("is the side with room for the patrol car and the spin", function()
      local a = P.assess(P.new(), inp({ roomRight = 2.0 }))
      expect(a.allowed).toBe(true)
      expect(a.side).toBe("left")
      a = P.assess(P.new(), inp({ roomLeft = 3.0, lateral = 1.5 }))
      expect(a.side).toBe("right")
      a = P.assess(P.new(), inp({ roomLeft = 3.0, roomRight = 2.0 }))
      expect(a.allowed).toBe(false)
      expect(a.why).toBe("no room")
    end)

    it("is the side the unit is already on when both are open", function()
      expect(P.assess(P.new(), inp({ lateral = 1.5 })).side).toBe("left")
      expect(P.assess(P.new(), inp({ lateral = -1.5 })).side).toBe("right")
      expect(P.assess(P.new(), inp({ lateral = 1.5, roomLeft = 6, roomRight = 6 })).side).toBe("left")
    end)

    it("is the right for a unit straight behind: the car spins to the roadside, not into oncoming traffic",
      function()
        expect(P.assess(P.new(), inp({ lateral = 0.2 })).side).toBe("right")
        expect(P.assess(P.new(), inp({ lateral = -0.4 })).side).toBe("right")
        expect(P.assess(P.new({ preferLeft = 1 }), inp({ lateral = 0.2 })).side).toBe("left")
      end)
  end)

  describe("while a PIT is running", function()
    it("keeps its side and ignores what the push itself causes", function()
      local a = P.assess(P.new(), inp({ activeSide = "left", lateral = -0.5, suspectYawRate = 0.9,
        backupDist = "nil", suspectSpeed = 7 }))
      expect(a.allowed).toBe(true)
      expect(a.side).toBe("left")
    end)

    it("is called off when a wall comes up on its side or bystanders come close", function()
      expect(P.assess(P.new(), inp({ activeSide = "left", roomLeft = 2 })).why).toBe("no room")
      expect(P.assess(P.new(), inp({ activeSide = "left", roomRight = 2 })).allowed).toBe(true)
      expect(P.assess(P.new(), inp({ activeSide = "right", bystanders = 1 })).why).toBe("bystanders")
    end)

    it("a push under way stops only for a car in the close zone, not one further on", function()
      local a = P.assess(P.new(), inp({ activeSide = "right", bystanders = 1, bystandersClose = 0 }))
      expect(a.allowed).toBe(true)
      expect(P.assess(P.new(), inp({ activeSide = "right", bystanders = 1, bystandersClose = 1 })).why)
        .toBe("bystanders")
      expect(P.assess(P.new(), inp({ bystanders = 1, bystandersClose = 0 })).why).toBe("bystanders")
    end)
  end)

  describe("measuring", function()
    -- A wall along the road: every point with y >= wallY (left of a car heading +x) is solid.
    local function wallCast(wallY)
      return function(from, to)
        if (from.y < wallY) == (to.y < wallY) then return nil end
        local f = (wallY - from.y) / (to.y - from.y)
        return f * math.sqrt((to.x - from.x) ^ 2 + (to.y - from.y) ^ 2)
      end
    end
    local pose = { pos = { x = 0, y = 0, z = 0 }, dir = { x = 1, y = 0 }, vel = { x = 15, y = 0 } }

    it("finds the room beside the suspect's body on each side", function()
      local left, right = P.sideRooms(wallCast(4.0), pose, { length = 4.6, width = 1.9 })
      expect(left).toBeNear(4.0 - 0.95, 1e-6)
      expect(right).toBeNil()
    end)

    it("looks ahead along its way, where the spin will happen", function()
      -- A building corner that starts 20 m ahead on the right.
      local function cast(from, to)
        if from.x < 15 then return nil end
        if to.y > -3 then return nil end
        return (from.y + 3) / (from.y - to.y) * math.abs(from.y - to.y)
      end
      local left, right = P.sideRooms(cast, pose, { length = 4.6, width = 1.9 })
      expect(left).toBeNil()
      expect(right).toBeNear(3 - 0.95, 1e-6)
    end)

    it("counts the vehicles a spinning car could reach", function()
      local n = P.bystanders(pose, {
        { x = 30, y = 3 },     -- ahead in the next lane: in the way
        { x = -40, y = 0 },    -- far behind: no
        { x = 20, y = 30 },    -- a parking lot away: no
        { x = 90, y = 0 },     -- far ahead: no
        { x = -8, y = -3 },    -- just behind, next lane: in the way
      })
      expect(n).toBe(2)
    end)

    it("loose counts only cars in his lane or the next one, about a second ahead (Greyson: loosen it)", function()
      local fast = { pos = { x = 0, y = 0, z = 0 }, dir = { x = 1, y = 0 }, vel = { x = 40, y = 0 } } -- 90 mph
      local cars = {
        { x = 100, y = 0 },  -- 2.5 s ahead in his lane: strict only
        { x = 30, y = 7.2 }, -- two lanes over (or oncoming): strict only
        { x = 30, y = 3.6 }, -- next lane, under a second ahead: both
        { x = -10, y = 0 },  -- 10 m behind: strict only
      }
      expect(P.bystanders(fast, cars, P.ZONES.strict)).toBe(4)
      expect(P.bystanders(fast, cars, P.ZONES.loose)).toBe(1)
      expect(P.bystanders(fast, cars, P.ZONES.push)).toBe(0) -- 0.75 s ahead: not in the push zone (0.5 s)
      expect(P.bystanders(fast, { { x = 15, y = 3.6 } }, P.ZONES.push)).toBe(1)
    end)
  end)

  describe("contact log", function()
    -- The suspect drives +x at 22 m/s, centre at the origin; the unit's nose is on its left rear quarter.
    local function suspect(dirDeg)
      local a = math.rad(dirDeg or 0)
      return { center = { x = 0, y = 0 }, dir = { x = math.cos(a), y = math.sin(a) }, vel = { x = 22, y = 0 },
        length = 4.6, width = 1.9 }
    end

    it("records speed, nose angle, push and place at the first touch, then how the suspect turned", function()
      local cs = P.contactNew()
      local a = math.rad(-10) -- nose turned 10 deg to the right, into the suspect on its right
      local far = P.contactTrack(cs, { t = 0, active = true, unitNose = { x = -1.5, y = 3 },
        unitDir = { x = math.cos(a), y = math.sin(a) }, unitVel = { x = 23, y = -1.5 }, suspect = suspect() })
      expect(far).toBeNil()
      expect(cs.rec).toBeNil() -- 2 m off its side: no touch yet
      P.contactTrack(cs, { t = 0.1, active = true, unitNose = { x = -1.5, y = 1.1 },
        unitDir = { x = math.cos(a), y = math.sin(a) }, unitVel = { x = 23, y = -1.5 }, suspect = suspect() })
      local rec = cs.rec
      expect(rec.side).toBe("left")
      expect(rec.noseInDeg).toBeNear(10, 1e-6)
      expect(rec.intoMps).toBeNear(1.5, 1e-6)
      expect(rec.fromRearM).toBeNear(0.8, 1e-6)
      expect(rec.unitSpeed).toBeNear(math.sqrt(23 ^ 2 + 1.5 ^ 2), 1e-6)
      local done
      for i = 1, 25 do
        done = P.contactTrack(cs, { t = 0.1 + i * 0.1, active = i < 10, suspect = suspect(i * 6),
          suspectYawRate = i < 12 and 1.2 or 0.4 })
        if done then break end
      end
      expect(done ~= nil).toBe(true)
      expect(math.deg(done.yawPeak)).toBeNear(math.deg(1.2), 1e-6)
      expect(math.deg(done.turned)).toBeNear(150, 1e-6)
      expect(cs.count).toBe(1)
      expect(P.contactLine(done)).toBe("PIT contact: unit 52 mph, suspect 49 mph, nose 10 deg in, pushing 1.5 m/s "
        .. "sideways, 0.8 m from the rear bumper on the left; then yaw up to 69 deg/s, turned 150 deg in 2.5 s")
    end)

    it("records nothing without a PIT on", function()
      local cs = P.contactNew()
      P.contactTrack(cs, { t = 0, active = false, unitNose = { x = -1.5, y = 1 }, unitDir = { x = 1, y = 0 },
        unitVel = { x = 22, y = 0 }, suspect = suspect() })
      expect(cs.rec).toBeNil()
    end)
  end)

  describe("report", function()
    it("says for the log how a PIT ended: speeds, and how far the unit was from its place", function()
      expect(P.report("alignTimeout", 31.3, 33.5, { gapError = 2.44, lateralError = -1.26 })).toBe(
        "PIT ended (alignTimeout): unit 70 mph, suspect 75 mph, 2.4 m short of its place along, 1.3 m left of it")
      expect(P.report("spun", 20, 18, { gapError = -0.31, lateralError = 0.2 })).toBe(
        "PIT ended (spun): unit 45 mph, suspect 40 mph, 0.3 m past its place along, 0.2 m right of it")
    end)

    it("does without the driver's numbers when there are none", function()
      expect(P.report("too fast", 44.7, 46, nil)).toBe("PIT ended (too fast): unit 100 mph, suspect 103 mph")
    end)
  end)

  describe("status", function()
    it("reports the last assessment", function()
      local ps = P.new()
      P.assess(ps, inp({ bystanders = 1 }))
      local s = P.status(ps)
      expect(s.allowed).toBe(false)
      expect(s.why).toBe("bystanders")
      P.assess(ps, inp({ roomRight = 1 }))
      s = P.status(ps)
      expect(s.allowed).toBe(true)
      expect(s.side).toBe("left")
      expect(s.level).toBe("standard")
      P.reset(ps)
      expect(P.status(ps).allowed).toBeNil()
    end)
  end)
end)
