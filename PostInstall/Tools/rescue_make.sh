#!/bin/sh
# Save the working config.plist and WhateverXe.kext on the ESP, with an undo.sh that runs from Ubuntu.
# Run BEFORE installing a test kext, with the ESP already mounted:
#   sudo sh rescue_make.sh [ESP mount point, default /Volumes/EFI]
set -eu
esp=${1:-/Volumes/EFI}
oc="$esp/EFI/OC"
save="$esp/rescue"
new="$(cd "$(dirname "$0")" && pwd)/../../../Developer/OpenCore-reference/WhateverXe-combined/build-release/WhateverXe.kext/Contents/MacOS/WhateverXe"

[ -f "$oc/config.plist" ] || { echo "no $oc/config.plist: is the ESP mounted?"; exit 1; }
[ -f "$oc/Kexts/WhateverXe.kext/Contents/MacOS/WhateverXe" ] || { echo "no WhateverXe.kext on the ESP"; exit 1; }
[ ! -e "$save" ] || { echo "$save already exists: not overwriting an earlier backup"; exit 1; }
if grep -q -E -- '-wex(hiz|pushconst|statecache)' "$oc/config.plist"; then
    echo "test flags are already in config.plist: this is not a clean state to save"; exit 1
fi
if [ -f "$new" ] && cmp -s "$new" "$oc/Kexts/WhateverXe.kext/Contents/MacOS/WhateverXe"; then
    echo "the test kext is already on the ESP: this is not a clean state to save"; exit 1
fi

mkdir "$save"
cp "$oc/config.plist" "$save/config.plist"
cp -R "$oc/Kexts/WhateverXe.kext" "$save/WhateverXe.kext"
cat > "$save/undo.sh" <<'EOF'
#!/bin/sh
# From Ubuntu: sudo mount /dev/nvme0n1p1 /mnt && sudo sh /mnt/rescue/undo.sh && sudo umount /mnt
set -eu
here=$(cd "$(dirname "$0")" && pwd)
oc="$here/../EFI/OC"
[ -f "$oc/config.plist" ] && [ -f "$here/config.plist" ] && [ -f "$here/WhateverXe.kext/Contents/MacOS/WhateverXe" ]
cp "$here/config.plist" "$oc/config.plist"
cp -R "$here/WhateverXe.kext/." "$oc/Kexts/WhateverXe.kext/"
sync
cmp "$here/config.plist" "$oc/config.plist"
cmp "$here/WhateverXe.kext/Contents/MacOS/WhateverXe" "$oc/Kexts/WhateverXe.kext/Contents/MacOS/WhateverXe"
echo "OK: config.plist and WhateverXe.kext restored. Reboot into macOS."
EOF
sync
cmp "$oc/config.plist" "$save/config.plist"
cmp "$oc/Kexts/WhateverXe.kext/Contents/MacOS/WhateverXe" "$save/WhateverXe.kext/Contents/MacOS/WhateverXe"
echo "OK: saved to $save"
