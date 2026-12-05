#!/bin/sh
#   sh bench.sh          compile, link and encode only (safe)
#   sh bench.sh run      measure on the GPU against MPSRayIntersector (can hang the GPU, save your work)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/rtbench.XXXXXX)
trap 'rm -rf "$out"' EXIT
swiftc -O "$here/dump.swift" -o "$out/dump"
clang -fobjc-arc -O2 -Wno-deprecated-declarations -framework Metal -framework Foundation -framework MetalPerformanceShaders -framework QuartzCore "$here/rt_bench.m" -o "$out/rt_bench"
"$out/dump" "$here/cases/many.metal" "$out/k.metallib" >/dev/null
python3 -I "$here/link.py" "$here" "$out/k" > "$out/link.log" 2>&1 || { cat "$out/link.log"; exit 1; }
"$out/rt_bench" "$out/k.linked.metallib" ${1:-}
