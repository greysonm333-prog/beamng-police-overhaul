# Tonight's run sheet (2026-12-09 evening build)

About 60 minutes, most important first. Replaces the morning sheet (same steps, updated, plus blocks 6-7). Stop after any block. A short note per step is enough ("as written",
or what looked wrong and where). Say "done" in the thread; results are read from your user folder
(`beamng.log`, `settings/pog/status.json`). Everything here is **unit-tested only**.

Build: latest main (cop commander, race driver, after-shots box-in, sirens, tick timing, POG Cops app, gun work,
all parts through plate designs, detailed item models, impact feel and police rounds on your car). Longer sheets
with more detail: `docs/m3/RUN_SHEET_3.md` (cops, "R3-n"), `docs/RUN_SHEET_ALL.md` (parts G-J, impact K),
`docs/weapons/RUN_SHEET_POLISH.md` (gun, G-D).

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
| 12 | Backups on. In a chase fire a few shots, keep driving; then stop and keep firing now and then [R3-11, R3-12] | Moving: they stay on you and PIT sooner, nobody shoots while driving. Stopped: they box you in (nose, rear, door) and the two nearest fire from there; no arrest while you shoot. POG Cops > After shots: Hang back = old cautious behaviour |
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

## 6. Impact feel and police rounds (8 min) [RUN_SHEET_ALL K]

| # | Do | Expect |
|---|---|---|
| 23 | Self-test row "Impact sound files play in the target car" [K1] | Passes |
| 24 | Shoot a parked car's door, then along its side at a flat angle, then a tire and a bumper [K2-K4] | Paint flakes and a "tak-tonk"; spark spray and a whine; tire thud and hiss; bumper knock |
| 25 | Third person in your car: POG Weapons > Police volley at my car; again in first person [K5-K6] | Chips, holes, broken glass; heavy thumps inside, snaps for near misses |
| 26 | After two volleys, drive [K7] | Still drives: tyres go soft over about a minute, slow fuel leak, engine runs |

## 7. More parts (6 min) [RUN_SHEET_ALL I, J]

| # | Do | Expect |
|---|---|---|
| 27 | Gavril Barstow, Rear Wheels > POG Beadlock Dragger 15x10, then 12 and 14; a few launches [B1-B3] | Polished beadlock ring on drag tyres, drives like the vanilla Dragger |
| 28 | License plates > Lone Star (white on black, blackout, yellow) [Q1-Q2] | Texas-style street plate with a big star, three colours |
| 29 | Stock plates + Plate cover > Smoked, then Dark smoked [Q4] | Plate behind dark glass, readable with Smoked, barely with Dark |

## 8. Wrap-up

`pog_core_main.dumpStatus()` in the console (`~`), then say "done".
