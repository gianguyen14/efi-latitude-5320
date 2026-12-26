#!/usr/bin/env python3
"""Save and decode the batch WhateverXe captures when the GPU hangs (read-only).

Needs boot-arg -wexdiag, which makes WhateverXe publish TGLHangBatch0..3 on the registry root
(only the first four hangs of a boot are captured).

  python3 -I hangbatch.py            # save and decode whatever is there now
  python3 -I hangbatch.py watch      # poll every 15 s and save as soon as a capture appears
  python3 -I hangbatch.py FILE.bin   # decode a saved capture again

Saved to ~/gpu-snapshots/hang-<time>-<name>.bin. The raw files hold GPU command bytes from whatever was
on screen: keep them private.
"""
import plistlib, struct, subprocess, sys, time
from pathlib import Path

OUT = Path.home() / "gpu-snapshots"
HEADER, REGS, RING = 128, 0xB0, 0x8A8  # struct Capture in wrapTGLHangRingDump (kern_xe.cpp)
BYTES_AT = HEADER + REGS + RING
EXTRA = ("TGLHangPreStop0", "TGLHangFull0", "TGLSubmitHistory0", "TGLSameTail0")
# Command opcodes, bits 31:16 of the first dword.
NAMES = {0x7A00: "PIPE_CONTROL", 0x6904: "PIPELINE_SELECT", 0x7105: "GPGPU_WALKER", 0x7208: "COMPUTE_WALKER",
         0x7B00: "3DPRIMITIVE", 0x6101: "STATE_BASE_ADDRESS", 0x7002: "MEDIA_INTERFACE_DESCRIPTOR_LOAD",
         0x7000: "MEDIA_VFE_STATE", 0x7004: "MEDIA_STATE_FLUSH", 0x7820: "3DSTATE_PS", 0x7810: "3DSTATE_VS"}
MI = {0x05: "MI_BATCH_BUFFER_END", 0x31: "MI_BATCH_BUFFER_START", 0x26: "MI_FLUSH_DW",
      0x1C: "MI_SEMAPHORE_WAIT", 0x22: "MI_LOAD_REGISTER_IMM", 0x24: "MI_STORE_REGISTER_MEM"}


def captures():
    # -l is required: without it ioreg -a omits the root's properties, so no capture was ever found.
    root = plistlib.loads(subprocess.check_output(["ioreg", "-a", "-l", "-d", "1"]))
    wanted = ["TGLHangBatch%d" % i for i in range(4)] + list(EXTRA)
    return {k: bytes(root[k]) for k in wanted if isinstance(root.get(k), bytes)}


def decode(raw):
    if len(raw) < BYTES_AT:
        return "capture too short: %d bytes" % len(raw)
    q = struct.unpack_from("<16Q", raw)
    if q[0] != 120:
        return "unknown schema %d" % q[0]
    bb, gpu, start, got = q[12] & ~3, q[6], q[9], q[10]
    out = ["time_ns=%d ring_ptr=%#x regs_read=%d ring_read=%d" % (q[1], q[2], q[3], q[4]),
           "ACTHD/BB=%#x stamp index=%d retired=%#x" % (q[12], q[13], q[14])]
    if q[5] == 2**64 - 1 or not got:
        out.append("no batch bytes: the pending submission holding that address was not found")
        return "\n".join(out)
    data = raw[BYTES_AT:BYTES_AT + got]
    base = gpu + start
    hit = bb - base
    out.append("batch gpu=%#x size=%d captured %d bytes from offset %#x; ACTHD at byte %#x" % (gpu, q[8], len(data), start, hit))
    words = struct.unpack("<%dI" % (len(data) // 4), data[:len(data) // 4 * 4])
    # Opcode scan, not a full parser: a data dword can look like a command, so treat lone matches with care.
    found = []
    for i, w in enumerate(words):
        top = w >> 16
        name = NAMES.get(top & 0xFFFF) or (MI.get((w >> 23) & 0x3F) if (w >> 29) == 0 and w else None)
        if name:
            found.append((i * 4, name, words[i:i + 6]))
    out.append("commands seen (offset, name, first dwords); '<<' = at or just before ACTHD:")
    before = [f for f in found if f[0] <= hit][-14:]
    after = [f for f in found if f[0] > hit][:6]
    for n, (off, name, dw) in enumerate(before + after):
        mark = "  <<" if before and n == len(before) - 1 else ""
        out.append("  +%#06x %-22s %s%s" % (off, name, " ".join("%08x" % d for d in dw), mark))
    if 0 <= hit < len(data):
        i = hit // 4
        out.append("raw dwords around ACTHD: " + " ".join("%08x" % d for d in words[max(0, i - 6):i + 4]))
    return "\n".join(out)


def summary(raw):
    """Records of TGLHangFull0 (struct TGLHangRecord in kern_xe.cpp): kind 1 = submission, 2 = pointed-at memory."""
    if raw[:4] != b"WXFB":
        return "not a full dump"
    at, rows = 8, []
    while at + 32 <= len(raw):
        kind, stamp, gpu, length, got, flags = struct.unpack_from("<IIQIIQ", raw, at)
        if kind not in (1, 2):
            break
        rows.append((kind, stamp, gpu, length, got, flags >> 63))
        at += 32 + ((got + 7) & ~7)
    out = ["full dump: %d bytes, %d submissions, %d pointed-at regions, page-table check ok on %d"
           % (len(raw), sum(r[0] == 1 for r in rows), sum(r[0] == 2 for r in rows), sum(r[5] for r in rows))]
    for kind, stamp, gpu, length, got, ok in rows:
        out.append("  %s stamp=%-7d gpu=%#012x length=%-7d saved=%d%s"
                   % ("batch " if kind == 1 else "region", stamp, gpu, length, got, " [walk=cpu]" if ok else ""))
    return "\n".join(out)


def is_history(raw):
    return len(raw) >= 64 and struct.unpack_from("<2Q", raw) == (1, 512)


def history(raw, last=40):
    """TGLSubmitHistory0 (kern_tgl_submit_history.hpp): driver port state around each RCS submission."""
    _, size, recent, early, attempts, drops, frozen, _ = struct.unpack_from("<8Q", raw)
    rows = []
    for i in range(recent + early):
        at = 64 + i * (8 + size)
        if at + 8 + size > len(raw):
            break
        seq = struct.unpack_from("<Q", raw, at)[0]
        if seq:
            rows.append((seq, struct.unpack_from("<16Q", raw, at + 8), struct.unpack_from("<40Q", raw, at + 136),
                         struct.unpack_from("<16I", raw, at + 456)))
    rows = sorted({r[0]: r for r in rows}.values())
    out = ["submit history: %d attempts, %d dropped, %d records kept; last %d, time is ms before the freeze"
           % (attempts, drops, len(rows), min(last, len(rows))),
           "ph 0=before 1=after | hw: ring head/tail, running ctx, ELSQ ctx, status | slot: ctx tail retired/written force"]
    for seq, q, slots, r in rows[-last:]:
        ports = []
        for n in range(4):
            item, _, _, _, tail, _, retired, write, force, ctx = slots[n * 10:n * 10 + 10]
            if item:
                ports.append("s%d:%d tail=%x %x/%x%s" % (n, ctx, tail, retired, write, " F" if force & 255 else ""))
        out.append("%9.2f #%d ph%d epoch%d bank%d csb=%d/%d last=%x | %x/%x run=%d elsq=%d st=%08x | %s"
                   % ((q[1] - frozen) / 1e6, q[3], q[4], q[7], q[8], q[11], q[12], q[13],
                      r[1] & 0x1ffffc, r[0] & 0x1ffffc, r[11] >> 5 & 0x7ff, r[13] >> 5 & 0x7ff, r[10], "  ".join(ports)))
    return "\n".join(out)


def save(found, seen):
    OUT.mkdir(exist_ok=True)
    stamp = time.strftime("%m%d-%H%M%S")
    for name, raw in sorted(found.items()):
        if seen.get(name) == raw:
            continue
        seen[name] = raw
        path = OUT / ("hang-%s-%s.bin" % (stamp, name))
        path.write_bytes(raw)
        print("saved", path)
        if name.startswith(("TGLHangBatch", "TGLHangFull", "TGLSubmitHistory")):
            text = (decode(raw) if name.startswith("TGLHangBatch") else
                    history(raw) if name.startswith("TGLSubmitHistory") else summary(raw))
            path.with_suffix(".txt").write_text(text + "\n")
            print(text)


def main():
    if len(sys.argv) > 1 and sys.argv[1] != "watch":
        raw = Path(sys.argv[1]).read_bytes()
        print(summary(raw) if raw[:4] == b"WXFB" else history(raw) if is_history(raw) else decode(raw))
        return
    seen = {}
    while True:
        found = captures()
        save(found, seen)
        if len(sys.argv) < 2:
            if not found:
                print("no capture: either no GPU hang since boot, or -wexdiag is not set")
            return
        time.sleep(15)


if __name__ == "__main__":
    main()
