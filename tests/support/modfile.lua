-- Load a mod source file by its path under mod/, the way the game would see it.
-- Usage: local probe = require("modfile")("lua/ge/extensions/pog/core/probe.lua")
return function(relativePath)
  local path = "mod/" .. relativePath
  local chunk, err = loadfile(path)
  if not chunk then
    error("cannot load " .. path .. ": " .. tostring(err), 2)
  end
  return chunk()
end
