#!/bin/sh
# Visible function tables through the shim (vis_check.m, cases/vis.metal).
#   sh vis.sh                compile and encode only (safe)
#   sh vis.sh run            execute on the GPU, every result checked against the CPU (can hang the GPU, save your work)
#   NATIVE=1 sh vis.sh ...   the same with the linker built into the shim, plus the functions from a second library
set -u
here=$(cd "$(dirname "$0")" && pwd)
export WEXRT_DISABLE=1      # keep an installed driver copy out of the way: two sets of hooks must not stack
out=$(mktemp -d /tmp/rtvis.XXXXXX)
trap 'rm -rf "$out"' EXIT
sh "$here/build-shim.sh" "$out/rtshim.dylib" ${NATIVE:+native} || exit 1
clang -fobjc-arc -O2 -framework Metal -framework Foundation "$here/vis_check.m" -o "$out/program" || exit 1
RTVERBOSE=1 DYLD_INSERT_LIBRARIES="$out/rtshim.dylib" "$out/program" "$here/cases/vis.metal" ${1:-} 2>&1 | grep -v '^builder'
[ -z "${NATIVE:-}" ] || RTVERBOSE=1 DYLD_INSERT_LIBRARIES="$out/rtshim.dylib" "$out/program" "$here/cases/vis.metal" split ${1:-} 2>&1 | grep -v '^builder'
