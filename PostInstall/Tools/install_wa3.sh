#!/bin/sh
# One step: make sure the rescue folder is on the ESP, install the test kext, add -wexhiz -wexpushconst.
#   sudo sh install_wa3.sh [ESP mount point]     (without an argument it mounts and unmounts disk0s1)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
esp=${1:-/Volumes/EFI}
if [ $# -eq 0 ] && [ ! -d "$esp/EFI/OC" ]; then diskutil mount disk0s1 >/dev/null; fi
oc="$esp/EFI/OC"
new="$here/../../../Developer/OpenCore-reference/WhateverXe-combined/build-release/WhateverXe.kext"
bin=Contents/MacOS/WhateverXe
[ -f "$oc/config.plist" ] || { echo "STOP: no $oc/config.plist"; exit 1; }
[ -f "$new/$bin" ] || { echo "STOP: test kext not found"; exit 1; }

if [ ! -e "$esp/rescue" ]; then sh "$here/rescue_make.sh" "$esp"; fi
for f in config.plist undo.sh "WhateverXe.kext/$bin"; do
    [ -f "$esp/rescue/$f" ] || { echo "STOP: rescue folder is incomplete: $f"; exit 1; }
done
if cmp -s "$new/$bin" "$esp/rescue/WhateverXe.kext/$bin"; then echo "STOP: rescue folder holds the test kext"; exit 1; fi

cp -X -R "$new/." "$oc/Kexts/WhateverXe.kext/"
cmp "$new/$bin" "$oc/Kexts/WhateverXe.kext/$bin"
for flag in -wexhiz -wexpushconst; do
    python3 -I "$here/raplprobe/set_bootarg.py" "$oc/config.plist" add "$flag" >/dev/null
    grep -q -- "$flag" "$oc/config.plist"
done
sync
if [ $# -eq 0 ]; then diskutil unmount "$esp" >/dev/null; fi
echo "OK: rescue saved, test kext installed, -wexhiz -wexpushconst added. Reboot."
