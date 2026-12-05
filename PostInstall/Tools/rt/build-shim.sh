#!/bin/sh
#   sh build-shim.sh <output.dylib> [native]    the shim, linking through link.py or, with "native", through wexlink.mm
set -u
here=$(cd "$(dirname "$0")" && pwd)
if [ "${2:-}" = native ]; then
    tmp=$(mktemp -d /tmp/rtshim.XXXXXX); trap 'rm -rf "$tmp"' EXIT
    (cd "$here" && xxd -i builtins.ll) > "$tmp/builtins.inc" || exit 1
    clang++ -std=c++17 -fobjc-arc -O2 -I "$tmp" -I "$here" -c "$here/wexlink.mm" -o "$tmp/wexlink.o" || exit 1
    clang -fobjc-arc -O2 -DWEXNATIVE -I "$here" -c "$here/rtshim.m" -o "$tmp/rtshim.o" || exit 1
    clang++ -dynamiclib -framework Metal -framework Foundation -lz "$tmp/rtshim.o" "$tmp/wexlink.o" -o "$1"
else
    clang -fobjc-arc -O2 -dynamiclib -framework Metal -framework Foundation "-DRTDIR=\"$here\"" "$here/rtshim.m" -lz -o "$1"
fi
