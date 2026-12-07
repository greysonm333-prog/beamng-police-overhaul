-- Loaded by BeamNG when the mod is active (every scripts/<name>/modScript.lua runs at startup).
-- Milestone 0 loads only the spike runner; its dependencies load with it.
-- "manual" unload mode keeps the extension alive across level changes.
-- Whether setExtensionUnloadMode exists in this BeamNG version is itself an
-- M0 check, so the call is guarded.

if type(setExtensionUnloadMode) == "function" then
  setExtensionUnloadMode("pog_spike_runner", "manual")
end

if type(extensions) == "table" and type(extensions.load) == "function" then
  extensions.load("pog_spike_runner")
end
