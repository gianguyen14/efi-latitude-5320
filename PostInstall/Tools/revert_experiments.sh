#!/bin/sh
# Remove the GPU/power experiments from the ESP: wexrpsoc, -wexraplprobe and the 24 W SSDT-PL1.
# Keeps -wexfencepoll and -wexdiag. This does not fix the GPU hang.
# Usage: sh revert_experiments.sh [OC directory]   (default: mounts disk0s1)
set -eu
here=$(cd "$(dirname "$0")" && pwd)
if [ $# -ge 1 ]; then
    oc=$1
else
    diskutil mount disk0s1 >/dev/null
    oc=/Volumes/EFI/EFI/OC
fi
bak="$HOME/EFI-backups/before-revert-$(date +%m%d-%H%M%S)"
mkdir -p "$bak"
cp "$oc/config.plist" "$oc/ACPI/SSDT-PL1.aml" "$bak/"
echo "backup: $bak"

for flag in wexrpsoc=1500 -wexraplprobe; do
    python3 -I "$here/raplprobe/set_bootarg.py" "$oc/config.plist" remove "$flag" >/dev/null
done

# SSDT-PL1 in the repository is the 18 W build.
cp "$here/pl1/SSDT-PL1.aml" "$oc/ACPI/SSDT-PL1.aml"
cmp "$here/pl1/SSDT-PL1.aml" "$oc/ACPI/SSDT-PL1.aml"

python3 -I - "$oc/config.plist" <<'EOF'
import plistlib, sys
args = plistlib.load(open(sys.argv[1], "rb"))["NVRAM"]["Add"]["7C436110-AB2A-4BBB-A880-FE41995C9F82"]["boot-args"].split()
for flag in ("wexrpsoc=1500", "-wexraplprobe"):
    assert flag not in args, flag + " still present"
for flag in ("-allow3d", "-disablegfxfirmware", "-wexfencepoll", "-wexdiag"):
    print(flag, "present" if flag in args else "absent")
EOF
echo "OK. Reboot to apply. Undo: copy config.plist and SSDT-PL1.aml back from $bak"
