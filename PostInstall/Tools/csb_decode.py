#!/usr/bin/env python3
"""Decode the RCS context-switch events stored in Intel .gpuRestart reports and say which hang shape it is.

  python3 -I csb_decode.py                  # reports in ~/gpu-snapshots/reports and DiagnosticReports
  python3 -I csb_decode.py FILE.gpuRestart

Events come from the CSB MMIO mirror (0x2370, 0x23c0) with the write pointer at 0x23a0, gen12 layout as
in Linux v6.12 intel_execlists_submission.c: dword0 = switched-to context (bit 0: new queue),
dword1 = switched-away context (bits 3:0: detail, 0 = complete). Context 2047 means idle.
"""
import glob, os, re, sys

IDLE = 0x7FF


def registers(text):
    v = {}
    for line in text.splitlines():
        s = line.strip()
        m = re.match(r"^\[(0x[0-9a-fA-F]+)\]:\s*\S+\s*:\s*(0x[0-9a-fA-F]+)", s)
        if m:
            v.setdefault(int(m[1], 16), int(m[2], 16))
            continue
        m = re.match(r"^(0x[0-9a-fA-F]{8})\s+:\s+((?:0x[0-9a-fA-F]{8}\s*)+)$", s)
        if m:
            for i, word in enumerate(m[2].split()):
                v.setdefault(int(m[1], 16) + 4 * i, int(word, 16))
    return v


def decode(path):
    text = open(path, errors="replace").read()
    v = registers(text)
    ptr = v.get(0x23A0)
    ring = re.search(r"-- RCS Ring --\s*RING_HEAD\s*=\s*\S+\s*\(offset = (0x\w+).*?RING_TAIL\s*=\s*(0x\w+)", text, re.S)
    if ptr is None or ring is None or (ptr & 0xF) >= 12:
        return "not enough data in this report"
    head, tail = int(ring[1], 16), int(ring[2], 16)
    running = (v.get(0x2238, 0) >> 5) & 0x7FF
    queued = [(v.get(0x2514 + 8 * k, 0) >> 5) & 0x7FF for k in range(2) if v.get(0x2510 + 8 * k, 0) & 1]
    events = []
    for back in range(5, -1, -1):
        i = ((ptr & 0xF) - back) % 12
        at = 0x2370 + 8 * i if i < 6 else 0x23C0 + 8 * (i - 6)
        lo, hi = v.get(at), v.get(at + 4)
        if lo is not None and hi is not None:
            events.append(((hi >> 15) & 0x7FF, (lo >> 15) & 0x7FF, lo & 1, hi & 15))
    if not events:
        return "no CSB entries in this report"
    name = lambda c: "idle" if c == IDLE else str(c)
    shown = " | ".join("%s->%s%s d%d" % (name(a), name(b), " NEWQ" if q else "", d) for a, b, q, d in events)
    last = events[-1]
    if head != tail:
        shape = "BUSY: ring not drained (head %#x, tail %#x), stuck inside the work" % (head, tail)
    elif last[1] == running:
        shape = ("NOT RETIRED: ring drained at %#x, hardware switched to context %d and never reported leaving it"
                 % (head, running))
    elif last[0] == running and last[1] == IDLE:
        shape = "RETIRED: the hardware reported leaving context %d, so look for a lost event in software" % running
    else:
        shape = "other: ring drained, last event does not involve the running context"
    return "running=%d queued(ELSQ)=%s\n  events: %s\n  => %s" % (running, queued, shown, shape)


paths = sys.argv[1:]
if not paths:
    found = {}
    for d in (os.path.expanduser("~/gpu-snapshots/reports"), "/Library/Logs/DiagnosticReports"):
        for p in glob.glob(d + "/*.gpuRestart"):
            found[os.path.basename(p)] = p
    paths = [found[k] for k in sorted(found)]
for p in paths:
    print(os.path.basename(p)[7:24], decode(p))
