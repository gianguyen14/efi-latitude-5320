// Put into the unused end of adapter.dylib's __TEXT by simdfix.py, so: no globals, no string constants, no calls out.
// The compiler returns each compute program three times (SIMD32, 16, 8). The driver reports the width of the first and
// runs the last, so simd_sum and friends cover 8 lanes while threadExecutionWidth says 32. For a kernel that can see
// the SIMD width (its bitcode names an air.simd*, air.quad* or *_simdgroup input) only the first one is left.
typedef unsigned long size;
typedef unsigned char byte;
extern int original(void *, const void *, size, int, const void *, size, void **, size *, void **, void **, void **, void **, const char **);

static int is(const byte *p, const byte *end, unsigned long long four) {          // four bytes, little-endian
    return end - p >= 4 && *(const unsigned *)p == (unsigned)four;
}
__attribute__((section("__TEXT,__text"))) int wex_build(void *compiler, const void *state, size stateSize, int flags, const void *code, size codeSize,
              void **reply, size *replySize, void **a, void **b, void **c, void **d, const char **error) {
    int failed = original(compiler, state, stateSize, flags, code, codeSize, reply, replySize, a, b, c, d, error);
    if (failed || !reply || !*reply || !replySize || !code) return failed;
    int wide = 0;
    for (const byte *p = code, *end = p + codeSize; !wide && end - p >= 16; p++) {
        if (!is(p, end, 0x2e726961)) continue;                                    // "air."
        wide = is(p + 4, end, 0x646d6973) || is(p + 4, end, 0x64617571)           // "simd", "quad"
            || (is(p + 4, end, 0x65726874) && p[8] == 'a' && p[9] == 'd' &&       // "thre" "ad..."
                ((is(p + 10, end, 0x646e695f) && is(p + 20, end, 0x646d6973))     // thread_index_in_simd..: "_ind", "simd"
                 || (is(p + 10, end, 0x65705f73) && is(p + 14, end, 0x69735f72))  // threads_per_simd..: "s_pe", "r_si"
                 || (is(p + 10, end, 0x646e695f) && is(p + 20, end, 0x64617571)))); // thread_index_in_quad..: "quad"
    }
    if (!wide) return failed;
    for (byte *p = *reply, *end = p + *replySize; end - p >= 28; p++) {
        // TGL patch-token header: CTNI, format version, device, pointer size, kernel count.
        if (!is(p, end, 0x494e5443) || !is(p + 4, end, 1062) || !is(p + 8, end, 17)
                || !is(p + 12, end, 8) || !is(p + 16, end, 3)) continue;
        *(unsigned *)(p + 16) = 1;
        break;
    }
    return failed;
}
__asm__(".text\n_original:\n pushq %rbp\n movq %rsp, %rbp\n pushq %r15\n .byte 0xe9\n .long 0x77777777\n");
