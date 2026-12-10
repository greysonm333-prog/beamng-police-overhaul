-- pog_lib/sound_anchor: the car node a sound is played at, so it comes from where it happened
-- (Greyson 2026-12-10: gunshots from the point of firing, impacts from the point of impact).
local SA = require("pog_lib/sound_anchor")

-- a box-shaped car: 8 corners, a centre node and some inner nodes
local function car()
  local nodes = { { cid = 0, x = 0, y = 0, z = 0.6 } }
  local id = 1
  for _, x in ipairs({ -0.9, 0.9 }) do
    for _, y in ipairs({ -2.2, 2.2 }) do
      for _, z in ipairs({ 0.2, 1.4 }) do
        nodes[#nodes + 1] = { cid = id, x = x, y = y, z = z }
        id = id + 1
      end
    end
  end
  for i = 1, 20 do nodes[#nodes + 1] = { cid = 100 + i, x = 0.3, y = -1 + i * 0.1, z = 0.8 } end
  return nodes
end

describe("sound anchors", function()
  it("picks the car's corners plus the reference node", function()
    local anchors = SA.pick(car(), 0)
    expect(#anchors).toBe(9)
    local set = {}
    for _, cid in ipairs(anchors) do set[cid] = true end
    expect(set[0]).toBe(true)
    for cid = 1, 8 do expect(set[cid]).toBe(true) end
  end)

  it("plays at the anchor nearest the point", function()
    local nodes = car()
    local pos = {}
    for _, n in ipairs(nodes) do pos[n.cid] = { x = n.x + 100, y = n.y + 50, z = n.z } end
    local anchors = SA.pick(nodes, 0)
    local function posOf(cid) return pos[cid] end
    -- front right top corner (x 0.9, y 2.2, z 1.4) is cid 8
    expect(SA.nearest(anchors, posOf, { x = 101.2, y = 52.5, z = 1.5 })).toBe(8)
    expect(SA.nearest(anchors, posOf, { x = 100, y = 50, z = 0.7 })).toBe(0)
  end)

  it("falls back to the reference node without nodes or a point", function()
    expect(SA.pick({}, 7)[1]).toBe(7)
    expect(SA.nearest({ 7 }, function() return nil end, { x = 0, y = 0, z = 0 })).toBe(7)
    expect(SA.nearest({ 3, 7 }, function() return { x = 0, y = 0, z = 0 } end, nil)).toBe(3)
  end)
end)
