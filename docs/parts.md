# POG parts menu

Every car gets a **POG** slot in the vanilla parts editor (Vehicle Config > Parts), with one dropdown per POG
item. Works on vanilla cars, mods built on them and custom mod cars, because no car file is touched.

Status: slot + gun dropdown built and unit-tested (2026-12-08). **Not run in game yet**
(`docs/parts/RUN_SHEET.md`).

## How the slot gets onto every car

Read from the vanilla 0.40.6 Lua (mirror `github.com/wlkmanist/BeamNG_lua`, tag 0.40.6.0.312033):

- Jbeam is loaded only in the GE VM (`jbeam/loader`); the vehicle VM gets the finished data through `jbeam/stage2`.
- The parts editor shows `config.partsTree`, built by `jbeam/slotSystem.findParts`, which walks the `slots2` list
  of every part it gets from `jbeam/io.getPart`, starting at the main part (`slotType: "main"`).
- `slotSystem`, `loader` and `core/vehicle/partmgmt` all call `jbeamIO.getPart(...)` through the module table,
  so wrapping `require("jbeam/io").getPart` reaches all of them. `getPart` decodes a fresh copy each call, so
  editing the returned part never touches the cache.
- `loader.loadVehicleStage1` always adds `/vehicles/common/`, so our parts in `vehicles/common/pog/` are found
  for every car.
- Slot labels come from `getAvailableParts()[part].slotInfoUi` (cached at file parse time), so that call is
  wrapped too; the cached entries are copied, never edited.
- The loader keeps an in-memory bundle cache keyed by config; `loader.onFileChanged` clears it, so a reload of an
  unchanged config picks the slot up.

Pieces: `pog_adapter.installJbeamPartHook` / `uninstallJbeamPartHook` / `clearVehicleBundleCache` /
`vehicleParts` (engine side), `pog_parts_kit` (pure: slot row, labels, catalogue, loadout, jbeam text),
`pog_parts_main` (subsystem: hook on start, off on stop, reads the player car's picks at 2 Hz).

Rejected alternatives: overriding each car's main part file or generating `<car>_mod` files (General Mod Slot
Generator style) conflicts with other mods and misses new cars; hanging the slot under a common part (e.g. the
licence plate) needs a vanilla file override and puts POG in an odd place.

## Items

Generated into `mod/vehicles/common/pog/pog_kit.jbeam` by `luajit tools/make_pog_parts.lua` from
`pog_parts_kit.items()`; `tests/spec/parts_kit_spec.lua` fails while the file is stale.

| Item | Status |
| --- | --- |
| Gun | Built: "Use the in-game gun menu" (default) or any gun of the player pool. A pick sets `gun.weapon` once per change; next/previous keys still switch afterwards. |
| Gap camera, radar detector, laser jammer, police scanner, strobes, plates, Dragy box | Waiting for Greyson's reference pictures before modeling. |
| Blackout switch, window tint, run-flat tyres | No model needed; waiting for his answers on the item list. |

Event: `parts.loadoutChanged` `{ vehId, loadout = { kit = bool, gun = id|nil } }`. Setting: `parts.slot`.

## Open questions (asked 2026-12-08)

One gun or a loadout; what "strobes" means; whether items give cops a reason to stop you; free for now;
automatic placement from the car's shape (no crash physics for the model) vs hand placement per car.
