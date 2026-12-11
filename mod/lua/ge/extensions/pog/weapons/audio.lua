-- pog_weapons_audio: how gunfire sounds to the player, on top of the bullet system (pog_weapons_main).
--
-- Greyson 2026-12-11 (audio audit, "implement everything ... I want perfection"):
--   * Far shots are heard late: a sound made d metres from the camera plays d / 343 s later (pog_lib/sound_travel),
--     so a far rifle round cracks past and hits before its bang arrives. weapons.soundDelay.
--   * Ringing ears: every shot fired inside the player's car adds to a "blast exposure" level (pog_lib/hearing).
--     A high whine plays when it jumps, the game's own sound is muffled (its g_GameAudioBlur parameter, written
--     after core_sounds writes it each frame) and our own sounds are turned down while it lasts. weapons.earRing,
--     weapons.earRingStrength.
--   * Muzzle light: a short warm light at the muzzle at night, from a pool of a few shadowless PointLights
--     (pog_lib/muzzle_light). weapons.muzzleLight, weapons.muzzleLightBrightness.
--   * Where world sounds come from (gunshots of shooters with no car, rounds hitting walls): weapons.worldSound
--     "ui" = the GE sound channel (known to play; maybe not placed in 3D, so its volume falls with distance by
--     our own curve), "channel3d" = the same call on the game's 3D sound description, "emitter" = a one-shot
--     sound emitter at the spot. Which of the last two the game places left/right is what the sound direction
--     test (a dev tool) asks him.
--   * Loudness: weapons.cabinShotVolume (your own gunshot heard inside the car) and weapons.handlingVolume
--     (reloads, spent cases, dry trigger) are separate from weapons.shotVolume (gunshots heard outside).
-- pog_weapons_main and pog_weapons_gun call M.delayFrom / M.duck / M.playWorld / M.playUi; everything works
-- (undelayed, unducked) when this module is not running.

local Hr = require("pog_lib/hearing")
local IS = require("pog_lib/impact_sound")
local L = require("pog_lib/muzzle_light")
local T = require("pog_lib/sound_travel")
local B = require("pog_lib/ballistics")
local D = require("pog_lib/ballistics_data")

local M = {}

M.dependencies = { "pog_core_log", "pog_core_events", "pog_core_config", "pog_core_scheduler", "pog_adapter" }

M.SETTINGS = {
  ["weapons.cabinShotVolume"] = { type = "number", default = 1.5, min = 0, max = 4,
    description = "Loudness of your own gunshot heard from inside your car (window up or down). Real guns are "
      .. "deafening in a car; turn this down if it is too much." },
  ["weapons.handlingVolume"] = { type = "number", default = 1, min = 0, max = 3,
    description = "Loudness of gun handling: reloads, the slide or pump, spent cases, the dry trigger." },
  ["weapons.soundDelay"] = { type = "boolean", default = true,
    description = "Far shots are heard late (sound travels 343 m/s): a far rifle's round hits before its bang." },
  ["weapons.earRing"] = { type = "boolean", default = true,
    description = "Ringing ears after shooting inside your car: a whine, and the world sounds muffled for a few "
      .. "seconds." },
  ["weapons.earRingStrength"] = { type = "number", default = 1, min = 0, max = 2,
    description = "How hard gunfire inside the car hits your ears (1 = realistic, 0 = never rings)." },
  ["weapons.muzzleLight"] = { type = "boolean", default = true,
    description = "A short flash of light at the muzzle at night (switch off if it costs frames)." },
  ["weapons.muzzleLightBrightness"] = { type = "number", default = 1, min = 0.1, max = 4,
    description = "Brightness of the muzzle light at night." },
  ["weapons.worldSound"] = { type = "enum", values = { "ui", "channel3d", "emitter" }, default = "ui",
    description = "How sounds with no car to come from are placed (firing squad shooters, rounds hitting walls): "
      .. "ui = always plays, may not come from a side; channel3d / emitter = placed by the game in 3D (try the "
      .. "sound direction test first)." },
}

local OWNER = "weapons.audio"
local EAR_HZ = 10            -- ring cue and duck refresh while the ears ring
local LIGHT_HZ = 240         -- every frame while a muzzle light is lit
local NIGHT_CHECK_S = 2      -- s between asking the game whether it is night
local EMITTER_LIFE_S = 5     -- s a one-shot emitter is kept (longest gunshot tail ~3 s)
local MAX_EMITTERS = 16      -- one-shot emitters alive at once; more play on the ui channel
local EMITTER_REF_M = 25     -- m: emitter reference distance (full volume inside it)
local EMITTER_MAX_M = 1500   -- m: emitter silent beyond
local LEVEL_QUIET = 0.01     -- hearing level below which the ears count as recovered
local PROBE_SIDE_M = 15      -- m to the camera's left the direction test plays its sounds
local PROBE_GAP_S = 2.5      -- s between the direction test's sounds

local state = {
  ctx = nil,
  hearing = Hr.new(),
  earTask = nil, blurTask = nil, lightTask = nil,
  ringSource = nil,
  lights = nil,            -- { pool, handles = {} }
  nightAt = -math.huge, night = false,
  emitters = 0,
  stats = nil,
}

local function adapter() return rawget(_G, "pog_adapter") end
local function cfg(key) return state.ctx.config.get(key) end
local function now() return state.ctx.scheduler.time() end

local function newStats()
  return { delayed = 0, maxDelay = 0, rings = 0, ringFailures = 0, blurWrites = 0, blurFailures = 0,
    lights = 0, lightFailures = 0, world = { ui = 0, channel3d = 0, emitter = 0 }, worldFailures = 0,
    lastError = nil, peakLevel = 0 }
end

local function fail(err)
  state.stats.lastError = tostring(err)
end

function M.isRunning() return state.ctx ~= nil end

-- Far shots ----------------------------------------------------------------------------------------------

local function listener()
  local cam = adapter().camera()
  return cam and cam.pos or nil
end

--- Seconds until a sound made at pos reaches the camera (0 when switched off or close).
function M.delayFrom(pos)
  if not state.ctx or not cfg("weapons.soundDelay") or not pos then return 0 end
  local d = T.between(pos, listener())
  if d > 0 then
    state.stats.delayed = state.stats.delayed + 1
    if d > state.stats.maxDelay then state.stats.maxDelay = d end
  end
  return d
end

-- Ears ----------------------------------------------------------------------------------------------------

--- Factor for our own sounds while the ears ring (1 = untouched).
function M.duck()
  if not state.ctx or not cfg("weapons.earRing") then return 1 end
  return Hr.duck(state.hearing, now())
end

--- Hearing level 0..1 (for the debug readout and tests).
function M.hearingLevel()
  if not state.ctx then return 0 end
  return Hr.level(state.hearing, now())
end

local function stopRing()
  if state.ringSource then adapter().soundStop(state.ringSource) end
  state.ringSource = nil
end

local function ring(volume)
  local n = IS.variants("ring")
  if n == 0 then return end
  stopRing()
  local id, err = adapter().playSoundFile(IS.file("ring", 1), volume * IS.volume("ring"), 1)
  if id then
    state.ringSource = id
    state.stats.rings = state.stats.rings + 1
  else
    state.stats.ringFailures = state.stats.ringFailures + 1
    fail(err)
  end
end

local function stopEars()
  if state.earTask then state.ctx.scheduler.cancel(state.earTask) end
  if state.blurTask then state.ctx.scheduler.cancel(state.blurTask) end
  state.earTask, state.blurTask = nil, nil
end

-- the game's muffling: written after core_sounds' own write every frame while it is wanted; once ours ends,
-- core_sounds' next write puts its own value back
local function writeBlur()
  local b = Hr.blur(state.hearing, now())
  if b <= 0 then return end
  local ok, err = adapter().setAudioParam("g_GameAudioBlur", b)
  if ok then
    state.stats.blurWrites = state.stats.blurWrites + 1
  else
    state.stats.blurFailures = state.stats.blurFailures + 1
    fail(err)
    if state.blurTask then state.ctx.scheduler.cancel(state.blurTask) end -- no point trying every frame
    state.blurTask = nil
  end
end

local function earTick()
  local t = now()
  local cue = Hr.ringCue(state.hearing, t)
  if cue then ring(cue) end
  if Hr.level(state.hearing, t) < LEVEL_QUIET then
    stopEars()
    Hr.reset(state.hearing)
  end
end

local function earShot(energyJ, sealed)
  if not cfg("weapons.earRing") then return end
  local t = now()
  local l = Hr.shot(state.hearing, t, energyJ, sealed, cfg("weapons.earRingStrength"))
  if l > state.stats.peakLevel then state.stats.peakLevel = l end
  local cue = Hr.ringCue(state.hearing, t)
  if cue then ring(cue) end
  if not state.earTask then
    state.earTask = state.ctx.scheduler.every("weapons.audio.ears", EAR_HZ, earTick, { owner = OWNER })
  end
  if not state.blurTask and Hr.blur(state.hearing, t) > 0 then
    state.blurTask = state.ctx.scheduler.onRender("weapons.audio.blur", writeBlur, { owner = OWNER })
  end
end

-- Muzzle light --------------------------------------------------------------------------------------------

local function isNight()
  local t = now()
  if t - state.nightAt >= NIGHT_CHECK_S then
    state.nightAt = t
    state.night = adapter().isNight() == true
  end
  return state.night
end

local function lightOff(i)
  local h = state.lights.handles[i]
  if h then adapter().setPropFields(h, { isEnabled = false, intensity = 0 }) end
end

local function lightTick()
  local t = now()
  local lights = state.lights
  local any = false
  for i = 1, lights.pool.n do
    local h = lights.handles[i]
    if h and lights.on[i] then
      local e = L.envelope(t - lights.pool.litAt[i])
      if e <= 0 then
        lightOff(i)
        lights.on[i] = false
      else
        adapter().setPropFields(h, { intensity = L.LUMENS * lights.gain[i] * e })
        any = true
      end
    end
  end
  if not any and state.lightTask then
    state.ctx.scheduler.cancel(state.lightTask)
    state.lightTask = nil
  end
end

local function lightHandle(i)
  local lights = state.lights
  local h = lights.handles[i]
  if h and adapter().propAlive(h) then return h end
  local err
  h, err = adapter().spawnLight("PointLight", { range = L.RANGE_M, color = L.COLOR, intensity = 0,
    castShadows = false, isEnabled = false }, "pog_muzzle_light")
  lights.handles[i] = h
  if not h then
    state.stats.lightFailures = state.stats.lightFailures + 1
    fail(err)
  end
  return h
end

local function muzzleLight(pos)
  local cam = listener()
  local d = cam and B.len(B.sub(pos, cam)) or nil
  if not L.wanted(cfg("weapons.muzzleLight"), isNight(), d) then return end
  state.lights = state.lights or { pool = L.pool(L.POOL), handles = {}, on = {}, gain = {} }
  local lights = state.lights
  local i = L.take(lights.pool, now())
  local h = lightHandle(i)
  if not h then return end
  local a = adapter()
  local okMove = a.aimLight(h, pos)
  local okOn, err = a.setPropFields(h, { isEnabled = true,
    intensity = L.LUMENS * cfg("weapons.muzzleLightBrightness") })
  if not (okMove and okOn) then
    state.stats.lightFailures = state.stats.lightFailures + 1
    fail(err)
    return
  end
  lights.on[i], lights.gain[i] = true, cfg("weapons.muzzleLightBrightness")
  state.stats.lights = state.stats.lights + 1
  if not state.lightTask then
    state.lightTask = state.ctx.scheduler.every("weapons.audio.light", LIGHT_HZ, lightTick, { owner = OWNER })
  end
end

local function deleteLights()
  if not state.lights then return end
  for _, h in pairs(state.lights.handles) do adapter().deleteProp(h) end
  state.lights = nil
end

-- A shot (event weapons.shot from pog_weapons_main) ---------------------------------------------------------

local function onShot(e)
  if not state.ctx or type(e) ~= "table" then return end
  if e.origin then muzzleLight(e.origin) end
  local playerId = adapter().playerVehicleId()
  if e.interior and e.shooterId ~= nil and e.shooterId == playerId then
    local w = D.weapon(e.weapon)
    local energy = w and B.energy(w.mass * (w.pellets or 1), w.speed) or nil
    earShot(energy, e.sealed ~= false)
  end
end

-- World sounds -------------------------------------------------------------------------------------------

local function playUiAt(file, pos, volume, pitch)
  return adapter().playSoundAt(file, pos, volume, pitch)
end

local function playEmitter(file, pos, volume, pitch)
  if state.emitters >= MAX_EMITTERS then return nil, "too many emitters" end
  local h, err = adapter().spawnSoundEmitter(file, { looping = false, pos = pos, volume = volume, pitch = pitch,
    referenceDistance = EMITTER_REF_M, maxDistance = EMITTER_MAX_M }, "pog_shot_sound")
  if not h then return nil, err end
  state.emitters = state.emitters + 1
  state.ctx.scheduler.after(EMITTER_LIFE_S, function()
    adapter().deleteProp(h)
    state.emitters = math.max(0, state.emitters - 1)
  end, { owner = OWNER, name = "weapons.audio.emitter" })
  return true
end

-- Play now, in the chosen mode. volume = the sound's own volume, gain = our distance falloff (used on the ui
-- channel only: the 3D modes let the game attenuate). Falls back to the ui channel when a 3D mode fails.
local function playWorldNow(file, pos, volume, gain, pitch, mode)
  local ok, err
  if mode == "channel3d" then
    ok, err = adapter().playSoundAt(file, pos, volume, pitch, "AudioDefault3D")
  elseif mode == "emitter" then
    ok, err = playEmitter(file, pos, volume, pitch)
  end
  if ok then
    state.stats.world[mode] = state.stats.world[mode] + 1
    return true
  end
  if mode ~= "ui" then fail(err) end
  ok, err = playUiAt(file, pos, volume * gain, pitch)
  if ok then
    state.stats.world.ui = state.stats.world.ui + 1
  else
    state.stats.worldFailures = state.stats.worldFailures + 1
    fail(err)
  end
  return ok, err
end

--- A sound at a world position with no car to play it (a squad shooter's gunshot, a round hitting a wall):
-- heard late when far (weapons.soundDelay), turned down while the ears ring, placed as weapons.worldSound says.
-- volume = the sound's volume before distance, gain = distance falloff (0..1). Returns true, or false, err when
-- it could not play now (a delayed sound reports later failures in the stats only).
function M.playWorld(file, pos, volume, gain, pitch)
  local a = adapter()
  if not state.ctx then return a.playSoundAt(file, pos, volume * (gain or 1), pitch) end
  local vol = volume * M.duck()
  local mode = cfg("weapons.worldSound")
  local delay = M.delayFrom(pos)
  if delay <= 0 then return playWorldNow(file, pos, vol, gain or 1, pitch, mode) end
  state.ctx.scheduler.after(delay, function() playWorldNow(file, pos, vol, gain or 1, pitch, mode) end,
    { owner = OWNER, name = "weapons.audio.late" })
  return true
end

--- A sound in the player's hands (gun handling): not positional, at the handling volume, ducked while the ears
-- ring. Returns true or false, err.
function M.playUi(file, volume, pitch)
  local a = adapter()
  local vol = volume
  if state.ctx then vol = vol * cfg("weapons.handlingVolume") * M.duck() end
  if vol < 0.01 then return true end
  local id, err = a.playSoundFile(file, vol, pitch or 1)
  if id == nil then return false, err end
  return true
end

--- Loudness of the player's own gunshot heard inside the car.
function M.cabinVolume()
  if not state.ctx then return nil end
  return cfg("weapons.cabinShotVolume")
end

-- Sound direction test (dev tool): which way of placing a sound does the game play from the left? ------------

--- Plays a gunshot PROBE_SIDE_M to the camera's left in each mode, PROBE_GAP_S apart, with a message naming each.
-- Greyson answers which ones came from the left; the best becomes weapons.worldSound. Returns true, note (the
-- dev tools button shows the note) or false, err.
function M.soundDirectionTest()
  if not state.ctx then return false, "not running" end
  local a = adapter()
  local cam = a.camera()
  if not cam then return false, "no camera" end
  local right = a.cameraBasis(cam.fwd)
  local pos = B.add(cam.pos, B.scale(right, -PROBE_SIDE_M))
  local GS = require("pog_lib/gun_sound")
  local file = GS.file("glock", false, 1)
  local modes = { "ui", "channel3d", "emitter" }
  for i, mode in ipairs(modes) do
    state.ctx.scheduler.after((i - 1) * PROBE_GAP_S, function()
      a.uiMessage(string.format("Sound test %d/3 (%s): did this shot come from your LEFT?", i, mode), PROBE_GAP_S,
        "pogSoundTest")
      local ok, err = playWorldNow(file, pos, 1, 1, 1, mode)
      state.ctx.log.info(OWNER, "sound direction test %s: %s", mode, ok and "played" or tostring(err))
    end, { owner = OWNER, name = "weapons.audio.probe" })
  end
  return true, "listen: ui, then channel3d, then emitter, " .. PROBE_GAP_S .. " s apart"
end

-- Subsystem contract ---------------------------------------------------------------------------------------

local function onConfigChanged(change)
  if change.key == "weapons.earRing" and not change.value then
    stopEars()
    stopRing()
    Hr.reset(state.hearing)
  elseif change.key == "weapons.muzzleLight" and not change.value then
    deleteLights()
  end
end

function M.pogStart(ctx)
  state.ctx = ctx
  state.stats = newStats()
  state.hearing = Hr.new()
  state.nightAt, state.night, state.emitters = -math.huge, false, 0
  ctx.events.on("weapons.shot", onShot, OWNER)
  ctx.events.on("config.changed", onConfigChanged, OWNER)
end

function M.pogLevelReady() end

function M.pogLevelEnd()
  if not state.ctx then return end
  stopEars()
  stopRing()
  Hr.reset(state.hearing)
  if state.lightTask then state.ctx.scheduler.cancel(state.lightTask) end
  state.lightTask = nil
  deleteLights() -- a level change destroys scene objects anyway
end

function M.pogStop(ctx)
  if not state.ctx then return end
  M.pogLevelEnd()
  ctx = ctx or state.ctx
  ctx.scheduler.cancelOwner(OWNER)
  ctx.events.offOwner(OWNER)
  state.emitters = 0
  state.ctx = nil
end

function M.pogStatus()
  if not state.ctx then return { running = false } end
  return { running = true, hearing = M.hearingLevel(), stats = state.stats,
    lightsLit = state.lights and L.lit(state.lights.pool, now()) or 0, emitters = state.emitters }
end

function M.onExtensionLoaded()
  local config = rawget(_G, "pog_core_config")
  if config then config.defineAll(M.SETTINGS) end
end

return M
