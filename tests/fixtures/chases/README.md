# Chase tapes kept as tests

Tapes the game wrote (`settings/pog/chase/tapes/chase_NN.json` in the BeamNG user folder) that show a bug.
Name each after what it shows (`role_flapping_2026-12-11.json`) and assert on
`require("chase_replay").run(require("chase_replay").load(path))` in a spec. See docs/chase.md, "Chase recorder".
