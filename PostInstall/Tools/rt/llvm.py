import ctypes as C, struct, sys
L = C.CDLL('/System/Library/PrivateFrameworks/GPUCompiler.framework/Versions/32023/Libraries/libLLVM.dylib')
V = C.c_void_p
def fn(n, r, *a): f = getattr(L, n); f.restype = r; f.argtypes = list(a); return f
ContextCreate = fn('LLVMContextCreate', V)
MemBuf = fn('LLVMCreateMemoryBufferWithMemoryRangeCopy', V, C.c_char_p, C.c_size_t, C.c_char_p)
Parse = fn('LLVMParseBitcodeInContext2', C.c_int, V, V, C.POINTER(V))
Print = fn('LLVMPrintModuleToString', V, V)
Link = fn('LLVMLinkModules2', C.c_int, V, V)
First = fn('LLVMGetFirstFunction', V, V); Next = fn('LLVMGetNextFunction', V, V)
Named = fn('LLVMGetNamedFunction', V, V, C.c_char_p)
GetName = fn('LLVMGetValueName2', C.c_char_p, V, C.POINTER(C.c_size_t))
SetName = fn('LLVMSetValueName2', None, V, C.c_char_p, C.c_size_t)
IsDecl = fn('LLVMIsDeclaration', C.c_int, V)
def bitcode(blob):
    """first LLVM bitcode (raw or wrapped) inside blob"""
    w = blob.find(b'\xde\xc0\x17\x0b'); r = blob.find(b'BC\xc0\xde')
    if w >= 0 and (r < 0 or w < r):
        _, _, off, size = struct.unpack_from('<4I', blob, w); return blob[w+off:w+off+size]
    if r < 0: raise ValueError('no bitcode')
    return blob[r:]
def parse(ctx, bc):
    m = V()
    if Parse(ctx, MemBuf(bc, len(bc), b'x'), C.byref(m)): raise ValueError('bitcode parse failed')
    return m
def ir(m): return C.string_at(Print(m)).decode(errors='replace')
def funcs(m):
    f = First(m)
    while f:
        n = C.c_size_t(); s = GetName(f, C.byref(n)); yield f, s.decode(errors='replace'), bool(IsDecl(f)); f = Next(f)
def members(path):
    """yield (name, bytes) of a BSD ar archive"""
    b = open(path, 'rb').read(); i = 8
    while i + 60 <= len(b):
        h = b[i:i+60]; name = h[:16].decode().strip(); size = int(h[48:58]); data = b[i+60:i+60+size]
        if name.startswith('#1/'): k = int(name[3:]); name = data[:k].rstrip(b'\0').decode(); data = data[k:]
        yield name, data; i += 60 + size + (size & 1)
RTLIB = '/System/Library/Frameworks/Metal.framework/Versions/A/Resources/MTLRaytracingRuntime.rtlib'
