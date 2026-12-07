-- Guards against module path clashes inside the game.
-- The extension loader turns an extension name into a module path (pog_ballistics -> "pog/ballistics",
-- extNameToLuaPath in the game's lua/common/extensions.lua) and loads it with require. A shared module
-- with the same require path is then shadowed by the extension: in the first in-game bullet run,
-- require("pog/ballistics") in the vehicle VM returned the pog_ballistics extension.

local function luaFiles(root)
  local out = {}
  local p = io.popen('find "' .. root .. '" -name "*.lua" 2>/dev/null')
  for line in p:lines() do
    out[#out + 1] = line:sub(#root + 2, -5) -- path relative to root, without ".lua"
  end
  p:close()
  return out
end

-- Every require path a module is reachable under, by VM: extensions (as the loader requires them) and
-- the plain package.path roots (vehicle: lua/vehicle/?.lua, lua/?.lua; GE: lua/ge/?.lua, lua/?.lua).
local function takenPaths()
  local taken = {}
  local function add(list, prefix, why)
    for _, rel in ipairs(list) do taken[(prefix or "") .. rel] = why .. ": " .. rel end
  end
  add(luaFiles("mod/lua/vehicle/extensions"), nil, "vehicle extension")
  add(luaFiles("mod/lua/ge/extensions"), nil, "GE extension")
  add(luaFiles("mod/lua/vehicle"), nil, "vehicle file")
  add(luaFiles("mod/lua/ge"), nil, "GE file")
  return taken
end

describe("module paths", function()
  it("finds the shared modules", function()
    local common = luaFiles("mod/lua/common")
    expect(#common >= 3).toBeTruthy()
  end)

  it("never gives a shared lua/common module the require path of an extension or VM file", function()
    local taken = takenPaths()
    local clashes = {}
    for _, rel in ipairs(luaFiles("mod/lua/common")) do
      if taken[rel] then clashes[#clashes + 1] = rel .. " clashes with " .. taken[rel] end
    end
    expect(table.concat(clashes, "; ")).toBe("")
  end)

  it("keeps shared modules out of the pog/ namespace that extensions use", function()
    for _, rel in ipairs(luaFiles("mod/lua/common")) do
      expect(rel:sub(1, 4) ~= "pog/").toBeTruthy()
    end
  end)
end)
