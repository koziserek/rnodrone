#!/bin/sh
# Run the Lua tests against the module-side service.
# Needs a C++ compiler and Lua 5.3 (EdgeTX's Lua version), for example:
#   nix shell nixpkgs#lua5_3 -c edgetx/tests/run_tests.sh
cd "$(dirname "$0")" || exit 1
tmp="${TMPDIR:-/tmp}/baylink.$$"
mkdir -p "$tmp" || exit 1
trap 'rm -rf "$tmp"' EXIT
${CXX:-c++} -std=c++17 -Wall -Wextra -Werror -o "$tmp/baysim" baysim.cpp || exit 1
mkfifo "$tmp/cmd" "$tmp/reply" || exit 1
rc=0
for t in test_baylink test_app; do
  "$tmp/baysim" "$tmp/cmd" "$tmp/reply" &
  ${LUA:-lua} "$t.lua" .. "$tmp/cmd" "$tmp/reply" || rc=1
  wait
done
exit $rc
