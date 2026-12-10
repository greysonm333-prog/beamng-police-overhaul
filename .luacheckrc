-- luacheck configuration. Run: luacheck .
std = "luajit"
max_line_length = 120
codes = true

-- BeamNG engine globals we read. Listed explicitly so typos still fail lint.
read_globals = {
  -- GE VM
  "extensions", "log", "jsonWriteFile", "jsonReadFile", "jsonEncode", "jsonDecode",
  "be", "scenetree", "core_vehicles", "core_vehicle_manager", "core_camera", "map",
  "gameplay_traffic", "gameplay_police", "guihooks", "getCurrentLevelIdentifier",
  "setExtensionUnloadMode", "getObjectByID", "castRayStatic", "spawn", "FS",
  "vec3", "quat", "quatFromDir", "quatFromEuler", "Engine", "Point3F", "worldEditorCppApi",
  "getPlayerVehicle", "MoveManager", "RenderViewManagerInstance", "QuatF", "Point2I", "RectI",
  "Frustum", "ui_imgui", "debugDrawer", "ColorF", "ui_message", "beamng_versiond", "beamng_versionb", "beamng_version",
  -- Vehicle VM
  "obj", "ai", "input", "electrics", "controller", "v", "wheels", "sensors", "mapmgr",
}

-- The test harness defines describe/it/expect helpers.
files["tests/"] = {
  read_globals = { "describe", "it", "before_each", "expect" },
  globals = { "_G" },
}

-- Extension files assign their module to globals through the loader, not directly.
exclude_files = { "dist/" }
