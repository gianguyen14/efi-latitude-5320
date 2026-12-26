// Reference conversions for the packed pixel types, written from the format definitions with libm, independently of
// builtins.ll. Shared by the CPU check (builtins_check.c) and the GPU check (pack_check.m).
#include <math.h>
#include <stdint.h>
static uint32_t ref_unorm(float x, int bits) { double m = (1u << bits) - 1; double c = isnan(x) ? 0 : x < 0 ? 0 : x > 1 ? 1 : x; return (uint32_t)rint((float)(c * m)); }
static uint32_t ref_snorm(float x, int bits) { double m = (1u << (bits - 1)) - 1; double c = isnan(x) ? 0 : x < -1 ? -1 : x > 1 ? 1 : x; return (uint32_t)(int32_t)rint((float)(c * m)) & ((1u << bits) - 1); }
static float ref_from_unorm(uint32_t v, int bits) { return (float)v / (float)((1u << bits) - 1); }
static float ref_from_snorm(uint32_t v, int bits) { int32_t s = (int32_t)(v << (32 - bits)) >> (32 - bits); float f = (float)s / (float)((1u << (bits - 1)) - 1); return f < -1 ? -1 : f; }
static uint32_t ref_small(float x, int mbits) {
    uint32_t top = 31u << mbits;
    if (isnan(x)) return top | 1;
    if (!(x > 0)) return 0;
    if (isinf(x)) return top;
    if (x < ldexpf(1, -14)) return (uint32_t)rint(ldexp(x, 14 + mbits));
    int e; double f = frexp(x, &e) * 2; e--;                     // x = f * 2^e, 1 <= f < 2
    uint32_t m = (uint32_t)rint((f - 1) * (1 << mbits));
    if (m == (1u << mbits)) { m = 0; e++; }
    uint32_t code = ((uint32_t)(e + 15) << mbits) | m;
    return e + 15 >= 31 ? top - 1 : code;
}
static float ref_from_small(uint32_t c, int mbits) {
    uint32_t e = c >> mbits, m = c & ((1u << mbits) - 1);
    if (e == 31) return m ? NAN : INFINITY;
    return e ? ldexpf(1 + ldexpf(m, -mbits), (int)e - 15) : ldexpf(m, -14 - mbits);
}
static uint32_t ref_rg11b10(float r, float g, float b) { return ref_small(r, 6) | ref_small(g, 6) << 11 | ref_small(b, 5) << 22; }
static uint32_t ref_rgb9e5(float r, float g, float b) {              // EXT_texture_shared_exponent
    float c[3] = {r, g, b}, max = 0;
    for (int i = 0; i < 3; i++) { c[i] = !(c[i] > 0) ? 0 : c[i] > 65408 ? 65408 : c[i]; if (c[i] > max) max = c[i]; }
    int e = max > 0 ? (int)floor(log2(max)) : -16; if (e < -16) e = -16; e += 16;
    if ((int)floor(max / ldexp(1, e - 24) + 0.5) == 512) e++;
    uint32_t out = (uint32_t)e << 27;
    for (int i = 0; i < 3; i++) out |= (uint32_t)floor(c[i] / ldexp(1, e - 24) + 0.5) << (9 * i);
    return out;
}
static void ref_from_rgb9e5(uint32_t v, float *o) { for (int i = 0; i < 3; i++) o[i] = ldexpf((v >> (9 * i)) & 511, (int)(v >> 27) - 24); }
// values worth packing: ties, edges, specials, then random ones over many magnitudes
static float ref_input(uint32_t i) {
    static const float edge[] = {0, -0.0f, 1, -1, 0.5f, -0.5f, 2, -2, NAN, INFINITY, -INFINITY, 65024, 65408, 64512, 1e9f, -1e9f, 0x1p-14f, 0x1p-15f, 0x1p-24f, 0x1.ffep-15f,
                                 0.5f / 255, 1.5f / 255, 2.5f / 255, -2.5f / 127, 0.5f / 65535, 1.5f / 65535, 511.5f / 512, 1.9999f, 0.0000001f};
    if (i < sizeof edge / 4) return edge[i];
    uint32_t h = i * 2654435761u ^ (i >> 3) * 2246822519u; h ^= h >> 15; h *= 3266489917u; h ^= h >> 13;
    switch (h & 3) { case 0: return (h >> 8) / (float)0xffffff; case 1: return (h >> 8) / (float)0x7fffff - 1;
                     case 2: return ldexpf(1 + (h >> 9) / (float)0x800000, (int)((h >> 2) & 63) - 40); default: return (((h >> 8) & 0x1ffff) + 0.5f) / ((h & 4) ? 255.f : 65535.f); }
}
static int same_float(float a, float b, float rel) { return (isnan(a) && isnan(b)) || a == b || fabsf(a - b) <= rel * fabsf(b); }
