#!/bin/sh
# builtins.ll on the CPU against the reference conversions (builtins_check.c). Nothing touches the GPU.
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/rtbi.XXXXXX); trap 'rm -rf "$out"' EXIT
clang -O1 -Wno-override-module -target x86_64-apple-macos13 -c -x ir "$here/builtins.ll" -o "$out/b.o" || exit 1
clang -O1 -Wno-override-module -target x86_64-apple-macos13 -c -x ir "$here/builtins_check.ll" -o "$out/w.o" || exit 1
clang -O1 -target x86_64-apple-macos13 -I "$here" "$here/builtins_check.c" "$out/b.o" "$out/w.o" -o "$out/check" || exit 1
"$out/check"
