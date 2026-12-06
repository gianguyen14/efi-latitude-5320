#!/bin/sh
# A second copy of the TGL Metal driver bundle with the ray tracing shim, the native linker, dynamic libraries and mesh draws inside it.
#   sh bundle.sh [output directory]      default ~/gpu-tools/wexrt; builds there, installs nothing
# The installed driver is only read. The copy keeps the bundle's name (impostor.dylib checks it) and leaves the main
# executable byte for byte (WhateverXe patches its pages); only impostor.dylib is replaced by the shim, which
# re-exports the original under the name impostor_xe.dylib.
set -u
here=$(cd "$(dirname "$0")" && pwd)
src=/Library/GPUBundles/AppleIntelTGLGraphicsMTLDriver.bundle
out=${1:-$HOME/gpu-tools/wexrt}
dst=$out/WexRT/AppleIntelTGLGraphicsMTLDriver.bundle
[ -e "$dst" ] && { echo "STOP: $dst exists, move it away first"; exit 1; }
mkdir -p "$out/WexRT" && cp -R "$src" "$dst" || exit 1
macos=$dst/Contents/MacOS
tmp=$(mktemp -d /tmp/rtbundle.XXXXXX); trap 'rm -rf "$tmp"' EXIT
mv "$macos/impostor.dylib" "$macos/impostor_xe.dylib" || exit 1
install_name_tool -id @loader_path/impostor_xe.dylib "$macos/impostor_xe.dylib" 2>/dev/null || exit 1
codesign -f -s - "$macos/impostor_xe.dylib" || exit 1
(cd "$here" && xxd -i builtins.ll) > "$tmp/builtins.inc" || exit 1
clang++ -std=c++17 -fobjc-arc -O2 -I "$tmp" -I "$here" -c "$here/wexlink.mm" -o "$tmp/wexlink.o" || exit 1
clang -fobjc-arc -O2 -DWEXNATIVE -DWEXDRIVER -I "$here" -c "$here/rtshim.m" -o "$tmp/rtshim.o" || exit 1
clang -fobjc-arc -O2 -Wall -c "$here/meshdraw.m" -o "$tmp/meshdraw.o" || exit 1
clang++ -std=c++17 -fobjc-arc -O2 -Wno-protocol -Wno-incomplete-implementation -Wno-property-attribute-mismatch -Wno-objc-protocol-property-synthesis -DWEXDRIVER -c "$here/metal4.mm" -o "$tmp/metal4.o" || exit 1
clang++ -dynamiclib -install_name @loader_path/impostor.dylib -framework Metal -framework Foundation -lz "$tmp/rtshim.o" "$tmp/wexlink.o" "$tmp/meshdraw.o" "$tmp/metal4.o" \
    -Wl,-reexport_library,"$macos/impostor_xe.dylib" -o "$macos/impostor.dylib" || exit 1
codesign -f -s - "$macos/impostor.dylib" || exit 1
cmp "$src/Contents/MacOS/AppleIntelTGLGraphicsMTLDriver" "$macos/AppleIntelTGLGraphicsMTLDriver" || { echo "STOP: main executable changed"; exit 1; }
echo "built $dst"
