-- pog_weapons_gun: the player shooting from their own car (R&D, standalone; police reaction comes later).
--
-- No gun model, no animations (Greyson, 2026-12-08). Run 4 rework:
--   * Gun out / put away (key or HUD). Only while it is out does the fire key shoot, so left click can be the
--     fire key without taking vanilla's left click away the rest of the time. Every player fire key goes
--     through here: ammo, short reloads, the weapon's fire rate, one shot per press for semi-automatics
--     (a held key's auto-repeat no longer machine-guns a .50).
--   * First person (camera inside the car): aim at the view centre with a dynamic reticle (pog_lib/aim; recoil
--     moves the reticle, not the camera). The shot comes from the camera; the vanilla driver camera moves the
--     head out of the window when the player looks far to the side.
--   * Third person (camera outside): aim with the mouse cursor (hold right mouse to swing the camera as usual,
--     let go, point, click). The shot comes from the driver's head, leaning up to ~0.55 m out of the driver's
--     window, whichever lean has the best line (pog_lib/line_of_fire, worked out by the car's VM). No muzzle
--     flash there, and tracers fade in with distance, so where the shot came from stays hidden.
--   * Line of fire, both views: grey = your car is in the way (body, pillar, dash, windshield): no shot;
--     yellow = only your side glass: the round breaks it; green = clear / open or broken window / leaning out.
--     A single grey probe between good ones does not block (line_of_fire filter).
--   * Windows: driver / passenger keys and HUD buttons. The car picks the pane (nearest its driver's eye) and
--     keeps the open state; the glass meshes fade (obj:setMeshAlpha, verified in game run 4).
--
-- Console:
--   pog_weapons_gun.setOut(true)        pog_weapons_gun.triggerDown() / triggerUp()
--   pog_weapons_gun.reload()            pog_weapons_gun.window("driver" | "passenger")

local B = require("pog_lib/ballistics")
local D = require("pog_lib/ballistics_data")
local A = require("pog_lib/aim")
local LOF = require("pog_lib/line_of_fire")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_weapons_main" }

M.UI_EVENT = "PogGun"

M.SETTINGS = {
  ["gun.ammo"] = { type = "boolean", default = true,
    description = "Limited magazines with reloads (off = endless ammo)." },
  ["gun.reticleColours"] = { type = "boolean", default = true,
    description = "Colour the reticle by what your own car puts in the way: grey blocked (no shot), yellow your "
      .. "own glass breaks, green clear." },
  ["gun.aimLag"] = { type = "number", default = 1, min = 0.25, max = 4,
    description = "How loosely the gun follows your view in first person: above 1 the reticle trails more." },
  ["gun.muzzleFlash"] = { type = "boolean", default = true,
    description = "Short muzzle flash at the shot (first person only)." },
  ["gun.brass"] = { type = "boolean", default = true,
    description = "Quiet brass landing on seats and carpet after each shot (placeholder sound)." },
  ["gun.windowFadeS"] = { type = "number", default = 0.3, min = 0, max = 3,
    description = "Seconds a window takes to go down or up (it fades; 0 = instant)." },
}

local OWNER = "weapons.gun"
local FRAME_HZ = 240              -- scheduler runs at most once per frame: every frame
local PROBE_HZ = 15               -- own-car line-of-fire checks per second while the gun is out
local PROBE_LENGTH = 4            -- m along the aim ray (enough to leave any car)
local RANGE_PROBE = 400           -- m, distance readout under the reticle (first person)
local UI_HZ = 8
local RETICLE_DIST = 0.6          -- m in front of the eye: closer than the dashboard, so nothing hides it
local RETICLE_MIN_DEG = 0.45      -- angular radius of the reticle ring at rest
local RETICLE_SEGMENTS = 16
local TP_RETICLE_RAD = 0.006      -- third person: ring radius per metre of distance to the target
local TP_RETICLE_MIN = 0.05       -- m
local TP_ORIGIN_MAX_AGE = 0.6     -- s a probe's lean origin stays usable for a shot
local TP_TARGET_MAX_AGE = 1.0     -- s the last cursor target stays usable when the cursor is over the sky
local MUZZLE_OFFSET = 0.05        -- m, rounds start this far along the aim ray
local FLASH_S = 0.05
local FLASH_DIST = 0.8            -- m: just outside a window from the driver's eye
local BRASS_DELAY = { 0.35, 0.7 } -- s after the shot
local BRASS_VOLUME = 0.12
local RELOAD_VOLUME = 0.35
local WINDOW_DEBOUNCE_S = 0.6     -- s: a second press while the car has not answered is ignored
local FALLBACK_ROOF = 0.35        -- m above the box centre: third-person origin when the car has no eye

local COLOURS = {
  clear = { 0.25, 1, 0.35, 0.95 },
  glass = { 1, 0.85, 0.1, 0.95 },
  blocked = { 0.6, 0.6, 0.6, 0.85 },
  reload = { 1, 0.3, 0.25, 0.8 },
}

local state = {
  ctx = nil, out = false, aim = nil, aimTask = nil, uiTask = nil, fadeTask = nil, triggerTask = nil,
  held = false, ammo = {}, reloading = nil, filter = nil, mode = nil,
  probe = { id = 0, sentAt = -1, originRel = nil, originT = -1 }, target = nil, range = nil,
  windows = { pending = {}, faded = {}, open = {}, nextId = 0 }, fades = {}, flashUntil = -1,
  lastVel = nil, lastT = nil, stats = nil, rngState = 1,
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
  return { shots = 0, dry = 0, reloads = 0, refused = 0, cycling = 0, probes = 0, probeReplies = 0,
    probeErrors = 0, windows = 0, fadeErrors = 0, lastFadeError = nil, lastProbeError = nil, noTarget = 0 }
end

local function currentWeapon()
  return D.weapon(cfg("weapons.weapon")) or D.weapon("pistol")
end

local function ammoOf(w)
  if state.ammo[w.id] == nil then state.ammo[w.id] = w.magazine end
  return state.ammo[w.id]
end

local function playerId() return adapter().playerVehicleId() end

function M.isRunning() return state.ctx ~= nil end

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

--- Third-person target: the point under the mouse cursor, or the last one for a moment (cursor over the sky).
local function cursorTarget(t)
  local hit = adapter().mouseHit()
  if hit and hit.pos then
    state.target = { pos = hit.pos, t = t, objectId = hit.objectId }
  elseif state.target and t - state.target.t > TP_TARGET_MAX_AGE then
    state.target = nil
  end
  return state.target and state.target.pos
end

local function sendProbe(req)
  local id = playerId()
  if not id then return end
  state.probe.id = state.probe.id + 1
  state.probe.sentAt = now()
  req.id = state.probe.id
  state.stats.probes = state.stats.probes + 1
  adapter().callVehicleExtensionEnsure(id, weapons().VEHICLE_EXTENSION, "probe", req)
end

function M.onProbe(r)
  if not state.ctx or type(r) ~= "table" then return end
  state.stats.probeReplies = state.stats.probeReplies + 1
  if r.error then
    state.stats.probeErrors = state.stats.probeErrors + 1
    state.stats.lastProbeError = tostring(r.error)
  end
  -- replies come back in order; an older one for the other view mode is ignored
  if (r.id or 0) < state.probe.id - 2 or (r.mode and r.mode ~= state.mode) then return end
  local t = now()
  LOF.update(state.filter, r.status or "clear", t)
  state.probe.kind = r.kind
  if r.originRel then
    state.probe.originRel, state.probe.originT, state.probe.lean = r.originRel, t, r.lean
  end
  state.probe.noEye = r.noEye
end

local function drawRingAt(centre, right, up, rad, colour)
  local a = adapter()
  local prev
  for i = 0, RETICLE_SEGMENTS do
    local th = i / RETICLE_SEGMENTS * 2 * math.pi
    local p = B.add(centre, B.add(B.scale(right, math.cos(th) * rad), B.scale(up, math.sin(th) * rad)))
    if prev then a.drawLine(prev, p, colour) end
    prev = p
  end
  local d = rad * 0.18
  a.drawLine(B.sub(centre, B.scale(right, d)), B.add(centre, B.scale(right, d)), colour)
  a.drawLine(B.sub(centre, B.scale(up, d)), B.add(centre, B.scale(up, d)), colour)
end

local function drawFlash(cam, dir)
  local a = adapter()
  local c = B.add(cam.pos, B.scale(dir, FLASH_DIST))
  local colour = { 1, 0.85, 0.45, 1 }
  for i = 0, 5 do
    local th = i / 6 * 2 * math.pi
    local spoke = B.add(B.scale(cam.right, math.cos(th)), B.scale(cam.up, math.sin(th)))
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

local function statusColour()
  if state.reloading then return COLOURS.reload end
  if not cfg("gun.reticleColours") then return COLOURS.clear end
  return COLOURS[LOF.shown(state.filter)] or COLOURS.clear
end

local function aimFrame()
  if not state.ctx or not state.out then return end
  local t = now()
  local dt = state.lastT and (t - state.lastT) or 0
  state.lastT = t
  local cam = view()
  if not cam then return end
  local mode = cam.inside and "fp" or "tp"
  if mode ~= state.mode then
    state.mode = mode
    state.filter = LOF.newFilter()
    state.probe.originRel = nil
    A.reset(state.aim)
  end
  local probeDue = t - state.probe.sentAt >= 1 / PROBE_HZ
  if mode == "fp" then
    local acc = carAccel(dt)
    local yaw, pitch = A.yawPitch(cam.fwd)
    A.update(state.aim, dt, yaw, pitch, acc and B.dot(acc, cam.right) or 0, acc and B.dot(acc, cam.up) or 0)
    local dir = aimDirection(cam)
    if probeDue then
      sendProbe({ origin = cam.pos, dir = dir, length = PROBE_LENGTH })
      state.range = adapter().castRay(cam.pos, B.add(cam.pos, B.scale(dir, RANGE_PROBE)))
    end
    local w = currentWeapon()
    local radDeg = math.max(RETICLE_MIN_DEG, (w.spreadDeg or 0) * 4)
    drawRingAt(B.add(cam.pos, B.scale(dir, RETICLE_DIST)), cam.right, cam.up,
      RETICLE_DIST * math.tan(math.rad(radDeg)), statusColour())
    if t < state.flashUntil then drawFlash(cam, dir) end
  else
    local target = cursorTarget(t)
    if target then
      if probeDue then sendProbe({ target = target }) end
      local dist = B.len(B.sub(target, cam.pos))
      state.range = dist
      drawRingAt(target, cam.right, cam.up, math.max(TP_RETICLE_MIN, dist * TP_RETICLE_RAD), statusColour())
    end
  end
end

-- Fire, ammo, reload ----------------------------------------------------------------------------------

local function finishReload()
  local r = state.reloading
  if not r then return end
  state.ammo[r.weapon] = r.magazine
  state.reloading = nil
  adapter().playSound2D(D.SOUNDS.magIn, RELOAD_VOLUME, 1.1)
  M.pushUi()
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
  M.pushUi()
  return true
end

--- Where a third-person shot starts: the car's best lean origin from the last probe, else the roof line.
local function thirdPersonOrigin(id, target, t)
  local a = adapter()
  local p = state.probe
  local carPos = a.position(id)
  if p.originRel and carPos and t - p.originT <= TP_ORIGIN_MAX_AGE then
    return B.add(carPos, p.originRel), true
  end
  local box = a.objectBox(id)
  if not box then return nil end
  local from = B.add(box.center, { x = 0, y = 0, z = FALLBACK_ROOF })
  local d = B.norm(B.sub(target, from))
  if not d then return nil end
  local _, tOut = B.rayBox(from, d, 50, box, 0)
  return B.add(from, B.scale(d, (tOut or 0) + MUZZLE_OFFSET)), false
end

--- One shot of the player's gun. Returns the shot id or nil, reason
-- (holstered, reloading, empty, blocked, cycling, no camera, no target, fire failed).
function M.fire()
  if not state.ctx then return nil, "not running" end
  if not state.out then return nil, "holstered" end
  if state.reloading then return nil, "reloading" end
  local w = currentWeapon()
  if cfg("gun.ammo") and ammoOf(w) <= 0 then
    state.stats.dry = state.stats.dry + 1
    adapter().playSound2D(D.SOUNDS.dryFire, RELOAD_VOLUME, 1.6)
    M.reload()
    return nil, "empty"
  end
  local t = now()
  if cfg("gun.reticleColours") and not LOF.canFire(state.filter, t) then
    state.stats.refused = state.stats.refused + 1
    return nil, "blocked"
  end
  local cam = view()
  if not cam then return nil, "no camera" end
  local id = playerId()
  local origin, dir, hitOwn
  if cam.inside or not id then
    dir = aimDirection(cam)
    origin, hitOwn = B.add(cam.pos, B.scale(dir, MUZZLE_OFFSET)), cam.inside and id ~= nil
  else
    local target = cursorTarget(t)
    if not target then
      state.stats.noTarget = state.stats.noTarget + 1
      return nil, "no target"
    end
    origin, hitOwn = thirdPersonOrigin(id, target, t)
    dir = origin and B.norm(B.sub(target, origin))
    if not dir then return nil, "no target" end
  end
  local shot, why = weapons().fire({ origin = origin, dir = dir, weapon = w.id, shooterId = id, hitOwnCar = hitOwn,
    rateLimit = true, interior = cam.inside and id ~= nil })
  if not shot then
    if why == "cycling" then state.stats.cycling = state.stats.cycling + 1 end
    return nil, why or "fire failed"
  end
  if cfg("gun.ammo") then state.ammo[w.id] = ammoOf(w) - 1 end
  state.stats.shots = state.stats.shots + 1
  if cam.inside then
    A.kick(state.aim, w.recoil or {}, rand)
    if cfg("gun.muzzleFlash") then state.flashUntil = t + FLASH_S end
  end
  if cfg("gun.brass") then
    local delay = BRASS_DELAY[1] + rand() * (BRASS_DELAY[2] - BRASS_DELAY[1])
    local pitch = 1.7 + rand() * 0.5
    state.ctx.scheduler.after(delay, function() adapter().playSound2D(D.SOUNDS.brass, BRASS_VOLUME, pitch) end,
      { owner = OWNER, name = "weapons.gun.brass" })
  end
  return shot
end

--- Press the trigger: one shot now, then at the weapon's rate while held if it is automatic. A key's
-- auto-repeat while held does nothing. opts.draw takes the gun out first (the old test fire keys).
function M.triggerDown(opts)
  if not state.ctx then return false end
  if state.held then return true end
  state.held = true
  if opts and opts.draw and not state.out then M.setOut(true) end
  M.fire()
  local w = currentWeapon()
  if w.auto and not state.triggerTask then
    state.triggerTask = state.ctx.scheduler.every("weapons.gun.trigger", (w.rpm or 600) / 60,
      function() M.fire() end, { owner = OWNER })
  end
  return true
end

function M.triggerUp()
  state.held = false
  if state.triggerTask and state.ctx then state.ctx.scheduler.cancel(state.triggerTask) end
  state.triggerTask = nil
end

--- Gun out (reticle, line-of-fire checks, fire key live) or put away.
function M.setOut(on)
  if not state.ctx then return false end
  state.out = on and true or false
  if state.out then
    state.aim = state.aim or A.new()
    A.reset(state.aim)
    local scale = cfg("gun.aimLag")
    state.aim.p.stiffness = A.DEFAULTS.stiffness / scale
    state.aim.p.damping = A.DEFAULTS.damping / math.sqrt(scale)
    state.aim.p.swayGain = A.DEFAULTS.swayGain * scale
    state.lastT, state.lastVel, state.mode = nil, nil, nil
    state.filter = LOF.newFilter()
    if not state.aimTask then
      state.aimTask = state.ctx.scheduler.every("weapons.gun.aim", FRAME_HZ, aimFrame, { owner = OWNER })
    end
    aimFrame()
  else
    if state.aimTask then state.ctx.scheduler.cancel(state.aimTask) end
    state.aimTask = nil
    M.triggerUp()
  end
  M.pushUi()
  return state.out
end

function M.toggleOut() return M.setOut(not state.out) end
-- older names (keys bound in the first gun build)
M.setAim, M.toggleAim = M.setOut, M.toggleOut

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

local function fade(vehId, meshes, to)
  -- a newer fade of the same meshes replaces an older one (fast double presses)
  for i = #state.fades, 1, -1 do
    local f = state.fades[i]
    if f.vehId == vehId and f.meshes[1] == meshes[1] then table.remove(state.fades, i) end
  end
  local key = tostring(vehId)
  state.windows.faded[key] = state.windows.faded[key] or {}
  for _, m in ipairs(meshes) do state.windows.faded[key][m] = (to < 1) or nil end
  state.fades[#state.fades + 1] = { vehId = vehId, meshes = meshes, from = 1 - to, to = to, t0 = now(),
    dur = cfg("gun.windowFadeS") }
  if not state.fadeTask then
    state.fadeTask = state.ctx.scheduler.every("weapons.gun.fade", FRAME_HZ, fadeFrame, { owner = OWNER })
  end
  fadeFrame()
end

--- Driver or passenger window down/up on the player's car (the car decides the pane and the state).
function M.window(which)
  if not state.ctx then return false end
  which = which == "passenger" and "passenger" or "driver"
  local id = playerId()
  if not id then return false end
  local w = state.windows
  local pend = w.pending[which]
  if pend and now() - pend.t < WINDOW_DEBOUNCE_S then return false end
  w.nextId = w.nextId + 1
  w.pending[which] = { t = now(), id = w.nextId, vehId = id }
  adapter().callVehicleExtensionEnsure(id, weapons().VEHICLE_EXTENSION, "toggleWindow", which, w.nextId)
  return true
end

function M.onWindow(r)
  if not state.ctx or type(r) ~= "table" or not r.vehId then return end
  local w = state.windows
  local which = r.which == "passenger" and "passenger" or "driver"
  if w.pending[which] and w.pending[which].id == r.id then w.pending[which] = nil end
  local a = adapter()
  local key = tostring(r.vehId)
  w.open[key] = w.open[key] or {}
  if r.error then
    a.uiMessage("Window: " .. tostring(r.error), 2, "pogGun")
    return
  end
  if not r.found then
    a.uiMessage("No " .. which .. " window found on this car", 2, "pogGun")
    return
  end
  local meshes = r.meshes or {}
  if r.broken then
    w.open[key][which] = nil
    -- show the broken glass if we had faded it away
    if #meshes > 0 and w.faded[key] and w.faded[key][meshes[1]] then fade(r.vehId, meshes, 1) end
    a.uiMessage("The " .. which .. " window is broken", 2, "pogGun")
    M.pushUi()
    return
  end
  state.stats.windows = state.stats.windows + 1
  w.open[key][which] = r.open and r.pane or nil
  if #meshes == 0 then
    a.uiMessage("Window " .. (r.open and "open" or "closed") .. " for bullets (no glass mesh found to fade)", 2,
      "pogGun")
  else
    fade(r.vehId, meshes, r.open and 0 or 1)
  end
  M.pushUi()
end

--- The car was reset: its windows are up again; show any glass we faded.
function M.onVehicleReset(vehId)
  local key = tostring(vehId)
  local faded = state.windows.faded[key]
  if faded and state.ctx then
    for i = #state.fades, 1, -1 do
      if state.fades[i].vehId == vehId then table.remove(state.fades, i) end
    end
    for mesh in pairs(faded) do adapter().setMeshAlpha(vehId, 1, mesh) end
  end
  state.windows.faded[key], state.windows.open[key] = nil, nil
end

-- UI / lifecycle --------------------------------------------------------------------------------------

function M.uiState()
  if not state.ctx then return { running = false } end
  local w = currentWeapon()
  local id = playerId()
  local open = id and state.windows.open[tostring(id)] or {}
  return {
    running = true, out = state.out, aiming = state.out, mode = state.mode, weapon = w.label, weaponId = w.id,
    ammo = cfg("gun.ammo") and ammoOf(w) or nil, magazine = w.magazine,
    reloading = state.reloading and math.max(0, state.reloading.untilT - now()) or nil,
    lineOfFire = state.filter and LOF.shown(state.filter) or "clear", firstSurface = state.probe.kind,
    range = state.range, driverOpen = open.driver ~= nil, passengerOpen = open.passenger ~= nil,
    lean = state.probe.lean, stats = state.stats,
  }
end

function M.pushUi()
  if state.ctx then adapter().uiTrigger(M.UI_EVENT, M.uiState()) end
end

function M.uiAction(action, arg)
  if not state.ctx then return false end
  if action == "aim" or action == "out" then M.toggleOut()
  elseif action == "fire" then M.fire()
  elseif action == "reload" then M.reload()
  elseif action == "window" then M.window(arg)
  else return false end
  M.pushUi()
  return true
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.ammo, state.reloading, state.fades = {}, nil, {}
  state.windows = { pending = {}, faded = {}, open = {}, nextId = 0 }
  state.probe = { id = 0, sentAt = -1, originRel = nil, originT = -1 }
  state.out, state.aim, state.flashUntil, state.held, state.mode = false, A.new(), -1, false, nil
  state.filter, state.target = LOF.newFilter(), nil
  state.stats = newStats()
  state.rngState = (ctx.seed or 1) % 2147483648
  state.uiTask = ctx.scheduler.every("weapons.gun.ui", UI_HZ, M.pushUi, { owner = OWNER })
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  if not state.ctx then return end
  M.setOut(false)
  state.fades, state.reloading = {}, nil
  state.windows = { pending = {}, faded = {}, open = {}, nextId = 0 }
end

function M.pogStop(ctx)
  if not state.ctx then return end
  local id = playerId()
  if id then M.onVehicleReset(id) end -- put faded glass back
  M.pogLevelEnd()
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  state.aimTask, state.uiTask, state.fadeTask, state.triggerTask = nil, nil, nil, nil
  state.ctx = nil
end

function M.pogStatus()
  return { running = state.ctx ~= nil, out = state.out, mode = state.mode, stats = state.stats,
    lineOfFire = state.filter and LOF.shown(state.filter) or "clear" }
end

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

return M
