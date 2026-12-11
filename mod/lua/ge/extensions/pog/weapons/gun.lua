-- pog_weapons_gun: the player shooting from their own car (R&D, standalone; police reaction comes later).
--
-- No gun model, no animations (Greyson, 2026-12-08). Aiming, rebuilt after run 4 felt janky (pog_lib/drive_aim):
--   * Gun out / put away (key or HUD). Only while it is out does the fire key (left mouse suggested) shoot.
--     Every player fire key goes through here: ammo, short reloads, the weapon's fire rate, one shot per press
--     for semi-automatics.
--   * First person: a fixed HUD crosshair (POG Gun app) at the screen centre; aim by moving the camera (vanilla
--     controls); nothing lags. The aim point is what lies under the crosshair (own car ignored); the round
--     leaves a hidden muzzle just outside the window on that side.
--   * Third person (Greyson 2026-12-10, free-cursor drive-bys): the crosshair is the mouse cursor and rounds
--     go at whatever is under it, with the same window rules. Holding right mouse swings the camera as usual;
--     the crosshair hides and the trigger holds while the mouse turns the camera (drive_aim.thirdPersonMode).
--     gun.cursorAim off, or a camera turned by pad / keys = the fixed crosshair a little above the centre.
--   * Crosshair colours: white = clear, yellow = your closed side window breaks on the first shot, red = no
--     shot (within gun.frontBlockDeg of straight ahead, i.e. through the windshield, or your own car in the way).
--     The gap shows the current spread (recoil bloom); a hit marker flashes when a round hits a car.
--   * Windows: driver / passenger keys and HUD buttons; the car picks the pane and keeps the open state; the
--     glass meshes fade (obj:setMeshAlpha, verified in game run 4).
--
-- Console:
--   pog_weapons_gun.setOut(true)        pog_weapons_gun.triggerDown() / triggerUp()
--   pog_weapons_gun.reload()            pog_weapons_gun.window("driver" | "passenger")

local B = require("pog_lib/ballistics")
local D = require("pog_lib/ballistics_data")
local DA = require("pog_lib/drive_aim")
local GM = require("pog_lib/gun_mech")
local IS = require("pog_lib/impact_sound")
local MF = require("pog_lib/muzzle_flash")
local S = require("pog_lib/gun_steadiness")
local X = require("pog_lib/crosshair")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter",
  "pog_weapons_main" }

M.UI_EVENT = "PogGun"
M.CARS_FILE = "settings/pog/gun/cars.json" -- gun per car (model and config file)
M.AIM_EVENT = "PogGunAim"

M.SETTINGS = {
  ["gun.weapon"] = { type = "enum", values = D.GUN_ORDER, default = "glock",
    description = "The weapon in your hand: any weapon (street guns, police guns, test guns). Next / previous "
      .. "weapon keys cycle it." },
  ["gun.ammo"] = { type = "boolean", default = true,
    description = "Limited magazines with reloads (off = endless ammo)." },
  ["gun.frontBlockDeg"] = { type = "number", default = DA.FRONT_BLOCK_DEG, min = 0, max = 90,
    description = "No shots this many degrees either side of straight ahead (the windshield); 0 = allowed." },
  ["gun.crosshairRaise"] = { type = "number", default = DA.TP_RAISE, min = 0, max = 0.6,
    description = "Third person: crosshair height above the screen centre (fraction of half the screen)." },
  ["gun.movingAccuracy"] = { type = "number", default = 1, min = 0, max = 3,
    description = "How much speed and bumps open up your shots (0 = a moving car shoots like a parked one)." },
  ["gun.muzzleFlash"] = { type = "boolean", default = true,
    description = "Short muzzle flash at the gun (a star burst for about 60 ms)." },
  ["gun.muzzleFlashSize"] = { type = "number", default = 1, min = 0.2, max = 3,
    description = "Size of the muzzle flash (1 = normal). Up close it never gets larger than a small spot on "
      .. "screen, whatever this says." },
  ["gun.firstPersonOnly"] = { type = "boolean", default = false,
    description = "The gun is put away while the camera is outside the car (orbit and other third-person "
      .. "views) and comes back out in first person. Off = shoot in third person too (gun.cursorAim)." },
  ["gun.cursorAim"] = { type = "boolean", default = true,
    description = "Third person: aim with the mouse cursor (the crosshair follows it; hold right mouse to swing "
      .. "the camera). Off = a fixed crosshair a little above the screen centre." },
  ["gun.gameCrosshair"] = { type = "boolean", default = true,
    description = "Third person: the game itself draws the crosshair at the mouse pointer every frame (no lag). "
      .. "Off = the HUD app draws it (a few frames behind the pointer)." },
  ["gun.hidePointer"] = { type = "boolean", default = true,
    description = "Third person, gun out: hide the game's mouse pointer over the 3D view (the crosshair is the "
      .. "pointer); it comes back over HUD apps, with the gun away and in first person." },
  ["gun.centreDot"] = { type = "boolean", default = true,
    description = "Small dot in the middle of the crosshair." },
  ["gun.orbitSeatPrompt"] = { type = "boolean", default = false,
    description = "Outside views of your car: keep the game's seat-swap outline and \"Sit here\" prompt. Off = "
      .. "they are gone there (doors, hood, trunk and cabin switches still work); always there in first person "
      .. "and on foot." },
  ["gun.brass"] = { type = "boolean", default = true,
    description = "Quiet brass landing on seats and carpet after each shot (placeholder sound)." },
  ["gun.perCar"] = { type = "boolean", default = true,
    description = "Each car keeps its own gun: switching to a car brings back the gun you last picked in it." },
  ["gun.windowFadeS"] = { type = "number", default = 0.3, min = 0, max = 3,
    description = "Seconds a window takes to go down or up (it fades; 0 = instant)." },
}

local OWNER = "weapons.gun"
local FRAME_HZ = 240              -- scheduler runs at most once per frame: every frame
local AIM_HZ = 30                 -- aim point, status and crosshair updates per second
local UI_HZ = 8
local SEAT_PROMPT_RANGE_M = 40    -- m around the player's car whose seat-swap prompts go in outside views
local BRASS_DELAY = { 0.35, 0.7 } -- s after the shot (or after a shotgun's pump) until the case lands
local MECH_VOLUME = 0.55          -- handling recordings (close-miked real guns, pog_lib/gun_mech)
local CASE_VOLUME = 0.225         -- spent case landing in the car, before impact_sound's own volume (halved
                                  -- 2026-12-11 night, Greyson: "1/2 volume and frequency")
local CASE_EVERY = 2              -- a case is heard after every CASE_EVERY-th shot (and half a revolver's cases)
local CASE_AFTER_PUMP_S = 0.12    -- s after the pump stroke the shotgun shell lands
local RELOAD_VOLUME = 0.35        -- the game's placeholder events, for a gun without recordings
local WINDOW_DEBOUNCE_S = 0.6     -- s: a second press while the car has not answered is ignored
local EYE_RETRY_S = 2             -- s before asking a car for its driver's eye again
local CURSOR_MOVE_FRAC = 0.002    -- of the view: a smaller cursor change between samples is not a mouse move
local WALK_FIRST_PERSON_CAMERA = "unicycle" -- the game's on-foot camera (first person); orbit etc. = third

local state = {
  ctx = nil, out = false, aimTask = nil, uiTask = nil, fadeTask = nil, triggerTask = nil, hitToken = nil,
  held = false, ammo = {}, reloading = nil, aim = nil, lastAimT = -1, flashUntil = -1, flashAt = nil,
  eye = { vehId = nil, askedAt = -math.huge, data = nil, nextId = 0 },
  windows = { pending = {}, faded = {}, open = {}, broken = {}, known = {}, probed = {}, nextId = 0 }, fades = {},
  hits = 0, stats = nil, rngState = 1,
  steady = S.new(), steadyFor = nil, steadyAt = nil, -- the car's speed and jolts (pog_lib/gun_steadiness)
  cars = nil, carFor = nil, carKey = nil,           -- gun per car: { [key] = weaponId }, the car it was read for
  cursor = {}, mouseLocked = false,                 -- third person: last cursor { fx, fy, aspect, movedAt }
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
  return { shots = 0, dry = 0, reloads = 0, refused = 0, cycling = 0, windows = 0, windowsBroken = 0,
    fadeErrors = 0, lastFadeError = nil, eyeRequests = 0, eyeReplies = 0, hits = 0, switches = 0, orbitHeld = 0 }
end

local function currentWeapon()
  return D.weapon(cfg("gun.weapon")) or D.weapon(D.GUN_ORDER[1])
end

local function ammoOf(w)
  if state.ammo[w.id] == nil then state.ammo[w.id] = w.magazine end
  return state.ammo[w.id]
end

local function playerId() return adapter().playerVehicleId() end

function M.isRunning() return state.ctx ~= nil end

-- Aim -------------------------------------------------------------------------------------------------

local function view()
  local a = adapter()
  local cam = a.camera()
  if not cam then return nil end
  local right, up = a.cameraBasis(cam.fwd)
  cam.right, cam.up = right, up
  cam.inside = a.firstPersonView(cam.pos)
  -- on foot the game's walking camera "unicycle" is the first-person view (Greyson 2026-12-10: the HUD said
  -- "3rd person" after stepping out in first person)
  if a.isWalking() then
    cam.onFoot = true
    local name = a.activeCameraName()
    if name then cam.inside = name == WALK_FIRST_PERSON_CAMERA end
  end
  return cam
end

--- Is the camera in a third-person view of the car the player drives?
-- Greyson, first run 2026-12-09: "whenever you go to third person a.k.a. orbit view around the car just force
-- us to put the gun away" (the crosshair there annoyed him; a separate third-person shooting system comes
-- later). The game's camera mode decides (adapter.firstPersonView: driver and seat cameras are first person,
-- even with the head turned out of the window); only without a mode name does the camera's position decide.
-- Never on foot: there is no car to sit in.
local function thirdPerson()
  if not cfg("gun.firstPersonOnly") then return false end
  local a = adapter()
  if a.isWalking() then return false end
  local cam = a.camera()
  return cam ~= nil and not a.firstPersonView(cam.pos)
end

--- The player car's driver eye (car-frame offsets), asked from its VM once per car (and again after a reset).
local function eyeOf(id)
  local e = state.eye
  if e.vehId ~= id then e.vehId, e.data, e.askedAt = id, nil, -math.huge end
  if not e.data and now() - e.askedAt >= EYE_RETRY_S then
    e.askedAt = now()
    e.nextId = e.nextId + 1
    state.stats.eyeRequests = state.stats.eyeRequests + 1
    adapter().callVehicleExtensionEnsure(id, weapons().VEHICLE_EXTENSION, "eyeInfo", e.nextId)
  end
  return e.data
end

function M.onEye(r)
  if not state.ctx or type(r) ~= "table" then return end
  state.stats.eyeReplies = state.stats.eyeReplies + 1
  if r.vehId ~= state.eye.vehId then return end
  if r.found then
    state.eye.data = { f = r.f, r = r.r, u = r.u, side = r.side, glassR = r.glassR, source = r.source }
    state.ctx.log.info(OWNER, "car %s: driver's head from %s at f %.2f r %.2f u %.2f m, driver glass %s",
      tostring(r.vehId), tostring(r.source or "?"), tonumber(r.f) or 0, tonumber(r.r) or 0, tonumber(r.u) or 0,
      r.glassR and string.format("glass %.2f m across", r.glassR) or "not found (glass taken from the box side)")
  elseif state.eye.warnedFor ~= r.vehId then -- asked again every EYE_RETRY_S: say it once per car
    state.eye.warnedFor = r.vehId
    state.ctx.log.warn(OWNER, "car %s: no driver camera%s: the gun hand is guessed from the car's box",
      tostring(r.vehId), r.error and (" (" .. tostring(r.error) .. ")") or "")
  end
end

--- Ask the player's car once which side windows it has (a car with no glass on a side shoots clear there).
-- Replies come to M.onWindowInfo; asked again after EYE_RETRY_S without an answer and after a reset.
local function probeWindows(id)
  local key = tostring(id)
  local w = state.windows
  if w.known[key] then return end
  local asked = w.probed[key]
  if asked and now() - asked < EYE_RETRY_S then return end
  w.probed[key] = now()
  w.nextId = w.nextId + 1
  state.stats.windowProbes = (state.stats.windowProbes or 0) + 1
  adapter().callVehicleExtensionEnsure(id, weapons().VEHICLE_EXTENSION, "windowInfo", w.nextId)
end

--- The car's answer: { vehId, driver = { found, broken }, passenger = { found, broken } }. No pane or a
-- broken one on a side = nothing to break there (clear crosshair).
function M.onWindowInfo(r)
  if not state.ctx or type(r) ~= "table" or not r.vehId or r.error then return end
  local key = tostring(r.vehId)
  local w = state.windows
  w.known[key] = true
  w.broken[key] = w.broken[key] or {}
  for _, which in ipairs({ "driver", "passenger", "rear" }) do
    local side = r[which]
    if type(side) == "table" and (side.found == false or side.broken) then w.broken[key][which] = true end
  end
end

--- Third person: read the mouse cursor (kept as fractions of the view; the last known position stays when the
-- game hides the cursor) and how the camera was last turned; return the aim mode (drive_aim.thirdPersonMode).
local function sampleCursor()
  local cur = state.cursor
  local c = adapter().cursor()
  if c then
    local fx, fy = c.x / c.w, c.y / c.h
    if cur.fx == nil or math.abs(fx - cur.fx) > CURSOR_MOVE_FRAC or math.abs(fy - cur.fy) > CURSOR_MOVE_FRAC then
      cur.movedAt = now()
    end
    cur.fx, cur.fy, cur.aspect, cur.h = fx, fy, c.w / c.h, c.h
  end
  return cur
end

local function thirdPersonAimMode()
  local a = adapter()
  local cur = sampleCursor()
  local turn = a.cameraTurn()
  local t = now()
  return DA.thirdPersonMode({ enabled = cfg("gun.cursorAim"), locked = state.mouseLocked, cursor = cur.fx ~= nil,
    cursorMovedAt = cur.movedAt, rotatedAt = turn and (t - turn.agoS) or nil, rotatedBy = turn and turn.by,
    now = t })
end

--- First thing under the crosshair: castRayStatic for the world, box tests for other cars (own car ignored).
-- Returns the point rounds are sent at, the distance to what is under the crosshair, and the car hit.
-- On a car the point is CONVERGE_DEPTH_M inside its box along the eye ray, not the box face: the hand
-- sits away from the eye, and a round aimed at the face (often the glass) kept climbing past it into the
-- roof or the sky (run 8 windshield video). Aimed inside, it crosses the eye ray where the player looks.
local CONVERGE_DEPTH_M = 1.0
local WALK_MUZZLE_BELOW_TOP_M = 0.3 -- about shoulder height on the walking character
local function aimPoint(origin, dir, ownId)
  local a = adapter()
  local dist = a.castRay(origin, B.add(origin, B.scale(dir, DA.RANGE)))
  local targetId, aimDist
  for _, vid in ipairs(a.vehicleIds() or {}) do
    if vid ~= ownId then
      local box = a.objectBox(vid)
      local tIn, tOut
      if box then tIn, tOut = B.rayBox(origin, dir, dist or DA.RANGE, box, 0) end
      if tIn and tIn > 0 and tIn < (dist or DA.RANGE) then
        dist, targetId = tIn, vid
        aimDist = tIn + math.min(CONVERGE_DEPTH_M, ((tOut or tIn) - tIn) / 2)
      end
    end
  end
  aimDist = targetId and aimDist or dist or DA.RANGE
  return B.add(origin, B.scale(dir, aimDist)), dist, targetId
end

--- Everything about the shot the player would fire now (see pog_lib/drive_aim), or nil without a camera.
local function computeAim()
  local cam = view()
  if not cam then return nil end
  local a = adapter()
  local id = playerId()
  local mode = cam.inside and "fp" or (a.isWalking() and "centre" or thirdPersonAimMode())
  local origin, dir
  if mode == "cursor" then
    local cur = state.cursor
    origin, dir = DA.cursorRay(cam, cur.fx, cur.fy, cur.aspect)
  else
    origin, dir = DA.aimRay(cam, cam.inside, cfg("gun.crosshairRaise"))
  end
  local target, dist, targetId = aimPoint(origin, dir, id)
  local aim = { inside = cam.inside, mode = mode, fovDeg = cam.fovDeg, target = target, dist = dist,
    targetId = targetId, status = "clear", muzzle = B.add(origin, B.scale(dir, 0.05)), onFoot = cam.onFoot }
  if mode == "cursor" then
    aim.cursor = { x = state.cursor.fx, y = state.cursor.fy }
    -- over a HUD app the pointer is the game's again: no crosshair, and a click there is for the app
    aim.overUi = a.mouseOverUi() or nil
  end
  -- On foot (vanilla walking mode) there is no window to shoot from: rounds leave from the camera in
  -- first person, from just under the top of the walker in third person.
  if a.isWalking() then
    local body = id and a.objectBox(id)
    if not cam.inside and body then
      aim.muzzle = B.add(body.center, { x = 0, y = 0, z = body.half[3] - WALK_MUZZLE_BELOW_TOP_M })
    end
    aim.outsideMix = 1
    return aim
  end
  local carPos = id and a.position(id)
  local fwd = id and a.direction(id)
  local box = id and a.objectBox(id)
  if not (carPos and fwd and box) then return aim end
  local eye = eyeOf(id)
  probeWindows(id)
  local key = tostring(id)
  local open, broken = state.windows.open[key] or {}, state.windows.broken[key] or {}
  local shot = DA.solve({ box = box, fr = DA.frame(fwd), carPos = carPos, eye = eye, eyeSide = eye and eye.side,
    target = target, frontBlockDeg = cfg("gun.frontBlockDeg"),
    windows = { driver = not (open.driver or broken.driver), passenger = not (open.passenger or broken.passenger),
      rear = not broken.rear } })
  aim.status, aim.which, aim.muzzle = shot.status, shot.which, shot.muzzle
  -- every window up and whole: the blast stays in the cabin (pog_weapons_audio: louder in the ears)
  aim.sealed = not (open.driver or broken.driver or open.passenger or broken.passenger or broken.rear)
  aim.outsideMix = DA.outsideMix(cam.pos, box, DA.frame(fwd))
  return aim
end

--- Feed the player's car motion to the steadiness model (every aim update, and right before a shot).
local function sampleMotion()
  local id = playerId()
  local t = now()
  if id ~= state.steadyFor then
    S.reset(state.steady) -- another car: its speed has nothing to do with the last one's
    state.steadyFor, state.steadyAt = id, nil
  end
  local pose = id and adapter().pose(id)
  local vel = pose and pose.valid ~= false and pose.vel or nil
  S.update(state.steady, vel, state.steadyAt and (t - state.steadyAt) or 0)
  state.steadyAt = t
end

--- Factor the weapon's spread is multiplied by right now: 1 in a standing car, more at speed and after a
-- bump (setting gun.movingAccuracy scales it, 0 switches it off).
function M.steadiness()
  if not state.ctx then return 1 end
  return S.factor(state.steady, cfg("gun.movingAccuracy"))
end

-- Muzzle flash: the small star burst of pog_lib/muzzle_flash, as depth-tested solid triangles (seen through
-- glass, hidden behind the body). It faces the camera, lasts MF.LIFE_S and rides along with the car
-- (state.flashAt.vel): at speed the old fixed-in-the-world flash was left metres behind the gun.
local flashTris = {}
local function drawFlash(f, age)
  local a = adapter()
  local cam = a.camera()
  local shown = f
  if f.vel then
    shown = f.moved or { dir = f.dir, scale = f.scale, spikes = f.spikes }
    f.moved = shown
    shown.pos = B.add(f.pos, B.scale(f.vel, age))
  end
  -- a slow frame must not skip the flash: it shows for MF.MIN_FRAMES drawn frames however long they take
  f.frames = (f.frames or 0) + 1
  age = math.min(age, MF.LIFE_S * (f.frames - 1) / MF.MIN_FRAMES)
  local n = MF.build(shown, age, cam and cam.pos, flashTris)
  for i = 1, n do
    local t = flashTris[i]
    -- both faces: whether the game culls back faces of these triangles is unverified (2026-12-11, no flash seen)
    a.drawTriSolid(t.a, t.b, t.c, t.colour)
    a.drawTriSolid(t.a, t.c, t.b, t.colour)
  end
end

--- The crosshair's state for the HUD (event PogGunAim, AIM_HZ while the gun is out).
function M.aimState()
  if not state.ctx or not state.out then return { out = false } end
  local w = currentWeapon()
  local aim = state.aim or {}
  local spread = weapons().currentSpread and weapons().currentSpread(playerId(), w.id) or w.spreadDeg or 0
  local steadiness = M.steadiness()
  spread = spread * steadiness
  return {
    out = true, status = state.reloading and "reload" or aim.status or "clear",
    raise = aim.mode == "centre" and cfg("gun.crosshairRaise") or 0,
    -- third person: the crosshair sits on the mouse cursor (fractions of the view), or hides while the mouse
    -- swings the camera
    cursor = aim.cursor, hidden = (aim.mode == "orbit" or aim.overUi) or nil, overUi = aim.overUi,
    -- the game draws the third-person crosshair itself (state.gameDrawn); the HUD then draws none
    drawn = (aim.mode == "cursor" and state.gameDrawn) or nil, dot = cfg("gun.centreDot"),
    spread = DA.spreadFrac(spread, aim.fovDeg), steadiness = steadiness, hits = state.hits, dist = aim.dist,
    crits = state.crits or 0, shots = state.stats.shots,
    ammo = cfg("gun.ammo") and ammoOf(w) or nil, magazine = w.magazine,
    reloading = state.reloading and math.max(0, state.reloading.untilT - now()) or nil,
    reloadS = state.reloading and w.reloadS or nil,
  }
end

--- Third person, every frame: the crosshair at the mouse pointer, drawn by the game in the same frame as the
-- pointer (Greyson 2026-12-10: the HUD's copy looked like 10 fps). Not while the mouse swings the camera, not
-- over a HUD app. state.gameDrawn tells the HUD whether to draw its own instead.
local crossShapes = {}
local function drawCursorCrosshair(t)
  local aim = state.aim
  if not (aim and aim.mode == "cursor") or not cfg("gun.gameCrosshair") then
    state.gameDrawn = false
    return
  end
  local a = adapter()
  if state.mouseLocked or a.mouseOverUi() then return end
  local cur = sampleCursor()
  if not cur.fx then return end
  local w = currentWeapon()
  local spread = (weapons().currentSpread and weapons().currentSpread(playerId(), w.id) or w.spreadDeg or 0)
    * M.steadiness()
  local shots = state.stats.shots
  if shots > (state.kickShots or shots) then
    state.kick = X.kickAfterShot(X.kickAt(state.kick, t - (state.kickT or t)), shots - state.kickShots)
    state.kickT = t
  end
  state.kickShots = shots
  local hit
  if state.hitT and t - state.hitT < X.HIT_S then hit = state.hitCrit and "crit" or "hit" end
  local _, n = X.build({ status = state.reloading and "reload" or aim.status, dot = cfg("gun.centreDot"), hit = hit,
    gap = X.gap(DA.spreadFrac(spread, aim.fovDeg), (cur.h or 1080) / 2, X.kickAt(state.kick, t - (state.kickT or t))),
  }, crossShapes)
  local ok, err = a.drawScreenShapes(crossShapes, n, { fx = cur.fx, fy = cur.fy, mouse = true })
  state.gameDrawn = ok
  if not ok and not state.drawWarned then
    state.drawWarned = true
    state.ctx.log.warn("weapons.gun", "game-drawn crosshair failed, the HUD draws it: %s", tostring(err))
  end
end

--- Every frame: the game's own pointer is hidden while the crosshair is the pointer (third-person cursor aim, not
-- over a HUD app; Greyson 2026-12-11) and shown otherwise. Left alone while right mouse swings the camera (the
-- game holds and hides the mouse then).
local function syncPointer()
  if state.mouseLocked then return end
  local a = adapter()
  -- Right mouse down: the pointer must be the game's again before it can take the mouse and swing the camera
  -- (Greyson 2026-12-11 night: right-click panning broke while the gun was out, since the pointer was hidden).
  -- Shown until the button is up again.
  if a.rightMouseDown() then
    a.cursorHidden(false)
    return
  end
  local aim = state.aim
  local hide = state.out and aim ~= nil and aim.mode == "cursor" and cfg("gun.hidePointer") and state.cursor.fx ~= nil
    and not a.mouseOverUi()
  local ok, err = a.cursorHidden(hide and true or false)
  if not ok and not state.pointerWarned then
    state.pointerWarned = true
    state.ctx.log.warn(OWNER, "could not hide the mouse pointer: %s", tostring(err))
  end
end

local function aimFrame()
  if not state.ctx or not state.out then return end
  local t = now()
  if t - state.lastAimT >= 1 / AIM_HZ then
    state.lastAimT = t
    if thirdPerson() then
      M.checkView() -- puts the gun away
      return
    end
    sampleMotion()
    state.aim = computeAim()
    adapter().uiTrigger(M.AIM_EVENT, M.aimState())
  end
  drawCursorCrosshair(t)
  syncPointer()
  local fl = state.flashAt
  if fl and (t < state.flashUntil or (fl.frames or 0) < MF.MIN_FRAMES) then
    drawFlash(fl, t - (state.flashUntil - MF.LIFE_S))
  end
end

local function onHit(entry)
  if not state.ctx or type(entry) ~= "table" or entry.kind ~= "vehicle" then return end
  local id = playerId()
  if id == nil or entry.shooterId ~= id or entry.vehId == id then return end
  state.hits = state.hits + 1
  state.stats.hits = state.stats.hits + 1
  state.hitT, state.hitCrit = now(), false
  if M.isCritical(entry.effects) then
    state.crits = (state.crits or 0) + 1
    state.hitCrit = true
  end
end

--- A hit that disables something (tire, engine, radiator, oil, fuel tank): the red hit marker.
function M.isCritical(effects)
  for _, e in ipairs(effects or {}) do
    if e.type == "engineDamage" or e.type == "puncture" or e.kind == "fuelTank" or e.kind == "radiator"
      or e.kind == "oilPan" or e.kind == "oilRadiator" then
      return true
    end
  end
  return false
end

-- Fire, ammo, reload ----------------------------------------------------------------------------------

-- Handling sounds (Greyson 2026-12-11 audio audit, step 5): real recordings of each gun (pog_lib/gun_mech) in the
-- player's hands, at weapons.handlingVolume, quieter while the ears ring (pog_weapons_audio). Until then the game's
-- turn-signal clicks stood in for every reload, case and dry trigger.

local function audioMod()
  local m = rawget(_G, "pog_weapons_audio")
  return m and m.isRunning and m.isRunning() and m or nil
end

local function playFile(file, volume, pitch)
  local au = audioMod()
  if au then return au.playUi(file, volume, pitch) end
  return adapter().playSoundFile(file, volume, pitch or 1) ~= nil
end

-- One handling event of the weapon (gun_mech event name), or the game's placeholder when it has no recording.
-- Returns true when something played.
local function mech(weaponId, event, placeholder, pitch)
  local file = GM.file(GM.setOf(weaponId), event)
  if file and playFile(file, MECH_VOLUME, pitch) then return true end
  if placeholder then return adapter().playSound2D(placeholder, RELOAD_VOLUME, pitch or 1) end
  return false
end

-- A spent case landing (impact_sound name brass_small / brass_large / shell).
local function caseSound(name)
  local n = IS.variants(name)
  if n == 0 then return end
  playFile(IS.file(name, 1 + math.floor(rand() * n)), CASE_VOLUME * IS.volume(name), 0.95 + rand() * 0.1)
end

-- Later by delay s, cancelled with the reload (list = the reload's task handles) or the subsystem.
local function later(delay, fn, list)
  local h = state.ctx.scheduler.after(delay, fn, { owner = OWNER, name = "weapons.gun.handling" })
  if list then list[#list + 1] = h end
  return h
end

local function cancelReload()
  local r = state.reloading
  if not r then return end
  if r.task then state.ctx.scheduler.cancel(r.task) end
  for _, h in ipairs(r.sounds or {}) do state.ctx.scheduler.cancel(h) end
  state.reloading = nil
end

local function finishReload()
  local r = state.reloading
  if not r then return end
  state.ammo[r.weapon] = r.magazine
  state.reloading = nil
  M.pushUi()
end

--- Start a reload of the selected weapon (short; you only hear it). Returns false if not needed.
-- The gun's own steps play across the reload time: a magazine gun drops its magazine, seats a fresh one and, when
-- it ran dry, sends the slide home; a pump shotgun loads shell by shell; a revolver swings out, drops its cases,
-- loads and closes (pog_lib/gun_mech.reloadSteps).
function M.reload()
  if not state.ctx or state.reloading then return false end
  local w = currentWeapon()
  local have = ammoOf(w)
  if not cfg("gun.ammo") or have >= w.magazine then return false end
  state.reloading = { weapon = w.id, magazine = w.magazine, untilT = now() + w.reloadS, sounds = {} }
  state.stats.reloads = state.stats.reloads + 1
  local set = GM.setOf(w.id)
  local missing = w.magazine - have
  local steps = set and GM.reloadSteps(set, w.reloadS, missing, have <= 0) or {}
  if #steps == 0 then
    adapter().playSound2D(D.SOUNDS.magOut, RELOAD_VOLUME, 1.0)
    later(w.reloadS, function() adapter().playSound2D(D.SOUNDS.magIn, RELOAD_VOLUME, 1.1) end,
      state.reloading.sounds)
  end
  local list = state.reloading.sounds
  for _, step in ipairs(steps) do
    if step.t <= 0 then mech(w.id, step.event) else later(step.t, function() mech(w.id, step.event) end, list) end
  end
  -- a revolver's cases leave when the cylinder swings out
  local cases, caseName = GM.casesOnReload(w.id, missing)
  cases = math.ceil(cases / CASE_EVERY)
  for i = 1, cases do
    later(0.12 * w.reloadS + (i - 1) * GM.EJECT_SPACING_S, function() caseSound(caseName) end, list)
  end
  state.reloading.task = state.ctx.scheduler.after(w.reloadS, finishReload,
    { owner = OWNER, name = "weapons.gun.reload" })
  M.pushUi()
  return true
end

local function breakWindow(id, which)
  local key = tostring(id)
  state.windows.broken[key] = state.windows.broken[key] or {}
  if state.windows.broken[key][which] then return end
  state.windows.broken[key][which] = true -- at once: the next shot is clear even before the car answers
  state.windows.nextId = state.windows.nextId + 1
  state.stats.windowsBroken = state.stats.windowsBroken + 1
  adapter().callVehicleExtensionEnsure(id, weapons().VEHICLE_EXTENSION, "breakWindow", which, state.windows.nextId)
end

--- One shot of the player's gun. Returns the shot id or nil, reason
-- (holstered, reloading, empty, blocked, cycling, no camera, fire failed).
function M.fire()
  if not state.ctx then return nil, "not running" end
  if not state.out then return nil, "holstered" end
  if state.reloading then return nil, "reloading" end
  local w = currentWeapon()
  if cfg("gun.ammo") and ammoOf(w) <= 0 then
    state.stats.dry = state.stats.dry + 1
    mech(w.id, "dry", D.SOUNDS.dryFire, 1)
    M.reload()
    return nil, "empty"
  end
  local aim = computeAim()
  if not aim then return nil, "no camera" end
  state.aim = aim
  if aim.mode == "orbit" then
    state.stats.orbitHeld = state.stats.orbitHeld + 1
    return nil, "turning camera"
  end
  if aim.overUi then return nil, "over HUD" end
  if aim.status == "blocked" then
    state.stats.refused = state.stats.refused + 1
    return nil, "blocked"
  end
  local id = playerId()
  local dir = B.norm(B.sub(aim.target, aim.muzzle))
  if not dir then return nil, "no target" end
  local shot, why = weapons().fire({ origin = aim.muzzle, dir = dir, weapon = w.id, shooterId = id,
    hitOwnCar = false, rateLimit = true, interior = aim.inside and id ~= nil, spreadScale = M.steadiness(),
    outsideMix = aim.outsideMix, sealed = aim.sealed })
  if not shot then
    if why == "cycling" then state.stats.cycling = state.stats.cycling + 1 end
    return nil, why or "fire failed"
  end
  if aim.status == "glass" and id then breakWindow(id, aim.which) end
  if cfg("gun.ammo") then state.ammo[w.id] = ammoOf(w) - 1 end
  state.stats.shots = state.stats.shots + 1
  local t = now()
  if cfg("gun.muzzleFlash") then
    state.flashUntil = t + MF.LIFE_S
    state.flashAt = MF.new({ pos = aim.muzzle, dir = dir, rand = rand,
      scale = (w.flashScale or 1) * cfg("gun.muzzleFlashSize") })
    state.flashAt.vel = id and adapter().velocity(id) or nil
  end
  -- a pump shotgun is pumped after every shot; its shell flies out with the pump
  local after, afterS = GM.afterShot(GM.setOf(w.id))
  if after then later(afterS, function() mech(w.id, after) end) end
  local case = cfg("gun.brass") and GM.caseAfterShot(w.id)
  state.casesDropped = (state.casesDropped or 0) + (case and 1 or 0)
  if case and state.casesDropped % CASE_EVERY == 1 then
    local delay = (after and afterS + CASE_AFTER_PUMP_S or 0) + BRASS_DELAY[1]
      + rand() * (BRASS_DELAY[2] - BRASS_DELAY[1])
    later(delay, function() caseSound(case) end)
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

--- Gun out (crosshair, fire key live) or put away.
local FIRST_PERSON_MSG = "Gun put away: it only comes out in first person for now"

function M.setOut(on)
  if not state.ctx then return false end
  state.parked = false -- an own choice replaces "put away by the camera"
  if on and thirdPerson() then
    state.thirdPerson = true
    adapter().uiMessage(FIRST_PERSON_MSG, 3, "pogGun")
    M.pushUi()
    return false
  end
  state.out = on and true or false
  if state.out then
    state.lastAimT = -1
    if not state.aimTask then
      state.aimTask = state.ctx.scheduler.every("weapons.gun.aim", FRAME_HZ, aimFrame, { owner = OWNER })
    end
    aimFrame()
  else
    if state.aimTask then state.ctx.scheduler.cancel(state.aimTask) end
    state.aimTask, state.aim = nil, nil
    M.triggerUp()
    adapter().cursorHidden(false)
    adapter().uiTrigger(M.AIM_EVENT, { out = false })
  end
  M.pushUi()
  return state.out
end

function M.toggleOut() return M.setOut(not state.out) end

--- Third-person rule (see thirdPerson above): a gun that is out is put away when the camera leaves the
-- car, and that same gun comes back out when the camera returns to first person. A gun the player put away
-- stays away. Runs with the HUD refresh and with every aim update.
function M.checkView()
  if not state.ctx then return end
  local tp = thirdPerson()
  state.thirdPerson = tp
  if tp and state.out then
    M.setOut(false)
    state.parked = true
    adapter().uiMessage(FIRST_PERSON_MSG, 3, "pogGun")
  elseif not tp and state.parked then
    M.setOut(true)
  end
end

--- Seat-swap prompt (Greyson 2026-12-10: "i dont want this to appear at all" in orbit view; 2026-12-11: it
-- still showed on other cars): the seat triggers of every car within SEAT_PROMPT_RANGE_M are out of reach while
-- the camera is outside the car he sits in, and back in first person, on foot (walking up to a car to get in),
-- out of range and when the mod stops. Runs with the HUD refresh; a reset or repair puts the game's own boxes
-- back, so the wanted state is set again on every pass (four property writes per car).
function M.checkSeatPrompt()
  if not state.ctx then return end
  local a = adapter()
  local id = playerId()
  local cam = id and not a.isWalking() and a.camera() or nil
  local hide = cam ~= nil and not cfg("gun.orbitSeatPrompt") and not a.firstPersonView(cam.pos)
  local want = {}
  if hide then
    local here = a.position(id) or cam.pos
    for _, vid in ipairs(a.vehicleIds()) do
      local p = vid == id and here or a.position(vid)
      if p and B.len(B.sub(p, here)) <= SEAT_PROMPT_RANGE_M then want[vid] = true end
    end
  end
  local seat = state.seat
  for vid in pairs(seat.hidden) do
    if not want[vid] then
      a.seatTriggersReachable(vid, true)
      seat.hidden[vid] = nil
    end
  end
  seat.count = 0
  for vid in pairs(want) do
    local n = a.seatTriggersReachable(vid, false)
    if n then
      seat.hidden[vid] = true
      seat.count = seat.count + n
    end
  end
end

local function restoreSeatPrompts()
  local seat = state.seat
  if not seat then return end
  for vid in pairs(seat.hidden) do adapter().seatTriggersReachable(vid, true) end
  seat.hidden, seat.count = {}, 0
end

local function inPool(id)
  for _, p in ipairs(D.GUN_ORDER) do
    if p == id then return true end
  end
  return false
end

-- The key a car's gun is kept under: model and config file (vehicle ids change between sessions).
local function carKey(vehId)
  local setup = vehId and adapter().vehicleSetup(vehId)
  if not setup or type(setup.model) ~= "string" then return nil end
  return setup.model .. "|" .. tostring(setup.configFile or "")
end

local function loadCars()
  if state.cars == nil then
    local data = adapter().readJson(M.CARS_FILE)
    state.cars = (type(data) == "table" and type(data.cars) == "table") and data.cars or {}
  end
  return state.cars
end

local function saveCar(id)
  if not cfg("gun.perCar") then return end
  local vehId = playerId()
  if vehId ~= state.carFor then -- picked before the HUD task saw this car
    state.carFor, state.carKey = vehId, carKey(vehId)
  end
  if not state.carKey then return end
  loadCars()[state.carKey] = id
  local ok, err = adapter().writeJson(M.CARS_FILE, { version = 1, cars = state.cars })
  if not ok then state.ctx.log.warn(OWNER, "could not save %s: %s", M.CARS_FILE, tostring(err)) end
end

-- Switching takes effect at once: no part change, so the car is not respawned. Stops a held trigger and a
-- reload in progress; each weapon keeps its own magazine.
local function switchTo(id, quiet)
  M.triggerUp()
  cancelReload()
  state.ctx.config.set("gun.weapon", id)
  state.stats.switches = state.stats.switches + 1
  if not quiet then
    -- the new gun made ready: its slide, bolt or pump worked once
    local draw = GM.drawEvent(GM.setOf(id))
    if not (draw and mech(id, draw)) then adapter().playSound2D(D.SOUNDS.magIn, RELOAD_VOLUME * 0.6, 1.3) end
    adapter().uiMessage(D.weapon(id).label, 1.5, "pogGun")
  end
end

--- Pick any weapon by id (the HUD dropdown). The car remembers it (gun.perCar).
-- Returns the weapon id, or nil and an error.
function M.selectWeapon(id)
  if not state.ctx then return nil, "gun not running" end
  if not inPool(id) then return nil, "unknown weapon: " .. tostring(id) end
  if id ~= currentWeapon().id then switchTo(id) end
  saveCar(id)
  M.pushUi()
  return id
end

--- Switch to the next (step 1) or previous (step -1) weapon of the list (D.GUN_ORDER). Returns the new weapon id.
function M.nextWeapon(step)
  if not state.ctx then return nil end
  local pool = D.GUN_ORDER
  local cur = currentWeapon().id
  local at = 1
  for i, id in ipairs(pool) do
    if id == cur then at = i end
  end
  return M.selectWeapon(pool[(at - 1 + (step or 1)) % #pool + 1])
end

--- The player got into another car: bring back the gun that car had (once per car change).
function M.checkCar()
  if not state.ctx then return end
  local id = playerId()
  if id == state.carFor then return end
  state.carFor = id
  state.carKey = carKey(id)
  if not cfg("gun.perCar") or not state.carKey then return end
  local remembered = loadCars()[state.carKey]
  if inPool(remembered) and remembered ~= currentWeapon().id then
    switchTo(remembered, true)
    adapter().uiMessage(D.weapon(remembered).label .. " (this car's gun)", 2, "pogGun")
  end
end

-- The police's view of the player for the HUD, when the chase runs: { level 0..5, armed, state }.
local function wanted()
  local chase = rawget(_G, "pog_chase_main")
  local w = chase and chase.wanted and chase.wanted() or nil
  return w
end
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
  local which = (r.which == "passenger" or r.which == "rear") and r.which or "driver"
  if w.pending[which] and w.pending[which].id == r.id then w.pending[which] = nil end
  local a = adapter()
  local key = tostring(r.vehId)
  w.open[key] = w.open[key] or {}
  w.broken[key] = w.broken[key] or {}
  if r.error then
    a.uiMessage("Window: " .. tostring(r.error), 2, "pogGun")
    return
  end
  if not r.found then
    -- no pane on that side (some cars): nothing to break or roll down, shots on that side are simply clear
    w.broken[key][which] = true
    if r.action ~= "breakWindow" then a.uiMessage("No " .. which .. " window found on this car", 2, "pogGun") end
    return
  end
  local meshes = r.meshes or {}
  if r.broken then
    w.open[key][which] = nil
    w.broken[key][which] = true
    -- show the broken glass if we had faded it away
    if #meshes > 0 and w.faded[key] and w.faded[key][meshes[1]] then fade(r.vehId, meshes, 1) end
    if r.action ~= "breakWindow" then a.uiMessage("The " .. which .. " window is broken", 2, "pogGun") end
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
  state.windows.faded[key], state.windows.open[key], state.windows.broken[key] = nil, nil, nil
  state.windows.known[key], state.windows.probed[key] = nil, nil
  if state.eye.vehId == vehId then state.eye.data, state.eye.askedAt = nil, -math.huge end
  if state.steadyFor == vehId then
    S.reset(state.steady) -- the reset moved the car: not a bump
    state.steadyAt = nil
  end
end

-- UI / lifecycle --------------------------------------------------------------------------------------

function M.uiState()
  if not state.ctx then return { running = false } end
  local w = currentWeapon()
  local id = playerId()
  local key = id and tostring(id)
  local open = key and state.windows.open[key] or {}
  local aim = state.aim or {}
  return {
    running = true, out = state.out, aiming = state.out, mode = aim.inside == false and "tp" or "fp",
    onFoot = aim.onFoot or nil,
    aimMode = aim.mode,
    weapon = w.label, weaponId = w.id, pool = D.GUN_ORDER, ammo = cfg("gun.ammo") and ammoOf(w) or nil,
    magazine = w.magazine,
    reloading = state.reloading and math.max(0, state.reloading.untilT - now()) or nil,
    lineOfFire = aim.status or "clear", range = aim.dist, driverOpen = open.driver ~= nil,
    passengerOpen = open.passenger ~= nil, stats = state.stats, weapons = state.weaponList,
    perCar = cfg("gun.perCar"), wanted = wanted(),
    -- the camera is outside the car and the gun stays away there; parked = it comes back in first person
    thirdPerson = state.thirdPerson == true, parked = state.parked == true,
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
  elseif action == "nextWeapon" then M.nextWeapon(1)
  elseif action == "prevWeapon" then M.nextWeapon(-1)
  elseif action == "selectWeapon" then M.selectWeapon(arg)
  else return false end
  M.pushUi()
  return true
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.ammo, state.reloading, state.fades = {}, nil, {}
  state.windows = { pending = {}, faded = {}, open = {}, broken = {}, known = {}, probed = {}, nextId = 0 }
  state.eye = { vehId = nil, askedAt = -math.huge, data = nil, nextId = 0 }
  state.out, state.aim, state.flashUntil, state.held, state.lastAimT, state.hits = false, nil, -1, false, -1, 0
  state.crits = 0
  state.stats = newStats()
  S.reset(state.steady)
  state.steadyFor, state.steadyAt = nil, nil
  state.hitToken = ctx.events.on("weapons.hit", onHit, OWNER)
  state.rngState = (ctx.seed or 1) % 2147483648
  state.cars, state.carFor, state.carKey = nil, nil, nil
  state.weaponList = {}
  for _, id in ipairs(D.GUN_ORDER) do
    state.weaponList[#state.weaponList + 1] = { id = id, label = D.weapon(id).label }
  end
  state.parked, state.thirdPerson = false, false
  state.cursor, state.mouseLocked = {}, false
  state.gameDrawn, state.drawWarned, state.kick, state.kickT, state.kickShots = false, false, 0, nil, nil
  state.hitT, state.hitCrit = nil, false
  state.seat = { hidden = {}, count = 0 }
  state.uiTask = ctx.scheduler.every("weapons.gun.ui", UI_HZ, function()
    M.checkCar()
    M.checkView()
    M.checkSeatPrompt()
    M.pushUi()
  end, { owner = OWNER })
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  if not state.ctx then return end
  M.setOut(false)
  restoreSeatPrompts()
  cancelReload()
  state.fades = {}
  state.windows = { pending = {}, faded = {}, open = {}, broken = {}, known = {}, probed = {}, nextId = 0 }
end

function M.pogStop(ctx)
  if not state.ctx then return end
  local id = playerId()
  if id then M.onVehicleReset(id) end -- put faded glass back
  M.pogLevelEnd()
  ctx = ctx or state.ctx
  adapter().cursorHidden(false)
  ctx.scheduler.cancelOwner(OWNER)
  if state.hitToken then ctx.events.off(state.hitToken) end
  state.aimTask, state.uiTask, state.fadeTask, state.triggerTask, state.hitToken = nil, nil, nil, nil, nil
  state.ctx = nil
end

function M.pogStatus()
  local aim = state.aim or {}
  return { running = state.ctx ~= nil, out = state.out, stats = state.stats, lineOfFire = aim.status or "clear",
    eye = state.eye.data }
end

--- Game hook: the game locks (hides and holds) the mouse while the right button swings the camera
-- (main.lua onMouseLocked -> extensions.hook, verified in game Lua 0.40.6). Third person holds fire meanwhile.
function M.onMouseLocked(locked)
  if not state.ctx then return end
  state.mouseLocked = locked == true or locked == 1
end

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

return M
