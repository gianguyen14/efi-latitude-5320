#!/usr/bin/env python3
"""Puts the WhateverXe built with -wexvp9 into an OpenCore folder and adds that boot argument.

    python3 -I efi.py <.../EFI/OC> <WhateverXe.kext>        edit
    python3 -I efi.py <.../EFI/OC> --undo                   put the old kext and config back

The old files are kept in <OC>/beforevp9."""
import argparse, pathlib, plistlib, shutil, sys

a = argparse.ArgumentParser(description=__doc__)
a.add_argument("oc", type=pathlib.Path)
a.add_argument("kext", type=pathlib.Path, nargs="?")
a.add_argument("--undo", action="store_true")
o = a.parse_args()

def copy(source, target):                       # contents only: an EFI partition has no owners or modes to carry over
    target.mkdir(exist_ok=True)
    for item in sorted(source.iterdir()):
        if item.name.startswith("._") or item.name == ".DS_Store":
            continue
        (copy if item.is_dir() else shutil.copyfile)(item, target / item.name)

config, kext, keep = o.oc / "config.plist", o.oc / "Kexts/WhateverXe.kext", o.oc / "beforevp9"
binary = "Contents/MacOS/WhateverXe"
if o.undo:
    if not (keep / "config.plist").exists():
        sys.exit(f"STOP: nothing kept in {keep}")
    copy(keep / "WhateverXe.kext", kext)
    shutil.copyfile(keep / "config.plist", config)
    print("old kext and config are back")
    sys.exit()
if not o.kext or b"-wexvp9" not in (o.kext / binary).read_bytes():
    sys.exit("STOP: give a WhateverXe.kext that knows -wexvp9")
if keep.exists():
    sys.exit(f"STOP: {keep} exists already")
raw = config.read_bytes()
data = plistlib.loads(raw)
nvram = data["NVRAM"]["Add"]["7C436110-AB2A-4BBB-A880-FE41995C9F82"]
args = nvram["boot-args"].split()
if "-wexvp9" in args:
    sys.exit("STOP: -wexvp9 is there already")
nvram["boot-args"] = " ".join(args + ["-wexvp9"])
keep.mkdir()
(keep / "config.plist").write_bytes(raw)
copy(kext, keep / "WhateverXe.kext")
copy(o.kext, kext)
config.write_bytes(plistlib.dumps(data, sort_keys=False))
if (kext / binary).read_bytes() != (o.kext / binary).read_bytes():
    sys.exit("STOP: the copied kext differs")
print(f"edited {config}: new WhateverXe, boot-args end with -wexvp9; old files in {keep.name}/")
