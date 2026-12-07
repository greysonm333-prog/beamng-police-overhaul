-- Loaded by BeamNG when the mod is active (every scripts/<name>/modScript.lua runs at startup).
-- pog_core_main is the entry point; it loads every pog system and owns the on/off switch.
-- pog_spike_runner stays available for developer tests (pog_spike_runner.run("perf")).
-- "manual" unload mode keeps the extensions alive across level changes.

local ROOTS = { "pog_core_main", "pog_spike_runner" }

for _, name in ipairs(ROOTS) do
  if type(setExtensionUnloadMode) == "function" then
    setExtensionUnloadMode(name, "manual")
  end
end

if type(extensions) == "table" and type(extensions.load) == "function" then
  for _, name in ipairs(ROOTS) do
    extensions.load(name)
  end
end
