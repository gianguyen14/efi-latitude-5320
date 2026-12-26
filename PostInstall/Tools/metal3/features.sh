#!/bin/sh
# features_check.m, one process per feature (a failed compile must not colour the next).
#   sh features.sh [run]      installed driver; "run" executes on the GPU (save your work first)
#   BUNDLES=<dir> sh ...      the driver copy ../rt/bundle.sh built in <dir>, loaded into the test processes
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/features.XXXXXX) || exit 1
trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -O2 -Wall -framework Foundation -framework Metal "$here/features_check.m" -o "$out/check" || exit 1
bad=0
if [ -n "${BUNDLES:-}" ]; then
    clang -O2 -dynamiclib -framework CoreFoundation -framework IOKit "$here/../rt/redirect.c" -o "$out/redirect.dylib" || exit 1
    export WEXPLUGIN="../..$(cd "$BUNDLES" && pwd)/WexRT/AppleIntelTGLGraphicsMTLDriver" DYLD_INSERT_LIBRARIES="$out/redirect.dylib"
fi
for f in flags atomicfloat simd renderdylib; do      # barycentric: reads zero on this GPU (2026-12-05), run it by name only
    "$out/check" $f "$@" > "$out/log" 2>&1; rc=$?
    grep -v '^rtshim\|^redirect\|^wexrt' "$out/log" | cut -c1-200 | head -6
    [ $rc -eq 0 ] || { echo "$f: exit $rc"; bad=1; }
done
exit $bad
