# Spike `ui`: can a HUD app talk to our GE Lua, both ways?

## The question

Can a HUD app in BeamNG.drive v0.40 receive live data from our Game Engine (GE) Lua,
and can it send commands back to Lua? How fast is the round trip?

## Why it matters

Every player-facing screen in the design is a HUD app fed by GE Lua: the pursuit
status, the heat meter, the race HUD and the Dragy-style performance meter (0-60 mph,
60-100 mph and so on). Many of them also send commands back (buttons, toggles). This
spike tells us:

- whether the **Vue** route works for a *mod* HUD app in v0.40 (BeamNG moved to Vue
  in v0.39, and v0.40 replaced `createVueApp` with `.vue` files);
- whether the **legacy AngularJS** route still works, as a fallback;
- whether an app can **pull** data by calling Lua and reading its return value
  (`engineLua(code, callback)`), as a second route if pushed events do not arrive;
- how long the GE -> app -> GE round trip takes, so we know how live a HUD meter can be.

The probe app is called **POG Dragy Probe**. It is the seed of the performance meter.

## What ships with the spike

| File | What it is |
| --- | --- |
| `mod/lua/ge/extensions/pog/spike/ui.lua` | The spike (`pog_spike_ui`): sends packets, receives pings, writes the result |
| `mod/lua/ge/extensions/pog/spike/ui/logic.lua` | Pure logic (`pog_spike_ui_logic`): packet building, speed maths, round-trip statistics |
| `mod/ui/modules/apps/PogDragyProbe/` | **POG Dragy Probe (Vue)**: `app.json` with `"vue": true`, and `app.vue` |
| `mod/ui/modules/apps/PogDragyProbeLegacy/` | **POG Dragy Probe (Angular)**: `app.json` and `app.js` (the fallback) |

No `app.png` (the app list falls back to a default picture) and no `mockdata/snapshot.json`:
v0.40 added that file so the layout editor can preview an app with sample data, but
its format is not documented anywhere we could read (patch notes, docs site, published
mods). See "Open questions".

### Tested outside the game

The game cannot run here, so this is what was checked before shipping:

- Lua: unit tests for the helper and for the whole spike driven through a real session
  with fake engine globals (`tests/spec/ui_logic_spec.lua`, `tests/spec/ui_spike_spec.lua`).
- Both apps were mounted in a headless browser (jsdom) with the real **Vue 3.5.47** and
  **AngularJS 1.8.3** libraries and a fake game bridge. Both rendered, showed pushed
  packets, sent pings and button presses as the Lua strings below, received the button
  acknowledgement, polled Lua and fell back to **LIVE (poll only)** when only polls
  answered, and stopped calling Lua once removed. This proves the app code itself; it
  cannot prove that BeamNG loads the apps or passes data the same way.

## Steps for Greyson

Do steps 1 to 6 once. After that, the apps stay on your HUD layout.

1. Install the mod zip as described in the main README, then **start the game**.
   If the game was already running when you copied the zip, quit and start it again,
   so the HUD app list picks up the two new apps.
2. Choose **Freeroam**, load **West Coast USA** (any map works), and pick any car.
   Traffic can stay as it is.
3. Press **Esc**, open **HUD Apps**, select the layout you are using, and choose
   **Edit layout** (the pencil icon).
4. Choose **Add app**. In the list (category **Utility**), add **POG Dragy Probe (Vue)**.
   Then add **POG Dragy Probe (Angular)** too. Please add **both**: the spike's job is
   to find out which kind works.
   - If one of them is missing from the list, that is a result. Note which one and
     carry on with the other.
5. Drag the two apps somewhere you can see them (they are about the size of a phone
   screen on its side) and **save** when you leave the editor.
6. Close the menu. Each app should show a dark panel titled
   `POG DRAGY PROBE · VUE` or `POG DRAGY PROBE · ANGULAR`, a speed of `--`, and an
   orange **waiting for spike** label. If an app's space is blank or shows an error,
   take a screenshot: that is a result too.
7. Open the Lua console with the `~` key and make sure the context is **GE**.
8. Type this and press Enter:

   ```lua
   pog_spike_runner.run("ui")
   ```

9. Close the console (`~` again) and **drive normally for about 45 seconds**. Speed
   up and slow down a few times so the speed changes.
10. While it runs, each working app should show:
    - a green **LIVE** label;
    - your speed in km/h (big) and mph (small), matching the car's speedometer;
    - **Packet #** counting up about 10 per second, with seconds left;
    - **Pings sent** counting up at the same rate;
    - **Lua got pings** counting up (proof Lua receives the app's calls);
    - **Round trip** in milliseconds;
    - **Poll replies** counting up about 4 per second, with the poll round trip in ms
      (this one also counts slowly, once a second, while no spike runs);
    - **Lua path** showing how the app calls Lua (`useBridge` or `window.bngApi` for
      Vue, `bngApi` for Angular).

    If an app says **LIVE (poll only)** in orange instead of a green **LIVE**, the app
    works and can call Lua, but the pushed packets are not reaching it. Please note
    which apps showed this: it is an important result.
11. Somewhere during the run, **click the blue "Send test command" button** on each app
    once or twice (move the mouse to get a cursor). The button text should change to,
    for example, `1 sent, 1 acked`. "Acked" means Lua received the click and answered.
12. After about 45 seconds the label turns blue: **spike finished**. The console prints
    a line like `spike 'ui' done: 10 passed, 0 failed, 45.0 s`.
13. Send back `<user folder>/settings/pog/spike_results/ui.json`, `beamng.log`, and a
    screenshot of the two apps taken during the run if you can.

Optional: `pog_spike_runner.run("ui", {duration = 20})` runs a shorter test (10 to 50 s).

You can leave the apps on your layout afterwards. Outside a spike run they show
"waiting for spike" and only ask Lua once a second whether a run has started (a tiny
call that returns at once). Remove them from the layout once M0 is over.

## What it measures

Every 0.1 s the GE side reads the player car's speed and sends a packet through
`guihooks.trigger("PogSpikeUiPacket", packet)`. Each app answers every packet at once
by running `pog_spike_ui.onAppPing(kind, n, seq)` in GE Lua, echoing the packet number.
The GE side times the gap between sending packet `seq` and receiving its echo, so the
whole round trip is measured on one clock. The two apps report under different `kind`
codes (1 = Vue via `useBridge`, 2 = Vue via `window.bngApi`, 3 = Angular), so each
app's numbers are separate.

Separately, each app **polls** four times a second during a run by evaluating
`pog_spike_ui and pog_spike_ui.pollState(kind, n, lastRttMs)` through
`engineLua(code, callback)`. Lua returns the latest packet and the game hands it to the
callback. The app times that itself and sends the time with its next poll, so the result
file shows both that the calls arrive and that return values come back. If pushed
events fail but polling works, the app still shows live speed (labelled "poll only").

The strings the apps send to Lua contain only numbers, never text from a packet:

```lua
if pog_spike_ui then pog_spike_ui.onAppPing(1, 17, 230) end      -- answer packet 230
if pog_spike_ui then pog_spike_ui.onAppCommand(1, 2) end         -- second button press
pog_spike_ui and pog_spike_ui.pollState(1, 40, 12.5)             -- poll 40, last poll took 12.5 ms
```

### Checks (pass/fail)

| Check | Passes when |
| --- | --- |
| `helper pog_spike_ui_logic loaded` | The helper extension loaded |
| `guihooks.trigger available` | The function exists. If not, the spike stops at once: nothing can reach the UI |
| `player vehicle speed readable` | The car's speed was read at least once |
| `packets sent at 10 Hz` | At least 90% of the expected packets went out without error |
| `Vue app round trip` | The Vue app answered at least one packet |
| `Angular app round trip` | The Angular app answered at least one packet |
| `round-trip p95 under 200 ms` | 95% of round trips took 200 ms or less |
| `an open app answered at least 90% of packets` | Counting from its first answer, the best app missed under 10% |
| `packet tick costs under 1.0 ms on average` | Building and sending a packet is cheap for the GE frame |
| `Lua return values reach an app (engineLua callback)` | At least one app received a poll reply and reported its round trip |

With both apps on the HUD and everything working, all 10 checks pass. With only one
app working, its sibling's round-trip check fails and the rest pass: that is a useful
result, not a broken spike. The detail text of a failed app check says whether that app
was silent (not loaded) or polled but never received pushed packets.

### Records (measured values in `ui.json`)

- `workingApps`: `vue`, `angular`, `both` or `none`: which apps received **pushed**
  packets and answered them. This is the headline answer.
- `workingAppsPollPath`: the same, for the **pull** path (the app received Lua return
  values).
- `polls`: polls per app, the app's own poll counter, and the app-measured poll round
  trips (`rttMs`).
- `roundTrips`: packets sent, pings per app, unmatched and duplicate pings, and
  round-trip statistics in ms (`count, min, max, mean, p50, p95, stddev`), overall and
  per app (`rttMsByApp`).
- `roundTripsFrameClock`: the same round trips measured with frame time instead of
  `os.clock()`, as a cross-check (it moves in steps of one frame, about 7-17 ms).
- `answerRatio`: share of packets the best app answered.
- `appPingCounters`: the highest ping number each app reported. If this is much higher
  than the pings Lua received, calls from the app to Lua are being lost.
- `commands`: button presses received per app (Lua received the click).
- `vehicleSource`, `velocityMethod`: which engine calls worked for the speed.
- `maxSpeedKmh`, `tickCostMs`, `sendErrors`, `firstSendError`, and `apis` (which
  UI-related engine functions exist).

### How to read the result

- **`workingApps` = `vue` or `both`**: build every HUD app in Vue. This is the plan.
- **`angular` only**: the mod Vue route does not work as we packaged it. Short term we
  build HUD apps in Angular (deprecated, so risky), and we dig into how v0.40 loads mod
  `.vue` apps before M1 UI work.
- **`workingApps` = `none` but `workingAppsPollPath` = `vue`**: Vue apps work but
  pushed hook events do not reach them. HUD apps then pull their state by polling
  (fine at 4-10 Hz for display), and we investigate the event route before M1.
- **Both `none`** with packets sent: either the apps were not on the HUD (check step 6
  screenshots) or neither route works. Then the HUD plan needs a rethink (for example
  imgui windows drawn from Lua).
- **Round trip p95**: under ~100 ms means a meter can be fully live from Lua. 100-200 ms
  is fine for display (the 0-60 timing itself runs in Lua, so it stays accurate) but
  buttons will feel slightly soft. Over 200 ms means the UI is updated only every few
  frames, and we send less data and fewer messages.
- **Answer ratio well under 90%**: hooks or Lua calls are dropped under load, so HUD
  apps must tolerate missing updates (send full state, not deltas).
- **Button "acked"** in the screenshot and `commands` in the result: HUD apps can take
  clicks. If clicks never arrive, interactive HUD controls need another route (for
  example a pause-menu page).

## API assumptions

| Call | What we expect | Source | Confidence |
| --- | --- | --- | --- |
| `guihooks.trigger(name, data)` (GE) | JSON-encodes `data` and queues it to the UI as event `name` | BeamNG.Earth research on a 0.39.4 install (`lua/common/guihooks.lua:26-38`): [world-map-ui.md](https://github.com/TecnaGamer/BeamNG.Earth/blob/main/docs/research/2026-10-10-world-map-ui.md); used by HeatSoak on 0.40.4: [HeatSoaked](https://github.com/finsk212-cloud/HeatSoaked) | high |
| HUD app folder `ui/modules/apps/<Name>/app.json` + `app.vue`, with `"vue": true` | The HUD app list picks up a mod's Vue app and compiles `app.vue` | `lua/ge/extensions/ui/apps.lua` per the BeamNG.Earth research above; TaxiDriverHUD mod targets 0.40.5 with exactly this layout: [TaxiDriverReloaded](https://github.com/noteMASTER11/TaxiDriverReloaded) (`ui/modules/apps/TaxiDriverHUD/app.json`, `app.vue`, `DEVELOPMENT.md`) | medium (published mod, not tested by us) |
| `app.json` keys `name, description, author, version, directive, domElement, types, css, interactive, preserveAspectRatio` | Accepted by the v0.40 app list; `types: ["ui.apps.categories.utility"]` puts it under Utility | [App creation docs](https://documentation.beamng.com/modding/ui/app_creation); TaxiDriverHUD and HeatSoak `app.json` files | medium |
| `import { useBridge } from "@/bridge"` in a mod `app.vue`; `useBridge()` returns `{ api, events, streams }` | `@/bridge` resolves to the game's UI bridge | TaxiDriverHUD `app.vue` and `game-bridge.js` (0.40.5) | medium |
| `useBridge().events.on(name, fn)` / `.off(name, fn)` | `fn(data)` runs for each `guihooks.trigger(name, data)` | TaxiDriverHUD `hud-model.js` (`bridge.events.on`); BeamNG.Earth research (`ui/ui-vue/src/services/events.js`) | medium |
| `useBridge().api.engineLua(code)` | Runs `code` in the GE Lua VM | TaxiDriverHUD `game-bridge.js`; BeamNG.Earth research (`bridge/libs/BeamNGAPI.js:56-72`) | medium |
| `engineLua(code, callback)` (both APIs) | Evaluates `code` as a Lua expression in GE and passes its return value (decoded from JSON) to `callback` | TaxiDriverHUD `hud-model.js` (`bngApi.engineLua('settings.getValue("AudioUiVol")', setGameUiVolume)`, 0.40.5); [App creation docs](https://documentation.beamng.com/modding/ui/app_creation) (Angular) | medium |
| `window.bngApi.engineLua(code)` | Global fallback that runs `code` in GE Lua, available to Vue and Angular | BeamNG.Earth `earthSettingsStore.js` (Vue mod, 0.39/0.40); TaxiDriverHUD `hud-model.js` | medium |
| Angular: `angular.module('beamng.apps').directive(...)`, `scope.$on(hookName, fn(event, data))` | Legacy app still loads in v0.40 and receives custom hooks | [App creation docs](https://documentation.beamng.com/modding/ui/app_creation); HeatSoak `app.js` on 0.40.4 (its author notes the on-screen display was not checked) | low-medium |
| Plain `<script>` SFC with a render function, no `<template>` | Avoids depending on runtime template compilation | TaxiDriverHUD ships precompiled render code the same way | medium |
| `getPlayerVehicle(0)` (GE global) | Player vehicle object, or nil/false | Game source `lua/ge/ge_utils.lua` ("replacement for be:getPlayerVehicle()") | high |
| `be:getPlayerVehicle(0)` | Fallback for the above | BeamNGpy's GE code (`researchGE.lua`): [BeamNGpy](https://github.com/BeamNG/BeamNGpy) | high |
| `vehicle:getVelocity()` (GE vehicle object) | A vector with `.x .y .z` in m/s | BeamNGpy `researchGE.lua` (`vel = vehicle:getVelocity()`); game `lua/ge/map.lua` (`vec3(obj:getVelocity())`) | high |
| `vehicle:getVelocityXYZ()` | Fallback: three numbers | Game `lua/ge/map.lua` (`obj.vel:set(object:getVelocityXYZ())`) | medium |
| `performance.now()` in the UI (Chromium Embedded Framework) | Millisecond clock for the app's poll timing | Standard web API, present in every Chromium | high |
| `os.clock()` | Wall-clock seconds on Windows (MSVC CRT `clock()`); CPU time on Linux | C runtime documentation; cross-checked against frame time in the result | medium |
| Adding apps: Esc > HUD Apps > Edit layout (pencil) > Add app | How a v0.40 player adds an app to the HUD | HeatSoak README (0.40.4); [v0.39 notes](https://beamng.com/game/news/patch/beamng-drive-v0-39) ("HUD Apps management and the layout editor have been fully ported to Vue"); [v0.40 notes](https://beamng.com/game/news/patch/beamng-drive-v0-40/) | medium |

## Known risks

- **The mod Vue app may not load.** We found one published mod (TaxiDriverHUD, 0.40.5)
  that ships a Vue `app.vue` HUD app with this layout, but no BeamNG documentation of
  how mod `.vue` apps are compiled. This is exactly why the Angular fallback is included. If the Vue app shows a blank
  panel, the console in the UI developer tools (if Greyson has them) or `beamng.log`
  may show a compile error.
- **Pushed events may not arrive.** TaxiDriverHUD's source notes that from 0.39 some
  `guihooks.trigger` pushes stopped reaching its *external* (browser-outside-the-game)
  client, with no error on either side, so it polls there. Its in-game HUD still uses
  pushed events. The poll path in this spike tells us if HUD apps are affected too.
- **Two apps, one hook.** Both apps listen to the same hook and answer every packet,
  so Lua handles 20 calls a second instead of 10. That is still tiny, and it is
  measured (`tickCostMs`), but round trips with both apps open are slightly
  pessimistic compared with one app. Polls add 8 more small calls a second.
- **The game may batch hooks per frame**, so round trips carry at least one frame of
  delay. At 60 FPS that is ~17 ms per hop; the result records this, it does not fail it.
- **`os.clock()`** is wall time on Windows (Greyson's PC) but would be CPU time on Linux.
  The frame-clock cross-check (`roundTripsFrameClock`) shows whether it behaved.
- **App metadata cache.** v0.39 notes mention the game updating "UI app metadata" when
  mods are enabled. If the apps are missing from the list, restarting the game or
  toggling the mod off and on in the Mods menu should refresh it.
- If the HUD layout editor wording differs from the steps above (menu names changed in
  v0.39 and v0.40), please tell us the exact labels so the docs can be fixed.

## Open questions

- **`mockdata/snapshot.json` format.** v0.40 notes say HUD apps can include sample data
  there for the layout editor preview. We found no documentation or example of its
  format, so it is not included. If Greyson can share the file from any stock HUD app
  (for example under `<game folder>/ui/modules/apps/*/mockdata/snapshot.json`, inside
  the game's `ui` zip), we will add one.
- Does `useBridge().events` deliver the hook payload as the first argument (as
  TaxiDriverHUD assumes)? The app also accepts a JSON string, and the spike result shows
  whether pings arrived at all.
- Does a mod Vue HUD app need an `app.png` to appear in the v0.40 list (the list now shows
  thumbnails)? We assume it falls back to a default picture, as for Angular apps.
