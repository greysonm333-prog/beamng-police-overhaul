-- Loaded by BeamNG when the mod is active (every scripts/<name>/modScript.lua runs at startup).
-- pog_core_main is the entry point; it loads every pog system and owns the on/off switch.
-- The developer spikes (pog_spike_runner) live in devmod/ and ship as a separate zip.
-- "manual" unload mode keeps the extension alive across level changes.

local ROOT = "pog_core_main"

if type(setExtensionUnloadMode) == "function" then
  setExtensionUnloadMode(ROOT, "manual")
end

if type(extensions) == "table" and type(extensions.load) == "function" then
  extensions.load(ROOT)
end
