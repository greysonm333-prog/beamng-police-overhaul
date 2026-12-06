#!/usr/bin/env sh
# Run lint and unit tests. Needs luajit and luacheck on PATH.
set -eu
cd "$(dirname "$0")/.."
luacheck --quiet .
luajit tests/run.lua tests/spec/*_spec.lua
