-- Replay a chase tape from the game through today's chase code and print what happened, next to what the game
-- recorded. Run from the repository root:
--
--   luajit tools/replay_chase.lua path/to/chase_03.json [from_s to_s]
--
-- Tapes are in the game's user folder: settings/pog/chase/tapes/ (index.json lists them). To keep a bug as a
-- test, copy the tape to tests/fixtures/chases/ and assert on Replay.run(...) in a spec (docs/chase.md).

package.path = "./tests/support/?.lua;./mod/lua/common/?.lua;" .. package.path

local Replay = require("chase_replay")

local path, from, to = arg[1], tonumber(arg[2]), tonumber(arg[3])
if not path then
  io.stderr:write("usage: luajit tools/replay_chase.lua <tape.json> [from_s to_s]\n")
  os.exit(2)
end

local tape = Replay.load(path)
local first = tape.frames[1].t
local r = Replay.run(tape, { from = from and first + from or nil, to = to and first + to or nil })

local function line(fmt, ...) io.write(string.format(fmt, ...), "\n") end

local rec = r.recorded
line("tape      %s  (%s, %s)", path, tostring(tape.meta.level), tostring(tape.meta.startedAt))
line("recorded  %.0f s, %d frames, %d police cars, states %s, outcome %s", rec.durationS, rec.frames, rec.units,
  table.concat(rec.states, " > "), tostring(rec.outcome))
local recRoles = {}
for name, n in pairs(rec.roleChanges) do recRoles[#recRoles + 1] = name .. " " .. n end
table.sort(recRoles)
line("          role changes: %s", #recRoles > 0 and table.concat(recRoles, ", ") or "none")

local states = {}
for _, s in ipairs(r.states) do states[#states + 1] = string.format("%s@%.0f", s.to, s.t - first) end
local roles = {}
for name, n in pairs(r.roleChanges) do roles[#roles + 1] = name .. " " .. n end
table.sort(roles)
local outs = {}
for _, o in ipairs(r.outcomes) do outs[#outs + 1] = o.kind end
line("replayed  police cars tied to the tape: %d; states %s; outcome %s", r.mapped,
  #states > 0 and table.concat(states, " > ") or "(no change)", #outs > 0 and table.concat(outs, ", ") or "none")
line("          role changes: %s", #roles > 0 and table.concat(roles, ", ") or "none")
for _, text in ipairs({ "no race corridor", "dropping back", "PIT ended", "rolling box", "back to the pool",
  "swap", "stuck", "slow tick" }) do
  local n = r.count(text)
  if n > 0 then line("          %-18s %d log lines", text, n) end
end
