-- pog_weapons_gun: the player shooting from their own car (R&D, standalone; police reaction comes later).
--
-- No gun model, no animations (Greyson, 2026-12-08). The shot comes from the camera: in first person the
-- vanilla driver camera already moves the head towards the window when the player looks far to the side
-- (core/cameraModes/occupant.lua "shoulder" offset), so leaning out really clears the pillar.
--
--   * Aim: centre of the view with a dynamic reticle (pog_lib/aim): the gun trails the view a little,
--     sways with the car and recoil pushes the reticle (not the camera); the player pulls it back.
--   * Reticle colour from the player's own car (first person): the car's VM traces the aim ray against its
--     own triangles (pog_ballistics.probe) a few times a second: grey = blocked by the car, amber = only
--     own glass in the way (the round breaks it), green = clear.
--   * Windows: driver / passenger keys fade the pane's meshes out (obj:setMeshAlpha) in gun.windowFadeS and
--     tell the car the pane is open so rounds pass. No real roll-down: that needs per-car jbeam edits.
--   * Ammo per weapon, short reloads you only hear, muzzle flash, quiet brass on seats/carpet.
--
-- Console:
--   pog_weapons_gun.setAim(true)        pog_weapons_gun.triggerDown() / triggerUp()
--   pog_weapons_gun.reload()            pog_weapons_gun.window("driver" | "passenger")

local B = require("pog_lib/ballistics")
local D = require("pog_lib/ballistics_data")
local A = require("pog_lib/aim")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_weapons_main" }

M.UI_EVENT = "PogGun"

M.SETTINGS = {
  ["gun.ammo"] = { type = "boolean", default = true,
    description = "Limited magazines with reloads (off = endless ammo)." },
  ["gun.reticleColours"] = { type = "boolean", default = true,
    description = "Colour the reticle by what your own car puts in the way: grey blocked, amber own glass, "
      .. "green clear (first person)." },
  ["gun.aimLag"] = { type = "number", default = 1, min = 0.25, max = 4,
    description = "How loosely the gun follows your view: above 1 the reticle trails and sways more." },
  ["gun.muzzleFlash"] = { type = "boolean", default = true, description = "Short muzzle flash at the shot." },
  ["gun.brass"] = { type = "boolean", default = true,
    description = "Quiet brass landing on seats and carpet after each shot (placeholder sound)." },
  ["gun.windowFadeS"] = { type = "number", default = 0.3, min = 0, max = 3,
    description = "Seconds a window takes to go down or up (it fades; 0 = instant)." },
}

local OWNER = "weapons.gun"
local FRAME_HZ = 240              -- scheduler runs at most once per frame: every frame
local PROBE_HZ = 15               -- own-car line-of-fire checks per second while aiming
local PROBE_LENGTH = 4            -- m along the aim ray (enough to leave any car)
local RANGE_PROBE = 400           -- m, distance readout under the reticle
local UI_HZ = 8
local RETICLE_DIST = 0.6          -- m in front of the eye: closer than the dashboard, so nothing hides it
local RETICLE_MIN_DEG = 0.45      -- angular radius of the reticle ring at rest
local RETICLE_SEGMENTS = 16
local MUZZLE_OFFSET = 0.05        -- m, rounds start this far along the aim ray
local FLASH_S = 0.05
local FLASH_DIST = 0.8            -- m: just outside a window from the driver's eye
local BRASS_DELAY = { 0.35, 0.7 } -- s after the shot
local BRASS_VOLUME = 0.12
local RELOAD_VOLUME = 0.35
local PANES_MAX_AGE = 5           -- s a car's window list stays cached
local THIRD_PERSON_TARGET = 200   -- m aim distance if nothing is hit (third person)

local COLOURS = {
  clear = { 0.25, 1, 0.35, 0.95 },
  glass = { 1, 0.72, 0.1, 0.95 },
  blocked = { 0.6, 0.6, 0.6, 0.85 },
  reload = { 1, 0.3, 0.25, 0.8 },
}

local state = {
  ctx = nil, aiming = false, aim = nil, aimTask = nil, uiTask = nil, fadeTask = nil, triggerTask = nil,
  ammo = {}, reloading = nil, probe = { status = "clear", id = 0, sentAt = -1 }, range = nil,
  panes = {}, open = {}, pendingWindow = nil, fades = {}, flashUntil = -1, lastVel = nil, lastT = nil,
  stats = nil, rngState = 1,
}

local function adapter() return rawget(_G, "pog_adapter") end
local function weapons() return rawget(_G, "pog_weapons_main") end
local function cfg(key) return state.ctx.config.get(key) end
local function now() return state.ctx.scheduler.time() end

local function rand()
  -- small LCG so the module stays deterministic in tests
  state.rngState = (state.rngState * 1103515245 + 12345) % 2147483648
  return state.rngState / 2147483648
end

local function newStats()
  return { shots = 0, dry = 0, reloads = 0, probes = 0, probeReplies = 0, probeErrors = 0, windows = 0,
    fadeErrors = 0, lastFadeError = nil, lastProbeError = nil }
end

local function currentWeapon()
  return D.weapon(cfg("weapons.weapon")) or D.weapon("pistol")
end

local function ammoOf(w)
  if state.ammo[w.id] == nil then state.ammo[w.id] = w.magazine end
  return state.ammo[w.id]
end

local function playerId() return adapter().playerVehicleId() end

-- View and aim ----------------------------------------------------------------------------------------

local function view()
  local a = adapter()
  local cam = a.camera()
  if not cam then return nil end
  local right, up = a.cameraBasis(cam.fwd)
  cam.right, cam.up = right, up
  cam.inside = a.cameraInside(cam.pos)
  return cam
end

local function aimDirection(cam)
  local oy, op = A.offset(state.aim)
  return A.direction(cam.fwd, cam.right, cam.up, oy, op)
end

local function sendProbe(cam, dir)
  local id = playerId()
  if not id then return end
  state.probe.id = state.probe.id + 1
  state.probe.sentAt = now()
  state.stats.probes = state.stats.probes + 1
  adapter().callVehicleExtensionEnsure(id, weapons().VEHICLE_EXTENSION, "probe",
    { id = state.probe.id, origin = cam.pos, dir = dir, length = PROBE_LENGTH })
end

function M.onProbe(r)
  if not state.ctx or type(r) ~= "table" then return end
  state.stats.probeReplies = state.stats.probeReplies + 1
  if r.error then
    state.stats.probeErrors = state.stats.probeErrors + 1
    state.stats.lastProbeError = tostring(r.error)
  end
  if r.id == state.probe.id then
    state.probe.status = r.status or "clear"
    state.probe.kind = r.kind
  end
end

local function drawRing(cam, dir, colour, radiusDeg)
  local a = adapter()
  local centre = B.add(cam.pos, B.scale(dir, RETICLE_DIST))
  local rad = RETICLE_DIST * math.tan(math.rad(radiusDeg))
  local prev
  for i = 0, RETICLE_SEGMENTS do
    local t = i / RETICLE_SEGMENTS * 2 * math.pi
    local p = B.add(centre, B.add(B.scale(cam.right, math.cos(t) * rad), B.scale(cam.up, math.sin(t) * rad)))
    if prev then a.drawLine(prev, p, colour) end
    prev = p
  end
  -- centre dot as a tiny cross
  local d = rad * 0.18
  a.drawLine(B.sub(centre, B.scale(cam.right, d)), B.add(centre, B.scale(cam.right, d)), colour)
  a.drawLine(B.sub(centre, B.scale(cam.up, d)), B.add(centre, B.scale(cam.up, d)), colour)
  return centre, rad
end

local function drawFlash(cam, dir)
  local a = adapter()
  local c = B.add(cam.pos, B.scale(dir, FLASH_DIST))
  local colour = { 1, 0.85, 0.45, 1 }
  for i = 0, 5 do
    local t = i / 6 * 2 * math.pi
    local spoke = B.add(B.scale(cam.right, math.cos(t)), B.scale(cam.up, math.sin(t)))
    a.drawLine(c, B.add(c, B.add(B.scale(spoke, 0.06), B.scale(dir, 0.08))), colour)
  end
end

local function carAccel(dt)
  local id = playerId()
  local v = id and adapter().velocity(id)
  if not v then return nil end
  local acc
  if state.lastVel and dt > 0 then acc = B.scale(B.sub(v, state.lastVel), 1 / dt) end
  state.lastVel = v
  return acc
end

local function aimFrame()
  if not state.ctx or not state.aiming then return end
  local t = now()
  local dt = state.lastT and (t - state.lastT) or 0
  state.lastT = t
  local cam = view()
  if not cam then return end
  local acc = carAccel(dt)
  local ar = acc and B.dot(acc, cam.right) or 0
  local au = acc and B.dot(acc, cam.up) or 0
  local yaw, pitch = A.yawPitch(cam.fwd)
  A.update(state.aim, dt, yaw, pitch, ar, au)
  local dir = aimDirection(cam)
  if cfg("gun.reticleColours") and cam.inside then
    if t - state.probe.sentAt >= 1 / PROBE_HZ then
      sendProbe(cam, dir)
      local dist = adapter().castRay(cam.pos, B.add(cam.pos, B.scale(dir, RANGE_PROBE)))
      state.range = dist
    end
  else
    state.probe.status = "clear"
  end
  local w = currentWeapon()
  local status = state.reloading and "reload" or state.probe.status
  local spread = math.max(RETICLE_MIN_DEG, (w.spreadDeg or 0) * 4)
  drawRing(cam, dir, COLOURS[status] or COLOURS.clear, spread)
  if t < state.flashUntil then drawFlash(cam, dir) end
end

-- Fire, ammo, reload ----------------------------------------------------------------------------------

local function finishReload()
  local r = state.reloading
  if not r then return end
  state.ammo[r.weapon] = r.magazine
  state.reloading = nil
  adapter().playSound2D(D.SOUNDS.magIn, RELOAD_VOLUME, 1.1)
end

--- Start a reload of the selected weapon (short; you only hear it). Returns false if not needed.
function M.reload()
  if not state.ctx or state.reloading then return false end
  local w = currentWeapon()
  if not cfg("gun.ammo") or ammoOf(w) >= w.magazine then return false end
  state.reloading = { weapon = w.id, magazine = w.magazine, untilT = now() + w.reloadS }
  state.stats.reloads = state.stats.reloads + 1
  adapter().playSound2D(D.SOUNDS.magOut, RELOAD_VOLUME, 1.0)
  state.ctx.scheduler.after(w.reloadS, finishReload, { owner = OWNER, name = "weapons.gun.reload" })
  return true
end

--- One shot of the player's gun along the reticle. Returns the shot id or nil, reason.
function M.fire()
  if not state.ctx then return nil, "not running" end
  if state.reloading then return nil, "reloading" end
  local w = currentWeapon()
  if cfg("gun.ammo") and ammoOf(w) <= 0 then
    state.stats.dry = state.stats.dry + 1
    adapter().playSound2D(D.SOUNDS.dryFire, RELOAD_VOLUME, 1.6)
    M.reload()
    return nil, "empty"
  end
  local a = adapter()
  local cam = view()
  if not cam then return nil, "no camera" end
  if not state.aim then state.aim = A.new() end
  local dir = aimDirection(cam)
  local id = playerId()
  local origin, hitOwn
  if cam.inside or not id then
    origin, hitOwn = B.add(cam.pos, B.scale(dir, MUZZLE_OFFSET)), cam.inside
  else
    -- third person: fire from the car's roof line towards the point under the reticle
    local dist = a.castRay(cam.pos, B.add(cam.pos, B.scale(dir, THIRD_PERSON_TARGET)))
    local target = B.add(cam.pos, B.scale(dir, dist or THIRD_PERSON_TARGET))
    local box = a.objectBox(id)
    if box then
      local from = B.add(box.center, { x = 0, y = 0, z = 0.35 })
      local d2 = B.norm(B.sub(target, from))
      if d2 then
        local _, tOut = B.rayBox(from, d2, 50, box, 0)
        origin, dir = B.add(from, B.scale(d2, (tOut or 0) + MUZZLE_OFFSET)), d2
      end
    end
    origin = origin or B.add(cam.pos, B.scale(dir, MUZZLE_OFFSET))
    hitOwn = false
  end
  local shot = weapons().fire({ origin = origin, dir = dir, weapon = w.id, shooterId = id, hitOwnCar = hitOwn })
  if not shot then return nil, "fire failed" end
  if cfg("gun.ammo") then state.ammo[w.id] = ammoOf(w) - 1 end
  state.stats.shots = state.stats.shots + 1
  A.kick(state.aim, w.recoil or {}, rand)
  if cfg("gun.muzzleFlash") then state.flashUntil = now() + FLASH_S end
  if cfg("gun.brass") then
    local delay = BRASS_DELAY[1] + rand() * (BRASS_DELAY[2] - BRASS_DELAY[1])
    local pitch = 1.7 + rand() * 0.5
    state.ctx.scheduler.after(delay, function() adapter().playSound2D(D.SOUNDS.brass, BRASS_VOLUME, pitch) end,
      { owner = OWNER, name = "weapons.gun.brass" })
  end
  return shot
end

--- Hold to fire: once now, then at the weapon's rate while it is automatic.
function M.triggerDown()
  if not state.ctx then return false end
  M.fire()
  local w = currentWeapon()
  if w.auto and not state.triggerTask then
    state.triggerTask = state.ctx.scheduler.every("weapons.gun.trigger", (w.rpm or 600) / 60,
      function() M.fire() end, { owner = OWNER })
  end
  return true
end

function M.triggerUp()
  if state.triggerTask and state.ctx then state.ctx.scheduler.cancel(state.triggerTask) end
  state.triggerTask = nil
end

--- Aim mode on/off: the reticle and its checks run only while aiming.
function M.setAim(on)
  if not state.ctx then return false end
  state.aiming = on and true or false
  if state.aiming then
    state.aim = state.aim or A.new()
    A.reset(state.aim)
    local scale = cfg("gun.aimLag")
    state.aim.p.stiffness = A.DEFAULTS.stiffness / scale
    state.aim.p.damping = A.DEFAULTS.damping / math.sqrt(scale)
    state.aim.p.swayGain = A.DEFAULTS.swayGain * scale
    state.lastT, state.lastVel = nil, nil
    if not state.aimTask then
      state.aimTask = state.ctx.scheduler.every("weapons.gun.aim", FRAME_HZ, aimFrame, { owner = OWNER })
    end
  else
    if state.aimTask then state.ctx.scheduler.cancel(state.aimTask) end
    state.aimTask = nil
    M.triggerUp()
  end
  M.pushUi()
  return state.aiming
end

function M.toggleAim() return M.setAim(not state.aiming) end

-- Windows ---------------------------------------------------------------------------------------------

local function fadeFrame()
  if not state.ctx then return end
  local a, t = adapter(), now()
  for i = #state.fades, 1, -1 do
    local f = state.fades[i]
    local k = f.dur > 0 and math.min(1, (t - f.t0) / f.dur) or 1
    local alpha = f.from + (f.to - f.from) * k
    for _, mesh in ipairs(f.meshes) do
      local ok, err = a.setMeshAlpha(f.vehId, alpha, mesh)
      if not ok then
        state.stats.fadeErrors = state.stats.fadeErrors + 1
        state.stats.lastFadeError = err
      end
    end
    if k >= 1 then table.remove(state.fades, i) end
  end
  if #state.fades == 0 and state.fadeTask then
    state.ctx.scheduler.cancel(state.fadeTask)
    state.fadeTask = nil
  end
end

--- Pick the driver or passenger window from the car's pane list. info = { panes, fwd, up }, carPos, cam.
-- Driver side: the side the camera is on in first person, else the left (US cars). Returns the pane or nil.
function M.choosePane(info, which, carPos, cam)
  local fwd, up = info.fwd, info.up
  if not (fwd and up and carPos) then return nil end
  local right = B.norm({ x = fwd.y * up.z - fwd.z * up.y, y = fwd.z * up.x - fwd.x * up.z,
    z = fwd.x * up.y - fwd.y * up.x })
  if not right then return nil end
  local driverSide, camF = -1, nil
  if cam and cam.inside then
    local rel = B.sub(cam.pos, carPos)
    driverSide = B.dot(rel, right) >= 0 and 1 or -1
    camF = B.dot(rel, fwd)
  end
  local function pick(side, nearF)
    local best, bestD
    for _, p in ipairs(info.panes or {}) do
      local rel = B.sub(p.centre, carPos)
      local lat, f = B.dot(rel, right), B.dot(rel, fwd)
      if (lat >= 0 and 1 or -1) == side then
        local d = nearF and math.abs(f - nearF) or -f -- no reference: the front-most pane
        if not bestD or d < bestD then best, bestD = p, d end
      end
    end
    return best
  end
  local driver = pick(driverSide, camF)
  if which == "driver" then return driver end
  local refF = driver and B.dot(B.sub(driver.centre, carPos), fwd) or camF
  return pick(-driverSide, refF)
end

local function applyWindow(vehId, info, which)
  local a = adapter()
  local pane = M.choosePane(info, which, a.position(vehId), view())
  if not pane then
    a.uiMessage("No " .. which .. " window found on this car", 2, "pogGun")
    return false
  end
  if pane.broken then
    a.uiMessage("The " .. which .. " window is already broken", 2, "pogGun")
    return false
  end
  local key = tostring(vehId)
  state.open[key] = state.open[key] or {}
  local open = not state.open[key][pane.name]
  state.open[key][pane.name] = open or nil
  a.callVehicleExtensionEnsure(vehId, weapons().VEHICLE_EXTENSION, "setPaneOpen", pane.name, open)
  state.stats.windows = state.stats.windows + 1
  local meshes = pane.meshes or {}
  if #meshes == 0 then
    a.uiMessage("Window " .. (open and "open" or "closed") .. " for bullets (no glass mesh found to fade)", 2,
      "pogGun")
  else
    state.fades[#state.fades + 1] = { vehId = vehId, meshes = meshes, from = open and 1 or 0, to = open and 0 or 1,
      t0 = now(), dur = cfg("gun.windowFadeS") }
    if not state.fadeTask then
      state.fadeTask = state.ctx.scheduler.every("weapons.gun.fade", FRAME_HZ, fadeFrame, { owner = OWNER })
    end
    fadeFrame()
  end
  M.pushUi()
  return true
end

--- Driver or passenger window down/up on the player's car.
function M.window(which)
  if not state.ctx then return false end
  local id = playerId()
  if not id then return false end
  local cached = state.panes[tostring(id)]
  if cached and now() - cached.t < PANES_MAX_AGE then
    return applyWindow(id, cached.info, which)
  end
  state.pendingWindow = { vehId = id, which = which }
  adapter().callVehicleExtensionEnsure(id, weapons().VEHICLE_EXTENSION, "panes")
  return true
end

function M.onPanes(info)
  if not state.ctx or type(info) ~= "table" or not info.vehId then return end
  -- the car's own state wins (a reset closes everything)
  local key = tostring(info.vehId)
  state.open[key] = {}
  for _, p in ipairs(info.panes or {}) do
    if p.open then state.open[key][p.name] = true end
  end
  state.panes[key] = { info = info, t = now() }
  local pw = state.pendingWindow
  if pw and pw.vehId == info.vehId then
    state.pendingWindow = nil
    applyWindow(info.vehId, info, pw.which)
  end
end

function M.onVehicleReset(vehId)
  local key = tostring(vehId)
  state.panes[key], state.open[key] = nil, nil
end

-- UI / lifecycle --------------------------------------------------------------------------------------

function M.uiState()
  if not state.ctx then return { running = false } end
  local w = currentWeapon()
  local id = playerId()
  local open = id and state.open[tostring(id)] or {}
  local openList = {}
  for name in pairs(open) do openList[#openList + 1] = name end
  table.sort(openList)
  return {
    running = true, aiming = state.aiming, weapon = w.label, weaponId = w.id,
    ammo = cfg("gun.ammo") and ammoOf(w) or nil, magazine = w.magazine,
    reloading = state.reloading and math.max(0, state.reloading.untilT - now()) or nil,
    lineOfFire = state.probe.status, firstSurface = state.probe.kind, range = state.range,
    openWindows = openList, stats = state.stats,
  }
end

function M.pushUi()
  if state.ctx then adapter().uiTrigger(M.UI_EVENT, M.uiState()) end
end

function M.uiAction(action, arg)
  if not state.ctx then return false end
  if action == "aim" then M.toggleAim()
  elseif action == "fire" then M.fire()
  elseif action == "reload" then M.reload()
  elseif action == "window" then M.window(arg == "passenger" and "passenger" or "driver")
  else return false end
  M.pushUi()
  return true
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.ammo, state.reloading, state.panes, state.open, state.fades = {}, nil, {}, {}, {}
  state.probe = { status = "clear", id = 0, sentAt = -1 }
  state.aiming, state.aim, state.flashUntil, state.pendingWindow = false, A.new(), -1, nil
  state.stats = newStats()
  state.rngState = (ctx.seed or 1) % 2147483648
  state.uiTask = ctx.scheduler.every("weapons.gun.ui", UI_HZ, M.pushUi, { owner = OWNER })
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  if not state.ctx then return end
  M.setAim(false)
  state.panes, state.open, state.fades, state.reloading = {}, {}, {}, nil
end

function M.pogStop(ctx)
  if not state.ctx then return end
  M.pogLevelEnd()
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  state.aimTask, state.uiTask, state.fadeTask, state.triggerTask = nil, nil, nil, nil
  state.ctx = nil
end

function M.pogStatus()
  return { running = state.ctx ~= nil, aiming = state.aiming, stats = state.stats, lineOfFire = state.probe.status }
end

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

return M
