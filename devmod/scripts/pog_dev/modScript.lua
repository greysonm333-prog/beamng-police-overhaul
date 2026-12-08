-- Developer tools for the POG mod (the Milestone 0 spikes and the perf run). Built as its own zip
-- (python3 tools/package.py --dev) so none of it ships with, loads with or slows down the mod itself.
-- Install it next to the mod zip only when a spike has to be re-run: pog_spike_runner.run("perf").
-- "manual" unload mode keeps the extension alive across level changes.

local ROOT = "pog_spike_runner"

if type(setExtensionUnloadMode) == "function" then
  setExtensionUnloadMode(ROOT, "manual")
end

if type(extensions) == "table" and type(extensions.load) == "function" then
  extensions.load(ROOT)
end
