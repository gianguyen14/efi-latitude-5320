#!/bin/sh
# A copy of the Xe compiler adapter that survives a failed compile and compiles mesh and object shaders.
# adapter.dylib keeps one text field at offset 0x60 of its compiler object. MTLCompilerCreate writes there why the
# compiler could not be made, and both build entry points return that text without compiling while it is not empty.
# A failed compile writes its "IGC compile status" into the same field, so every later compile in that
# MTLCompilerService "fails" without running. The patch makes the two checks ask whether creation completed instead:
# the runtime library size at offset 0x20 is only stored by a complete creation (0x124b20, so byte 0x22 is not zero).
# Second patch: Apple's mesh shader emulation sends the object and mesh kernels with an empty compute state, which the
# adapter rejects ("unsupported serialized request"). A request with state size 0 and no flags now goes on with the
# default compute state; the code for that sits in the unused end of __TEXT.
#   sh adapter.sh [output directory]    default ~/gpu-tools/xecfix; builds and checks there (CPU only), installs nothing
#   sh adapter.sh service [adapter]     compile only, through the system's compiler service, optionally another adapter.dylib
#   sudo sh adapter.sh install [dir]    put the built adapter.dylib in place of the installed one (the original or the
#                                       first patch); the original is kept as adapter.dylib.orig; puts the previous one
#                                       back by itself unless the compile check passes
#   sudo sh adapter.sh restore          put adapter.dylib.orig back
# It has to be in place: the service aborts on a plugin path outside /Library/GPUBundles/*.bundle and the like, and
# its sandbox only reads a copy there because WhateverXe allows these exact files of XeCompilerAdapter.bundle
# (kern_xe_data_policy.hpp). A copy under any other name is denied.
set -u
here=$(cd "$(dirname "$0")" && pwd)
src=/Library/GPUBundles/XeCompilerAdapter.bundle/Contents/MacOS
original=11609123ce5b930aee500736f8bd504cd0280c37654f8e9f353fcc9fc876aff0
failfix=34d9a1f1bdf82227f5750fb17c5c7cdaed1926ea48a17628793ff33e9b4e8fce    # installed by the first patch alone
cmd=${1:-}
user=${SUDO_USER:-$(id -un)}
home=$(eval echo "~$user")
asuser() { if [ "$(id -u)" = 0 ]; then sudo -u "$user" "$@"; else "$@"; fi; }
sha() { shasum -a 256 "$1" | awk '{print $1}'; }
tmp=$(asuser mktemp -d /tmp/xecfix.XXXXXX) || exit 1
undo=
finish() { [ -z "$undo" ] || { place "$tmp/previous" && echo "restored the previous adapter"; }; rm -rf "$tmp"; }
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
    [ "$(xxd -p -s 0xd8a -l 6 "$new")" = 807f22007514 ] && [ "$(xxd -p -s 0x138b -l 6 "$new")" = 807f2200754f ] && [ "$(xxd -p -s 0x13e0 -l 7 "$new")" = e91b1500009090 ] || { echo "STOP: $new is not the patched adapter"; exit 1; }
    now=$(sha "$dir/adapter.dylib")
    if [ "$now" = $original ]; then cp -p "$dir/adapter.dylib" "$dir/adapter.dylib.orig"
    elif [ "$now" != $failfix ]; then echo "STOP: $dir/adapter.dylib is neither the original nor the first patch (already installed?)"; exit 1; fi
    [ "$(sha "$dir/adapter.dylib.orig")" = $original ] && cp "$dir/adapter.dylib" "$tmp/previous" || { echo "STOP: backup failed"; exit 1; }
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
# MTLCompilerBuildRequestWithSerializedBitcode, cmpq $0xd8,%r14 (state size) -> jmp to the code below
site, cave, state = 0x13e0, 0x2900, 0x2940
if data[site:site + 7] != bytes.fromhex('4981fed8000000') or any(data[cave:state + 0xd8]):
    sys.exit('STOP: unexpected code at %#x or the space at %#x is in use' % (site, cave))
def rel(end, to): return (to - end).to_bytes(4, 'little', signed=True)
code = bytes.fromhex('4d85f6 7511 4585ff 750c')                   # state size 0 and flags 0, else to the last two lines
code += bytes.fromhex('488d35') + rel(cave + 17, state)           # leaq default state, %rsi
code += b'\xe9' + rel(cave + 22, 0x13fd)                          # go on as an accepted request
code += bytes.fromhex('4981fed8000000')                           # cmpq $0xd8,%r14
code += b'\xe9' + rel(cave + 34, site + 7)
data[cave:cave + len(code)] = code
data[state], data[state + 0xd7] = 3, 1                            # a compute request, everything else default
data[site:site + 7] = b'\xe9' + rel(site + 5, cave) + b'\x90\x90'
open(sys.argv[1], 'wb').write(data)
END
codesign -f -s - "$out/adapter.dylib" || exit 1
echo "== installed adapter"; check direct "$src"
echo "== patched copy"; check direct "$out" || exit 1
echo "built $out"
