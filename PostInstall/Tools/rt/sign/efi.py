#!/usr/bin/env python3
"""Adds AMFIAnchor and the injector ca.sh made to an OpenCore folder, ahead of AMFIPass.

    python3 -I efi.py <.../EFI/OC> --beside OCTEST      copy the folder to .../EFI/OCTEST and edit only the copy
    python3 -I efi.py <.../EFI/OC>                      edit that folder (a copy on a USB stick)

The copy made by --beside is started by hand from the firmware's boot-from-file entry (OCTEST/OpenCore.efi) and does
not register itself as a boot option, so the next ordinary start uses the untouched folder. config.plist is kept as
config.plist.beforeanchor; copying it back undoes the edit. Running it twice is refused."""
import argparse, pathlib, plistlib, shutil, sys

home = pathlib.Path.home()
a = argparse.ArgumentParser(description=__doc__)
a.add_argument("oc", type=pathlib.Path)
a.add_argument("--anchor", type=pathlib.Path, default=home / "gpu-tools/wex-signing/WexAnchor.kext")
a.add_argument("--engine", type=pathlib.Path, default=home / "gpu-tools/dl-amfianchor/AMFIAnchor/build/Release/AMFIAnchor.kext")
a.add_argument("--beside", metavar="NAME", help="folder to create next to the given one")
a.add_argument("--picker", action="store_true", help="show the text picker for 5 s, so Recovery can be chosen")
o = a.parse_args()

def copy(source, target):                       # contents only: an EFI partition has no owners or modes to carry over
    target.mkdir()
    for item in sorted(source.iterdir()):
        if item.name.startswith("._") or item.name == ".DS_Store":
            continue
        (copy if item.is_dir() else shutil.copyfile)(item, target / item.name)

source = o.oc
if o.beside:
    o.oc = source.parent / o.beside
    if o.oc.exists():
        sys.exit(f"STOP: {o.oc} exists already")
    if not (source / "OpenCore.efi").exists():
        sys.exit(f"STOP: no OpenCore.efi in {source}")
config, kexts = o.oc / "config.plist", o.oc / "Kexts"
backup = o.oc / "config.plist.beforeanchor"
checked = source if o.beside else o.oc
for need in (checked / "config.plist", checked / "Kexts/Lilu.kext", o.anchor / "Contents/Info.plist", o.engine / "Contents/MacOS/AMFIAnchor"):
    if not need.exists():
        sys.exit(f"STOP: missing {need}")
for new in (backup, kexts / "AMFIAnchor.kext", kexts / "WexAnchor.kext"):
    if new.exists():
        sys.exit(f"STOP: {new} exists already")
raw = (checked / "config.plist").read_bytes()
data = plistlib.loads(raw)
add = data["Kernel"]["Add"]
paths = [e["BundlePath"] for e in add]
if "Lilu.kext" not in paths or "AMFIPass.kext" not in paths:
    sys.exit("STOP: config.plist has no Lilu or AMFIPass entry")
at = paths.index("AMFIPass.kext")
if paths.index("Lilu.kext") > at:
    sys.exit("STOP: AMFIPass is listed before Lilu")

def entry(bundle, executable, comment):
    return {"Arch": "x86_64", "BundlePath": bundle, "Comment": comment, "Enabled": True, "ExecutablePath": executable,
            "MaxKernel": "25.99.99", "MinKernel": "20.0.0", "PlistPath": "Contents/Info.plist"}

add[at:at] = [entry("AMFIAnchor.kext", "Contents/MacOS/AMFIAnchor", "trust anchors, ahead of AMFIPass"),
              entry("WexAnchor.kext", "", "local signing anchor for the WexRT driver copy")]
if o.beside:
    data["Misc"]["Boot"]["LauncherOption"] = "Disabled"
    copy(source, o.oc)
if o.picker:
    data["Misc"]["Boot"].update(PickerMode="Builtin", ShowPicker=True, Timeout=5)
backup.write_bytes(raw)
copy(o.engine, kexts / "AMFIAnchor.kext")
copy(o.anchor, kexts / "WexAnchor.kext")
config.write_bytes(plistlib.dumps(data, sort_keys=False))
print(f"edited {config} (old one: {backup.name}); order:", ", ".join(e["BundlePath"] for e in add[:at + 4]))
