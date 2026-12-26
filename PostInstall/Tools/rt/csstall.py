#!/usr/bin/env python3
# AppleIntelTGLGraphicsMTLDriver: a command streamer stall after every 10 draws, in WindowServer only.
# Intel's Tiger Lake PRM Vol 14 lists a hang, "PSS flush done does not comprehend PSD state change", with that workaround;
# Apple's render batches run up to 30 draws without one. EXPERIMENT: not proven to be this machine's hang.
#   csstall.py <driver binary>     patch it in place (unsigned afterwards)
# Every draw function ends in IGAccelRenderCommandEncoder::segmentListSizeCheck(); its first 6 bytes become a jump to code
# in the unused space before __text (WhateverXe Graphics' own code ends at 0x16c2). Counters: the zero page tail of __DATA.
import struct, sys

path = sys.argv[1]
d = bytearray(open(path, 'rb').read())
SITE, CAVE, TABLE, IS_WS = 0x625fe, 0x1700, 0x4b3f80, 0x11b2   # IS_WS: the driver's own check, 1 in WindowServer
PROLOGUE = bytes.fromhex('554889e55350')
if d[SITE:SITE + 14] != PROLOGUE + bytes.fromhex('4889fb4881c74016') or \
   d[IS_WS:IS_WS + 8] != bytes.fromhex('554889e553508b1d') or d[0x161c:0x1629] != b'WindowServer\0' or any(d[CAVE:0x1e00]):
    sys.exit('STOP: not the driver this was written for, or already patched')

code, done = bytearray(), []
def put(hexa, target=None, tail=b''):            # target: a 32-bit displacement from the end of the instruction
    code.extend(bytes.fromhex(hexa))
    if target is not None:
        code.extend(struct.pack('<i', target - (CAVE + len(code) + 4 + len(tail))))
    code.extend(tail)
def leave(jcc):                                  # a short jump to `done`
    put(jcc + '00'); done.append(len(code))
put('554889e55350')                              # the prologue the jump replaced; keeps the stack aligned
put('4889fb')                                    # rbx = encoder
put('e8', IS_WS); put('83f801'); leave('75')
put('4889d8'); put('48c1e810'); put('83e01f')    # slot = encoder >> 16 & 31
put('488d0d', TABLE); put('488d0c81')            # rcx = &count[slot]
put('ff01'); put('83390a'); leave('72')          # fewer than 10 draws since the last one
put('488b9388160000'); put('488bb390160000')     # rdx = write pointer, rsi = end of the stream buffer
put('4829d6'); put('4881fe00020000'); leave('7c')  # nearly full: try again after the next draw
put('c70100000000')
put('48b8' + struct.pack('<II', 0x7a000004, 0x00100002).hex())   # PIPE_CONTROL: CS stall, stall at pixel scoreboard
put('488902'); put('31c0'); put('48894208'); put('48894210')
put('4883838816000018')                          # write pointer += 24
for at in done:
    code[at - 1] = len(code) - at
put('4889df'); put('e9', SITE + 6)
d[CAVE:CAVE + len(code)] = code
d[SITE:SITE + 6] = b'\xe9' + struct.pack('<i', CAVE - (SITE + 5)) + b'\x90'
open(path, 'wb').write(d)
print('patched: %d bytes at %#x' % (len(code), CAVE))
