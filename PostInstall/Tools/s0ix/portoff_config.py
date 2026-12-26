#!/usr/bin/env python3
"""portoff_config.py <EFI/OC directory> add|remove: install or remove SSDT-PORTOFF and its DSDT rename.

config.plist is saved to config.plist.bak-portoff before the first change.
"""
import plistlib, shutil, sys
from pathlib import Path

NAME = "SSDT-PORTOFF.aml"
FIND = bytes.fromhex("14421347 55414d09".replace(" ", ""))
REPLACE = bytes.fromhex("14421358 55414d09".replace(" ", ""))
COMMENT = "PORTOFF: rename GUAM definition to XUAM (SSDT-PORTOFF)"

oc, action = Path(sys.argv[1]), sys.argv[2]
if action not in ("add", "remove"):
    sys.exit(__doc__)
config = oc / "config.plist"
d = plistlib.loads(config.read_bytes())
backup = oc / "config.plist.bak-portoff"
if not backup.exists():
    shutil.copy2(config, backup)

add, patch = d["ACPI"]["Add"], d["ACPI"]["Patch"]
add[:] = [e for e in add if e.get("Path") != NAME]
patch[:] = [e for e in patch if e.get("Comment") != COMMENT]
if action == "add":
    shutil.copy2(Path(__file__).with_name(NAME), oc / "ACPI" / NAME)
    add.append({"Comment": "Link off for RP05/RP07 in Deep Idle", "Enabled": True, "Path": NAME})
    patch.append({"Base": "", "BaseSkip": 0, "Comment": COMMENT, "Count": 1, "Enabled": True, "Find": FIND,
                  "Limit": 0, "Mask": b"", "OemTableId": b"", "Replace": REPLACE, "ReplaceMask": b"",
                  "Skip": 0, "TableLength": 0, "TableSignature": b"DSDT"})
config.write_bytes(plistlib.dumps(d, sort_keys=False))
print(action, "ok:", NAME, "in ACPI/Add =", any(e.get("Path") == NAME for e in add),
      "| rename patch =", any(e.get("Comment") == COMMENT for e in patch))
