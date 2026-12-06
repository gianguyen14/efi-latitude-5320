#!/bin/sh
# Dynamic libraries through the driver copy that bundle.sh built (loaded into this test process only), or installed.
#   sh dylib.sh [run]            copy in $BUNDLES (default ~/gpu-tools/wexrt); "run" executes on the GPU
#   SYSTEM=1 sh dylib.sh [run]   nothing inserted: the installed driver
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/dylib.XXXXXX) || exit 1
trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -O2 -Wall -framework Foundation -framework Metal "$here/dylib_check.m" -o "$out/check" || exit 1
[ -z "${SYSTEM:-}" ] || { "$out/check" "$@"; exit; }
BUNDLES=${BUNDLES:-$HOME/gpu-tools/wexrt}
[ -d "$BUNDLES/WexRT/AppleIntelTGLGraphicsMTLDriver.bundle" ] || { echo "STOP: no copy in $BUNDLES (sh bundle.sh $BUNDLES)"; exit 1; }
clang -O2 -dynamiclib -framework CoreFoundation -framework IOKit "$here/redirect.c" -o "$out/redirect.dylib" || exit 1
WEXPLUGIN="../..$(cd "$BUNDLES" && pwd)/WexRT/AppleIntelTGLGraphicsMTLDriver" RTVERBOSE=1 DYLD_INSERT_LIBRARIES="$out/redirect.dylib" "$out/check" "$@" > "$out/log" 2>&1; rc=$?
cat "$out/log"
grep -q "wexrt: ray tracing added to $(cd "$BUNDLES" && pwd)/WexRT/" "$out/log" || { echo "STOP: the copy was not the driver in use"; exit 1; }
exit $rc
