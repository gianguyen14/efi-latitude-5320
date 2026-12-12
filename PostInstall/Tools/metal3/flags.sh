#!/bin/sh
# Metal 3 features outside ray tracing and mesh shaders, on the installed compiler and driver (no hooks).
#   sh flags.sh        compile and encode only, plus the dynamic library probe; nothing is sent to the GPU
#   sh flags.sh run    execute int64 and pull-model interpolation on the GPU (save your work first)
# BUNDLES=<dir> ...    through the driver copy ../rt/bundle.sh built there; SYSTEM=1: the installed one, with its hooks
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/flags.XXXXXX) || exit 1
trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -O2 -Wall -framework Foundation -framework Metal "$here/flags_check.m" -o "$out/check" || exit 1
if [ -n "${SYSTEM:-}" ]; then "$out/check" "$@"; exit; fi
if [ -n "${BUNDLES:-}" ]; then
    clang -O2 -dynamiclib -framework CoreFoundation -framework IOKit "$here/../rt/redirect.c" -o "$out/redirect.dylib" || exit 1
    WEXPLUGIN="../..$(cd "$BUNDLES" && pwd)/WexRT/AppleIntelTGLGraphicsMTLDriver" RTVERBOSE=1 DYLD_INSERT_LIBRARIES="$out/redirect.dylib" "$out/check" "$@" > "$out/log" 2>&1; rc=$?
    cat "$out/log"
    grep -q "wexrt: ray tracing added to $(cd "$BUNDLES" && pwd)/WexRT/" "$out/log" || { echo "STOP: the copy was not the driver in use"; exit 1; }
    exit $rc
fi
WEXRT_DISABLE=1 "$out/check" "$@"; rc=$?
WEXRT_DISABLE=1 "$out/check" dylib
exit $rc
