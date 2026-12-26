#!/bin/sh
# An ordinary ray tracing program (compiles its own source, checks supportsRaytracing) run with rtshim inserted.
#   sh app.sh                compile and encode only (safe)
#   NATIVE=1 sh app.sh ...   the same with the linker built into the shim (no python)
#   sh app.sh run [case...]  execute on the GPU, every ray checked against the CPU (can hang the GPU, save your work)
set -u
export WEXRT_DISABLE=1      # keep an installed driver copy out of the way: two sets of hooks must not stack
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/rtapp.XXXXXX)
trap 'rm -rf "$out"' EXIT
sh "$here/build-shim.sh" "$out/rtshim.dylib" ${NATIVE:+native} || exit 1
clang -fobjc-arc -O2 -DPLAIN -framework Metal -framework Foundation "$here/rt_cases.m" -o "$out/program" || exit 1
echo "without the shim:"; "$out/program" "$here/cases/all.metal" many | grep -v '^build'
echo "with the shim:"
mode=${1:-}; [ $# -gt 0 ] && shift
[ $# -gt 0 ] || set -- many query inst refit compact box render primdata primgeo primrefit motion curve ift alpha rift
for c in "$@"; do
    DYLD_INSERT_LIBRARIES="$out/rtshim.dylib" "$out/program" "$here/cases/all.metal" $c $mode > "$out/$c.run" 2>&1; rc=$?
    grep -v '^build' "$out/$c.run"
    [ $rc -eq 0 ] || { echo "$c: exit $rc, stopping"; exit 1; }
done
