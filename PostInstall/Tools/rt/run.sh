#!/bin/sh
# Experiment: link Apple's software ray tracing runtime into a Metal kernel so the Xe compiler accepts it.
# Compiles only, dispatches nothing. Needs no download: uses the system's private libLLVM and MTLRaytracingRuntime.rtlib.
#   sh run.sh [file.metal]      the kernel must be named k
set -eu
here=$(cd "$(dirname "$0")" && pwd)
src=${1:-$here/intersector.metal}
out=$(mktemp -d /tmp/rtlink.XXXXXX)
trap 'rm -rf "$out"' EXIT
swiftc -O "$here/dump.swift" -o "$out/dump"
swiftc -O "$here/load.swift" -o "$out/load"
"$out/dump" "$src" "$out/k.metallib"
python3 -I "$here/link.py" "$here" "$out/k" > "$out/link.log" 2>&1 || { cat "$out/link.log"; exit 1; }
grep -E 'lowered|verify|wrote' "$out/link.log" | cut -c1-200
"$out/load" "$out/k.linked.metallib"
