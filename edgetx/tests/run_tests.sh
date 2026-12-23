#!/bin/sh
# Run the Lua tests against the module-side service.
# Needs a C++ compiler and Lua 5.3 (EdgeTX's Lua version), for example:
#   nix shell nixpkgs#lua5_3 -c edgetx/tests/run_tests.sh
cd "$(dirname "$0")" || exit 1
command -v "${LUA:-lua}" > /dev/null || { echo "Lua 5.3 not found: set LUA or run inside 'nix shell nixpkgs#lua5_3'"; exit 1; }
tmp="${TMPDIR:-/tmp}/baylink.$$"
mkdir -p "$tmp" || exit 1
trap 'rm -rf "$tmp"' EXIT
${CXX:-c++} -std=c++17 -Wall -Wextra -Werror -o "$tmp/baysim" baysim.cpp || exit 1
mkfifo "$tmp/cmd" "$tmp/reply" || exit 1

# EdgeTX's Lua has no string methods: text:sub(1, 2) fails on the radio but
# works here. Refuse them in the tool's own files.
if grep -nE '[A-Za-z_")]:(sub|find|gmatch|gsub|match|byte|len|format|rep|upper|lower)\(' ../SCRIPTS/TOOLS/*.lua ../SCRIPTS/TOOLS/rnode/*.lua; then
  echo "string method calls are not supported by EdgeTX: use string.sub(text, ...) and so on"
  exit 1
fi
rc=0
for t in test_baylink test_app; do
  "$tmp/baysim" "$tmp/cmd" "$tmp/reply" &
  sim=$!
  ${LUA:-lua} "$t.lua" .. "$tmp/cmd" "$tmp/reply" || { rc=1; kill "$sim" 2> /dev/null; }
  wait
done
exit $rc
