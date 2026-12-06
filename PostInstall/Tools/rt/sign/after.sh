#!/bin/sh
# After starting from the test folder (efi.py --beside), 3 minutes later: is the local anchor registered, and does a
# program with library validation accept the signed copy? Only loads libraries and creates a device; nothing runs on the GPU.
#   sh after.sh [signed copy]      default ~/gpu-tools/wexflag-signed
set -u
here=$(cd "$(dirname "$0")" && pwd)
signed=${1:-$HOME/gpu-tools/wexflag-signed}
file=WexRT/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/impostor.dylib
out=$(mktemp -d /tmp/wexafter.XXXXXX); trap 'rm -rf "$out"' EXIT
bad=0; say() { printf '%-4s %s\n' "$1" "$2"; [ "$1" = ok ] || bad=1; }
anchor=$(ioreg -r -c AMFIAnchor -l -w0)
echo "$anchor" | grep -q '"InstallStatus" = 1' && say ok "AMFIAnchor hooks installed" || say FAIL "AMFIAnchor not installed (started from the usual folder?)"
echo "$anchor" | grep -q 'local.wexrt.code-signing' && say ok "local anchor registered" || say FAIL "local anchor not registered"
cat > "$out/dl.c" <<'END'
#include <dlfcn.h>
#include <stdio.h>
int main(int c, char **v) { if (dlopen(v[1], RTLD_LAZY)) return 0; puts(dlerror()); return 1; }
END
clang "$out/dl.c" -o "$out/dl" && codesign -f -s - -o runtime,library "$out/dl" 2>/dev/null || exit 1
load() { WEXRT_DISABLE=1 "$out/dl" "$1" > "$out/log" 2>&1; }
[ -f "$signed/$file" ] || { say FAIL "no signed copy in $signed"; exit 1; }
load "$signed/$file" && say ok "signed copy accepted under library validation" || { say FAIL "signed copy refused"; cut -c1-200 "$out/log" | head -3; }
# the control: an ad-hoc signed copy must still be refused, or library validation itself has gone
other=/Library/GPUBundles/WexRT.shim/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/impostor.dylib
if [ -f "$other" ]; then load "$other" && say FAIL "an ad-hoc copy was accepted too" || say ok "ad-hoc copy still refused"; fi
sh "$here/../lv.sh" > "$out/lv" 2>&1 && say ok "installed (stock) driver still works under library validation" || { say FAIL "installed driver: $(tail -1 "$out/lv")"; }
exit $bad
