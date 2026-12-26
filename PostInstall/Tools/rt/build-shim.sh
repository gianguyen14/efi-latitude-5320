#!/bin/sh
#   sh build-shim.sh <output.dylib> [native]    the shim, linking through link.py or, with "native", through wexlink.mm
set -u
here=$(cd "$(dirname "$0")" && pwd)
# own class names: the shim also gets loaded next to the installed driver copy, which defines the same classes
names="-DWexHandle=WexShimHandle -DWexTable=WexShimTable -DWexFunction=WexShimFunction"
if [ "${2:-}" = native ]; then
    tmp=$(mktemp -d /tmp/rtshim.XXXXXX); trap 'rm -rf "$tmp"' EXIT
    (cd "$here" && xxd -i builtins.ll) > "$tmp/builtins.inc" || exit 1
    clang++ $names -std=c++17 -fobjc-arc -O2 -I "$tmp" -I "$here" -c "$here/wexlink.mm" -o "$tmp/wexlink.o" || exit 1
    clang $names -fobjc-arc -O2 -DWEXNATIVE -I "$here" -c "$here/rtshim.m" -o "$tmp/rtshim.o" || exit 1
    clang++ -dynamiclib -framework Metal -framework Foundation -lz "$tmp/rtshim.o" "$tmp/wexlink.o" -o "$1"
else
    clang $names -fobjc-arc -O2 -dynamiclib -framework Metal -framework Foundation "-DRTDIR=\"$here\"" "$here/rtshim.m" -lz -o "$1"
fi
