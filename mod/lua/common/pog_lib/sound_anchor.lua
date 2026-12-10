--- Which car node a sound is played at, so it comes from where it happened (pure, unit-tested).
--
-- Greyson 2026-12-10: "all volume for all guns every time they are fired should originate from point of firing.
-- impact noises should originate from point of impact." A car's sound source (obj:createSFXSource) is fixed to
-- one node when it is made, and our sources are pooled, so a sound cannot go to any node: it goes to the nearest
-- of a few anchors, the car's reference node and its eight corners (the node furthest out toward each corner of
-- the car), at most a metre or so from any point on the body. Sources are pooled per anchor.
--
--   local anchors = SA.pick(nodes, refCid)        -- nodes = { { cid, x, y, z } } in the car's frame
--   local cid = SA.nearest(anchors, posOf, worldPos) -- posOf(cid) -> current world position
local M = {}

local CORNERS = {}
for _, sx in ipairs({ -1, 1 }) do
  for _, sy in ipairs({ -1, 1 }) do
    for _, sz in ipairs({ -1, 1 }) do CORNERS[#CORNERS + 1] = { sx, sy, sz } end
  end
end

--- Anchor node ids: refCid first, then the node furthest toward each of the 8 corners (no repeats).
function M.pick(nodes, refCid)
  local out, seen = { refCid }, { [refCid] = true }
  for _, c in ipairs(CORNERS) do
    local best, bestCid = -math.huge, nil
    for _, n in ipairs(nodes) do
      local d = c[1] * n.x + c[2] * n.y + c[3] * n.z
      if d > best then best, bestCid = d, n.cid end
    end
    if bestCid ~= nil and not seen[bestCid] then
      seen[bestCid] = true
      out[#out + 1] = bestCid
    end
  end
  return out
end

--- The anchor nearest `pos` (world), by their current positions; the first anchor when that cannot be told.
function M.nearest(anchors, posOf, pos)
  if not pos then return anchors[1] end
  local best, bestCid = math.huge, anchors[1]
  for _, cid in ipairs(anchors) do
    local p = posOf(cid)
    if p then
      local dx, dy, dz = p.x - pos.x, p.y - pos.y, p.z - pos.z
      local d = dx * dx + dy * dy + dz * dz
      if d < best then best, bestCid = d, cid end
    end
  end
  return bestCid
end

return M
