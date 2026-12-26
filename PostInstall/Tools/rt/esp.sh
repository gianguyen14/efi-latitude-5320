#!/bin/sh
# Installs the -wexrt WhateverXe build on the machine's own ESP. Run it yourself:
#   sudo sh esp.sh status      what the ESP has now (changes nothing)
#   sudo sh esp.sh install     back up kext and config.plist, copy the new kext, add -wexrt,
#                              show the OpenCore text picker for 5 s so Recovery can be chosen
#   sudo sh esp.sh quiet       put the picker settings back as before (keeps -wexrt)
#   sudo sh esp.sh off         only remove -wexrt (the new kext then leaves the Metal driver alone)
#   sudo sh esp.sh restore     put the backed up kext and config.plist back
# The EFI in this repo carries the new kext but not -wexrt: without the driver copy the argument would point new Metal
# processes at a bundle that is not there. On a new system install the copy first (see README), then run "install".
# The Metal driver is switched 3 minutes after boot: whatever is opened before that keeps the stock one.
# If the machine does not get that far, pick Recovery in the picker (space shows it), open Terminal:
#   diskutil mount disk0s1
#   sh /Volumes/EFI/wexrt-backup/restore.sh
set -eu
user=${SUDO_USER:-$(id -un)}
home=$(eval echo "~$user")
new=${NEWKEXT:-$home/Developer/OpenCore-reference/WhateverXe-combined/build-wexrt/WhateverXe.kext}
backup=${BACKUP:-$home/EFI-backups/before-wexrt}
base=FE09F117-7F61-3DE6-B0B9-58D25762AC52     # the installed build the new one was made from
key=':NVRAM:Add:7C436110-AB2A-4BBB-A880-FE41995C9F82:boot-args'
picker='PickerMode ShowPicker Timeout'
cmd=${1:-status}
if [ -n "${ESPDIR:-}" ]; then root=$ESPDIR; mounted=; else
    [ "$(id -u)" = 0 ] || { echo "STOP: run with sudo"; exit 1; }
    diskutil mount disk0s1 >/dev/null; mounted=/Volumes/EFI; root=$mounted
fi
finish() { sync; [ -z "$mounted" ] || diskutil unmount "$mounted" >/dev/null || echo "note: $mounted is still mounted"; }
trap finish EXIT
oc=$root/EFI/OC; kext=$oc/Kexts/WhateverXe.kext; config=$oc/config.plist; onesp=$root/wexrt-backup
[ -f "$config" ] && [ -d "$kext" ] || { echo "STOP: no OpenCore with WhateverXe in $oc"; exit 1; }
uuid() { dwarfdump --uuid "$1/Contents/MacOS/WhateverXe" 2>/dev/null | awk '{print $2}'; }
# what may be backed up: the build the new one was made from, or the new one itself (an ESP made from this repo)
known() { [ "$(uuid "$1")" = "$base" ] || [ "$(uuid "$1")" = "$(uuid "$new")" ]; }
get() { /usr/libexec/PlistBuddy -c "Print $2" "$1"; }
put() { /usr/libexec/PlistBuddy -c "Set $1 $2" "$config"; plutil -lint "$config" >/dev/null; [ "$(get "$config" "$1")" = "$2" ] || { echo "STOP: could not set $1, run: sudo sh esp.sh restore"; exit 1; }; }
args() { get "$config" "$key"; }
without() { args | tr ' ' '\n' | grep -vx -- '-wexrt' | grep -v '^$' | paste -sd' ' -; }
status() {
    echo "kext on the ESP: $(uuid "$kext")"
    case " $(args) " in *" -wexrt "*) echo "-wexrt: ON";; *) echo "-wexrt: off";; esac
    for k in $picker; do echo "$k: $(get "$config" ":Misc:Boot:$k")"; done
    [ ! -f "$onesp/restore.sh" ] || echo "restore script on the ESP: yes"
}
case $cmd in
status) status ;;
install)
    [ -x /Library/GPUBundles/WexRT/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/AppleIntelTGLGraphicsMTLDriver ] || [ -n "${ESPDIR:-}" ] || { echo "STOP: the driver copy is not installed in /Library/GPUBundles/WexRT"; exit 1; }
    [ -n "$(uuid "$new")" ] || { echo "STOP: no built kext at $new"; exit 1; }
    now=$(uuid "$kext")
    [ "$now" = "$base" ] || [ "$now" = "$(uuid "$new")" ] || { echo "STOP: the ESP kext is $now, not the build this one was made from ($base)"; exit 1; }
    for k in $picker; do get "$config" ":Misc:Boot:$k" >/dev/null; done
    if [ ! -d "$backup" ]; then
        mkdir -p "$backup" && cp -R "$kext" "$backup/" && cp "$config" "$backup/config.plist"
        [ "$(id -u)" != 0 ] || chown -R "$user" "$backup"
    fi
    known "$backup/WhateverXe.kext" || { echo "STOP: backup in $backup is not an expected build"; exit 1; }
    mkdir -p "$onesp"
    rm -rf "$onesp/WhateverXe.kext"; cp -R "$backup/WhateverXe.kext" "$onesp/"; cp "$backup/config.plist" "$onesp/config.plist"
    cat > "$onesp/restore.sh" <<'END'
#!/bin/sh
set -e
b=$(cd "$(dirname "$0")" && pwd); oc=$b/../EFI/OC
[ -f "$b/config.plist" ] && [ -f "$b/WhateverXe.kext/Contents/MacOS/WhateverXe" ]
rm -rf "$oc/Kexts/WhateverXe.kext"
cp -R "$b/WhateverXe.kext" "$oc/Kexts/"
cp "$b/config.plist" "$oc/config.plist"
sync
echo "restored; restart"
END
    known "$onesp/WhateverXe.kext" && cmp -s "$onesp/config.plist" "$backup/config.plist" || { echo "STOP: backup on the ESP failed; nothing else was changed"; exit 1; }
    rm -rf "$kext"; cp -R "$new" "$kext"
    [ "$(uuid "$kext")" = "$(uuid "$new")" ] || { echo "STOP: copy failed, run: sudo sh esp.sh restore"; exit 1; }
    put "$key" "$(without) -wexrt"
    put :Misc:Boot:PickerMode Builtin; put :Misc:Boot:ShowPicker true; put :Misc:Boot:Timeout 5
    status; echo "backup: $backup and wexrt-backup on the ESP" ;;
quiet)
    [ -f "$backup/config.plist" ] || { echo "STOP: no backup in $backup"; exit 1; }
    for k in $picker; do put ":Misc:Boot:$k" "$(get "$backup/config.plist" ":Misc:Boot:$k")"; done
    status ;;
off) put "$key" "$(without)"; status ;;
restore)
    [ -d "$backup/WhateverXe.kext" ] && [ -f "$backup/config.plist" ] || { echo "STOP: no backup in $backup"; exit 1; }
    rm -rf "$kext"; cp -R "$backup/WhateverXe.kext" "$kext"; cp "$backup/config.plist" "$config"
    status ;;
*) echo "usage: sudo sh esp.sh status|install|quiet|off|restore"; exit 2 ;;
esac
