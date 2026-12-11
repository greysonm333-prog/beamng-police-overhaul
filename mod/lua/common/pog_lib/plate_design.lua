-- pog_lib/plate_design: POG street plate designs and the tinted plate cover. Pure logic, no engine calls.
--
-- Plates in 0.40.6 are drawn from a design file (*.sktemplate.json, "version": 3): per plate format
-- ("30-15" US 512x256, "52-11" EU wide 1024x196) a background, an emboss amount and a tree of
-- text / box / image nodes that the engine's Skia renderer paints into the car's plate material
-- (vanilla core/skiaTemplate.lua, core/licensePlateDesign.lua). core_vehicles.setPlateText(text, vehId,
-- designPath) switches a car to another design file. Read from the game's own level designs:
-- node keys name/type/text/font/fontSize/fontWeight/letterSpacing/fit/color/style/children/src, boxes
-- take roughness/metallic, colours "#rrggbb" and "#rrggbbaa" (an alpha colour appears in a vanilla
-- shadow; alpha on a box fill is unverified).
--
--   plate_design.DESIGNS            -- street designs: id -> { label, file, accent, field, image }
--   plate_design.design(id)         -- the design table for one street design (written to its file)
--   plate_design.path(id)           -- the design file path inside the mod
--   plate_design.COVERS             -- tinted covers: id -> { label, color, roughness }
--   plate_design.cover(design, id)  -- copy of a design with the cover painted over every format
--   plate_design.coverPath(base, id) -- user-folder file for a covered design
--   plate_design.levelPath(level)   -- vanilla's per-level default design path
--
-- The cover is a glossy smoked box over the whole plate, on top of whatever design the car uses,
-- so it also works on the level's own plates. Only "no plate" gives the police a reason to stop you
-- (Greyson, 2026-12-08); a cover does not.

local M = {}

M.DIR = "vehicles/common/licenseplates/pog/"
M.COVER_DIR = "settings/pog/plates/"
M.DEFAULT_PATH = "vehicles/common/licenseplates/default/licensePlate-default.sktemplate.json"
M.NORMAL_MAP = "vehicles/common/licenseplates/default/licenseplate-default_n.png" -- vanilla, used by WCUSA
M.MAX_TEXT = 8

local US = "30-15"
local EU = "52-11"
local US_SIZE = { 512, 256 }
local EU_SIZE = { 1024, 196 }

-- Street designs, laid out like Greyson's references (black Texas "QUIET" plate, 2026-12-08, and the
-- Corvette photo, 2026-12-09): a frame in the accent colour around a black field, a big star cut off at the
-- field's left edge, small spaced "TEXAS" with the state outline on top, tall plate text, small motto below,
-- and four mounting slots. `accent` colours the frame, star, outline and text; `image` names the PNG set.
M.DESIGNS = {
  lonestar = { label = "Lone Star white", file = "pog_lonestar", accent = "#f2f2f2", field = "#0b0b0b",
    image = "white" },
  blackout = { label = "Lone Star blackout", file = "pog_blackout", accent = "#3a3a3d", field = "#060606",
    image = "grey" },
  legacy = { label = "Lone Star yellow", file = "pog_legacy", accent = "#f2c230", field = "#0d0d0d",
    image = "yellow" },
}
M.DESIGN_ORDER = { "lonestar", "blackout", "legacy" }

-- Accent images written by tools/make_pog_meshes.py (STAR_SIZE / TEXAS_SIZE px), per colour set.
M.IMAGE_COLOURS = { white = "#f2f2f2", grey = "#3a3a3d", yellow = "#f2c230" }
M.STAR_SIZE = { 150, 228 }
M.TEXAS_SIZE = { 64, 64 }

function M.starImage(set) return M.DIR .. "pog_star_" .. set .. ".png" end
function M.texasImage(set) return M.DIR .. "pog_texas_" .. set .. ".png" end

-- Smoked covers: a dark glossy box over the plate. Alpha = how much of the plate it hides.
M.COVERS = {
  smoked = { label = "Smoked plate cover", color = "#0a0c0f", alpha = 0.55, roughness = 0.06 },
  dark = { label = "Dark smoked plate cover", color = "#050608", alpha = 0.8, roughness = 0.05 },
}
M.COVER_ORDER = { "smoked", "dark" }

local function copy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = copy(x) end
  return out
end

local function text(name, value, color, size, style, extra)
  local node = { name = name, type = "text", text = value, font = "plate", fontSize = size, color = color,
    fit = "shrink", letterSpacing = 2, style = style }
  for k, v in pairs(extra or {}) do node[k] = v end
  return node
end

local function root(children, style)
  local s = { alignItems = "center", justifyContent = "center" }
  for k, v in pairs(style or {}) do s[k] = v end
  return { name = "root", style = s, children = children }
end

local function format(size, background, children, rootStyle)
  return { size = size, background = background, emboss = 1, normal = size == US_SIZE and M.NORMAL_MAP or nil,
    root = root(children, rootStyle) }
end

local FRAME = 14 -- px of frame around the black field (US plate)

local function abs(left, top, width, height)
  return { position = "absolute", left = left, top = top, width = width, height = height }
end

local function box(name, color, style, radius)
  return { name = name, type = "box", color = color, radius = radius, style = style }
end

local function image(name, src, style)
  return { name = name, type = "image", src = src, style = style }
end

local function usFormat(def)
  local a, w, h = def.accent, US_SIZE[1], US_SIZE[2]
  local fieldW, fieldH = w - 2 * FRAME, h - 2 * FRAME
  local children = {
    box("field", def.field, abs(FRAME, FRAME, fieldW, fieldH), 10),
    image("star", M.starImage(def.image), abs(FRAME, FRAME, M.STAR_SIZE[1], M.STAR_SIZE[2])),
    text("state", "TEXAS", a, 34, abs(162, 22, 214, 36), { fontWeight = "bold", letterSpacing = 9 }),
    image("outline", M.texasImage(def.image), abs(436, 30, 44, 44)),
    text("plate", "{plate}", a, 156, abs(152, 66, 278, 144)),
    text("motto", "LONE STAR STATE", a, 17, abs(166, 214, 210, 20), { fontWeight = "bold", letterSpacing = 3 }),
  }
  for _, x in ipairs({ 112, 392 }) do -- mounting slots, frame colour, in the field
    children[#children + 1] = box("slotTop" .. x, a, abs(x, 22, 36, 9), 4)
    children[#children + 1] = box("slotBottom" .. x, a, abs(x, 225, 36, 9), 4)
  end
  return format(US_SIZE, a, children)
end

local function euFormat(def)
  local a, w, h, f = def.accent, EU_SIZE[1], EU_SIZE[2], 10
  local starH = h - 2 * f
  return format(EU_SIZE, a, {
    box("field", def.field, abs(f, f, w - 2 * f, h - 2 * f), 10),
    image("star", M.starImage(def.image), abs(f, f, math.floor(starH * M.STAR_SIZE[1] / M.STAR_SIZE[2]), starH)),
    text("plate", "{plate}", a, 168, abs(170, 12, 820, 172)),
  })
end

function M.design(id)
  local def = M.DESIGNS[id]
  if not def then return nil end
  return {
    version = 3,
    type = "licenseplate",
    name = "POG " .. def.label,
    format = { [US] = usFormat(def), [EU] = euFormat(def) },
    vars = { plate = { type = "string", default = "QUIET", minLength = 0, maxLength = M.MAX_TEXT } },
  }
end


-- Strict JSON for a design file: objects with sorted keys, one key per line, 2-space indent.
local function encode(v, indent)
  local tv = type(v)
  if tv == "string" then
    return '"' .. v:gsub('\\', '\\\\'):gsub('"', '\\"') .. '"'
  elseif tv == "number" then
    if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
    return (string.format("%.4f", v):gsub("0+$", ""))
  elseif tv == "boolean" then
    return tostring(v)
  elseif tv ~= "table" then
    error("cannot encode " .. tv)
  end
  local pad, inner = indent, indent .. "  "
  if #v > 0 then
    local scalar = true
    for i = 1, #v do scalar = scalar and type(v[i]) ~= "table" end
    local out = {}
    for i = 1, #v do out[i] = encode(v[i], inner) end
    if scalar then return "[" .. table.concat(out, ", ") .. "]" end
    return "[\n" .. inner .. table.concat(out, ",\n" .. inner) .. "\n" .. pad .. "]"
  end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = tostring(k) end
  if #keys == 0 then return "{}" end
  table.sort(keys)
  local out = {}
  for i, k in ipairs(keys) do out[i] = encode(k, inner) .. ": " .. encode(v[k], inner) end
  return "{\n" .. inner .. table.concat(out, ",\n" .. inner) .. "\n" .. pad .. "}"
end

-- Text of a street design's file (what tools/make_pog_parts.lua writes into the mod).
function M.fileText(id)
  local d = M.design(id)
  return d and (encode(d, "") .. "\n") or nil
end

function M.path(id)
  local def = M.DESIGNS[id]
  return def and (M.DIR .. def.file .. ".sktemplate.json") or nil
end

function M.levelPath(level)
  if type(level) ~= "string" or level == "" then return nil end
  return "vehicles/common/licenseplates/" .. level .. "/licensePlate-default.sktemplate.json"
end

-- "#rrggbb" + alpha 0..1 -> "#rrggbbaa".
function M.alphaColor(rgb, alpha)
  local a = math.floor(math.max(0, math.min(1, alpha)) * 255 + 0.5)
  return string.format("%s%02x", rgb, a)
end

-- The cover box for one plate format. `size` = the format's { width, height } in px: the box is given that
-- size in pixels from the top-left corner. Greyson (2026-12-11): covers were not centred on the plates.
-- The first version used width/height "100%" inside a root that centres its children
-- (alignItems/justifyContent center), which the game's plate renderer did not size to the plate. Pixels
-- are what every other node in the plate designs uses. "100%" stays only for a format without a size.
function M.coverNode(id, size)
  local c = M.COVERS[id]
  if not c then return nil end
  local w = type(size) == "table" and tonumber(size[1]) or nil
  local h = type(size) == "table" and tonumber(size[2]) or nil
  return { name = "pogCover", type = "box", color = M.alphaColor(c.color, c.alpha), roughness = c.roughness,
    metallic = 0, style = { position = "absolute", left = 0, top = 0, width = w or "100%", height = h or "100%" } }
end

-- Copy of `design` with the cover on top of every format's node tree, or nil if it cannot be covered.
function M.cover(design, id)
  if not M.COVERS[id] or type(design) ~= "table" or type(design.format) ~= "table" then return nil end
  local out = copy(design)
  local covered = 0
  for _, fmt in pairs(out.format) do
    if type(fmt) == "table" and type(fmt.root) == "table" then
      fmt.root.children = type(fmt.root.children) == "table" and fmt.root.children or {}
      fmt.root.children[#fmt.root.children + 1] = M.coverNode(id, fmt.size)
      covered = covered + 1
    end
  end
  if covered == 0 then return nil end
  out.name = tostring(out.name or "plate") .. " + " .. M.COVERS[id].label
  return out
end

-- True for a design file this module wrote (a covered copy); such a path is never the base for a cover.
function M.isCoverPath(path)
  return type(path) == "string" and path:sub(1, #M.COVER_DIR) == M.COVER_DIR
end

-- User-folder file for `basePath` under cover `id`: settings/pog/plates/<base file name>_<id>.sktemplate.json.
function M.coverPath(basePath, id)
  if type(basePath) ~= "string" or not M.COVERS[id] then return nil end
  local dir, file = basePath:match("^(.-)([^/]+)%.sktemplate%.json$")
  if not file then
    dir, file = basePath:match("^(.-)([^/]+)%.json$")
  end
  if not file then return nil end
  local parent = dir:match("([^/]+)/$") or "plate"
  local name = (parent .. "_" .. file):gsub("[^%w_%-]", "_")
  return M.COVER_DIR .. name .. "_" .. id .. ".sktemplate.json"
end

-- Plate text for the street designs: the setting if it is usable, else the default. Uppercase,
-- at most MAX_TEXT characters, no quotes (vanilla refuses text with ").
function M.cleanText(value, default)
  if type(value) ~= "string" then return default end
  local t = value:gsub('"', ""):gsub("^%s+", ""):gsub("%s+$", ""):upper()
  if t == "" then return default end
  return t:sub(1, M.MAX_TEXT)
end

return M
