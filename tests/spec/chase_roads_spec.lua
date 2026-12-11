local R = require("modfile")("lua/ge/extensions/pog/chase/roads.lua")
local Rng = require("modfile")("lua/ge/extensions/pog/core/rng.lua")

local function graph()
  return {
    a = { pos = { x = 0, y = 0, z = 1 }, links = { b = { speedLimit = 25, drivability = 1 } } },
    b = { pos = { x = 200, y = 0, z = 1 }, links = { a = { speedLimit = 25, drivability = 1 },
      c = { drivability = 0.2 } } },
    c = { pos = { x = 200, y = 200, z = 1 }, links = { b = { drivability = 0.2 } } },
    d = { pos = { x = -200, y = 0, z = 1 }, links = { e = { oneWay = true, inNode = "e", drivability = 1 } } },
    e = { pos = { x = -260, y = 0, z = 1 }, links = { d = { oneWay = true, inNode = "e", drivability = 1 } } },
    broken = { pos = { x = 0 / 0, y = 0, z = 0 }, links = {} },
  }
end

local function built()
  local idx = R.newIndex()
  while not R.indexStep(idx, graph(), 2) do end
  return idx
end

describe("road index", function()
  it("copies nodes in steps and skips nodes without a usable position", function()
    local nodes = graph()
    local idx = R.newIndex()
    expect(R.indexStep(idx, nodes, 2)).toBe(false)
    expect(#idx.list >= 1 and #idx.list <= 2).toBe(true) -- 2 visited ("broken" may be one)
    while not R.indexStep(idx, nodes, 2) do end
    expect(#idx.list).toBe(5)
    expect(idx.byName.broken).toBe(nil)
  end)

  it("reads speed limits in either direction and falls back to the default", function()
    local idx = built()
    expect(R.speedLimit(idx, "a", "b")).toBe(25)
    expect(R.speedLimit(idx, "b", "a")).toBe(25)
    expect(R.speedLimit(idx, "b", "c")).toBe(R.DEFAULT_LIMIT)
    expect(R.speedLimit(idx, "x", "y", 12)).toBe(12)
  end)

  -- The game keeps each link on one side only: at the end of loading, map.lua's convertToSingleSided()
  -- leaves an edge in the links of its outNode alone, under the name of its inNode (0.40.6). Read as it
  -- stands, every road can be followed in one direction only. (In game: "no race corridor (noRoute)" for
  -- a unit right behind the suspect on the same road, 8482 nodes with 9227 links in Greyson's log.)
  it("fills in the other side of links the game stores on one side only", function()
    local nodes = {
      n1 = { pos = { x = 0, y = 0, z = 0 }, links = {} },
      n2 = { pos = { x = 50, y = 0, z = 0 }, links = { n1 = { inNode = "n1", outNode = "n2", speedLimit = 30,
        drivability = 1 } } },
      n3 = { pos = { x = 100, y = 0, z = 0 }, links = { n2 = { inNode = "n2", outNode = "n3", oneWay = true,
        drivability = 1, lanes = "-+" } } },
    }
    local idx = R.newIndex()
    while not R.indexStep(idx, nodes, 2) do end
    local function to(name)
      local out = {}
      for _, l in ipairs(idx.byName[name].links) do out[#out + 1] = l.to end
      table.sort(out)
      return table.concat(out, ",")
    end
    expect(to("n1")).toBe("n2")
    expect(to("n2")).toBe("n1,n3")
    expect(to("n3")).toBe("n2")
    -- the mirrored side carries the same road: its speed limit, its direction
    expect(idx.byName.n1.links[1].speedLimit).toBe(30)
    local forward
    for _, l in ipairs(idx.byName.n2.links) do
      if l.to == "n3" then forward = l end
    end
    expect(forward.oneWay).toBe(true)
    expect(forward.inNode).toBe("n2")
    expect(idx.edges).toBe(2)
    -- counted for the log: one road marked one-way, and it has lanes both ways
    expect(idx.oneWay).toBe(1)
    expect(idx.oneWayBothLanes).toBe(1)
    expect(forward.lanes).toBe("-+")
  end)

  it("leaves a graph alone that has both sides already", function()
    local idx = built()
    expect(#idx.byName.a.links).toBe(1)
    expect(#idx.byName.b.links).toBe(2)
    expect(#idx.byName.d.links).toBe(1)
  end)

  it("treats a missing graph as an empty, finished index", function()
    local idx = R.newIndex()
    expect(R.indexStep(idx, nil)).toBe(true)
    expect(select(2, R.sampleSpawn(idx, { x = 0, y = 0 }, 1, 2, Rng.new(1)))).toBe("no road graph")
  end)
end)

describe("spawn spots", function()
  it("only picks paved nodes in the ring, facing along a link, one-way roads the right way", function()
    local idx = built()
    local rng = Rng.new(7)
    for _ = 1, 50 do
      local spot = R.sampleSpawn(idx, { x = 0, y = 0 }, 150, 300, rng)
      expect(spot ~= nil).toBe(true)
      expect(spot.node == "b" or spot.node == "e").toBe(true) -- c is a dirt track, d only leads into e
      if spot.node == "b" then
        expect(spot.toward).toBe("a")
        expect(spot.dir.x).toBe(-1)
      else
        expect(spot.toward).toBe("d")
        expect(spot.dir.x).toBe(1)
      end
    end
  end)

  it("lets the caller veto spots and reports why nothing was found", function()
    local idx = built()
    local spot, why = R.sampleSpawn(idx, { x = 0, y = 0 }, 150, 300, Rng.new(3), function() return false end)
    expect(spot).toBe(nil)
    expect(why).toBe("no acceptable spot")
    expect(select(2, R.sampleSpawn(idx, { x = 5000, y = 0 }, 10, 20, Rng.new(3)))).toBe("no road in range")
  end)
end)

describe("off-road distance", function()
  it("measures from the road edge along the segment, zero on the road", function()
    local idx = built() -- a (0,0) - b (200,0), radius 4 (default)
    expect(R.offRoadDistance(idx, "a", "b", { x = 100, y = 3 })).toBe(0)
    expect(R.offRoadDistance(idx, "a", "b", { x = 100, y = -14 })).toBeNear(10, 1e-9)
    expect(R.offRoadDistance(idx, "a", "b", { x = -10, y = 0 })).toBeNear(6, 1e-9) -- past the end: to node a
    expect(R.offRoadDistance(idx, "a", nil, { x = 0, y = 9 })).toBeNear(5, 1e-9)
    expect(R.offRoadDistance(idx, "zz", "b", { x = 0, y = 0 })).toBeNil()
  end)

  it("interpolates the road width between nodes", function()
    local idx = R.newIndex()
    R.indexStep(idx, { p = { pos = { x = 0, y = 0, z = 0 }, radius = 2, links = {} },
      q = { pos = { x = 100, y = 0, z = 0 }, radius = 10, links = {} } })
    expect(R.offRoadDistance(idx, "p", "q", { x = 50, y = 10 })).toBeNear(4, 1e-9)
  end)
end)
