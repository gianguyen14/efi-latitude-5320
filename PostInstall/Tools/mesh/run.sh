#!/bin/sh
# Mesh shader draws: known pictures, compared pixel by pixel.
#   sh run.sh             compile the pipelines and encode every case; nothing is sent to the GPU
#   sh run.sh run <case>  execute one case on the GPU (names in mesh_check.m; can hang the GPU, save your work)
#   MESH_LOG=1 ...        also print compiler requests and draw layouts
# Where the mesh support comes from; none of these installs anything:
#   (default)             ../rt/meshdraw.m inserted into the test process, on the installed driver
#   BUNDLES=<dir> ...     the driver copy that ../rt/bundle.sh built in <dir>, loaded into the test process
#   SYSTEM=1 ...          nothing inserted: what is installed
# bridge.mm compiles what an unpatched adapter rejects; MESH_ADAPTER=<adapter.dylib> gives those requests to that
# adapter instead (rt/adapter.sh's copy). SYSTEM=1 uses neither.
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/mesh.XXXXXX) || exit 1
trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -O2 -Wall -framework Foundation -framework Metal "$here/mesh_check.m" -o "$out/check" || exit 1
[ -z "${SYSTEM:-}" ] || { "$out/check" "$@"; exit; }
clang++ -std=c++17 -fblocks -O2 -Wall -dynamiclib -framework Foundation "$here/bridge.mm" -o "$out/bridge.dylib" || exit 1
if [ -n "${BUNDLES:-}" ]; then
    [ -d "$BUNDLES/WexRT/AppleIntelTGLGraphicsMTLDriver.bundle" ] || { echo "STOP: no copy in $BUNDLES (sh ../rt/bundle.sh $BUNDLES)"; exit 1; }
    clang -O2 -dynamiclib -framework CoreFoundation -framework IOKit "$here/../rt/redirect.c" -o "$out/redirect.dylib" || exit 1
    # "../.." from the driver directory is the root, so any directory can be reached
    WEXPLUGIN="../..$(cd "$BUNDLES" && pwd)/WexRT/AppleIntelTGLGraphicsMTLDriver" RTVERBOSE=1 DYLD_INSERT_LIBRARIES="$out/redirect.dylib:$out/bridge.dylib" "$out/check" "$@" > "$out/log" 2>&1; rc=$?
    cat "$out/log"
    grep -q "wexrt: ray tracing added to $(cd "$BUNDLES" && pwd)/WexRT/" "$out/log" || { echo "STOP: the copy was not the driver in use"; exit 1; }
    exit $rc
fi
clang -fobjc-arc -O2 -Wall -DWEXMESHTEST -dynamiclib -framework Foundation -framework Metal "$here/../rt/meshdraw.m" -o "$out/meshdraw.dylib" || exit 1
WEXRT_DISABLE=1 DYLD_INSERT_LIBRARIES="$out/bridge.dylib:$out/meshdraw.dylib" "$out/check" "$@"
