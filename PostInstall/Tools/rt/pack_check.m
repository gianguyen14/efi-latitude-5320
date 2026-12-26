// The packed pixel types the Xe compiler cannot convert by itself: one kernel per type that unpacks given codes and
// packs given floats. Without "run" it only compiles. Every pipeline is made in a fresh copy of this program, since
// one failed compile makes the following ones fail too. Run: sh pack.sh [run]
#import <Metal/Metal.h>
#include <string.h>
#include "builtins_ref.h"
typedef struct { const char *type; int channels, bits, bytes, kind; } Pixel;     // kind: 0 unorm, 1 snorm, 2 rg11b10f, 3 rgb9e5
static const Pixel pixels[] = {
    {"r8unorm<float>", 1, 8, 1, 0}, {"r8unorm<half>", 1, 8, 1, 0}, {"r8snorm<float>", 1, 8, 1, 1}, {"r8snorm<half>", 1, 8, 1, 1},
    {"rg8unorm<float2>", 2, 8, 2, 0}, {"rg8unorm<half2>", 2, 8, 2, 0}, {"rg8snorm<float2>", 2, 8, 2, 1}, {"rg8snorm<half2>", 2, 8, 2, 1},
    {"r16unorm<float>", 1, 16, 2, 0}, {"r16snorm<float>", 1, 16, 2, 1}, {"rgba16unorm<float4>", 4, 16, 8, 0}, {"rgba16snorm<float4>", 4, 16, 8, 1},
    {"rg11b10f<float3>", 3, 0, 4, 2}, {"rg11b10f<half3>", 3, 0, 4, 2}, {"rgb9e5<float3>", 3, 0, 4, 3}, {"rgb9e5<half3>", 3, 0, 4, 3}};
enum { N = 65536 };
static const char *SWIZZLE[] = {"", "x", "xy", "xyz", "xyzw"};
static NSString *source(Pixel p) {
    NSString *v = [NSString stringWithFormat:@"v[i].%s", SWIZZLE[p.channels]];
    NSString *half = strstr(p.type, "half") ? [NSString stringWithFormat:@"half%s", p.channels > 1 ? [@(p.channels) stringValue].UTF8String : ""] : nil;
    if (half) v = [NSString stringWithFormat:@"%@(%@)", half, v];
    NSString *r = p.channels == 4 ? @"float4(in[i])" : p.channels == 3 ? @"float4(float3(in[i]), 0)" : p.channels == 2 ? @"float4(float2(in[i]), 0, 0)" : @"float4(float(in[i]), 0, 0, 0)";
    return [NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\nkernel void k(const device %s *in [[buffer(0)]], device %s *out [[buffer(1)]], "
            "const device float4 *v [[buffer(2)]], device float4 *f [[buffer(3)]], uint i [[thread_position_in_grid]]) { f[i] = %@; out[i] = %@; }", p.type, p.type, r, v];
}
static int one(int n, BOOL run) {
    Pixel p = pixels[n]; NSError *e = nil;
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    id<MTLLibrary> l = [d newLibraryWithSource:source(p) options:nil error:&e];
    id<MTLComputePipelineState> s = l ? [d newComputePipelineStateWithFunction:[l newFunctionWithName:@"k"] error:&e] : nil;
    if (!s) { printf("%s: FAILED to compile: %s\n", p.type, e.localizedDescription.UTF8String); return 1; }
    if (!run) { printf("%s: compiled\n", p.type); return 0; }
    id<MTLBuffer> in = [d newBufferWithLength:N * p.bytes options:0], out = [d newBufferWithLength:N * p.bytes options:0];
    id<MTLBuffer> v = [d newBufferWithLength:N * 16 options:0], f = [d newBufferWithLength:N * 16 options:0];
    uint8_t *codes = in.contents; float *vs = v.contents;
    for (uint32_t i = 0; i < N; i++) {
        uint64_t c = p.bytes == 1 ? i & 255 : p.bytes == 2 ? i : p.bytes == 4 ? i * 2654435761u : (uint64_t)i | (uint64_t)(65535 - i) << 16 | (uint64_t)(i * 7 & 65535) << 32 | (uint64_t)(i ^ 0x1234) << 48;
        memcpy(codes + i * p.bytes, &c, p.bytes);
        for (int j = 0; j < 4; j++) vs[i * 4 + j] = ref_input(i * (2 * j + 1) + j);
    }
    id<MTLCommandBuffer> cb = [[d newCommandQueue] commandBuffer]; id<MTLComputeCommandEncoder> x = [cb computeCommandEncoder];
    [x setComputePipelineState:s]; NSUInteger k = 0; for (id<MTLBuffer> b in @[in, out, v, f]) [x setBuffer:b offset:0 atIndex:k++];
    [x dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(s.threadExecutionWidth, 1, 1)];
    [x endEncoding]; [cb commit]; [cb waitUntilCompleted];
    if (cb.status != MTLCommandBufferStatusCompleted) { printf("%s: GPU error: %s\n", p.type, cb.error.localizedDescription.UTF8String); return 1; }
    // With fast math (the default) the compiler may keep a half at float precision, dropping a float -> half -> float
    // round trip. For the half types either exact result is right; "wide" counts the ones kept at float precision.
    BOOL half = strstr(p.type, "half") != NULL; long wrong = 0, wide = 0;
    for (uint32_t i = 0; i < N; i++) {
        uint64_t c = 0, got = 0, want = 0; memcpy(&c, codes + i * p.bytes, p.bytes); memcpy(&got, (uint8_t *)out.contents + i * p.bytes, p.bytes);
        float u[4] = {0}; uint64_t full = 0;
        float in3[4]; for (int j = 0; j < 4; j++) { float t = vs[i * 4 + j]; in3[j] = half ? (float)(_Float16)t : t; }
        const float *t = vs + i * 4;
        if (p.kind == 2) { u[0] = ref_from_small(c & 2047, 6); u[1] = ref_from_small((c >> 11) & 2047, 6); u[2] = ref_from_small(c >> 22, 5); want = ref_rg11b10(in3[0], in3[1], in3[2]); full = ref_rg11b10(t[0], t[1], t[2]); }
        else if (p.kind == 3) { ref_from_rgb9e5((uint32_t)c, u); want = ref_rgb9e5(in3[0], in3[1], in3[2]); full = ref_rgb9e5(t[0], t[1], t[2]); }
        else for (int j = 0; j < p.channels; j++) {
            uint32_t part = (c >> (p.bits * j)) & ((1u << p.bits) - 1);
            u[j] = p.kind ? ref_from_snorm(part, p.bits) : ref_from_unorm(part, p.bits);
            want |= (uint64_t)(p.kind ? ref_snorm(in3[j], p.bits) : ref_unorm(in3[j], p.bits)) << (p.bits * j);
            full |= (uint64_t)(p.kind ? ref_snorm(t[j], p.bits) : ref_unorm(t[j], p.bits)) << (p.bits * j);
        }
        int ok = got == want || (half && got == full), kept = half && got != want && got == full;
        for (int j = 0; j < p.channels; j++) {
            float a = ((float *)f.contents)[i * 4 + j], b = half ? (float)(_Float16)u[j] : u[j];
            if (same_float(a, b, 3e-7f) || (fabsf(b) < 0x1p-14f && half && a == 0)) continue;   // half denormals may flush
            if (half && same_float(a, u[j], 3e-7f)) kept = 1; else ok = 0;
        }
        wide += ok && kept;
        if (!ok && wrong++ < 3) printf("  %s at %u: code %llx -> %g, in %g -> %llx want %llx\n", p.type, i, c, ((float *)f.contents)[i * 4], in3[0], got, want);
    }
    printf("%s: values %d, wrong %ld", p.type, N, wrong); if (half) printf(" (wide %ld)", wide); printf("\n");
    return wrong != 0;
}
int main(int argc, char **argv) { @autoreleasepool {
    BOOL run = argc > 1 && !strcmp(argv[1], "run"), single = argc > 2;
    if (single) return one(atoi(argv[2]), run);
    for (int n = 0; n < (int)(sizeof pixels / sizeof *pixels); n++) {
        NSTask *t = [NSTask new]; t.executableURL = [NSURL fileURLWithPath:@(argv[0])]; t.arguments = @[run ? @"run" : @"compile", @(n).stringValue];
        fflush(stdout); [t launchAndReturnError:nil]; [t waitUntilExit];
        if (t.terminationStatus) { printf("stopping\n"); return 1; }
    }
    return 0;
}}
