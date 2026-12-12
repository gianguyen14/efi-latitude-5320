#!/bin/sh
# Builds av1dec (tool) and vttest (the same decoder behind VideoToolbox) into the given directory.
set -e
src=$(dirname "$0"); out=${1:?usage: build.sh dir}
clang -O2 "$src/av1dec.c" "$src/av1hdr.c" -o "$out/av1dec"
clang -O2 -Wno-unused-function -DAV1DEC_LIB "$src/vttest.c" "$src/vtav1.c" "$src/av1dec.c" "$src/av1hdr.c" -o "$out/vttest" \
    -framework Metal -framework VideoToolbox -framework CoreMedia -framework CoreVideo -framework CoreFoundation
