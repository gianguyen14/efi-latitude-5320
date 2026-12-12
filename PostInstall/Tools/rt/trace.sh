#!/bin/sh
#   sh trace.sh            compile and encode only (safe)
#   sh trace.sh build      run the BVH build on the GPU   (can hang the GPU, save your work)
#   sh trace.sh trace      build and trace 256 rays       (can hang the GPU, save your work)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/rtlink.XXXXXX)
trap 'rm -rf "$out"' EXIT
swiftc -O "$here/dump.swift" -o "$out/dump"
clang -fobjc-arc -O -framework Metal -framework Foundation "$here/rt_trace.m" -o "$out/rt_trace"
"$out/dump" "$here/trace.metal" "$out/k.metallib" >/dev/null
python3 -I "$here/link.py" "$here" "$out/k" > "$out/link.log" 2>&1 || { cat "$out/link.log"; exit 1; }
grep -E 'lowered|verify' "$out/link.log" | cut -c1-160
"$out/rt_trace" "$out/k.linked.metallib" "${1:-encode}"
