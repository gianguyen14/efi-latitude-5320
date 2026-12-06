#include <unistd.h>
// builtins.ll compiled for the CPU and checked against builtins_ref.h. Nothing touches the GPU. Run: sh builtins.sh
#include <stdio.h>
#include "builtins_ref.h"
typedef float f2 __attribute__((ext_vector_type(2)));
typedef float f3 __attribute__((ext_vector_type(3)));
typedef float f4 __attribute__((ext_vector_type(4)));
// the half builtins are reached through builtins_check.ll, which takes and returns floats
typedef float h1; typedef f2 h2; typedef f3 h3;
static float half(float x) { return (float)(_Float16)x; }
#define AIR(name, ret, fn, ...) extern ret fn(__VA_ARGS__) __asm__("_air." name);
#define AIRW(name, ret, fn, ...) extern ret fn(__VA_ARGS__) __asm__("_w.air." name);
#define NORM(k) \
    AIR("pack." #k "1x8.f32", uint8_t, p_##k##8, float)   AIR("unpack." #k "1x8.f32", float, u_##k##8, uint8_t) \
    AIRW("pack." #k "1x8.f16", uint8_t, p_##k##8h, h1)     AIRW("unpack." #k "1x8.f16", h1, u_##k##8h, uint8_t) \
    AIR("pack." #k "2x8.v2f32", uint16_t, p_##k##88, f2)  AIR("unpack." #k "2x8.v2f32", f2, u_##k##88, uint16_t) \
    AIRW("pack." #k "2x8.v2f16", uint16_t, p_##k##88h, h2) AIRW("unpack." #k "2x8.v2f16", h2, u_##k##88h, uint16_t) \
    AIR("pack." #k "1x16.f32", uint16_t, p_##k##16, float) AIR("unpack." #k "1x16.f32", float, u_##k##16, uint16_t) \
    AIR("pack." #k "4x16.v4f32", uint64_t, p_##k##x4, f4) AIR("unpack." #k "4x16.v4f32", f4, u_##k##x4, uint64_t)
NORM(unorm) NORM(snorm)
AIR("pack.unorm.rg11b10f.v3f32", uint32_t, p_rg11, f3)   AIR("unpack.unorm.rg11b10f.v3f32", f3, u_rg11, uint32_t)
AIRW("pack.unorm.rg11b10f.v3f16", uint32_t, p_rg11h, h3)  AIRW("unpack.unorm.rg11b10f.v3f16", h3, u_rg11h, uint32_t)
AIR("pack.unorm.rgb9e5.v3f32", uint32_t, p_e5, f3)       AIR("unpack.unorm.rgb9e5.v3f32", f3, u_e5, uint32_t)
AIRW("pack.unorm.rgb9e5.v3f16", uint32_t, p_e5h, h3)      AIRW("unpack.unorm.rgb9e5.v3f16", h3, u_e5h, uint32_t)
static long checks, bad;
static void want(int ok, const char *what, uint64_t in) { checks++; if (!ok && bad++ < 20) printf("wrong: %s at %llu\n", what, (unsigned long long)in); }
#define HALFOK(a, b) same_float((a), half(b), 0)
#define CHECKNORM(k) do { \
    for (uint32_t c = 0; c < 256; c++) { float r = ref_from_##k(c, 8); want(u_##k##8(c) == r, #k "8 unpack", c); want(HALFOK(u_##k##8h(c), r), #k "8h unpack", c); } \
    for (uint32_t c = 0; c < 65536; c++) { f2 a = u_##k##88(c); h2 h = u_##k##88h(c); want(a.x == ref_from_##k(c & 255, 8) && a.y == ref_from_##k(c >> 8, 8), #k "88 unpack", c); \
        want(HALFOK(h.x, ref_from_##k(c & 255, 8)) && HALFOK(h.y, ref_from_##k(c >> 8, 8)), #k "88h unpack", c); want(u_##k##16(c) == ref_from_##k(c, 16), #k "16 unpack", c); \
        want(p_##k##16(u_##k##16(c)) == ref_##k(ref_from_##k(c, 16), 16), #k "16 round trip", c); \
        uint64_t q = (uint64_t)c | (uint64_t)(c ^ 0x1234) << 16 | (uint64_t)(65535 - c) << 32 | (uint64_t)(c * 7 & 65535) << 48; f4 v = u_##k##x4(q); \
        for (int j = 0; j < 4; j++) want(v[j] == ref_from_##k((q >> (16 * j)) & 65535, 16), #k "x4 unpack", c); } \
    for (uint32_t i = 0; i < 400000; i++) { f4 v = {ref_input(i), ref_input(i + 1), ref_input(i * 7 + 3), ref_input(i * 13 + 5)}; f2 two = {v.x, v.y}; \
        h1 x = half(v.x); h2 xy = {half(v.x), half(v.y)}; \
        want(p_##k##8(v.x) == ref_##k(v.x, 8), #k "8 pack", i); want(p_##k##8h(x) == ref_##k(x, 8), #k "8h pack", i); want(p_##k##16(v.x) == ref_##k(v.x, 16), #k "16 pack", i); \
        want(p_##k##88(two) == (ref_##k(v.x, 8) | ref_##k(v.y, 8) << 8), #k "88 pack", i); want(p_##k##88h(xy) == (ref_##k(xy.x, 8) | ref_##k(xy.y, 8) << 8), #k "88h pack", i); \
        uint64_t q = p_##k##x4(v); for (int j = 0; j < 4; j++) want(((q >> (16 * j)) & 65535) == ref_##k(v[j], 16), #k "x4 pack", i); } \
} while (0)
int main(void) {
    alarm(120);                                                     // a loop that does not end is a failure too
    CHECKNORM(unorm); CHECKNORM(snorm);
    for (uint32_t c = 0; c < 2048; c++) { uint32_t v = c | (2047 - c) << 11 | (c & 1023) << 22; f3 a = u_rg11(v); h3 h = u_rg11h(v);
        float r[3] = {ref_from_small(c, 6), ref_from_small(2047 - c, 6), ref_from_small(c & 1023, 5)};
        for (int j = 0; j < 3; j++) { want(same_float(a[j], r[j], 0), "rg11b10f unpack", v); want(HALFOK(h[j], r[j]), "rg11b10f half unpack", v); } }
    for (uint32_t i = 0; i < 2000000; i++) { f3 v = {ref_input(i), ref_input(i * 5 + 1), ref_input(i * 11 + 2)}; h3 h = {half(v.x), half(v.y), half(v.z)};
        want(p_rg11(v) == ref_rg11b10(v.x, v.y, v.z), "rg11b10f pack", i); want(p_rg11h(h) == ref_rg11b10(h.x, h.y, h.z), "rg11b10f half pack", i);
        want(p_e5(v) == ref_rgb9e5(v.x, v.y, v.z), "rgb9e5 pack", i); want(p_e5h(h) == ref_rgb9e5(h.x, h.y, h.z), "rgb9e5 half pack", i);
        uint32_t code = i * 2654435761u; f3 u = u_e5(code); h3 uh = u_e5h(code); float r[3]; ref_from_rgb9e5(code, r);
        for (int j = 0; j < 3; j++) { want(u[j] == r[j], "rgb9e5 unpack", code); want(HALFOK(uh[j], r[j]), "rgb9e5 half unpack", code); } }
    extern float atomics(float *, float, int, float *) __asm__("_w.atomics");
    float cell = 10, expected = 0;
    want(atomics(&cell, 2.5f, 0, &expected) == 10 && cell == 12.5f, "atomic add", 0);
    want(atomics(&cell, 0.5f, 1, &expected) == 12.5f && cell == 12, "atomic sub", 0);
    want(atomics(&cell, 0, 2, &expected) == 12, "atomic load", 0);
    atomics(&cell, 3, 3, &expected); want(cell == 3, "atomic store", 0);
    want(atomics(&cell, 4, 4, &expected) == 3 && cell == 4, "atomic exchange", 0);
    // compare-exchange returns the value found; the caller (metal_atomic) calls it a success when that is what it expected
    want(atomics(&cell, 5, 5, &expected) == 4 && expected == 4 && cell == 4, "atomic compare, other value", 0);
    want(atomics(&cell, 5, 5, &expected) == 4 && cell == 5, "atomic compare, same value", 0);
    // the loop a kernel writes around it, and the one inside add and sub, from zero and from other values: they must end
    cell = 0;
    for (int i = 0; i < 1000; i++) {
        float e = atomics(&cell, 0, 2, &expected), before; int tries = 0;
        if (i & 1) e = -1;                                          // a stale value: one failure first
        do before = e; while (atomics(&cell, before + 0.25f, 5, &e) != before && ++tries < 4);
        want(tries == (i & 1), "atomic compare loop", i);
    }
    want(cell == 250, "atomic compare loop sum", 0);
    cell = 0;
    for (int i = 0; i < 1000; i++) atomics(&cell, 0.5f, 0, &expected);
    want(cell == 500, "atomic add from zero", 0);
    printf("builtins: %ld checks, wrong %ld\n", checks, bad);
    return bad != 0;
}
