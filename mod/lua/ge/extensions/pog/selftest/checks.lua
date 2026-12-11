-- pog_selftest_checks: what the self-test fires and how each answer is judged. Pure logic.
--
-- pog_selftest_main does the work in game (finds a target car, fires, asks the car what changed);
-- this module turns the car's ray plan into shot steps and turns hits and before / after readings into
-- results. A result is { id, title, status, detail } with status:
--   "pass"  the game did what the mod asked
--   "fail"  it did not (detail says what was expected and what came back)
--   "skip"  could not be tested here (detail says why; not counted as a failure)
--   "note"  worth knowing, not a verdict (an engine function this game version lacks: the adapter guards
--           every call and falls back, and a fallback that matters shows up as a failed check elsewhere)
-- Things only eyes and ears can judge are listed in M.EYES and never get a pass from this file.

local D = require("pog_lib/ballistics_data")

local M = {}

M.PASS, M.FAIL, M.SKIP, M.NOTE = "pass", "fail", "skip", "note"

M.EXTRA_SHOTS = 2            -- rounds allowed beyond the calculated number before a part counts as failed
M.COMPONENT_SHOTS = 3        -- tries at a part behind panels (a round can deflect on its way in)
M.TIRE_DROP_FRACTION = 0.03  -- a leaking tyre must have lost at least this share of its gauge pressure
M.PSI = 6894.757             -- Pa
M.THROUGH_EXTRA_M = 4        -- m a through-the-cabin round flies beyond the first window
-- Performance limits for the run (the weapons Perf tab shows the same numbers).
M.PERF = {
  stepMaxMs = 2.0,           -- ms, worst bullet step on the game thread
  vmMaxMs = 8.0,             -- ms, worst trace of one round in a car
  replyMaxS = 0.25,          -- s, slowest answer from a car
  modelMs = 150,             -- ms, building a car's hit model (once per car)
}

--- Per target: title, the effect that proves it, and how many rounds it may take.
-- effect = { type = {set of effect types}, kind = crossing kind or nil }.
local SPECS = {
  door = { title = "Door panel stops or passes a pistol round", crossing = "steel" },
  sideGlass = { title = "Side window takes its hits, then breaks",
    effect = { types = { glassShatter = true }, kind = "glass" }, glass = "sideGlassJ", hits = "sideGlassHits" },
  windshield = { title = "Windshield takes hits, then cracks all over",
    effect = { types = { glassShatter = true }, kind = "windshield" }, glass = "windshieldJ" },
  tire = { title = "Tyre is punctured and loses air", effect = { types = { puncture = true } } },
  -- only the lens: a round that breaks the light's mounting group drops the whole part (first run 2026-12-09)
  light = { title = "Light lens cracks", effect = { types = { deformGroup = true }, kind = "light" } },
  radiator = { title = "Radiator is holed", effect = { types = { deformBeam = true }, kind = "radiator" },
    shots = M.COMPONENT_SHOTS },
  fuelTank = { title = "Fuel tank is holed",
    effect = { types = { breakBeam = true, breakGroup = true }, kind = "fuelTank" }, shots = M.COMPONENT_SHOTS },
  engine = { title = "Engine block takes damage", effect = { types = { engineDamage = true } },
    shots = M.COMPONENT_SHOTS },
}
M.SPECS = SPECS

--- Things the self-test cannot judge. Shown with every report so the eyes-only list stays short.
M.EYES = {
  "Side window: holes first, spiderweb from the third hit, vanilla shards and an open frame after the sixth",
  "Headlights, taillights and mirrors stay on the car when shot; only the lens cracks",
  "Windshield: the vanilla cracked look, still in place",
  "Gunshots: a real recorded shot per gun, fuller from inside the car",
  "Crosshair: red through the windshield, yellow at a closed side window, white when clear",
  "Small dents where rounds hit the door",
}

local function energy(weaponId)
  local w = D.weapon(weaponId)
  if not w then return nil end
  return 0.5 * w.mass * w.speed * w.speed
end

--- Rounds a pane needs before it gives way: threshold energy over the round's muzzle energy, rounded up.
function M.shotsToBreak(weaponId, thresholdJ)
  local e = energy(weaponId)
  if not e or e <= 0 or not thresholdJ then return 1 end
  return math.max(1, math.ceil(thresholdJ / e))
end

--- Turn the car's ray plan (pog_lib/selftest_targets.pick) into firing steps.
-- settings = { sideGlassJ, sideGlassHits, windshieldJ }. Returns a list of
-- { id, title, weapon, from, to, maxShots, found, reason, target } in firing order. The step "through"
-- (a rifle round through the cabin) is added after the side window when that has a ray.
function M.shotPlan(targets, settings)
  settings = settings or {}
  local steps = {}
  for _, t in ipairs(targets or {}) do
    local spec = SPECS[t.id]
    if spec then
      local maxShots = spec.shots or 1
      if spec.glass then
        local shots = M.shotsToBreak(t.weapon, settings[spec.glass])
        if spec.hits then shots = math.max(shots, settings[spec.hits] or 1) end
        maxShots = shots + M.EXTRA_SHOTS
      end
      steps[#steps + 1] = { id = t.id, title = spec.title, weapon = t.weapon, from = t.from, to = t.to,
        maxShots = maxShots, found = t.found == true, reason = t.reason, target = t }
      if t.id == "sideGlass" and t.found then
        -- same line as the window shots, far enough to leave through the other side
        local dx, dy, dz = t.to.x - t.from.x, t.to.y - t.from.y, t.to.z - t.from.z
        local len = math.sqrt(dx * dx + dy * dy + dz * dz)
        local k = (len + M.THROUGH_EXTRA_M) / math.max(len, 1e-6)
        steps[#steps + 1] = { id = "through", title = "Rifle round goes through the cabin and out the far side",
          weapon = "rifle", from = t.from,
          to = { x = t.from.x + dx * k, y = t.from.y + dy * k, z = t.from.z + dz * k },
          maxShots = 1, found = true, target = t }
      end
    end
  end
  return steps
end

local function hasEffect(hit, want)
  for _, e in ipairs(hit.effects or {}) do
    if want.types[e.type] and (want.kind == nil or e.kind == want.kind) then return e end
  end
  return nil
end

--- Has this step seen what it is waiting for (so no more rounds are needed)?
function M.stepDone(step, hits)
  local spec = SPECS[step.id]
  if not spec or not spec.effect then return #hits >= 1 end
  for _, hit in ipairs(hits) do
    if hasEffect(hit, spec.effect) then return true end
  end
  return false
end

local function crossingText(hit)
  local parts = {}
  for i, c in ipairs(hit.crossings or {}) do
    if i > 4 then
      parts[#parts + 1] = "..."
      break
    end
    parts[#parts + 1] = tostring(c.kind) .. ":" .. tostring(c.result)
  end
  return table.concat(parts, ", ")
end

--- Judge the rounds fired for one step.
-- hits: the weapons.hit entries that came back (one per round that reached the car); fired: rounds sent.
function M.evalShots(step, hits, fired)
  local r = { id = step.id, title = step.title }
  if not step.found then
    r.status, r.detail = M.SKIP, step.reason or "no ray for this part"
    return r
  end
  if step.blocked then
    r.status, r.detail = M.SKIP, "something stands between the muzzle and the car (" .. tostring(step.blocked) .. ")"
    return r
  end
  if (fired or 0) == 0 then
    r.status, r.detail = M.SKIP, "not fired"
    return r
  end
  if #hits == 0 then
    r.status = M.FAIL
    r.detail = string.format("%d round(s) fired, the car never answered (no hit within the time limit)", fired)
    return r
  end
  local first = hits[1]
  if step.id == "through" then
    local n = #(first.crossings or {})
    if (first.speedOut or 0) > 0 and n >= 2 then
      r.status = M.PASS
      r.detail = string.format("%d surfaces crossed, left the car at %.0f m/s", n, first.speedOut)
    else
      r.status = M.FAIL
      r.detail = string.format("expected the round to leave the far side; got %s (speed out %.0f m/s)",
        crossingText(first), first.speedOut or 0)
    end
    return r
  end
  local spec = SPECS[step.id]
  if spec.crossing then
    local c = first.crossings and first.crossings[1]
    if c and c.kind == spec.crossing then
      r.status, r.detail = M.PASS, crossingText(first)
    else
      r.status = M.FAIL
      r.detail = "expected " .. spec.crossing .. " first; got " .. crossingText(first)
    end
    return r
  end
  for n, hit in ipairs(hits) do
    local e = hasEffect(hit, spec.effect)
    if e then
      r.status = M.PASS
      r.detail = string.format("%s after %d round(s) (%s)", e.type, n, crossingText(hit))
      return r
    end
  end
  r.status = M.FAIL
  r.detail = string.format("no %s after %d round(s); last round: %s", step.id, #hits, crossingText(hits[#hits]))
  return r
end

local function groupOf(state, name)
  for _, g in ipairs(state and state.groups or {}) do
    if g.name == name then return g end
  end
  return nil
end

local function wheelOf(state, wheelId)
  for _, w in ipairs(state and state.wheels or {}) do
    if w.wheelId == wheelId then return w end
  end
  return nil
end

local function contains(list, value)
  for _, x in ipairs(list or {}) do
    if x == value then return true end
  end
  return false
end

--- BreakGroup names the car should count beams for, from the plan's targets.
function M.groupsToWatch(targets)
  local out, seen = {}, {}
  for _, t in ipairs(targets or {}) do
    -- a light's mounting group (t.group, unless that is only its lens deformGroup) is counted to see it hold
    for _, g in ipairs({ t.breakGroup or false,
      (t.id == "light" and t.group ~= t.deformGroup) and t.group or false }) do
      if g and not seen[g] then
        seen[g] = true
        out[#out + 1] = g
      end
    end
  end
  return out
end

--- Did the game itself change the way the mod asked? Compares the car's readings before the first round
-- and after the settle time. shot = the step's own result (a readback only makes sense after a pass).
-- Returns a result (id "<step>.game") or nil when this step has nothing to read back.
function M.evalReadback(step, shot, before, after, applyDamage)
  local t = step.target or {}
  local r = { id = step.id .. ".game" }
  local function done(status, detail)
    r.status, r.detail = status, detail
    return r
  end
  if step.id == "sideGlass" then
    r.title = "Game shows the side window as broken"
  elseif step.id == "windshield" then
    r.title = "Game switched the windshield to its cracked look"
  elseif step.id == "tire" then
    r.title = "Tyre pressure is falling"
  elseif step.id == "light" then
    r.title = "Game shows the light as broken"
  else
    return nil
  end
  if not shot or shot.status ~= M.PASS then return done(M.SKIP, "the shot itself did not pass") end
  if applyDamage == false then return done(M.SKIP, "weapons.applyDamage is off") end
  if not (before and after) then return done(M.SKIP, "the car did not report its state") end
  if step.id == "tire" then
    local b, a = wheelOf(before, t.wheelId), wheelOf(after, t.wheelId)
    if not (b and a and b.gaugePa and a.gaugePa) then
      return done(M.SKIP, "tyre pressure cannot be read on this car")
    end
    local text = string.format("%.1f psi before, %.1f psi after", b.gaugePa / M.PSI, a.gaugePa / M.PSI)
    if a.gaugePa <= b.gaugePa * (1 - M.TIRE_DROP_FRACTION) then return done(M.PASS, text) end
    return done(M.FAIL, "pressure did not fall: " .. text)
  end
  if step.id == "windshield" then
    if contains(after.triggered, t.pane) then
      return done(M.PASS, "deform group " .. tostring(t.pane) .. " triggered")
    end
    return done(M.FAIL, "deform group " .. tostring(t.pane) .. " was not triggered")
  end
  local group = step.id == "sideGlass" and t.breakGroup or (not t.deformGroup and t.group or nil)
  if step.id == "light" and t.deformGroup then
    if not contains(after.triggered, t.deformGroup) then
      return done(M.FAIL, "deform group " .. t.deformGroup .. " was not triggered")
    end
    local text = "deform group " .. t.deformGroup .. " triggered"
    -- the part itself must stay: no new broken beams in its mounting group
    local mount = t.group ~= t.deformGroup and t.group or nil
    local b, a = mount and groupOf(before, mount), mount and groupOf(after, mount)
    if b and a and a.beams > 0 then
      if a.broken > b.broken then
        return done(M.FAIL, string.format("%s, but the light came off: %d of %d beams in %s broken (%d before)",
          text, a.broken, a.beams, mount, b.broken))
      end
      text = text .. ", the light is still on the car"
    end
    return done(M.PASS, text)
  end
  if not group then return done(M.SKIP, "this part has no break group of its own to read back") end
  local b, a = groupOf(before, group), groupOf(after, group)
  if not (b and a) or a.beams == 0 then return done(M.SKIP, "no beams found in break group " .. group) end
  local text = string.format("%d of %d beams in %s broken (%d before)", a.broken, a.beams, group, b.broken)
  if a.broken > b.broken or (a.vanilla and not b.vanilla) then return done(M.PASS, text) end
  return done(M.FAIL, text)
end

--- Did the car's Lua raise errors during the run? before / after: selfTestState replies.
function M.evalErrors(before, after)
  local r = { id = "car.errors", title = "No Lua errors in the target car" }
  if not (before and after) then
    r.status, r.detail = M.SKIP, "the car did not report its state"
    return r
  end
  local n = (after.errors or 0) - (before.errors or 0)
  if n > 0 then
    r.status, r.detail = M.FAIL, string.format("%d error(s); last: %s", n, tostring(after.lastError))
  else
    r.status, r.detail = M.PASS, "none"
  end
  return r
end

--- Did the mod's own impact sound files play in the target car (pog_lib/impact_sound)? `before` / `after`
-- are the car's self-test states (impactSounds, soundFailures); filesOn false skips the check (the mod always
-- uses its files since the weapons.impactSoundFiles switch was removed, so the self-test passes true).
function M.evalImpactSounds(before, after, filesOn)
  local r = { id = "car.impactSounds", title = "Impact sound files play in the target car" }
  if not (before and after) then
    r.status, r.detail = M.SKIP, "the car did not report its state"
    return r
  end
  if not filesOn then
    r.status, r.detail = M.SKIP, "impact sound files are off"
    return r
  end
  local played = (after.impactSounds or 0) - (before.impactSounds or 0)
  local failed = (after.soundFailures or 0) - (before.soundFailures or 0)
  if failed > 0 then
    r.status, r.detail = M.FAIL, string.format("%d file(s) could not be loaded (the game's sounds played instead; "
      .. "see beamng.log), %d played", failed, played)
  elseif played > 0 then
    r.status, r.detail = M.PASS, string.format("%d played", played)
  else
    r.status, r.detail = M.NOTE, "no hit of this run used one (glass keeps the game's own sounds)"
  end
  return r
end

--- Can the engine make the police helicopter (pog_police_heli.probe())? probe = { model, rotor, tail, light,
-- move, aim, sound (true or an error text), soundVolume, emitter, emitterMove (the 3D rotor sound; nil = not
-- probed), busy } or nil when the helicopter system is not loaded.
-- Only what the game reports back: whether it looks and sounds right is for the run sheet.
function M.evalHeli(probe)
  local r = { id = "heli.engine", title = "The game can build the police helicopter" }
  if type(probe) ~= "table" then
    r.status, r.detail = M.SKIP, "pog_police_heli is not running"
    return r
  end
  if probe.busy then
    r.status, r.detail = M.SKIP, "the helicopter is in the air"
    return r
  end
  local bad = {}
  for _, key in ipairs({ "model", "move", "aim", "sound" }) do
    if probe[key] ~= true then bad[#bad + 1] = key .. ": " .. tostring(probe[key]) end
  end
  for _, key in ipairs({ "rotor", "tail", "light" }) do
    if probe[key] ~= true then bad[#bad + 1] = key .. " not created" end
  end
  local emitterBad = (probe.emitter ~= nil and probe.emitter ~= true)
    or (probe.emitter == true and probe.emitterMove ~= true)
  if #bad > 0 then
    r.status, r.detail = M.FAIL, table.concat(bad, "; ")
  elseif emitterBad then
    r.status, r.detail = M.NOTE, string.format("the 3D rotor sound could not be %s (%s): set heli.rotorSound = "
      .. "chunks to hear the rotor without direction", probe.emitter == true and "moved" or "created",
      tostring(probe.emitter == true and probe.emitterMove or probe.emitter))
  elseif probe.soundVolume ~= true then
    r.status, r.detail = M.NOTE, "model, light and sound were created; a playing sound's volume cannot be "
      .. "changed (the rotor gets louder and quieter in steps)"
  else
    r.status, r.detail = M.PASS, "model, rotors, searchlight and sound" .. (probe.emitter == true
      and " (also the 3D rotor sound)" or "") .. " were created, moved and removed"
  end
  return r
end

--- The last car check (pog_selftest_carcheck: each cop car driven flat out and timed). It takes minutes, so the
-- self-test does not run it; this row repeats its last result. summary = its lastSummary() or nil.
function M.evalCarCheck(summary)
  local r = { id = "police.carCheck", title = "The cop tiers are in speed order (car check)" }
  if type(summary) ~= "table" then
    r.status, r.detail = M.SKIP, "no car check yet: POG Control > Tools > Car check (about a minute per car)"
    return r
  end
  local parts = { tostring(summary.line) .. (summary.time and (" (" .. summary.time .. ")") or "") }
  for _, v in ipairs(summary.violations or {}) do parts[#parts + 1] = v end
  for _, v in ipairs(summary.unsure or {}) do parts[#parts + 1] = "unsure: " .. v end
  r.detail = table.concat(parts, "; ")
  if summary.aborted then
    r.status = M.NOTE -- stopped by hand: nothing to judge
  elseif (summary.violations and #summary.violations > 0) or (summary.measured or 0) < (summary.cars or 0) then
    r.status = M.FAIL
  else
    r.status = summary.ok and M.PASS or M.NOTE
  end
  return r
end

--- Does the gun know where the driver's head is (the driver camera, pog_lib/driver_camera)? The gun hand and
-- the window choice are measured from it; without it they are guessed from the car's box and differ per car.
-- inp = pog_weapons_gun.pogStatus(): { running, eye = { f, r, u, source, glassR } or nil, stats }.
function M.evalGunEye(inp)
  local r = { id = "gun.eye", title = "The gun hand starts at the driver's head" }
  local st = inp and inp.stats or {}
  if not inp or not inp.running then
    r.status, r.detail = M.SKIP, "the gun is not running"
  elseif inp.eye then
    r.status, r.detail = M.PASS, string.format("from %s, %.2f m %s of the centre line, %s",
      tostring(inp.eye.source or "?"), math.abs(inp.eye.r or 0), (inp.eye.r or 0) < 0 and "left" or "right",
      inp.eye.glassR and string.format("driver glass %.2f m across", inp.eye.glassR) or "no driver glass found")
  elseif (st.eyeReplies or 0) > 0 then
    r.status, r.detail = M.FAIL, "the car has no driver camera the mod can read: the gun hand is guessed"
  elseif (st.eyeRequests or 0) > 0 then
    r.status, r.detail = M.NOTE, "asked the car, no answer yet; run again in a few seconds"
  else
    r.status, r.detail = M.SKIP, "take the gun out once in this car, then run again"
  end
  return r
end

--- Can the gun read what third-person cursor aim needs (pog_weapons_gun, drive_aim.thirdPersonMode)?
-- inp = { cursorAim (gun.cursorAim setting), cursor (adapter.cursor(): { x, y, w, h } or nil), turn
-- (adapter.cameraTurn(): { agoS, by } or nil) }.
function M.evalCursorAim(inp)
  local r = { id = "gun.cursor", title = "Third-person aim can read the mouse cursor" }
  if not inp or not inp.cursorAim then
    r.status, r.detail = M.SKIP, "gun.cursorAim is off"
  elseif not inp.turn then
    r.status, r.detail = M.FAIL, "core_camera.timeSinceLastRotation is missing: the crosshair cannot hide while "
      .. "right mouse swings the camera"
  elseif not inp.cursor then
    r.status, r.detail = M.NOTE, "no cursor in the game window right now (hidden or outside the window); "
      .. "run again with the mouse over the game"
  else
    r.status, r.detail = M.PASS, string.format("cursor at %d, %d of %d x %d; camera last turned by %s",
      inp.cursor.x, inp.cursor.y, inp.cursor.w, inp.cursor.h, tostring(inp.turn.by))
  end
  return r
end

--- Do the officers sit in the police cars (the game's seat system, pog_chase_gunfight)?
-- inp = { running (the chase subsystem has a level), settingOn (chase.officerFigures),
--   gameOption (the game's "enableSeatOccupants"; nil: unknown), cars, officers, shown } or nil.
function M.evalOfficers(inp)
  local r = { id = "police.officers", title = "Officers sit in the police cars" }
  if not inp or not inp.running then
    r.status, r.detail = M.SKIP, "the chase is not running"
  elseif not inp.settingOn then
    r.status, r.detail = M.SKIP, "chase.officerFigures is off"
  elseif (inp.cars or 0) == 0 then
    r.status, r.detail = M.SKIP, "no police car is out (POG Cops > Spawn patrol, then run this again)"
  elseif (inp.shown or 0) < (inp.officers or 0) then
    r.status = M.FAIL
    r.detail = string.format("%d of %d officers have no figure: the car has no seats in the game's seat system "
      .. "(see beamng.log)", inp.officers - inp.shown, inp.officers)
  elseif inp.gameOption == false then
    r.status = M.NOTE
    r.detail = string.format("%d seated, but the game's seat occupants option (enableSeatOccupants) is off, so "
      .. "it does not draw them", inp.shown)
  else
    r.status, r.detail = M.PASS, string.format("%d officer(s) seated in %d car(s); look through a windscreen "
      .. "to confirm they are drawn", inp.shown, inp.cars)
  end
  return r
end

--- Did the police pool load our own cop cars (vehicles/<model>/pog_*.pc) for every wanted-level tier?
-- slots = pog_police_pool.pogStatus().slots ({ tier, source, model, config, state, error }) or nil.
function M.evalFleet(slots)
  local r = { id = "police.fleet", title = "The cop cars by wanted level loaded" }
  if not slots or #slots == 0 then
    r.status, r.detail = M.SKIP, "the police pool is empty (pool.size 0, or the level is still loading)"
    return r
  end
  local tiered, fallback, failed, untiered = {}, {}, {}, 0
  for _, s in ipairs(slots) do
    local name = tostring(s.model) .. "/" .. tostring(s.config)
    if s.state == "failed" then
      failed[#failed + 1] = name
    elseif not s.tier then
      untiered = untiered + 1
    elseif s.source == "tiered" then
      tiered[#tiered + 1] = s.tier .. " " .. name
    else
      fallback[#fallback + 1] = s.tier .. " " .. name .. " (" .. tostring(s.source) .. ")"
    end
  end
  if #failed > 0 then
    r.status, r.detail = M.FAIL, "cars that did not spawn: " .. table.concat(failed, ", ")
  elseif untiered == #slots then
    r.status, r.detail = M.SKIP, "the pool uses a fleet override or mode all, not the cars by wanted level"
  elseif #fallback > 0 then
    r.status = M.FAIL
    r.detail = "stand-ins in use, so the game did not list our config: " .. table.concat(fallback, ", ")
  else
    r.status, r.detail = M.PASS, string.format("%d cars: %s", #tiered, table.concat(tiered, ", "))
  end
  return r
end

--- The game reports crash damage for the player's car (pog_adapter.vehicleDamage, map.objects[id].damage):
-- needed for chase.arrestMaxDamage (a wrecked unit cannot arrest). inp = { hasPlayer, damage = number or nil }.
function M.evalCrashDamage(inp)
  local r = { id = "chase.crashDamage", title = "The game reports crash damage (wrecked cops cannot arrest)" }
  if not inp or not inp.hasPlayer then
    r.status, r.detail = M.SKIP, "no player car"
  elseif type(inp.damage) ~= "number" then
    r.status = M.FAIL
    r.detail = "no damage number for the player's car: chase.arrestMaxDamage cannot work (crashed and flipped "
      .. "units still cannot arrest)"
  else
    r.status, r.detail = M.PASS, string.format("player's car damage %.0f", inp.damage)
  end
  return r
end

--- Checks that need no shooting.
-- inp = { subsystems = { [name] = { loaded, failure } }, tasks = scheduler.stats(), capabilities = { name =
-- bool } or nil, drawFailures = { [call] = error } or nil (pog_adapter.drawFailures()), hasPlayer = bool }
function M.evalPreflight(inp)
  local out = {}
  local function add(id, title, status, detail)
    out[#out + 1] = { id = id, title = title, status = status, detail = detail }
  end
  local failed = {}
  for name, s in pairs(inp.subsystems or {}) do
    if s.failure or s.loaded == false then
      failed[#failed + 1] = name .. (s.failure and (": " .. tostring(s.failure)) or "")
    end
  end
  table.sort(failed)
  add("mod.subsystems", "Every part of the mod loaded", #failed == 0 and M.PASS or M.FAIL,
    #failed == 0 and "all loaded" or table.concat(failed, "; "))
  local broken, over = {}, {}
  for _, t in ipairs(inp.tasks or {}) do
    if (t.errors or 0) > 0 then broken[#broken + 1] = string.format("%s (%d)", tostring(t.name), t.errors) end
    if (t.overBudget or 0) > 0 then over[#over + 1] = string.format("%s (%d)", tostring(t.name), t.overBudget) end
  end
  add("mod.tasks", "No background task raised errors", #broken == 0 and M.PASS or M.FAIL,
    #broken == 0 and (#over > 0 and ("none; over budget: " .. table.concat(over, ", ")) or "none")
      or table.concat(broken, ", "))
  if inp.capabilities then
    local missing = {}
    for name, there in pairs(inp.capabilities) do
      if not there then missing[#missing + 1] = name end
    end
    table.sort(missing)
    add("engine.calls", "Engine functions the mod looks for exist", #missing == 0 and M.PASS or M.NOTE,
      #missing == 0 and "all present" or ("not in this game version: " .. table.concat(missing, ", ")))
  end
  if inp.drawFailures ~= nil then
    local calls = {}
    for name, err in pairs(inp.drawFailures) do calls[#calls + 1] = tostring(name) .. " (" .. tostring(err) .. ")" end
    table.sort(calls)
    add("engine.draw", "Drawing calls work", #calls == 0 and M.PASS or M.FAIL,
      #calls == 0 and "no failures" or table.concat(calls, "; "))
  end
  add("player.car", "You are in a car", inp.hasPlayer and M.PASS or M.FAIL,
    inp.hasPlayer and "yes" or "no player vehicle found")
  return out
end

--- Judge the weapons performance numbers of the run. stats: pog_weapons_main's stats table.
function M.evalPerf(stats)
  local r = { id = "perf", title = "Bullets stay inside their time budget" }
  if type(stats) ~= "table" then
    r.status, r.detail = M.SKIP, "no numbers"
    return r
  end
  local over = {}
  local function check(key, unit, scale)
    local limit, value = M.PERF[key], stats[key]
    if type(value) == "number" and value > limit then
      over[#over + 1] = string.format("%s %.2f %s (limit %.2f)", key, value * (scale or 1), unit, limit * (scale or 1))
    end
  end
  check("stepMaxMs", "ms")
  check("vmMaxMs", "ms")
  check("replyMaxS", "ms", 1000)
  check("modelMs", "ms")
  if (stats.timeouts or 0) > 0 then over[#over + 1] = tostring(stats.timeouts) .. " car replies timed out" end
  if (stats.vehicleErrors or 0) > 0 then
    over[#over + 1] = string.format("%d car errors (%s)", stats.vehicleErrors, tostring(stats.lastVehicleError))
  end
  if #over > 0 then
    r.status, r.detail = M.FAIL, table.concat(over, "; ")
  else
    r.status = M.PASS
    r.detail = string.format("step %.2f ms max, car trace %.2f ms max, reply %.0f ms max, model %.0f ms",
      stats.stepMaxMs or 0, stats.vmMaxMs or 0, (stats.replyMaxS or 0) * 1000, stats.modelMs or 0)
  end
  return r
end

--- Totals and a one-line verdict for a list of results.
function M.summarize(results)
  local s = { pass = 0, fail = 0, skip = 0, note = 0, total = #results, failed = {} }
  for _, r in ipairs(results) do
    if r.status == M.PASS then s.pass = s.pass + 1
    elseif r.status == M.FAIL then
      s.fail = s.fail + 1
      s.failed[#s.failed + 1] = r.id
    elseif r.status == M.NOTE then s.note = s.note + 1
    else s.skip = s.skip + 1 end
  end
  s.ok = s.fail == 0
  s.line = string.format("%d passed, %d failed, %d skipped", s.pass, s.fail, s.skip)
  if s.note > 0 then s.line = s.line .. string.format(", %d note%s", s.note, s.note == 1 and "" or "s") end
  return s
end

--- Plain-text table of the results, for the log.
function M.format(results)
  local lines = {}
  for _, r in ipairs(results) do
    lines[#lines + 1] = string.format("%-4s %-16s %s%s", string.upper(r.status), r.id, r.title or "",
      r.detail and (" -> " .. r.detail) or "")
  end
  return lines
end

return M
