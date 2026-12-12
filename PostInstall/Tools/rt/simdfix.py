#!/usr/bin/env python3
# libigc-tgl.dylib: AIR::AirConverter::ProcessInputArgsCompute gives a `ushort` kernel argument such as
# [[thread_index_in_simdgroup]] the 32-bit value of the OpenCL builtin without a cast. The IR is then invalid
# (`icmp eq i32 %id, i16 0`) and IGC's instruction combiner removes the comparison: `lane == 0` is never true, so
# `if (lane == 0) shared[sg] = sum;` stores nothing. Where the arguments are stored, an i32 value for an i16
# argument is now cast. The code goes in the unused space between the load commands and __text.
#   simdfix.py <directory>     patch the copies of libigc-tgl.dylib and adapter.dylib in it and sign them ad hoc.
# The second fix, in adapter.dylib, is described in simdfix.c.
# adapter.dylib refuses a libigc whose SHA-256 it does not know, so the stored hash is replaced as well.
import hashlib, os, re, struct, subprocess, sys, tempfile

path, adapter = sys.argv[1] + '/libigc-tgl.dylib', sys.argv[1] + '/adapter.dylib'
d = bytearray(open(path, 'rb').read())
old = hashlib.sha256(d).digest()
site, cave, int16, int32, int_cast = 0x8f5f1, 0x4d00, 0xa819e0, 0xa819f0, 0x232050
original = bytes.fromhex('488b4c2440' '488b09' '488b542448' '488904d1')      # args[i] = value
ncmds, size = struct.unpack_from('<II', d, 16)
if d[site:site + len(original)] != original:
    sys.exit('STOP: unexpected code at %#x' % site)
if 32 + size > cave or any(d[cave:cave + 0x90]):
    sys.exit('STOP: the space at %#x is in use' % cave)

code, done = bytearray(), []
def put(hexa, target=None):
    code.extend(bytes.fromhex(hexa))
    if target is not None:                       # a 32-bit displacement from the end of the instruction
        code.extend(struct.pack('<i', target - (cave + len(code) + 4)))
def leave(jcc):                                  # a short jump to `done`
    put(jcc + '00'); done.append(len(code))
put('4883ec40'); put('48890424')                 # sub rsp, 64; [rsp] = value
put('4885c0'); leave('74')                       # no value
put('488b4c2470'); put('488b09'); put('48894c2408')   # [rsp+8] = the argument's type
put('488b39'); put('e8', int16)                  # Type::getInt16Ty(its context)
put('483b442408'); leave('75')
put('488b4c2408'); put('488b39'); put('e8', int32)
put('488b0c24'); put('483b01'); leave('75')      # is the value an i32?
put('488bbc2438010000')                          # the builder
put('488b3424'); put('488b542408'); put('31c9')  # value, argument type, unsigned
put('66c74424300101'); put('4c8d442420')         # an empty llvm::Twine
put('e8', int_cast); put('48890424')             # IRBuilder::CreateIntCast
for at in done:
    code[at - 1] = len(code) - at
put('488b0424'); put('4883c440')
put('488b4c2440'); put('e9', site + 5)           # the instruction the jump replaced, and back
d[cave:cave + len(code)] = code
d[site:site + 5] = b'\xe9' + struct.pack('<i', cave - (site + 5))
open(path, 'wb').write(d)
subprocess.run(['codesign', '-f', '-s', '-', path], check=True)
new = hashlib.sha256(open(path, 'rb').read()).digest()
a = bytearray(open(adapter, 'rb').read())

# --- adapter.dylib: one SIMD variant for kernels that can see the width (simdfix.c) ---
build, hole = 0x12c0, 0x2a40
with tempfile.TemporaryDirectory() as t:
    subprocess.run(['clang', '-arch', 'x86_64', '-Os', '-dynamiclib', '-fno-builtin', '-fno-stack-protector', '-fno-vectorize',
                    '-fno-slp-vectorize', '-fomit-frame-pointer', os.path.join(os.path.dirname(os.path.abspath(__file__)), 'simdfix.c'),
                    '-o', t + '/b.dylib'], check=True)
    sections = subprocess.run(['otool', '-l', t + '/b.dylib'], capture_output=True, text=True, check=True).stdout
    names = re.findall(r'sectname (\S+)', sections)
    if [n for n in names if n not in ('__text', '__unwind_info')]:
        sys.exit('STOP: the compiled code needs more than __text: %s' % names)
    at, length, offset = re.search(r'sectname __text.*?addr (\w+)\s+size (\w+)\s+offset (\d+)', sections, re.S).groups()
    blob = bytearray(open(t + '/b.dylib', 'rb').read()[int(offset):int(offset) + int(length, 16)])
    symbols = subprocess.run(['nm', t + '/b.dylib'], capture_output=True, text=True, check=True).stdout
    entry = int(re.search(r'(\w+) T _wex_build', symbols).group(1), 16) - int(at, 16)
jump = blob.index(b'\xe9\x77\x77\x77\x77')
blob[jump + 1:jump + 5] = struct.pack('<i', build + 6 - (hole + jump + 5))     # on after the three pushes
if a[build:build + 6] != bytes.fromhex('554889e54157') or hole + len(blob) > 0x3000 or any(a[hole:hole + len(blob)]):
    sys.exit('STOP: unexpected adapter code')
a[hole:hole + len(blob)] = blob
a[build:build + 6] = b'\xe9' + struct.pack('<i', hole + entry - (build + 5)) + b'\x90'
a = bytes(a)
for i in (0, 16):                             # stored whole, and as two 16-byte constants of the compare
    if a.count(old[i:i + 16]) != 2:
        sys.exit('STOP: the adapter does not hold the hash of this libigc')
    a = a.replace(old[i:i + 16], new[i:i + 16])
open(adapter, 'wb').write(a)
subprocess.run(['codesign', '-f', '-s', '-', adapter], check=True)
print('patched', path, 'and', adapter)
