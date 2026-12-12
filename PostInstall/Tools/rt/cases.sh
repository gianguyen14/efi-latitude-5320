#!/bin/sh
#   sh cases.sh                     compile, link and encode every case (safe, nothing sent to the GPU)
#   sh cases.sh run [case...]       execute on the GPU and check every ray against the CPU (can hang the GPU, save your work)
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/rtcases.XXXXXX)
trap 'rm -rf "$out"' EXIT
mode=${1:-encode}; [ $# -gt 0 ] && shift
[ $# -gt 0 ] || set -- many query inst refit compact box render primdata primgeo primrefit motion curve
swiftc -O "$here/dump.swift" -o "$out/dump" || exit 1
clang -fobjc-arc -O2 -framework Metal -framework Foundation "-DRTDIR=\"$here\"" "$here/rt_cases.m" -o "$out/rt_cases" || exit 1
failed=0
for c in "$@"; do
    src=$c; case $c in refit|compact) src=many;; primrefit) src=primgeo;; esac
    "$out/dump" "$here/cases/$src.metal" "$out/$c.metallib" >/dev/null || { failed=1; continue; }
    python3 -I "$here/link.py" "$here" "$out/$c" > "$out/$c.log" 2>&1 || { cat "$out/$c.log"; failed=1; continue; }
    "$out/rt_cases" "$out/$c.linked.metallib" "$c" "$mode" > "$out/$c.run" 2>&1; rc=$?
    grep -v '^builder pipeline' "$out/$c.run"
    [ $rc -eq 0 ] || { echo "$c: exit $rc"; failed=1; [ "$mode" = run ] && { echo "stopping after the first failure"; break; }; }
done
exit $failed
