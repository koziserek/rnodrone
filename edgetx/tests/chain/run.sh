#!/bin/sh
# Runs the tool against the module's real messaging code and the Python
# reference. See chain_test.py and ../../README.md.
# Needs: PlatformIO, Lua 5.3 (LUA, default "lua"), Python with rns and lxmf.
cd "$(dirname "$0")" || exit 1
interop=../../../firmware/microReticulum_Firmware/tests/interop
python3 "$interop/../../patches/patch_microreticulum.py" "$interop/../../.pio/libdeps/radiomaster-bandit-nano/microReticulum" || exit 1
(cd "$interop" && pio run) || exit 1
python3 chain_test.py "$interop/.pio/build/native17/program" "${LUA:-lua}" ../..
