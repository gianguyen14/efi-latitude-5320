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
xcrun metal -std=metal4.0 -O2 -S -emit-llvm "$here/tensorops.metal" -o "$tmp/tensorops.ll" || exit 1
(cd "$tmp" && xxd -i tensorops.ll) > "$tmp/tensorops.inc" || exit 1
clang++ -std=c++17 -fobjc-arc -O2 -I "$tmp" -I "$here" -c "$here/wexlink.mm" -o "$tmp/wexlink.o" || exit 1
clang -fobjc-arc -O2 -DWEXNATIVE -DWEXDRIVER -I "$here" -c "$here/rtshim.m" -o "$tmp/rtshim.o" || exit 1
clang -fobjc-arc -O2 -Wall -c "$here/meshdraw.m" -o "$tmp/meshdraw.o" || exit 1
clang++ -std=c++17 -fobjc-arc -O2 -Wno-protocol -Wno-incomplete-implementation -Wno-property-attribute-mismatch -Wno-objc-protocol-property-synthesis -DWEXDRIVER -c "$here/metal4.mm" -o "$tmp/metal4.o" || exit 1
# AV1 decoder (av1/), off until the flag file WexRT.av1; left out when there are no CDF tables to build in
av1=$here/../av1; cdf=${WEXAV1_CDF:-$HOME/gpu-tools/av1/cdf.bin}; hook=
if [ -f "$cdf" ]; then
    cp "$cdf" "$tmp/cdf.bin" && (cd "$tmp" && xxd -i cdf.bin) > "$tmp/cdf.inc" || exit 1
    clang -O2 -dynamiclib -DAV1DEC_LIB -Wno-unused-function -I "$tmp" -I "$av1" -install_name @loader_path/wexav1.dylib \
        "$av1/register.c" "$av1/vtav1.c" "$av1/av1dec.c" "$av1/av1hdr.c" -framework VideoToolbox -framework CoreMedia \
        -framework CoreVideo -framework CoreFoundation -o "$macos/wexav1.dylib" || exit 1
    codesign -f -s - "$macos/wexav1.dylib" || exit 1
    clang -O2 -Wall -c "$av1/shimhook.c" -o "$tmp/av1hook.o" || exit 1
    hook=$tmp/av1hook.o
else echo "no $cdf: built without the AV1 decoder"; fi
clang++ -dynamiclib -install_name @loader_path/impostor.dylib -framework Metal -framework Foundation -lz "$tmp/rtshim.o" "$tmp/wexlink.o" "$tmp/meshdraw.o" "$tmp/metal4.o" $hook \
    -Wl,-reexport_library,"$macos/impostor_xe.dylib" -o "$macos/impostor.dylib" || exit 1
codesign -f -s - "$macos/impostor.dylib" || exit 1
cmp "$src/Contents/MacOS/AppleIntelTGLGraphicsMTLDriver" "$macos/AppleIntelTGLGraphicsMTLDriver" || { echo "STOP: main executable changed"; exit 1; }
echo "built $dst"
