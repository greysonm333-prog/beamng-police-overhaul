-- Load a mod source file by its path inside the mod, the way the game would see it.
-- Usage: local probe = require("modfile")("lua/ge/extensions/pog/core/probe.lua")
--
-- Two source roots mount into the same virtual file system in game: mod/ (the shipped mod) and
-- devmod/ (developer tools: the M0 spikes, built as a separate zip). mod/ wins, as the first root.
local ROOTS = { "mod/", "devmod/" }

return function(relativePath)
  local firstErr
  for _, root in ipairs(ROOTS) do
    local path = root .. relativePath
    local file = io.open(path, "r")
    if file then
      file:close()
      local chunk, err = loadfile(path)
      if not chunk then error("cannot load " .. path .. ": " .. tostring(err), 2) end
      return chunk()
    end
    firstErr = firstErr or ("no such file: " .. path)
  end
  error("cannot load " .. relativePath .. ": " .. tostring(firstErr), 2)
end
