-- pog_parts_kit: the POG slot in the vanilla parts editor. Pure logic, no engine calls.
--
-- Every car gets one extra top-level slot, "POG", whose default part (pog_kit) holds one
-- sub-slot per POG item (gap camera, dash cams, radar detector, plates, tint, ...; docs/parts.md).
-- The gun is NOT here: swapping a part respawns the car (Greyson, 2026-12-08), so guns are
-- picked in the HUD. The parts themselves live in vehicles/common/pog/pog_kit.jbeam, which
-- tools/make_pog_parts.lua generates from this catalogue; a spec checks the file is current.
--
-- How the slot reaches every car (vanilla 0.40.6 Lua, read from the game code, not run in
-- game yet): the parts editor shows config.partsTree, which jbeam/slotSystem builds by
-- walking the slots2 list of each part it gets from jbeam/io.getPart, starting at the
-- vehicle's main part (slotType "main"). pog_adapter wraps io.getPart and calls addSlot()
-- on every main part, so no car file is overwritten. /vehicles/common/ is always loaded.
--
--   local kit = pog_parts_kit
--   kit.addSlot(part)                    -- part = decoded jbeam part; returns true if added
--   kit.addSlotInfo(available, names)    -- copy of getAvailableParts() with the slot label
--   kit.loadout(items, partsMap)         -- { kit = bool, <item key> = choice id } from slotId -> part

local M = {}

-- Slot on the main part. Only the five slots2 columns: everything else in a slot row is
-- inherited by the child parts' sections as "slot options" (jbeam/slotSystem).
M.SLOT_NAME = "pog"
M.KIT_TYPE = "pog_kit"
M.KIT_PART = "pog_kit"
M.SLOT_LABEL = "POG"
M.KIT_LABEL = "POG items"
M.AUTHORS = "POG"

-- Items, in the order the editor lists them: { key, slot, label, default, choices = { {id, label, jbeam} } }.
-- `default` is the choice used when the player has not picked one; each choice is one part
-- named pog_<key>_<id>, with its extra jbeam sections in `jbeam` (written verbatim).

local GAPCAM_CATEGORY = "POG gap camera"

-- Tuning sliders (Vehicle Config > Tuning). Columns follow vanilla jbeam "variables" sections.
local GAPCAM_VARIABLES = {
  { "name", "type", "unit", "category", "default", "min", "max", "title", "description" },
  { "$pog_gc_len", "range", "m", GAPCAM_CATEGORY, 1.6, 0.6, 2.6, "Pole length", "Length of the camera pole" },
  { "$pog_gc_tilt", "range", "deg", GAPCAM_CATEGORY, 35, 0, 85, "Pole angle",
    "How steeply the pole rises behind the car (0 = level)" },
  { "$pog_gc_yaw", "range", "deg", GAPCAM_CATEGORY, 0, -90, 90, "Pole turn", "Turns the pole left or right" },
  { "$pog_gc_dx", "range", "m", GAPCAM_CATEGORY, 0, -0.6, 0.6, "Mount side offset", "Moves the mount sideways" },
  { "$pog_gc_dy", "range", "m", GAPCAM_CATEGORY, 0.05, -0.6, 0.6, "Mount front/back offset",
    "Moves the mount back (+) down the rear glass or forward (-) onto the roof" },
  { "$pog_gc_dz", "range", "m", GAPCAM_CATEGORY, -0.04, -0.6, 0.3, "Mount height offset",
    "Moves the mount up or down so the suction cups sit on the glass" },
}

-- The gap camera view (core/cameraModes/pog_gapcam.lua) is offered only where this entry exists.
local GAPCAM_CAMERA = { pog_gapcam = { pogGapcam = true, fov = 115, pitchDeg = 14, order = 15 } }

local GAPCAM_JBEAM = {
  cameras = GAPCAM_CAMERA,
  variables = GAPCAM_VARIABLES,
  pogMounts = { gapcam = { kind = "gapcam", length = "$pog_gc_len", tilt = "$pog_gc_tilt", yaw = "$pog_gc_yaw",
    dx = "$pog_gc_dx", dy = "$pog_gc_dy", dz = "$pog_gc_dz" } },
  flexbodies = {
    { "mesh", "[group]:", "nonFlexMaterials" },
    { "pog_gapcam_mount", { "pog_gapcam_mount" } },
    { "pog_gapcam_pole", { "pog_gapcam_pole" } },
    { "pog_gapcam_head", { "pog_gapcam_head" } },
  },
}

local DASHCAM_CATEGORY = "POG dash cams"

local DASHCAM_FRONT_VARIABLES = {
  { "$pog_dcf_dy", "range", "m", DASHCAM_CATEGORY, 0, -0.4, 0.4, "Front cam front/back",
    "Moves the front dash cam back (+) into the cabin or forward (-) onto the glass" },
  { "$pog_dcf_dz", "range", "m", DASHCAM_CATEGORY, 0, -0.4, 0.4, "Front cam height",
    "Moves the front dash cam up or down" },
}
local DASHCAM_REAR_VARIABLES = {
  { "$pog_dcr_dy", "range", "m", DASHCAM_CATEGORY, 0, -0.4, 0.4, "Rear cam front/back",
    "Moves the rear dash cam back (+) onto the glass or forward (-) into the cabin" },
  { "$pog_dcr_dz", "range", "m", DASHCAM_CATEGORY, 0, -0.4, 0.4, "Rear cam height",
    "Moves the rear dash cam up or down" },
}

local VARIABLES_HEADER = GAPCAM_VARIABLES[1]

local function dashcamJbeam(rear)
  local vars = { VARIABLES_HEADER }
  for _, v in ipairs(DASHCAM_FRONT_VARIABLES) do vars[#vars + 1] = v end
  local mounts = { dashcamFront = { kind = "dashcamFront", dy = "$pog_dcf_dy", dz = "$pog_dcf_dz" } }
  local flex = { { "mesh", "[group]:", "nonFlexMaterials" }, { "pog_dashcam_front", { "pog_dashcam_front" } } }
  if rear then
    for _, v in ipairs(DASHCAM_REAR_VARIABLES) do vars[#vars + 1] = v end
    mounts.dashcamRear = { kind = "dashcamRear", dy = "$pog_dcr_dy", dz = "$pog_dcr_dz" }
    flex[#flex + 1] = { "pog_dashcam_rear", { "pog_dashcam_rear" } }
  end
  -- The dash cam view (core/cameraModes/pog_dashcam.lua) is offered only where this entry exists;
  -- `rear` turns on the split screen (pog_parts_dashcam).
  return {
    cameras = { pog_dashcam = { pogDashcam = true, rear = rear, fov = 75, pitchDeg = 9, order = 16 } },
    variables = vars,
    pogMounts = mounts,
    flexbodies = flex,
  }
end

local DRAGPACK_CATEGORY = "POG drag pack"

local DRAGPACK_JBEAM = {
  variables = { VARIABLES_HEADER,
    { "$pog_dp_dy", "range", "m", DRAGPACK_CATEGORY, 0, -0.4, 0.4, "Pack front/back",
      "Moves the drag pack frame back (+) or forward (-) to sit on the bumper" },
    { "$pog_dp_dz", "range", "m", DRAGPACK_CATEGORY, 0, -0.4, 0.4, "Pack height", "Moves the drag pack up or down" },
  },
  pogMounts = { dragpack = { kind = "dragpack", dy = "$pog_dp_dy", dz = "$pog_dp_dz" } },
  flexbodies = {
    { "mesh", "[group]:", "nonFlexMaterials" },
    { "pog_dragpack_frame", { "pog_dragpack_frame" } },
    { "pog_dragpack_bag", { "pog_dragpack_bag" } },
  },
}

-- A small box item placed by pog_parts_mount (kind = mount kind = mesh group), with two sliders.
local function smallItemJbeam(kind, mesh, category, var, what)
  return {
    variables = { VARIABLES_HEADER,
      { "$" .. var .. "_dy", "range", "m", category, 0, -0.4, 0.4, what .. " front/back",
        "Moves it back (+) or forward (-)" },
      { "$" .. var .. "_dz", "range", "m", category, 0, -0.4, 0.4, what .. " height", "Moves it up or down" },
    },
    pogMounts = { [kind] = { kind = kind, dy = "$" .. var .. "_dy", dz = "$" .. var .. "_dz" } },
    flexbodies = { { "mesh", "[group]:", "nonFlexMaterials" }, { mesh, { mesh } } },
  }
end

M.ITEMS = {
  { key = "gapcam", slot = "pog_gapcam", label = "Gap camera", default = "none",
    choices = { { id = "none", label = "No gap camera" },
      { id = "pole", label = "Gap camera (360 cam on a suction pole)", jbeam = GAPCAM_JBEAM } } },
  { key = "dashcam", slot = "pog_dashcam", label = "Dash cams", default = "none",
    choices = { { id = "none", label = "No dash cam" },
      { id = "front", label = "Front dash cam", jbeam = dashcamJbeam(false) },
      { id = "both", label = "Front and rear dash cams (split screen view)", jbeam = dashcamJbeam(true) } } },
  { key = "dragpack", slot = "pog_dragpack", label = "Drag pack", default = "none",
    choices = { { id = "none", label = "No drag pack" },
      { id = "chute", label = "Drag chute pack (looks only)", jbeam = DRAGPACK_JBEAM } } },
  { key = "detector", slot = "pog_detector", label = "Radar detector", default = "none",
    choices = { { id = "none", label = "No radar detector" },
      { id = "radar", label = "Radar detector (alerts in the POG Radar Detector app)",
        jbeam = smallItemJbeam("detector", "pog_detector", "POG radar detector", "pog_rd", "Detector") } } },
  { key = "jammer", slot = "pog_jammer", label = "Laser jammer", default = "none",
    choices = { { id = "none", label = "No laser jammer" },
      { id = "laser", label = "Laser jammer heads (front bumper; looks only until police get laser guns)",
        jbeam = smallItemJbeam("jammer", "pog_jammer", "POG laser jammer", "pog_lj", "Jammer") } } },
  { key = "scanner", slot = "pog_scanner", label = "Police scanner", default = "none",
    choices = { { id = "none", label = "No police scanner" },
      { id = "scanner", label = "Police scanner (hear the police radio)",
        jbeam = smallItemJbeam("scanner", "pog_scanner", "POG police scanner", "pog_sc", "Scanner") } } },
  { key = "dragy", slot = "pog_dragy", label = "Dragy box", default = "none",
    choices = { { id = "none", label = "No Dragy box" },
      { id = "box", label = "Dragy box on the dash",
        jbeam = smallItemJbeam("dragybox", "pog_dragybox", "POG Dragy box", "pog_db", "Dragy box") } } },
  { key = "tires", slot = "pog_tires", label = "Tyres", default = "stock",
    choices = { { id = "stock", label = "Stock tyres" },
      { id = "runflat", label = "Run-flat tyres (drive on about 10 miles after a puncture)" } } },
  -- Tint: pog_parts_tint points every window's outer glass at our tinted material while loading.
  { key = "tint", slot = "pog_tint", label = "Window tint", default = "none",
    choices = { { id = "none", label = "No tint" },
      { id = "light", label = "Light tint (35%)", jbeam = { pogTint = { level = "light" } } },
      { id = "dark", label = "Dark tint (20%)", jbeam = { pogTint = { level = "dark" } } },
      { id = "limo", label = "Limo tint (5%)", jbeam = { pogTint = { level = "limo" } } } } },
  -- Switches with no model: pog_parts_lights does the work (keys in Options > Controls > Gameplay).
  { key = "blackout", slot = "pog_blackout", label = "Blackout switch", default = "none",
    choices = { { id = "none", label = "No blackout switch" },
      { id = "switch", label = "Blackout switch (key: POG lights: blackout switch)" } } },
  { key = "strobes", slot = "pog_strobes", label = "Strobes", default = "none",
    choices = { { id = "none", label = "No strobes" },
      { id = "rear", label = "Rear strobes: brake and reverse lights (key: POG lights: strobes)" },
      { id = "all", label = "Strobes all round: rear plus headlights (key: POG lights: strobes)" } } },
  -- Plates: only "none" gives the police a reason to stop you (pog_parts_plates).
  { key = "plate", slot = "pog_plate", label = "License plates", default = "stock",
    choices = { { id = "stock", label = "Stock plates" },
      { id = "none", label = "No plates (police can stop you for it)", jbeam = { pogPlates = { hide = true } } },
      { id = "quiet", label = "QUIET plates: Lone Star, white on black (text: setting parts.plateText)",
        jbeam = { pogPlates = { text = "QUIET", design = "lonestar" } } },
      { id = "blackout", label = "QUIET plates: Lone Star blackout, dark grey on black",
        jbeam = { pogPlates = { text = "QUIET", design = "blackout" } } },
      { id = "legacy", label = "QUIET plates: Lone Star, yellow on black",
        jbeam = { pogPlates = { text = "QUIET", design = "legacy" } } },
      { id = "flip", label = "Flip plates (key: POG plates: flip; flipped counts as no plates)",
        jbeam = { pogPlates = { flip = true } } } } },
  -- Plate cover: a smoked cover painted over whatever plate the car shows (pog_lib/plate_design).
  { key = "platecover", slot = "pog_platecover", label = "Plate cover", default = "none",
    choices = { { id = "none", label = "No plate cover" },
      { id = "smoked", label = "Smoked plate cover", jbeam = { pogPlateCover = "smoked" } },
      { id = "dark", label = "Dark smoked plate cover", jbeam = { pogPlateCover = "dark" } } } },
}

function M.items()
  return M.ITEMS
end

-- Part name for an item choice: pog_<key>_<id>.
function M.partName(itemKey, choiceId)
  return "pog_" .. itemKey .. "_" .. choiceId
end

-- Choice id from a part name of an item, or nil.
function M.choiceOf(itemKey, partName)
  if type(partName) ~= "string" then return nil end
  local prefix = "pog_" .. itemKey .. "_"
  if partName:sub(1, #prefix) ~= prefix then return nil end
  local id = partName:sub(#prefix + 1)
  return id ~= "" and id or nil
end

function M.slotDef()
  return { name = M.SLOT_NAME, allowTypes = { M.KIT_TYPE }, denyTypes = {}, default = M.KIT_PART,
    description = M.SLOT_LABEL }
end

-- True if a decoded jbeam part is a vehicle's main part.
function M.isMainPart(part)
  if type(part) ~= "table" then return false end
  local st = part.slotType
  if st == "main" then return true end
  if type(st) == "table" then
    for _, v in ipairs(st) do
      if v == "main" then return true end
    end
  end
  return false
end

-- Append the POG slot to a main part's slots2 list (in place; getPart hands out fresh
-- copies). Returns true if the slot was added, false if the part is not a main part or
-- already has a slot of that name.
function M.addSlot(part)
  if not M.isMainPart(part) then return false end
  local slots = part.slots2 or part.slots
  if type(slots) ~= "table" then
    slots = {}
    part.slots2 = slots
  end
  for _, s in ipairs(slots) do
    if type(s) == "table" and (s.name or s.type) == M.SLOT_NAME then return false end
  end
  slots[#slots + 1] = M.slotDef()
  return true
end

-- getAvailableParts() returns the io module's cached descriptions by reference, so this
-- returns a new top-level table with copied entries for the main parts only. `mainNames` is one
-- name or a list (io.getMainPartName only gives the first main part of a folder, so the main
-- parts seen by the getPart hook are passed too).
function M.addSlotInfo(available, mainNames)
  if type(available) ~= "table" then return available end
  if type(mainNames) == "string" then mainNames = { mainNames } end
  if type(mainNames) ~= "table" then return available end
  local out
  for _, mainName in ipairs(mainNames) do
    local desc = type(mainName) == "string" and available[mainName] or nil
    local hasSlot = type(desc) == "table" and type(desc.slotInfoUi) == "table" and desc.slotInfoUi[M.SLOT_NAME] ~= nil
    if type(desc) == "table" and not hasSlot then
      if not out then
        out = {}
        for k, v in pairs(available) do out[k] = v end
      end
      local copy = {}
      for k, v in pairs(desc) do copy[k] = v end
      local info = {}
      for k, v in pairs(type(desc.slotInfoUi) == "table" and desc.slotInfoUi or {}) do info[k] = v end
      info[M.SLOT_NAME] = { name = M.SLOT_NAME, allowTypes = { M.KIT_TYPE }, denyTypes = {},
        description = M.SLOT_LABEL }
      copy.slotInfoUi = info
      out[mainName] = copy
    end
  end
  return out or available
end

-- Flatten a partsTree ({ children = { slotId = { chosenPartName, children } } }) into
-- slotId -> chosenPartName, like vanilla partmgmt.partsTreeToPartsMap. POG slot ids are
-- unique, so the flat map is enough to read them.
function M.flattenTree(tree)
  local out = {}
  local function walk(node, depth)
    if type(node) ~= "table" or depth > 60 then return end
    for slotId, child in pairs(type(node.children) == "table" and node.children or {}) do
      if type(child) == "table" then
        local id = child.id or slotId
        if type(child.chosenPartName) == "string" then out[tostring(id)] = child.chosenPartName end
        walk(child, depth + 1)
      end
    end
  end
  walk(tree, 0)
  return out
end

-- What the player picked: { kit = bool, <item key> = choice id } (an item is absent while its
-- default part, an empty slot or an unknown part is chosen). `partsMap` slotId -> part name.
function M.loadout(items, partsMap)
  local out = { kit = false }
  if type(partsMap) ~= "table" then return out end
  out.kit = partsMap[M.SLOT_NAME] == M.KIT_PART
  for _, item in ipairs(items or {}) do
    local id = out.kit and M.choiceOf(item.key, partsMap[item.slot]) or nil
    local known = false
    for _, c in ipairs(item.choices) do
      if c.id == id then known = true end
    end
    if known and id ~= item.default then out[item.key] = id end
  end
  return out
end

-- Stable text for change detection.
function M.signature(loadout, items)
  local parts = { tostring(loadout and loadout.kit) }
  for _, item in ipairs(items or {}) do
    parts[#parts + 1] = item.key .. "=" .. tostring(loadout and loadout[item.key])
  end
  return table.concat(parts, ";")
end

-- Strict JSON for jbeam: arrays for sequences, objects with sorted keys, numbers without noise.
local function encode(v)
  local tv = type(v)
  if tv == "string" then
    return '"' .. v:gsub('\\', '\\\\'):gsub('"', '\\"') .. '"'
  elseif tv == "number" then
    if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
    return (string.format("%.6f", v):gsub("0+$", ""))
  elseif tv == "boolean" then
    return tostring(v)
  elseif tv == "table" then
    if next(v) == nil then return "[]" end
    if #v > 0 then
      local out = {}
      for i = 1, #v do out[i] = encode(v[i]) end
      return "[" .. table.concat(out, ", ") .. "]"
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    local out = {}
    for _, k in ipairs(keys) do out[#out + 1] = encode(k) .. ": " .. encode(v[k]) end
    return "{" .. table.concat(out, ", ") .. "}"
  end
  error("cannot encode " .. tv)
end
M.encode = encode

-- The jbeam text for vehicles/common/pog/pog_kit.jbeam (strict JSON, parts in a fixed order).
function M.jbeamText(items)
  local function info(label)
    return '"information": {"authors": ' .. encode(M.AUTHORS) .. ', "name": ' .. encode(label) .. '}'
  end
  local slotRows = { '      ["name", "allowTypes", "denyTypes", "default", "description"]' }
  for _, item in ipairs(items) do
    slotRows[#slotRows + 1] = "      " .. encode({ item.slot, { item.slot }, {}, M.partName(item.key, item.default),
      item.label })
  end
  local entries = {}
  entries[#entries + 1] = "  " .. encode(M.KIT_PART) .. ": {\n    " .. info(M.KIT_LABEL) .. ",\n    \"slotType\": "
    .. encode(M.KIT_TYPE) .. ",\n    \"slots2\": [\n" .. table.concat(slotRows, ",\n") .. "\n    ]\n  }"
  for _, item in ipairs(items) do
    for _, c in ipairs(item.choices) do
      local body = { "    " .. info(c.label), '    "slotType": ' .. encode(item.slot) }
      local sections = {}
      for name in pairs(type(c.jbeam) == "table" and c.jbeam or {}) do sections[#sections + 1] = name end
      table.sort(sections)
      for _, name in ipairs(sections) do
        local value = c.jbeam[name]
        if type(value) == "table" and #value > 0 then
          local rows = {}
          for i, row in ipairs(value) do rows[i] = "      " .. encode(row) end
          body[#body + 1] = "    " .. encode(name) .. ": [\n" .. table.concat(rows, ",\n") .. "\n    ]"
        else
          body[#body + 1] = "    " .. encode(name) .. ": " .. encode(value)
        end
      end
      entries[#entries + 1] = "  " .. encode(M.partName(item.key, c.id)) .. ": {\n" .. table.concat(body, ",\n")
        .. "\n  }"
    end
  end
  return "{\n" .. table.concat(entries, ",\n") .. "\n}\n"
end

return M
