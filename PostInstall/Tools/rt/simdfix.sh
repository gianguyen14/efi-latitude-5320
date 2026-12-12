#!/bin/sh
# Two SIMD fixes for the installed Xe compiler adapter (see simdfix.py and simdfix.c):
#   - `lane == 0` with `ushort lane [[thread_index_in_simdgroup]]` was never true;
#   - pipelines reported a SIMD width of 32 and ran 8 wide.
#   sh simdfix.sh [directory]          default ~/gpu-tools/simdfix; builds and checks there (CPU only), installs nothing
#   sudo sh simdfix.sh install [dir]   put the built adapter.dylib and libigc-tgl.dylib in place; the previous pair is
#                                      kept as *.presimd and comes back by itself unless the compile check passes
#   sudo sh simdfix.sh restore         put the *.presimd pair back
# The two files belong together (the adapter checks libigc's hash): after this, `adapter.sh restore` must not be used
# without `simdfix.sh restore` first.
set -u
here=$(cd "$(dirname "$0")" && pwd)
src=/Library/GPUBundles/XeCompilerAdapter.bundle/Contents/MacOS
cmd=${1:-}
user=${SUDO_USER:-$(id -un)}
home=$(eval echo "~$user")

swap() {    # copy $1/<name> over $src/<name> through a new file, so that a running service keeps the old one
    for f in libigc-tgl.dylib adapter.dylib; do
        cp "$1/$f$2" "$src/$f.new" && chown root:wheel "$src/$f.new" && chmod 755 "$src/$f.new" && mv "$src/$f.new" "$src/$f" || return 1
    done
    killall MTLCompilerService 2>/dev/null; return 0
}

case $cmd in
install)
    out=${2:-$home/gpu-tools/simdfix}
    [ "$(id -u)" = 0 ] || { echo "STOP: run with sudo"; exit 1; }
    [ -f "$out/adapter.dylib" ] && [ -f "$out/libigc-tgl.dylib" ] || { echo "STOP: build first: sh simdfix.sh"; exit 1; }
    [ "$(shasum -a 256 $src/adapter.dylib $src/libigc-tgl.dylib | awk '{print $1}')" = "$(cat "$out/built-from")" ] \
        || { echo "STOP: the installed files are not the ones this was built from; build again"; exit 1; }
    for f in adapter.dylib libigc-tgl.dylib; do cp -p $src/$f $src/$f.presimd || exit 1; done
    before=$(sudo -u "$user" sh "$here/adapter.sh" service 2>&1 | grep -v plugin)
    swap "$out" "" || { swap $src .presimd; echo "STOP: copy failed, previous files put back"; exit 1; }
    after=$(sudo -u "$user" sh "$here/adapter.sh" service 2>&1 | grep -v plugin); echo "$after"
    if [ "$after" = "$before" ] && echo "$after" | grep -q '^good  *ok'; then echo "installed"
    else swap $src .presimd; echo "STOP: the compile check failed, previous files put back"; exit 1; fi ;;
restore)
    [ "$(id -u)" = 0 ] || { echo "STOP: run with sudo"; exit 1; }
    [ -f $src/adapter.dylib.presimd ] && [ -f $src/libigc-tgl.dylib.presimd ] || { echo "STOP: nothing to restore"; exit 1; }
    swap $src .presimd && echo "restored" ;;
*)
    out=${cmd:-$home/gpu-tools/simdfix}
    mkdir -p "$out" && cp $src/adapter.dylib $src/libigc-tgl.dylib $src/runtime.igc64.bc "$out/" || exit 1
    shasum -a 256 $src/adapter.dylib $src/libigc-tgl.dylib | awk '{print $1}' > "$out/built-from"
    python3 -I "$here/simdfix.py" "$out" || { rm -f "$out/adapter.dylib" "$out/libigc-tgl.dylib"; exit 1; }
    clang -fobjc-arc "$here/adapter_check.m" -framework Foundation -framework Metal -o "$out/check" || exit 1
    # the patched pair has to answer every request as the installed pair does (some answers are already "unexpected")
    mkdir -p "$out/ref" && cp $src/adapter.dylib $src/libigc-tgl.dylib $src/runtime.igc64.bc "$out/ref/" || exit 1
    was=$("$out/check" direct-smoke "$out/ref" 2>&1 | grep -v plugin)
    now=$("$out/check" direct-smoke "$out" 2>&1 | grep -v plugin)
    echo "$now"
    if [ "$was" != "$now" ] || ! printf '%s\n' "$now" | grep -qx 'good: ok' ||
        ! printf '%s\n' "$now" | grep -qx 'good again: ok'; then
        echo "STOP: the patched compiler did not pass the baseline compile checks"
        rm -f "$out/adapter.dylib"
        exit 1
    fi
    echo "built in $out" ;;
esac
