# Morning run sheet (2026-12-09 overnight build)

About 45 minutes, most important first. Stop after any block. A short note per step is enough ("as written",
or what looked wrong and where). Say "done" in the thread; results are read from your user folder
(`beamng.log`, `settings/pog/status.json`). Everything here is **unit-tested only**.

Installed build: 1,383,446 bytes = main (parts PR 28, gun PR 24) + cop commander and fixes (PR 25 with 26) + tick
timing (PR 27) + race driver, boxing in, PIT rules (PR 30) + window tint (PR 29). Longer sheets with more detail:
`docs/m3/RUN_SHEET_3.md` (cops, "R3-n"), `docs/RUN_SHEET_ALL.md` (parts G/H), `docs/weapons/RUN_SHEET_POLISH.md`.

## 0. Setup (2 min)

1. Freeroam > West Coast USA, a fast car, Borderless, traffic **off**.
2. Add the apps **POG Cops**, **POG Gun**, **POG Radar Detector**, **POG Police Scanner**. POG Control: Debug overlay on.
   Bind **POG lights: blackout switch**, **POG lights: strobes**, **POG plates: flip** (Options > Controls > Gameplay).
3. Radio messages now only show with the POG police scanner fitted. Either fit it (Parts > POG > Police scanner)
   or turn on **POG Control > Radio without scanner (test)**.
4. POG Control > Self-test > Run once. Note any FAIL line.

## 1. Cops one-on-one (10 min) — POG Cops > "1 cop behind me"

| # | Do | Expect |
|---|---|---|
| 1 | Drive off at 30-40 mph on a straight road [R3-1] | One fast sedan, no backup ever. It pulls up smoothly and follows close, no weaving |
| 2 | Town at 40-60 mph with 90 degree turns [R3-2] | Brakes before corners, clean line, keeps up. If it drives badly: POG Cops > **Race driver** off compares the old driving |
| 3 | Highway flat out, then brake hard [R3-3] | Keeps up, closes when you lift, does not ram you |
| 4 | Stop in the road and stay stopped [R3-7] | Radio "block it in"; it boxes you without hitting you |
| 5 | POG Cops > **PIT needs backup** off, cruise 30-40 mph on an open straight [R3-13] | It lines up on your rear quarter and PITs. Never into a wall, never above ~45 mph |

## 2. Several cops (10 min) — POG Cops > Reset chase, Make me wanted, backup units 2

| # | Do | Expect |
|---|---|---|
| 6 | Stay in the chase 30 s+ | Overlay/log roles: one primary on you, a cutoff ("I'll cut it off ahead") on another road, others hanging back. No pile-ups |
| 7 | Break line of sight and hide 30 s | One searches, others "posted on an exit route" |
| 8 | Stop with 3 cops close [R3-10] | One across your nose, one at the rear, one beside the door; nobody rams |
| 9 | Note any lag with 3+ cops close | Log gets "slow tick ..." lines that say which part costs time |

## 3. Sirens and shots (8 min) — POG Cops > Reset chase, one patrol (Spawn patrol)

| # | Do | Expect |
|---|---|---|
| 10 | Speed past the patrol car | Lights and siren come on 1-2 s after it reacts, not instantly |
| 11 | Reset. Out of its sight (behind a building, < 300 m), fire a pistol a few times | It comes **dark and quiet**, lights up when it sees you or gets close |
| 12 | In a chase, fire a few shots, then stop [R3-11, R3-12] | Morning build (12:33 UTC): cops drop back to ~30 m. Builds after that: they stay close, PIT and box (`chase.armedResponse`). Stopped: morning build stops ~20 m back and two return fire; later builds box you in and fire from there |
| 13 | During a chase, get out on foot | The cops keep after you (no "lost sight" the moment you step out) |

## 4. Gun (8 min) [G-D]

| # | Do | Expect |
|---|---|---|
| 14 | Lean out of the window slowly while firing | Shot gets louder and more open gradually, no jump |
| 15 | Spray the AK | Four small lines, no dot, spread and settle; hit X white on body, red on tire/engine |
| 16 | Shoot through a parked car's windshield on foot; then another car's side glass from your car | Rounds land on the crosshair |
| 17 | Shoot into the sky; put 40+ holes in a car | No fps drop, no lag |

## 5. New parts (7 min) [RUN_SHEET_ALL G, H]

| # | Do | Expect |
|---|---|---|
| 18 | Fit Radar detector, drive toward a patrol car facing you [R1-R3] | Bars, front arrow and beeps from about 500 m; arrow flips to rear as you pass |
| 19 | Fit Blackout switch and Strobes; at night press the blackout key, then strobes [S1-S2] | All lights off (also braking); strobes flash left/right |
| 20 | License plates > Flip plates, press the flip key, pass a patrol at legal speed [L4-L5] | Plates fade out and back; flipped, it pulls you over for no plates |
| 21 | Tyres > Run-flat tyres, shoot one of your own tyres [T1-T2] | "Run-flat holding" message, drivable at half pressure |
| 22 | Window tint Dark / Light / Limo on a D-Series [W1-W2] | Side and rear glass dark at three levels, windshield clear. No tint at all: see W4 |

## 6. Wrap-up

`pog_core_main.dumpStatus()` in the console (`~`), then say "done".
