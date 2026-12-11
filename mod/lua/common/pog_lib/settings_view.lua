-- pog_lib/settings_view: the settings browser of the POG Control app. Pure logic, no engine calls.
--
-- Turns pog_core_config.describe() (every defined setting, in definition order) into groups for a tab strip and
-- rows for one group, with a readable name, the value, the default and whether it was changed. The app sets and
-- resets values through pog_core_main.setSetting, so this module only shapes data.
--
--   local V = require("pog_lib/settings_view")
--   local groups = V.groups(config.describe())          -- { { id, label, count, changed }, ... }
--   local rows = V.rows(config.describe(), "chase", { search = "pit", changedOnly = false })

local M = {}

-- Tab order and labels. A setting's group is the part of its key before the first dot; keys without a dot and
-- the small core sections go to "mod". Groups not listed here come last, in the order they were defined.
M.ORDER = { "mod", "chase", "pool", "drivers", "heli", "news", "weapons", "gun", "dragy", "parts", "selftest" }
M.LABELS = {
  mod = "Mod", chase = "Cops", pool = "Fleet", drivers = "Driving", heli = "Helicopter", news = "News heli",
  weapons = "Bullets",
  gun = "Gun", dragy = "Dragy", parts = "Parts", selftest = "Self-test",
}
local CORE_SECTIONS = { debug = true, log = true, rng = true }

--- Group id of a setting key ("chase.pitEnabled" -> "chase", "enabled" -> "mod", "debug.overlay" -> "mod").
function M.groupOf(key)
  local head = string.match(key, "^([^%.]+)%.")
  if not head or CORE_SECTIONS[head] then return "mod" end
  return head
end

--- "pitNeedsBackup" -> "pit needs backup", "squadDistanceM" -> "squad distance m", "fuelMin" -> "fuel min".
function M.humanize(name)
  local s = string.gsub(name, "(%l)(%u)", "%1 %2")
  s = string.gsub(s, "(%u)(%u%l)", "%1 %2")
  return string.lower(s)
end

local function same(a, b)
  if type(a) == "number" and type(b) == "number" then return math.abs(a - b) < 1e-9 end
  return a == b
end

--- True when the setting's value differs from its default.
function M.changed(s)
  return not same(s.value, s.default)
end

--- Tabs: { { id, label, count, changed } } in M.ORDER, then any other groups in definition order.
function M.groups(described)
  local byId, seen = {}, {}
  for _, s in ipairs(described or {}) do
    local id = M.groupOf(s.key)
    local grp = byId[id]
    if not grp then
      grp = { id = id, label = M.LABELS[id] or M.humanize(id), count = 0, changed = 0 }
      byId[id] = grp
      seen[#seen + 1] = id
    end
    grp.count = grp.count + 1
    if M.changed(s) then grp.changed = grp.changed + 1 end
  end
  local out, used = {}, {}
  for _, id in ipairs(M.ORDER) do
    if byId[id] then
      out[#out + 1] = byId[id]
      used[id] = true
    end
  end
  for _, id in ipairs(seen) do
    if not used[id] then out[#out + 1] = byId[id] end
  end
  return out
end

local function matches(s, needle)
  if not needle or needle == "" then return true end
  local hay = string.lower(s.key .. " " .. (s.description or ""))
  return string.find(hay, string.lower(needle), 1, true) ~= nil
end

--- Rows of one group (or of every group when group is nil or "all"), in definition order.
-- opts.search: text to find in key or description (case-insensitive); opts.changedOnly: only changed settings.
-- Each row: { key, name, type, value, default, min, max, values, description, slider, changed }.
function M.rows(described, group, opts)
  opts = opts or {}
  local out = {}
  for _, s in ipairs(described or {}) do
    local inGroup = group == nil or group == "all" or M.groupOf(s.key) == group
    local changed = M.changed(s)
    if inGroup and matches(s, opts.search) and (not opts.changedOnly or changed) then
      local short = string.match(s.key, "^[^%.]+%.(.+)$") or s.key
      out[#out + 1] = {
        key = s.key, name = M.humanize(short), type = s.type, value = s.value, default = s.default,
        min = s.min, max = s.max, values = s.values, description = s.description, slider = s.slider,
        changed = changed,
      }
    end
  end
  return out
end

--- Keys of a group whose value differs from the default (for "reset group").
function M.changedKeys(described, group)
  local out = {}
  for _, row in ipairs(M.rows(described, group, { changedOnly = true })) do
    out[#out + 1] = row.key
  end
  return out
end

return M
