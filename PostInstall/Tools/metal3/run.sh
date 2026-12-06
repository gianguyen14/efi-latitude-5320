#!/bin/sh
# MetalFX and MTLIO measurements (metal3_check.m).
#   sh run.sh           build, create and encode everything; nothing is sent to the GPU
#   sh run.sh run       execute on the GPU (can hang the GPU, save your work)
#   SHIM=1 sh run.sh [run]  with the ray tracing shim inserted, which also makes the temporal scaler work
#   sh run.sh read      only the read() half of the loading measurement, CPU only
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/metal3.XXXXXX)
trap 'rm -rf "$out"' EXIT
mode=${1:-}
clang -fobjc-arc -O2 -Wall -framework Foundation -framework Metal -framework MetalFX "$here/metal3_check.m" -o "$out/check" || exit 1
fx() { "$out/check" fx $mode; }
if [ -n "${SHIM:-}" ]; then
    WEXRT_DISABLE=1 sh "$here/../rt/build-shim.sh" "$out/rtshim.dylib" native || exit 1
    fx() { WEXRT_DISABLE=1 TEMPORAL=1 DYLD_INSERT_LIBRARIES="$out/rtshim.dylib" "$out/check" fx $mode; }
fi
[ "$mode" = read ] || { echo "== MetalFX"; fx || exit 1; }
echo "== MTLIO (256 MiB test file in $out, removed afterwards)"; "$out/check" io "$out" $mode || exit 1
