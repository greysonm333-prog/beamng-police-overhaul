-- pog_lib/walker_steer: where a figure on foot walks next. Pure logic, no engine calls.
--
-- An officer who steps out of his car gets an order: points to walk through, a point to face when he is
-- there, and whether to crouch. Each frame `step` says which way to walk and how hard, or that he has
-- arrived. Used by the vehicle extension pog_walker (the game's walking figure, vehicle "unicycle").
--
--   local W = require("pog_lib/walker_steer")
--   local st = W.new()
--   W.order(st, { points = { {x, y}, ... }, face = {x, y}, crouch = true, sprint = 0.6, seq = 3 })
--   local out = W.step(st, pos)   -- { walk = {x, y} unit or nil, input 0..1, look = {x, y} unit or nil,
--                                 --   arrived (true on the frame he gets there), there }

local M = {}

M.PASS_M = 0.45        -- m: a point on the way counts as reached within this
M.ARRIVE_M = 0.3       -- m: the last point counts as reached within this
M.LEAVE_M = 0.8        -- m: pushed this far off his spot, he walks back to it
M.SLOW_M = 1.5         -- m from the last point: from here he slows down, so he does not overshoot
M.MIN_INPUT = 0.35     -- the slowest walk input (below it the figure hardly moves)

local function unit(dx, dy)
  local l = math.sqrt(dx * dx + dy * dy)
  if l < 1e-6 then return nil end
  return { x = dx / l, y = dy / l }, l
end

--- A new walker state.
function M.new()
  return { points = {}, i = 1, face = nil, crouch = false, sprint = 0, seq = 0, there = false }
end

--- A new order. order = { points = { {x, y}, ... } (in walking order; none: stay), face = {x, y} (a point
-- to look at once there), crouch, sprint (0 walk .. 1 run), seq }. Returns false for an order without a
-- usable point list.
function M.order(st, order)
  if type(order) ~= "table" then return false end
  local points = {}
  for _, p in ipairs(type(order.points) == "table" and order.points or {}) do
    if type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" then
      points[#points + 1] = { x = p.x, y = p.y }
    end
  end
  st.points, st.i, st.there = points, 1, #points == 0
  st.face = (type(order.face) == "table" and type(order.face.x) == "number" and type(order.face.y) == "number")
    and { x = order.face.x, y = order.face.y } or nil
  st.crouch = order.crouch == true
  st.sprint = math.max(0, math.min(1, tonumber(order.sprint) or 0))
  st.seq = tonumber(order.seq) or (st.seq + 1)
  return true
end

--- Look at another point from where he stands (the suspect moved).
function M.face(st, point)
  if type(point) == "table" and type(point.x) == "number" and type(point.y) == "number" then
    st.face = { x = point.x, y = point.y }
  end
end

--- One frame. pos = {x, y}. Returns { walk (unit direction or nil: stand), input (0..1), look (unit
-- direction to face, or nil: keep), arrived (true on the frame the last point is reached), there }.
function M.step(st, pos)
  local out = { there = st.there, arrived = false, input = 0 }
  local last = st.points[#st.points]
  if st.there and last then
    local _, off = unit(last.x - pos.x, last.y - pos.y)
    if off and off > M.LEAVE_M then st.there, st.i = false, #st.points end -- pushed off his spot
  end
  if not st.there then
    while st.i < #st.points do -- points on the way
      local p = st.points[st.i]
      local _, d = unit(p.x - pos.x, p.y - pos.y)
      if d and d > M.PASS_M then break end
      st.i = st.i + 1
    end
    local p = st.points[st.i]
    local dir, d = unit(p.x - pos.x, p.y - pos.y)
    local final = st.i == #st.points
    if final and (not dir or d <= M.ARRIVE_M) then
      st.there, out.arrived = true, true
    else
      out.walk = dir
      out.input = (final and d < M.SLOW_M) and math.max(M.MIN_INPUT, d / M.SLOW_M) or 1
      out.look = dir
    end
  end
  out.there = st.there
  if st.there and st.face then
    out.look = unit(st.face.x - pos.x, st.face.y - pos.y)
  end
  return out
end

return M
