#!/bin/sh
# Metal 3 features outside ray tracing and mesh shaders, on the installed compiler and driver (no hooks).
#   sh flags.sh        compile and encode only, plus the dynamic library probe; nothing is sent to the GPU
#   sh flags.sh run    execute int64 and pull-model interpolation on the GPU (save your work first)
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/flags.XXXXXX) || exit 1
trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -O2 -Wall -framework Foundation -framework Metal "$here/flags_check.m" -o "$out/check" || exit 1
WEXRT_DISABLE=1 "$out/check" "$@"; rc=$?
WEXRT_DISABLE=1 "$out/check" dylib
exit $rc
