#!/bin/sh
# A copy of the Xe compiler adapter that survives a failed compile.
# adapter.dylib keeps one text field at offset 0x60 of its compiler object. MTLCompilerCreate writes there why the
# compiler could not be made, and both build entry points return that text without compiling while it is not empty.
# A failed compile writes its "IGC compile status" into the same field, so every later compile in that
# MTLCompilerService "fails" without running. The patch makes the two checks ask whether creation completed instead:
# the runtime library size at offset 0x20 is only stored by a complete creation (0x124b20, so byte 0x22 is not zero).
#   sh adapter.sh [output directory]    default ~/gpu-tools/xecfix; builds and checks there (CPU only), installs nothing
#   sh adapter.sh service [adapter]     compile only, through the system's compiler service, optionally another adapter.dylib
#   sudo sh adapter.sh install [dir]    put the built adapter.dylib in place of the installed one, which is kept as
#                                       adapter.dylib.orig; puts it back by itself unless the compile check passes
#   sudo sh adapter.sh restore          put adapter.dylib.orig back
# It has to be in place: the service aborts on a plugin path outside /Library/GPUBundles/*.bundle and the like, and
# its sandbox only reads a copy there because WhateverXe allows these exact files of XeCompilerAdapter.bundle
# (kern_xe_data_policy.hpp). A copy under any other name is denied.
set -u
here=$(cd "$(dirname "$0")" && pwd)
src=/Library/GPUBundles/XeCompilerAdapter.bundle/Contents/MacOS
original=11609123ce5b930aee500736f8bd504cd0280c37654f8e9f353fcc9fc876aff0
cmd=${1:-}
user=${SUDO_USER:-$(id -un)}
home=$(eval echo "~$user")
asuser() { if [ "$(id -u)" = 0 ]; then sudo -u "$user" "$@"; else "$@"; fi; }
sha() { shasum -a 256 "$1" | awk '{print $1}'; }
tmp=$(asuser mktemp -d /tmp/xecfix.XXXXXX) || exit 1
undo=
finish() { [ -z "$undo" ] || { putback; echo "restored the original adapter"; }; rm -rf "$tmp"; }
trap finish EXIT
trap 'exit 1' HUP INT TERM
# a new file moved into place: rewriting a mapped, signed file in place gets its users killed
place() { cp "$1" "$dir/adapter.dylib.new" && chmod 755 "$dir/adapter.dylib.new" && mv -f "$dir/adapter.dylib.new" "$dir/adapter.dylib"; }
putback() { place "$dir/adapter.dylib.orig"; }
# ADIR: rehearse on a copy of the directory, without root
dir=${ADIR:-$src}
if [ "$cmd" = install ] || [ "$cmd" = restore ]; then
    [ -n "${ADIR:-}" ] || [ "$(id -u)" = 0 ] || { echo "STOP: run with sudo"; exit 1; }
fi
if [ "$cmd" = restore ]; then
    [ "$(sha "$dir/adapter.dylib.orig")" = $original ] || { echo "STOP: no original in $dir/adapter.dylib.orig"; exit 1; }
    putback && echo "restored the original adapter"; exit
fi
asuser clang -fobjc-arc -O2 -Wall -framework Foundation -framework Metal "$here/adapter_check.m" -o "$tmp/check" || exit 1
check() { asuser env WEXRT_DISABLE=1 "$tmp/check" "$@"; }
if [ "$cmd" = service ]; then check service ${2:-}; exit; fi
if [ "$cmd" = install ]; then
    new=${2:-$home/gpu-tools/xecfix}/adapter.dylib
    codesign -v "$new" || exit 1
    [ "$(xxd -p -s 0xd8a -l 6 "$new")" = 807f22007514 ] && [ "$(xxd -p -s 0x138b -l 6 "$new")" = 807f2200754f ] || { echo "STOP: $new is not the patched adapter"; exit 1; }
    [ "$(sha "$dir/adapter.dylib")" = $original ] || { echo "STOP: $dir/adapter.dylib is not the original one (already installed?)"; exit 1; }
    cp -p "$dir/adapter.dylib" "$dir/adapter.dylib.orig" && [ "$(sha "$dir/adapter.dylib.orig")" = $original ] || { echo "STOP: backup failed"; exit 1; }
    undo=yes
    place "$new" || exit 1
    check service || { echo "STOP: the compile check failed with the patched adapter"; exit 1; }
    undo=
    echo "installed; the original is $dir/adapter.dylib.orig"; exit 0
fi
out=${cmd:-$home/gpu-tools/xecfix}
[ -e "$out" ] && { echo "STOP: $out exists, move it away first"; exit 1; }
pristine=$src/adapter.dylib; [ ! -f "$pristine.orig" ] || pristine=$pristine.orig
mkdir -p "$out" && cp "$pristine" "$out/adapter.dylib" && cp "$src/libigc-tgl.dylib" "$src/runtime.igc64.bc" "$out/" || exit 1
python3 -I - "$out/adapter.dylib" <<'END' || { rm -rf "$out"; exit 1; }
import hashlib, sys
data = bytearray(open(sys.argv[1], 'rb').read())
if hashlib.sha256(data).hexdigest() != '11609123ce5b930aee500736f8bd504cd0280c37654f8e9f353fcc9fc876aff0':
    sys.exit('STOP: this adapter.dylib is not the 0.4.4 one the offsets were read from')
# cmpb $0, 0x60(%rdi); je  ->  cmpb $0, 0x22(%rdi); jne
for at, old, new in ((0xd8a, '807f60007414', '807f22007514'), (0x138b, '807f6000744f', '807f2200754f')):
    if data[at:at + 6] != bytes.fromhex(old):
        sys.exit('STOP: unexpected code at %#x' % at)
    data[at:at + 6] = bytes.fromhex(new)
open(sys.argv[1], 'wb').write(data)
END
codesign -f -s - "$out/adapter.dylib" || exit 1
echo "== installed adapter"; check direct "$src"
echo "== patched copy"; check direct "$out" || exit 1
echo "built $out"
