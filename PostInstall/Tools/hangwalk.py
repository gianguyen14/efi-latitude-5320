#!/usr/bin/env python3
"""Walk every command of a TGLHangFull0 capture with Mesa's genxml (read-only).

  python3 -I hangwalk.py FULL0.bin GENXML_DIR [stamp]     # list submissions, or dump one with its pointed-at regions
GENXML_DIR holds Mesa's gen40.xml .. gen120.xml. Raw captures hold screen contents: keep them private.
"""
import struct, sys, xml.etree.ElementTree as ET


def load(directory, name, seen=()):
    root = ET.parse("%s/%s" % (directory, name)).getroot()
    out = {}
    for imp in root.findall("import"):
        skip = {e.get("name") for e in imp.findall("exclude")}
        out.update({k: v for k, v in load(directory, imp.get("name")).items() if k not in skip})
    for ins in root.findall("instruction"):
        if "render" in ins.get("engine", "render"):
            out[ins.get("name")] = ins
    return out


def span(f):
    """(first bit, last bit) of a field counted from the start of the instruction."""
    hi, lo = (int(x) for x in f.get("bits").split(":"))
    base = 32 * int(f.get("dword"))
    return base + lo, base + hi


class Commands:
    def __init__(self, directory):
        self.table = []
        for name, ins in load(directory, "gen120.xml").items():
            mask = value = 0
            lenmask = 0
            for f in ins.findall("field"):
                a, b = span(f)
                if a >= 32:
                    continue
                bits = ((1 << (b - a + 1)) - 1) << a
                if f.get("name") == "DWord Length":
                    lenmask = bits
                elif f.get("default") is not None and a >= 16:
                    mask |= bits
                    value |= int(f.get("default")) << a
            if mask:
                self.table.append((bin(mask).count("1"), mask, value, name, lenmask,
                                   int(ins.get("bias", "2")), int(ins.get("length", "1")), ins))
        self.table.sort(key=lambda t: -t[0])

    def match(self, dw):
        for _, mask, value, name, lenmask, bias, length, ins in self.table:
            if dw & mask == value:
                return name, (dw & lenmask) + bias if lenmask else length, ins
        return None

    def walk(self, words):
        i = 0
        while i < len(words):
            dw = words[i]
            if dw == 0:
                i += 1
                continue
            m = self.match(dw)
            if not m:
                yield i, "?", words[i:i + 1], None
                i += 1
                continue
            name, n, ins = m
            yield i, name, words[i:i + n], ins
            i += n


def fields(ins, dw):
    """Non-zero fields of one instruction as name=value."""
    out = []
    total = 0
    for k, d in enumerate(dw):
        total |= d << (32 * k)
    for f in ins.findall("field"):
        a, b = span(f)
        if f.get("default") is not None or f.get("name") == "DWord Length":
            continue
        v = total >> a & ((1 << (b - a + 1)) - 1)
        if v:
            out.append("%s=%s" % (f.get("name"), v if v < 10 else hex(v)))
    return ", ".join(out)


def records(raw):
    at = 8
    while at + 32 <= len(raw):
        kind, stamp, gpu, length, got, flags = struct.unpack_from("<IIQIIQ", raw, at)
        if kind not in (1, 2):
            return
        data = raw[at + 32:at + 32 + got]
        yield kind, stamp, gpu, length, struct.unpack("<%dI" % (len(data) // 4), data[:len(data) // 4 * 4])
        at += 32 + ((got + 7) & ~7)


def main():
    raw = open(sys.argv[1], "rb").read()
    cmds = Commands(sys.argv[2])
    rows = list(records(raw))
    if len(sys.argv) < 4:
        for kind, stamp, gpu, length, words in rows:
            names = [n for _, n, _, _ in cmds.walk(words)] if kind == 1 else []
            print("%s stamp=%d gpu=%#x len=%d draws=%d walkers=%d unknown=%d" %
                  ("batch " if kind == 1 else "region", stamp, gpu, length, names.count("3DPRIMITIVE"),
                   names.count("GPGPU_WALKER"), names.count("?")))
        return
    for kind, stamp, gpu, length, words in rows:
        if stamp != int(sys.argv[3]):
            continue
        print("## %s gpu=%#x len=%d" % ("batch" if kind == 1 else "region", gpu, length))
        for i, name, dw, ins in cmds.walk(words):
            print("%#011x %-40s %s" % (gpu + 4 * i, name, fields(ins, dw) if ins is not None else "%08x" % dw[0]))


if __name__ == "__main__":
    main()
