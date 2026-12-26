// Features of the Metal 3 programming model that the installed driver reports as missing: does each still work?
//   check <name>        build the pipelines and encode; nothing is sent to the GPU
//   check <name> run    execute on the GPU, compared with the CPU
// names: flags barycentric atomicfloat simd renderdylib
// Sparse heaps are refused by Metal itself on this driver: nothing to probe.
#import <Metal/Metal.h>
enum { N = 4096, SIDE = 64 };
static id<MTLDevice> d;
static void die(NSString *what, NSError *e) { printf("%s: %s\n", what.UTF8String, e.localizedDescription.UTF8String ?: "nil"); exit(1); }
static id<MTLLibrary> lib(NSString *body) {
    MTLCompileOptions *o = [MTLCompileOptions new]; o.languageVersion = MTLLanguageVersion3_0;
    NSError *e = nil; id<MTLLibrary> l = [d newLibraryWithSource:[NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\n%@\n// %u\n", body, arc4random()] options:o error:&e];
    if (!l) die(@"library", e);
    return l;
}
static int finish(id<MTLCommandBuffer> c, BOOL run, const char *name, int (^check)(void)) {
    if (!run) { printf("%-12s pipeline and encoding ok (not executed)\n", name); return 0; }
    [c commit]; [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) die(@(name), c.error);
    int wrong = check(); printf("%-12s wrong %d\n", name, wrong); return wrong != 0;
}
static int compute(const char *name, NSString *source, id<MTLBuffer> a, id<MTLBuffer> b, NSUInteger threads, NSUInteger group, BOOL run, int (^check)(void)) {
    NSError *e = nil; id<MTLComputePipelineState> s = [d newComputePipelineStateWithFunction:[lib(source) newFunctionWithName:@"k"] error:&e];
    if (!s) die(@(name), e);
    id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
    [k setComputePipelineState:s]; [k setBuffer:a offset:0 atIndex:0]; [k setBuffer:b offset:0 atIndex:1];
    [k dispatchThreads:MTLSizeMake(threads, 1, 1) threadsPerThreadgroup:MTLSizeMake(group, 1, 1)]; [k endEncoding];
    return finish(c, run, name, check);
}
// add and sub under contention, compare-exchange as a loop under contention, and exchange, store and load alone
static int atomicFloat(BOOL run) {
    id<MTLBuffer> sums = [d newBufferWithLength:64 * 4 options:0], seen = [d newBufferWithLength:N * 4 options:0];
    ((float *)sums.contents)[48] = 7;
    return compute("atomicfloat", @"kernel void k(device atomic_float *s [[buffer(0)]], device float *o [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
        "    float v = float(i % 7) + 0.25f; atomic_fetch_add_explicit(&s[i % 16], v, memory_order_relaxed); atomic_fetch_sub_explicit(&s[16 + i % 16], v, memory_order_relaxed);\n"
        "    float e = atomic_load_explicit(&s[32 + i % 16], memory_order_relaxed);\n"
        "    uint tries = 0; while (!atomic_compare_exchange_weak_explicit(&s[32 + i % 16], &e, e + v, memory_order_relaxed, memory_order_relaxed) && ++tries < 100000) {}\n"   // bounded: a fault must show as a wrong sum, not a hang
        
        "    if (i == 0) { float old = atomic_exchange_explicit(&s[48], 3.5f, memory_order_relaxed); atomic_store_explicit(&s[49], old + 1, memory_order_relaxed); o[0] = atomic_load_explicit(&s[49], memory_order_relaxed); } }",
        sums, seen, N, 64, run, ^int {
            float want[16] = {0}; for (int i = 0; i < N; i++) want[i % 16] += (float)(i % 7) + 0.25f;
            const float *s = sums.contents; int wrong = 0;
            for (int i = 0; i < 16; i++) wrong += (s[i] != want[i]) + (s[16 + i] != -want[i]) + (s[32 + i] != want[i]);
            return wrong + (s[48] != 3.5f) + (s[49] != 8) + (*(float *)seen.contents != 8);
        });
}
static int simd(BOOL run) {
    id<MTLBuffer> out = [d newBufferWithLength:N * 16 options:0], unused = [d newBufferWithLength:4 options:0];
    return compute("simd", @"kernel void k(device uint4 *o [[buffer(0)]], uint i [[thread_position_in_grid]], uint lane [[thread_index_in_simdgroup]], uint width [[threads_per_simdgroup]]) {"
        "o[i] = uint4(simd_sum(1u), width, simd_prefix_exclusive_sum(1u) == lane, simd_max(lane) + 1); }", out, unused, N, 64, run, ^int {
            const uint32_t *v = out.contents; int wrong = 0;
            for (int i = 0; i < N; i++) wrong += v[4 * i] != v[4 * i + 1] || v[4 * i + 2] != 1 || v[4 * i + 3] != v[4 * i + 1];
            return wrong;
        });
}
static int barycentric(BOOL run) {
    id<MTLLibrary> l = lib(@"struct O { float4 p [[position]]; };\n"
        "vertex O v(uint i [[vertex_id]], constant float *w [[buffer(0)]]) { O o; float2 p = float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1); o.p = float4(p * w[i], 0, w[i]); return o; }\n"
        "fragment float4 f(float3 b [[barycentric_coord]]) { return float4(b, 1); }");
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new]; p.vertexFunction = [l newFunctionWithName:@"v"]; p.fragmentFunction = [l newFunctionWithName:@"f"];
    p.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA32Float;
    NSError *e = nil; id<MTLRenderPipelineState> s = [d newRenderPipelineStateWithDescriptor:p error:&e]; if (!s) die(@"barycentric", e);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:SIDE height:SIDE mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget; td.storageMode = MTLStorageModeShared; id<MTLTexture> t = [d newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor]; pass.colorAttachments[0].texture = t; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLRenderCommandEncoder> x = [c renderCommandEncoderWithDescriptor:pass];
    static const float w[3] = {1, 2, 4};
    [x setRenderPipelineState:s]; [x setVertexBytes:w length:sizeof w atIndex:0]; [x drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [x endEncoding];
    return finish(c, run, "barycentric", ^int {
        static float px[SIDE * SIDE * 4]; [t getBytes:px bytesPerRow:SIDE * 16 fromRegion:MTLRegionMake2D(0, 0, SIDE, SIDE) mipmapLevel:0];
        int wrong = 0;
        for (int y = 0; y < SIDE; y++) for (int i = 0; i < SIDE; i++) {
            float l1 = (i + 0.5f) / SIDE / 2, l2 = (1 - (y + 0.5f) / SIDE) / 2, q0 = (1 - l1 - l2) / w[0], q1 = l1 / w[1], q2 = l2 / w[2], q = q0 + q1 + q2;
            const float *g = px + (y * SIDE + i) * 4;
            if (fabsf(g[0] - q0 / q) > 0.002f || fabsf(g[1] - q1 / q) > 0.002f || fabsf(g[2] - q2 / q) > 0.002f) if (!wrong++) printf("barycentric first wrong %d,%d: %f %f %f, wanted %f %f %f\n", i, y, g[0], g[1], g[2], q0 / q, q1 / q, q2 / q);
        }
        return wrong;
    });
}
// a dynamic library called from a vertex and a fragment shader
static int renderDylib(BOOL run) {
    MTLCompileOptions *o = [MTLCompileOptions new]; o.libraryType = MTLLibraryTypeDynamic; o.installName = [NSString stringWithFormat:@"@executable_path/r%u.metallib", arc4random()];
    NSError *e = nil; id<MTLLibrary> dl = [d newLibraryWithSource:@"int scaled(int x) { return x * 7 + 3; }" options:o error:&e]; if (!dl) die(@"dylib", e);
    id<MTLDynamicLibrary> y = [d newDynamicLibrary:dl error:&e]; if (!y) die(@"dylib", e);
    o = [MTLCompileOptions new]; o.libraries = @[y];
    id<MTLLibrary> l = [d newLibraryWithSource:@"int scaled(int);\nstruct O { float4 p [[position]]; int a [[flat]]; };\n"
        "vertex O v(uint i [[vertex_id]]) { O o; o.p = float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); o.a = scaled(5); return o; }\nfragment int f(O o [[stage_in]]) { return scaled(int(o.p.x)) * 100 + o.a; }" options:o error:&e];
    if (!l) die(@"program", e);
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new]; p.vertexFunction = [l newFunctionWithName:@"v"]; p.fragmentFunction = [l newFunctionWithName:@"f"];
    p.colorAttachments[0].pixelFormat = MTLPixelFormatR32Sint;
    id<MTLRenderPipelineState> s = [d newRenderPipelineStateWithDescriptor:p error:&e]; if (!s) die(@"renderdylib", e);
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Sint width:SIDE height:1 mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget; td.storageMode = MTLStorageModeShared; id<MTLTexture> t = [d newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor]; pass.colorAttachments[0].texture = t; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLRenderCommandEncoder> x = [c renderCommandEncoderWithDescriptor:pass];
    [x setRenderPipelineState:s]; [x drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [x endEncoding];
    return finish(c, run, "renderdylib", ^int {
        int px[SIDE]; [t getBytes:px bytesPerRow:SIDE * 4 fromRegion:MTLRegionMake2D(0, 0, SIDE, 1) mipmapLevel:0];
        int wrong = 0; for (int i = 0; i < SIDE; i++) wrong += px[i] != (i * 7 + 3) * 100 + 38;
        return wrong;
    });
}
int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        d = MTLCreateSystemDefaultDevice();
        NSString *name = argc > 1 ? @(argv[1]) : @"flags"; BOOL run = argc > 2 && !strcmp(argv[2], "run");
        if ([name isEqualToString:@"atomicfloat"]) return atomicFloat(run);
        if ([name isEqualToString:@"simd"]) return simd(run);
        if ([name isEqualToString:@"barycentric"]) return barycentric(run);
        if ([name isEqualToString:@"renderdylib"]) return renderDylib(run);
        printf("metal3 family %d, raytracing %d, function pointers %d, dynamic libraries %d, render dynamic libraries %d, barycentric %d\n",
            [d supportsFamily:MTLGPUFamilyMetal3], d.supportsRaytracing, d.supportsFunctionPointers, d.supportsDynamicLibraries, d.supportsRenderDynamicLibraries, d.supportsShaderBarycentricCoordinates);
        return 0;
    }
}
