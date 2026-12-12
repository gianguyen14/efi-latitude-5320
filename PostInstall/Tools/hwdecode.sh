#!/bin/sh
# on: allow hardware video decode (removes -wexnohwdecode; can cause GPU hang loops, upstream #75)
# off: block it again (adds -wexnohwdecode)
# Usage: sh hwdecode.sh on|off [OC directory]   (default: mounts disk0s1). Reboot to apply.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
case "${1:-}" in
    on) op=remove ;;
    off) op=add ;;
    *) echo "usage: sh hwdecode.sh on|off [OC directory]"; exit 2 ;;
esac
if [ $# -ge 2 ]; then
    oc=$2
else
    diskutil mount disk0s1 >/dev/null
    oc=/Volumes/EFI/EFI/OC
fi
bak="$HOME/EFI-backups/before-hwdecode-$1-$(date +%m%d-%H%M%S)"
mkdir -p "$bak"
cp "$oc/config.plist" "$bak/"
python3 -I "$here/raplprobe/set_bootarg.py" "$oc/config.plist" "$op" -wexnohwdecode >/dev/null
if python3 -I -c 'import plistlib,sys; a=plistlib.load(open(sys.argv[1],"rb"))["NVRAM"]["Add"]["7C436110-AB2A-4BBB-A880-FE41995C9F82"]["boot-args"].split(); sys.exit(0 if "-wexnohwdecode" in a else 1)' "$oc/config.plist"; then
    echo "hardware decode: BLOCKED (-wexnohwdecode present)"
else
    echo "hardware decode: ALLOWED (-wexnohwdecode removed)"
fi
echo "backup: $bak  |  reboot to apply"
