-- pog_parts_kit: the POG slot in the vanilla parts editor. Pure logic, no engine calls.
--
-- Every car gets one extra top-level slot, "POG", whose default part (pog_kit) holds one
-- sub-slot per POG item (gun now; gap camera, radar detector, ... once Greyson has sent
-- reference pictures). The parts themselves live in vehicles/common/pog/pog_kit.jbeam, which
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
--   kit.addSlotInfo(available, mainName) -- copy of getAvailableParts() with the slot label
--   kit.loadout(partsMap)                -- { gun = "glock" | nil } from slotId -> part name

local M = {}

-- Slot on the main part. Only the five slots2 columns: everything else in a slot row is
-- inherited by the child parts' sections as "slot options" (jbeam/slotSystem).
M.SLOT_NAME = "pog"
M.KIT_TYPE = "pog_kit"
M.KIT_PART = "pog_kit"
M.SLOT_LABEL = "POG"
M.KIT_LABEL = "POG items"
M.AUTHORS = "POG"

-- Items, in the order the editor lists them. `default` is the part chosen when the
-- player has not picked one; `choices` are { id, label } pairs, one part each.
-- The gun's default keeps the in-game gun menu (next/previous weapon keys) in charge.
M.GUN_DEFAULT_ID = "default"

local function gunChoices(pool, weapons)
  local out = { { id = M.GUN_DEFAULT_ID, label = "Use the in-game gun menu" } }
  for _, id in ipairs(pool or {}) do
    local w = weapons and weapons[id]
    out[#out + 1] = { id = id, label = (w and w.label) or id }
  end
  return out
end

-- Item catalogue. `data` = pog_lib/ballistics_data (gun pool and labels).
function M.items(data)
  return {
    { key = "gun", slot = "pog_gun", label = "Gun", default = M.GUN_DEFAULT_ID,
      choices = gunChoices(data and data.POOLS and data.POOLS.player, data and data.WEAPONS) },
  }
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
-- returns a new top-level table with a copied entry for the main part only.
function M.addSlotInfo(available, mainName)
  if type(available) ~= "table" or type(mainName) ~= "string" then return available end
  local desc = available[mainName]
  if type(desc) ~= "table" then return available end
  local out = {}
  for k, v in pairs(available) do out[k] = v end
  local copy = {}
  for k, v in pairs(desc) do copy[k] = v end
  local info = {}
  for k, v in pairs(type(desc.slotInfoUi) == "table" and desc.slotInfoUi or {}) do info[k] = v end
  if info[M.SLOT_NAME] == nil then
    info[M.SLOT_NAME] = { name = M.SLOT_NAME, allowTypes = { M.KIT_TYPE }, denyTypes = {},
      description = M.SLOT_LABEL }
  end
  copy.slotInfoUi = info
  out[mainName] = copy
  return out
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

-- What the player picked: { gun = "<weapon id>" } (gun is nil while the default part, an
-- empty slot or an unknown part is chosen). `items` from M.items(); `partsMap` slotId -> part.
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

-- The jbeam text for vehicles/common/pog/pog_kit.jbeam (strict JSON, parts in a fixed order).
function M.jbeamText(items)
  local function q(s)
    return '"' .. tostring(s):gsub('\\', '\\\\'):gsub('"', '\\"') .. '"'
  end
  local function info(label)
    return '"information": {"authors": ' .. q(M.AUTHORS) .. ', "name": ' .. q(label) .. '}'
  end
  local lines = { "{" }
  local entries = {}
  local slotRows = { '      ["name", "allowTypes", "denyTypes", "default", "description"]' }
  for _, item in ipairs(items) do
    slotRows[#slotRows + 1] = "      [" .. q(item.slot) .. ", [" .. q(item.slot) .. "], [], "
      .. q(M.partName(item.key, item.default)) .. ", " .. q(item.label) .. "]"
  end
  entries[#entries + 1] = "  " .. q(M.KIT_PART) .. ": {\n    " .. info(M.KIT_LABEL) .. ",\n    \"slotType\": "
    .. q(M.KIT_TYPE) .. ",\n    \"slots2\": [\n" .. table.concat(slotRows, ",\n") .. "\n    ]\n  }"
  for _, item in ipairs(items) do
    for _, c in ipairs(item.choices) do
      entries[#entries + 1] = "  " .. q(M.partName(item.key, c.id)) .. ": {\n    " .. info(c.label)
        .. ",\n    \"slotType\": " .. q(item.slot) .. "\n  }"
    end
  end
  lines[#lines + 1] = table.concat(entries, ",\n")
  lines[#lines + 1] = "}"
  return table.concat(lines, "\n") .. "\n"
end

return M
