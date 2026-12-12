#!/bin/sh
# Installs or removes the video driver copy prepare.sh made, and switches XeVP9 inside it.
#   sh driver.sh status
#   sudo sh driver.sh install <stage>    swaps the bundle in, VP9 switched off; the old bundle is kept
#   sudo sh driver.sh dry                VP9 context on, nothing is sent to the GPU (pictures come out empty)
#   sudo sh driver.sh live               VP9 batches go to the video engine
#   sudo sh driver.sh off
#   sudo sh driver.sh restore            puts the old bundle back
# A switch applies to processes started afterwards. VP9 needs a WhateverXe with -wexvp9.
set -eu
umask 022
lib=/Library/GPUBundles
name=AppleIntelTGLGraphicsVADriver.bundle
old=$lib/$name.beforevp9
bin=Contents/MacOS/AppleIntelTGLGraphicsVADriver

# Can a program with library validation (Chrome, Safari) still load the driver? Loads it, nothing else.
loads() {
    out=$(mktemp -d /tmp/vp9lv.XXXXXX)
    printf '%s\n' '#include <dlfcn.h>' '#include <stdio.h>' \
        'int main(int c, char **v) { if (dlopen(v[1], RTLD_NOW)) return 0; puts(dlerror()); return 1; }' > "$out/lv.c"
    clang "$out/lv.c" -o "$out/lv" && codesign -f -s - -o runtime,library "$out/lv" 2>/dev/null
    chmod -R a+rx "$out"
    r=0; sudo -u "${SUDO_USER:-$(id -un)}" "$out/lv" "$1" || r=1
    rm -rf "$out"; return $r
}
root() { [ "$(id -u)" = 0 ] || { echo "STOP: run with sudo"; exit 1; }; }
switch() { echo "$1" > "$lib/G15VP9.conf"; echo "$2" > "$lib/G15VP9.modo"; chmod 644 "$lib/G15VP9.conf" "$lib/G15VP9.modo"; }
installed() { [ -f "$lib/$name/Contents/MacOS/V9" ] && [ -d "$old" ]; }

case "${1:-status}" in
status)
    if installed; then echo "driver: XeVP9 copy (old one in $old)"; else echo "driver: without XeVP9"; fi
    echo "switch: $(cat $lib/G15VP9.conf 2>/dev/null || echo off), mode: $(cat $lib/G15VP9.modo 2>/dev/null || echo dry)"
    echo "boot-arg -wexvp9: $(sysctl -n kern.bootargs | tr ' ' '\n' | grep -cx -- -wexvp9)"
    ioreg -r -c IOAccelerator -d 1 | grep -o '"IOGVAXDecode" = "[^"]*"' || echo "IOGVAXDecode: not published" ;;
install)
    root; stage=${2:?usage: sudo sh driver.sh install <stage>}; stage=$(cd "$stage" && pwd)
    [ -f "$stage/$name/Contents/MacOS/V9" ] || { echo "STOP: no prepared copy in $stage"; exit 1; }
    [ ! -e "$old" ] && [ ! -e "$lib/$name/Contents/MacOS/V9" ] || { echo "STOP: already installed (restore first)"; exit 1; }
    [ ! -e "$lib/$name.new" ] || { echo "STOP: $lib/$name.new exists"; exit 1; }
    codesign --verify --deep --strict "$stage/$name"
    cp -R "$stage/$name" "$lib/$name.new"; chown -R root:wheel "$lib/$name.new"; chmod -R go+rX,go-w "$lib/$name.new"
    switch off seco
    mv "$lib/$name" "$old"; mv "$lib/$name.new" "$lib/$name"
    if ! loads "$lib/$name/$bin"; then
        mv "$lib/$name" "$lib/$name.new"; mv "$old" "$lib/$name"
        echo "STOP: refused under library validation (booted without the anchor?); old driver put back, copy left in $name.new"; exit 1
    fi
    echo "installed, VP9 off" ;;
dry)  root; installed || { echo "STOP: not installed"; exit 1; }; switch on seco; echo "VP9 dry run" ;;
live) root; installed || { echo "STOP: not installed"; exit 1; }; switch on envio; echo "VP9 live" ;;
off)  root; switch off seco; echo "VP9 off" ;;
restore)
    root; [ -d "$old" ] || { echo "STOP: nothing to restore"; exit 1; }
    gone=$lib/$name.vp9.$(date +%Y%m%d%H%M%S)
    mv "$lib/$name" "$gone"; mv "$old" "$lib/$name"; rm -f "$lib/G15VP9.conf" "$lib/G15VP9.modo"
    echo "old driver is back (XeVP9 copy moved to $gone)" ;;
*) echo "usage: sh driver.sh status | install <stage> | dry | live | off | restore"; exit 1 ;;
esac
