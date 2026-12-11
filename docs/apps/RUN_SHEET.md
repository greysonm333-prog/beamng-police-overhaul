# Run sheet: reworked apps and dev tools (2026-12-11)

About 10 minutes. West Coast USA, Borderless window. Install the new zip with the game closed. Open the UI apps
**POG Control**, **POG Debug** and **POG Cops** (they keep their old place; POG Control and POG Cops are a bit
bigger, drag the corners if they overlap). Nothing to send back: say "done", the results are read from
`beamng.log` and `settings/pog/`.

| # | Do | Expect |
|---|----|--------|
| U1 | POG Control: click **Home**, **Settings**, **Tools**. | Three tabs. Home has Mod, 3D markers, Dragy unit, Self-test, Status report, Perf recording. |
| U2 | Settings: click a few tabs (Cops, Helicopter, Bullets). Hover a setting name. | Each tab lists its settings with on/off buttons, drop-downs or number boxes. Hovering shows the key, range, default and what it does. |
| U3 | Settings > Cops: set **max backups** to 3. | A yellow dot and a ↺ button appear next to it, and the tab name shows ●1. ↺ puts it back to 2. |
| U4 | Click in **Search**, type `pit`. **Watch the car while you type.** | Only PIT settings are listed (from every tab). The car, horn and camera ignore the keys while the box has the cursor; click the game (or press Enter) and the keys drive again. |
| U4b | Settings > Cops: click the **armed response** drop-down, pick another value. Then click a number box (max backups), type 4, press Enter. | The list opens under the button and closes on a pick (or a click elsewhere); the new value stays. The number box keeps what you type while the app refreshes and saves on Enter or when you click away (Escape puts the old value back). |
| U4c | POG Weapons > Tune: open a drop-down and change a number. POG Gun: open the weapon list and pick another. | Same: lists open and pick, numbers type and save. |
| U5 | Tools tab. Hover a button, then press **1 cop behind me**. | A cop appears behind you. A green "Done: 1 cop behind me" line. Buttons are grouped Cops / Helicopter / Bullets / Reports and logs. |
| U6 | POG Cops. | The same Cops and Helicopter buttons at the top. Below: folding sections Driving, Shooting, Helicopter (click the titles). |
| U7 | POG Debug, during that chase. | Big fps number, Lua memory, cars, then chase (state, stars, force), police cars (role, driver mode, distance, mph), PIT, helicopter, bullets. Click a section title to fold it. |
| U8 | Keep the chase going for 2+ minutes. | POG Debug > performance says "perf recording on, N samples" by itself (you are wanted). If fps drops, yellow "!" hints say what grew. |
| U9 | Options > Controls > Gameplay: bind **POG dev: mark this moment** to a free key. Press it when a cop does something odd (a bad PIT, a crash). | A toast "POG: marked moment 1 in beamng.log". Say roughly what happened at each mark when you report back. |
| U10 | Lose the cops (or press Reset chase). | The recording stops; `settings/pog/perf.json` is written. |
| U11 | POG Weapons. | Tabs Test / Tune / Hits / Perf. Test has the police volley and the firing squad; the camera test-fire buttons are gone. Changing a Tune value survives a game restart now. |
| U12 | POG Control > Home: turn **Mod** off, look at Settings and POG Debug, then turn it back on. | Settings still works while off; POG Debug says "mod off". |
