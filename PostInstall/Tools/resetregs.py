#!/usr/bin/env python3
"""Show which render registers differ between before and after a GPU reset (TGLResetRegs, needs -wexdiag and
-wexwarestore and a kext that publishes it). Read-only."""
import plistlib, struct, subprocess

raw = plistlib.loads(subprocess.check_output(["ioreg", "-a", "-l", "-d", "1"])).get("TGLResetRegs")
if not isinstance(raw, bytes) or len(raw) < 24:
    raise SystemExit("no TGLResetRegs: kext without it, or -wexdiag missing")
version, n, before_samples, lost_samples, samples, reset_path = struct.unpack_from("<6I", raw)
if version != 1 or len(raw) < 24 + 24 * n:
    raise SystemExit(f"unknown layout {version}, {len(raw)} bytes")
columns = [struct.unpack_from(f"<{n}I", raw, 24 + 4 * n * c) for c in range(6)]
print(f"samples {samples}, before any reset {before_samples}, with registers lost {lost_samples}, on the reset path {reset_path}")
if not before_samples:
    raise SystemExit("no sample before a reset yet: draw something for a while and run again")
print("register  before    (bits that vary)  when lost  now       ")
changed = []
for offset, before, ored, anded, lost, now in zip(*columns):
    varies = ored ^ anded
    note = ""
    if lost_samples:
        if (now ^ before) & ~varies:
            note = "STAYS CHANGED"
            changed.append(offset)
        elif (lost ^ before) & ~varies:
            note = "changed at the reset, back now"
        elif now != before or lost != before:
            note = "only bits that vary anyway"
    print(f"{offset:#07x}  {before:08x}  {varies:08x}          {lost if lost_samples else 0:08x}   {now:08x}  {note}")
if not lost_samples:
    print("no reset seen since boot: this is the baseline")
else:
    print("still changed:", " ".join(f"{o:#x}" for o in changed) or "none of these registers")
