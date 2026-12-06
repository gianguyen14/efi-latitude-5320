#!/bin/sh
# Packed pixel types (pack_check.m).
#   sh pack.sh [run]            through the shim; "run" executes on the GPU (can hang the GPU, save your work)
#   SYSTEM=1 sh pack.sh [run]   with nothing inserted, on the installed driver copy
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/rtpack.XXXXXX); trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -O2 -I "$here" -framework Metal -framework Foundation "$here/pack_check.m" -o "$out/program" || exit 1
if [ -n "${SYSTEM:-}" ]; then "$out/program" ${1:-compile} 2>&1; exit; fi
export WEXRT_DISABLE=1      # keep an installed driver copy out of the way: two sets of hooks must not stack
sh "$here/build-shim.sh" "$out/rtshim.dylib" ${NATIVE:+native} || exit 1
DYLD_INSERT_LIBRARIES="$out/rtshim.dylib" "$out/program" ${1:-compile} 2>&1 | grep -v '^builder'
