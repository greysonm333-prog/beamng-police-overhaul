-- pog_spike_paint_plan: pure helpers for the painted-in bullet hole spike (no engine calls).
-- Unit-tested in tests/spec/paint_plan_spec.lua.
--
-- The spike bakes stamps into a car's paint with the game's livery engine. A stamp lands where the
-- centre ray of a camera meets the body, so every stamp here is a camera shift: { x, z } metres
-- along the camera's own right and up axes, away from where the real camera looks.

local M = {}

-- Layer type and blend mode numbers of the livery engine (editor/api/dynamicDecals.lua, 0.40.6).
M.LAYER_DECAL = 0
M.LAYER_FILL = 1
M.LAYER_TEXTURE_FILL = 2
M.BLEND_NORMAL = 1
M.OWN_COLOR_PALETTE_ID = 0        -- palette map 0 = the layer shows its own colour (ui/liveries/paint.lua)
M.SETTING_USE_MOUSE_POS = 4       -- bit.lshift(1, 2): cursor follows the mouse instead of the screen centre
M.BAKE_OK = 0
M.BAKE_TEXTURE_MISSING = 16       -- bit.lshift(1, 4)

M.CAMERA_MIN_M = 1.2              -- the camera must stand this far from the car's centre at least
M.CAMERA_MAX_M = 8.0
M.CAMERA_MAX_OFF_SIDE_DEG = 35    -- and look at the side this squarely

local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
local function cross(a, b)
  return { x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x }
end
local function len(a) return math.sqrt(dot(a, a)) end

--- Is the camera beside the car, looking at its side? Returns ok, { distanceM, offSideDeg, side }.
-- side = "left" or "right" (the car's own left/right). All vectors are world space.
function M.cameraCheck(camPos, camForward, vehPos, vehDir, vehUp)
  local sideAxis = cross(vehDir, vehUp)             -- points to the car's right
  local l = len(sideAxis)
  if l < 1e-6 or len(camForward) < 1e-6 then
    return false, { reason = "degenerate vectors" }
  end
  local c = dot(camForward, sideAxis) / (l * len(camForward))
  local offSide = math.deg(math.acos(math.min(1, math.abs(c))))
  local d = len({ x = camPos.x - vehPos.x, y = camPos.y - vehPos.y, z = camPos.z - vehPos.z })
  local info = { distanceM = d, offSideDeg = offSide, side = c > 0 and "left" or "right" }
  if d < M.CAMERA_MIN_M or d > M.CAMERA_MAX_M then
    info.reason = string.format("camera is %.1f m from the car (want %.1f to %.1f m)", d, M.CAMERA_MIN_M,
      M.CAMERA_MAX_M)
    return false, info
  end
  if offSide > M.CAMERA_MAX_OFF_SIDE_DEG then
    info.reason = string.format("camera looks %.0f deg away from square-on to the car's side (max %d)",
      offSide, M.CAMERA_MAX_OFF_SIDE_DEG)
    return false, info
  end
  return true, info
end

--- Which of three camera-matrix axes is the view direction? axes = { {x,y,z}, {x,y,z}, {x,y,z} } in world
-- space (the matrix's local X, Y, Z), forward = the known view direction. Returns
-- { forward = index, right = index, up = index, rightSign = +-1, upSign = +-1 } or nil.
-- Up is the remaining axis closest to world up; right is the last one. Signs make right x forward = up
-- irrelevant here: the stamps only need two in-plane axes and a consistent "up".
function M.cameraAxes(axes, forward)
  local best, bestDot = nil, 0.9
  for i = 1, 3 do
    local d = dot(axes[i], forward) / math.max(1e-9, len(axes[i]) * len(forward))
    if d > bestDot then best, bestDot = i, d end
  end
  if not best then return nil end
  local rest = {}
  for i = 1, 3 do
    if i ~= best then rest[#rest + 1] = i end
  end
  local a, b = rest[1], rest[2]
  local up, right = a, b
  if math.abs(axes[b].z) > math.abs(axes[a].z) then up, right = b, a end
  return {
    forward = best, right = right, up = up,
    upSign = axes[up].z >= 0 and 1 or -1,
    rightSign = 1,
  }
end

--- Deterministic random numbers in [0, 1) (so two runs stamp the same pattern).
function M.rng(seed)
  local state = seed or 1
  return function()
    state = (state * 1103515245 + 12345) % 2147483648
    return state / 2147483648
  end
end

--- Stamps of the size calibration row: one per scale, spaced apart along the camera's right axis.
function M.scaleRow(scales, spacingM, z)
  local out = {}
  local n = #scales
  for i, s in ipairs(scales) do
    out[#out + 1] = { x = (i - (n + 1) / 2) * spacingM, z = z, scale = s, label = "scale " .. tostring(s) }
  end
  return out
end

--- Random stamps in a box centred on (cx, cz): { x, z, rotation (rad), variant (1..variants) }.
function M.cluster(count, cx, cz, halfW, halfH, seed, variants)
  local rnd = M.rng(seed)
  local out = {}
  for i = 1, count do
    out[i] = {
      x = cx + (rnd() * 2 - 1) * halfW,
      z = cz + (rnd() * 2 - 1) * halfH,
      rotation = rnd() * 2 * math.pi,
      variant = 1 + math.floor(rnd() * (variants or 1)),
    }
  end
  return out
end

--- Pick the paint material(s) the stamps go on, the way the vanilla livery tool does
-- (editor/api/dynamicDecals.lua setVehicleMaterialJob). names = { [index] = materialName } from the shape,
-- jbeam = model name, partMaterials = the paint_design part's dynDecalMaterials list or nil.
-- Returns { indices = { ... }, how = "part" | "model" | "main" | "body" | "none" }.
function M.pickMaterials(names, jbeam, partMaterials)
  local keys = {}
  for k in pairs(names or {}) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  if type(partMaterials) == "table" and #partMaterials > 0 then
    local wanted, indices = {}, {}
    for _, m in ipairs(partMaterials) do wanted[m] = true end
    for _, k in ipairs(keys) do
      if wanted[names[k]] then indices[#indices + 1] = k end
    end
    if #indices > 0 then return { indices = indices, how = "part" } end
  end
  local main, body
  for _, k in ipairs(keys) do
    local name = tostring(names[k])
    if name == jbeam then return { indices = { k }, how = "model" } end
    if not main and name:sub(-4) == "main" then main = k end
    if not body and name:sub(-4) == "body" then body = k end
  end
  if main then return { indices = { main }, how = "main" } end
  if body then return { indices = { body }, how = "body" } end
  return { indices = {}, how = "none" }
end

--- The skin name of a paint_design part ("roamer_skin_sheriff" on a roamer -> "sheriff"), or nil.
function M.skinOfPart(partName, jbeam)
  if type(partName) ~= "string" or partName == "" or type(jbeam) ~= "string" then return nil end
  local prefix = jbeam .. "_skin_"
  if partName:sub(1, #prefix) ~= prefix then return nil end
  return partName:sub(#prefix + 1)
end

--- mean, p95, max and count of a list of numbers (all 0 for an empty list).
function M.stats(values)
  local n = #values
  if n == 0 then return { count = 0, mean = 0, p95 = 0, max = 0, total = 0 } end
  local sorted, sum = {}, 0
  for i, v in ipairs(values) do
    sorted[i] = v
    sum = sum + v
  end
  table.sort(sorted)
  return {
    count = n, mean = sum / n, total = sum, max = sorted[n],
    p95 = sorted[math.max(1, math.ceil(n * 0.95))],
  }
end

--- A short unique layer id (the engine keys bake results by it).
function M.uid(prefix, n)
  return string.format("pog%s%05d", prefix or "", n or 0)
end

--- The bake status as a number. The game answers status = { code = n } (in-game run 2026-12-10); a plain
-- number is taken as is. nil when there is no code.
function M.bakeCode(status)
  if type(status) == "table" then status = status.code end
  return type(status) == "number" and status or nil
end

--- Names and bit values of a bake status (number or { code }), for the report.
function M.bakeStatusText(status)
  local code = M.bakeCode(status)
  if code == nil then return tostring(status) end
  status = code
  if status == 0 then return "ok" end
  local names = { [1] = "warning", [2] = "error", [4] = "layer stack type", [8] = "layer type",
    [16] = "texture file missing", [32] = "font file missing" }
  local parts = {}
  local bitValue = 1
  local rest = status
  while rest > 0 do
    if rest % 2 == 1 then parts[#parts + 1] = names[bitValue] or ("bit " .. bitValue) end
    rest = math.floor(rest / 2)
    bitValue = bitValue * 2
  end
  return table.concat(parts, ", ")
end

return M
