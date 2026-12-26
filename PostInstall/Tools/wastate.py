#!/usr/bin/env python3
"""Show the live state of the WhateverXe reset mitigations (TGLWAState, needs -wexdiag). Read-only."""
import plistlib, struct, subprocess

raw = plistlib.loads(subprocess.check_output(["ioreg", "-a", "-l", "-d", "1"])).get("TGLWAState")
if not isinstance(raw, bytes) or len(raw) < 88:
    raise SystemExit("no TGLWAState: kext without it, or -wexdiag missing")
v = struct.unpack("<22I", raw[:88])
print("snapshot taken      :", "yes" if v[1] else "NO")
print("WA restores         :", v[2])
print("submissions / render samples : %d / %d" % (v[3], v[4]))
print("RING_PSMI_CTL now   : %#06x (%s)" % (v[5], "healthy" if v[5] & 0x1080 == 0x1080 else "bits 7/12 missing"))
print("ring tail restores  :", v[6])
print("push waits          :", v[7])
print("saved whitelist     :", " ".join("%#x" % x for x in v[8:20]))
print("saved 0x2248/0x25a4 : %#x %#x" % (v[20], v[21]))
if len(raw) >= 96:
    print("saved 0x2054/0x20b4 : %#x %#x (0 = not captured)" % struct.unpack_from("<2I", raw, 88))
if len(raw) >= 116:
    hiz, row, opt, inst, dec = struct.unpack_from("<5I", raw, 96)
    on = [n for b, n in ((1, "-wexhiz"), (2, "-wexpushconst"), (4, "-wexstatecache")) if opt & b]
    print("opt-in workarounds  :", " ".join(on) or "none")
    print("0x7018 bit 13 seen  : %s (ORed samples %#x)" % ("yes" if hiz & 0x2000 else "not seen", hiz))
    print("0xE4F4 bit 8 / 14   : %d / %d (last %#x)" % (row >> 8 & 1, row >> 14 & 1, row))
    print("state-cache pointer : %d installed, %d declined" % (inst, dec))
