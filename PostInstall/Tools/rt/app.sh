#!/bin/sh
# An ordinary ray tracing program (compiles its own source, checks supportsRaytracing) run with rtshim inserted.
#   sh app.sh                compile and encode only (safe)
#   sh app.sh run            execute on the GPU, every ray checked against the CPU (can hang the GPU, save your work)
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/rtapp.XXXXXX)
trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -O2 -dynamiclib -framework Metal -framework Foundation "-DRTDIR=\"$here\"" "$here/rtshim.m" -o "$out/rtshim.dylib" || exit 1
clang -fobjc-arc -O2 -DPLAIN -framework Metal -framework Foundation "$here/rt_cases.m" -o "$out/program" || exit 1
echo "without the shim:"; "$out/program" "$here/cases/all.metal" many | grep -v '^build'
echo "with the shim:"
for c in many query inst refit compact box render primdata primgeo primrefit motion curve; do
    DYLD_INSERT_LIBRARIES="$out/rtshim.dylib" "$out/program" "$here/cases/all.metal" $c ${1:-} > "$out/$c.run" 2>&1; rc=$?
    grep -v '^build' "$out/$c.run"
    [ $rc -eq 0 ] || { echo "$c: exit $rc, stopping"; exit 1; }
done
