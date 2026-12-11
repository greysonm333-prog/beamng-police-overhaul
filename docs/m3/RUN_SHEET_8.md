# Run sheet 8: cops turning round without getting hit (2026-12-11)

Unit-tested only. In your 2026-12-11 playthrough every cop-on-cop crash was a cop at 45-80 mph hitting a
teammate that was turning round across the road (Mary-23 and Tom-33 twice). Two fixes:

- **Racers see a car turned across the road as it really is:** about 5 m across instead of 1.9 m, plus where it
  will be in a second if it is moving sideways. They plan their pass around that.
- **Cops look both ways before turning round:** if a car (a teammate or traffic) will reach them within about
  4 s, they stop in their lane and wait for it to pass, then turn. They never wait more than 10 s.

## Runs

| # | What | How | Look for | Time |
|---|---|---|---|---|
| 1 | Turn behind a teammate | 2-3 stars, POG Cops **4 cops behind me** on a two-lane road, then turn round and drive back past them | The front cops stop briefly and turn only after the cops behind have passed; no cop drives into a turning one. Log "waiting for car N (D m, S s away) to pass before turning round" | 3 min |
| 2 | Same on a highway | Run 1 on a highway with traffic | Same; cops also wait for traffic before crossing | 3 min |
| 3 | Long chase | A normal 5+ minute chase at 3-4 stars with U-turns of your own | Cops don't crash into each other; tell me if one stops in the road for a long time (the cap is 10 s, log "turning round after N s although car ...") | 5+ min |

## Log lines

- `unit N: waiting for car M (D m, S s away) to pass before turning round`
- `unit N: turning round after T s although car M is S s away` (it gave up waiting)
- `unit N: X crashed (A -> B mph ...)` lines should no longer follow a "turning round" or "three-point turn" line
  of a teammate a few seconds earlier.
