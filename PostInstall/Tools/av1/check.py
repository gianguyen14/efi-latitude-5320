#!/usr/bin/env python3
"""Compares every header syntax element av1hdr reads with what ffmpeg's trace_headers reads.

    python3 check.py ./av1hdr file.ivf..."""
import re, subprocess, sys

SKIP = re.compile(r"^(trailing_(one|zero)_bit|zero_bit|subexp_.*|tile_size_minus_1)$")

def reference(path):
    run = subprocess.run(["ffmpeg", "-nostdin", "-v", "trace", "-i", path, "-c", "copy", "-bsf:v", "trace_headers", "-f",
                          "null", "-"], capture_output=True, text=True, errors="replace", check=True)
    out, section, packets = [], "", False
    for line in run.stderr.splitlines():
        if not line.startswith("[trace_headers"):
            continue
        line = line.split("] ", 1)[1]
        m = re.match(r"\d+\s+(\S+)\s+[01]*\s*= (-?\d+)$", line)
        if not m:
            packets |= line.startswith("Packet:")
            if not re.match(r"Frame \d", line):
                section = line
            continue
        name = re.sub(r"\[.*?\]", "", m[1]).replace("tile_size_bytes_minus1", "tile_size_bytes_minus_1")
        if packets and section in ("Sequence Header", "Frame Header", "Tile Group") and not SKIP.match(name):
            out.append(f"{name} {m[2]}")
    return out

failed = 0
for path in sys.argv[2:]:
    ours = subprocess.run([sys.argv[1], path], capture_output=True, text=True)
    got = [l for l in ours.stdout.splitlines() if not SKIP.match(l.split()[0])]
    want = reference(path)
    same = next((i for i, (a, b) in enumerate(zip(got, want)) if a != b), min(len(got), len(want)))
    ok = not ours.returncode and got == want and want
    failed += not ok
    print(f"{'ok  ' if ok else 'FAIL'} {path}: {len(want)} elements; {ours.stderr.strip()}")
    if not ok:
        print(f"     first difference at {same}: before {got[max(0, same - 3):same]}\n     ours {got[same:same + 4]}\n     ffmpeg {want[same:same + 4]}")
sys.exit(bool(failed))
