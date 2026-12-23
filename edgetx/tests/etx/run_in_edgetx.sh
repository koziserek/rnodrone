#!/bin/sh
# Run the RNode tool inside EdgeTX's native test binary for the V12.
#
#   run_in_edgetx.sh <EdgeTX source tree> <EdgeTX build directory>
#
# The build directory must be configured for the V12 with the native part
# configured ("cmake -DPCB=V12 <source>; cmake --build . --target
# native-configure"). The script adds one file to the EdgeTX tree,
# radio/src/tests/rnode_tool.cpp, which includes the test from this project.
set -e
here=$(cd "$(dirname "$0")" && pwd)
src=$1; build=$2
[ -d "$src/radio/src/tests" ] && [ -d "$build/native" ] || { echo "usage: $0 <EdgeTX source> <EdgeTX build dir>"; exit 2; }
cat > "$src/radio/src/tests/rnode_tool.cpp" <<EOT
// Added by rnodrone's edgetx/tests/etx/run_in_edgetx.sh
#include "gtests.h"
#define RNODRONE_EDGETX_DIR "$(dirname "$(dirname "$here")")"
#include "$here/rnode_tool_gtest.cpp"
EOT
# EdgeTX compiles the scripts it loads and keeps the result next to them
# (*.luac). Remove those before and after, so that a stale one is never
# run in place of an edited script and none is left in the project.
sd=$(dirname "$(dirname "$here")")
clean() { rm -f "$sd/SCRIPTS/TOOLS/RNode.luac" "$sd"/SCRIPTS/TOOLS/rnode/*.luac; }
clean
trap clean EXIT
cmake "$build/native" > /dev/null          # pick up the new test file
cmake --build "$build/native" --target gtests-radio
"$build/native/gtests-radio" --gtest_filter='RNodeTool.*'
