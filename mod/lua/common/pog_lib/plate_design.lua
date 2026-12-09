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
--   plate_design.DESIGNS            -- street designs: id -> { label, file }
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
M.STAR_IMAGE = M.DIR .. "pog_star.png"
M.NORMAL_MAP = "vehicles/common/licenseplates/default/licenseplate-default_n.png" -- vanilla, used by WCUSA
M.MAX_TEXT = 8

local US = "30-15"
local EU = "52-11"
local US_SIZE = { 512, 256 }
local EU_SIZE = { 1024, 196 }

-- Street designs (Greyson's reference: the black Texas "QUIET" plate).
M.DESIGNS = {
  lonestar = { label = "Lone Star black", file = "pog_lonestar" },
  blackout = { label = "Blackout", file = "pog_blackout" },
  legacy = { label = "Black and yellow", file = "pog_legacy" },
}
M.DESIGN_ORDER = { "lonestar", "blackout", "legacy" }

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

local BUILDERS = {}

BUILDERS.lonestar = function()
  local white = "#f4f4f4"
  return {
    [US] = format(US_SIZE, "#0b0b0b", {
      { name = "star", type = "image", src = M.STAR_IMAGE,
        style = { position = "absolute", left = -44, top = 14, width = 200, height = 228 } },
      text("state", "TEXAS", white, 52, { position = "absolute", top = 20, left = 172, width = 300, height = 56 },
        { fontWeight = "bold", letterSpacing = 10 }),
      text("plate", "{plate}", white, 128, { position = "absolute", top = 72, left = 166, width = 330, height = 132 }),
      text("motto", "LONE STAR STATE", white, 24, { position = "absolute", top = 206, left = 186, width = 270,
        height = 28 }, { fontWeight = "bold" }),
    }),
    [EU] = format(EU_SIZE, "#0b0b0b", {
      { name = "star", type = "image", src = M.STAR_IMAGE,
        style = { position = "absolute", left = 20, top = 14, width = 150, height = 168 } },
      text("plate", "{plate}", white, 170, { position = "absolute", top = 14, left = 190, width = 800, height = 170 }),
    }),
  }
end

BUILDERS.blackout = function()
  local grey = "#2c2c2e"
  return {
    [US] = format(US_SIZE, "#050505", {
      text("plate", "{plate}", grey, 120, { position = "absolute", width = "94%" }),
    }, { paddingLeft = 24, paddingRight = 24 }),
    [EU] = format(EU_SIZE, "#050505", {
      text("plate", "{plate}", grey, 170, { position = "absolute", width = "90%" }),
    }),
  }
end

BUILDERS.legacy = function()
  local yellow = "#f2c230"
  return {
    [US] = format(US_SIZE, "#111111", {
      text("plate", "{plate}", yellow, 120, { position = "absolute", width = "92%" }),
    }, { paddingLeft = 24, paddingRight = 24 }),
    [EU] = format(EU_SIZE, "#111111", {
      text("plate", "{plate}", yellow, 170, { position = "absolute", width = "90%" }),
    }),
  }
end

function M.design(id)
  local def, build = M.DESIGNS[id], BUILDERS[id]
  if not def or not build then return nil end
  return {
    version = 3,
    type = "licenseplate",
    name = "POG " .. def.label,
    format = build(),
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

function M.coverNode(id)
  local c = M.COVERS[id]
  if not c then return nil end
  return { name = "pogCover", type = "box", color = M.alphaColor(c.color, c.alpha), roughness = c.roughness,
    metallic = 0, style = { position = "absolute", left = 0, top = 0, width = "100%", height = "100%" } }
end

-- Copy of `design` with the cover on top of every format's node tree, or nil if it cannot be covered.
function M.cover(design, id)
  local node = M.coverNode(id)
  if not node or type(design) ~= "table" or type(design.format) ~= "table" then return nil end
  local out = copy(design)
  local covered = 0
  for _, fmt in pairs(out.format) do
    if type(fmt) == "table" and type(fmt.root) == "table" then
      fmt.root.children = type(fmt.root.children) == "table" and fmt.root.children or {}
      fmt.root.children[#fmt.root.children + 1] = copy(node)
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
