#!/bin/sh
# Loads the copy built by bundle.sh the way the system would load it, into one test process only, without installing it:
# an ordinary ray tracing program with nothing but redirect.c inserted (no shim).
#   sh redirect.sh                 compile and encode only (safe)
#   sh redirect.sh run [case...]   execute on the GPU (can hang the GPU, save your work)
#   BUNDLES=/Library/GPUBundles sh redirect.sh ...     test the installed copy instead
set -u
here=$(cd "$(dirname "$0")" && pwd)
BUNDLES=${BUNDLES:-$HOME/gpu-tools/wexrt}
[ -d "$BUNDLES/WexRT/AppleIntelTGLGraphicsMTLDriver.bundle" ] || { echo "STOP: no copy in $BUNDLES (sh bundle.sh)"; exit 1; }
out=$(mktemp -d /tmp/rtredir.XXXXXX); trap 'rm -rf "$out"' EXIT
clang -O2 -dynamiclib -framework CoreFoundation -framework IOKit "$here/redirect.c" -o "$out/redirect.dylib" || exit 1
clang -fobjc-arc -O2 -DPLAIN -framework Metal -framework Foundation "$here/rt_cases.m" -o "$out/program" || exit 1
mode=; if [ "${1:-}" = run ]; then mode=run; shift; fi
[ $# -gt 0 ] || set -- many query inst refit compact box render primdata primgeo primrefit motion curve ift alpha
# installed: the plain relative name, the one the system would be given. Elsewhere: "../.." from the driver directory is
# the root, so any directory can be reached.
if [ "$BUNDLES" = /Library/GPUBundles ]; then plugin=WexRT/AppleIntelTGLGraphicsMTLDriver; else plugin=../..$BUNDLES/WexRT/AppleIntelTGLGraphicsMTLDriver; fi
failed=0
for c in "$@"; do
    WEXPLUGIN="$plugin" RTVERBOSE=1 DYLD_INSERT_LIBRARIES="$out/redirect.dylib" \
        "$out/program" "$here/cases/all.metal" $c $mode > "$out/$c.run" 2>&1; rc=$?
    grep -v '^build' "$out/$c.run"
    grep -q "wexrt: ray tracing added to $BUNDLES/WexRT/" "$out/$c.run" || { echo "$c: the copy was not the driver in use"; failed=1; }
    [ $rc -eq 0 ] || { echo "$c: exit $rc"; failed=1; }
    [ $failed -eq 0 ] || [ -z "$mode" ] || { echo "stopping after the first failure"; exit 1; }
done
exit $failed
