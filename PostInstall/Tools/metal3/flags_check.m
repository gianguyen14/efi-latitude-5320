// Metal 3 features the Tiger Lake driver reports as missing, or reports and does not deliver.
//   check            build the pipelines and encode; nothing is sent to the GPU
//   check run        execute int64 and pull-model interpolation on the GPU, compared with values computed on the CPU
//   check dylib      try to build a dynamic library (compile only; run it in its own process)
#import <Metal/Metal.h>

static NSString *const SOURCE = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"constant uint OUTPUTS = 12;\n"
"kernel void wide(device const long *in [[buffer(0)]], device ulong *out [[buffer(1)]], uint i [[thread_position_in_grid]]) {\n"
"    long a = in[2 * i], b = in[2 * i + 1]; ulong ua = a, ub = b; device ulong *o = out + i * OUTPUTS;\n"
"    o[0] = ua + ub; o[1] = ua - ub; o[2] = ua * ub; o[3] = a / b; o[4] = a % b; o[5] = ua / ub; o[6] = ua % ub;\n"
"    o[7] = a >> (ub & 63); o[8] = ua << (ub & 63); o[9] = (a < b) | (ua < ub) << 1 | ulong(clz(ua)) << 8 | ulong(popcount(ua)) << 16;\n"
"    o[10] = as_type<uint>(float(a)); o[11] = long(float(a >> 2));\n"
"}\n"
"struct O { float4 p [[position]]; float2 at; };\n"
"vertex O big(uint i [[vertex_id]], constant float *w [[buffer(0)]]) { O o; float2 p = float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1); o.p = float4(p * w[i], 0, w[i]); o.at = float2(p.x + 1, 1 - p.y) * 8; return o; }\n"
"struct I { float4 p [[position]]; interpolant<float2, interpolation::perspective> at; };\n"
"struct C { float4 a [[color(0)]]; float4 b [[color(1)]]; };\n"
"fragment C pull(I in [[stage_in]], constant float2 &offset [[buffer(0)]], constant uint &sample [[buffer(1)]]) {\n"
"    C c; c.a = float4(in.at.interpolate_at_offset(offset), in.at.interpolate_at_center());\n"
"    c.b = float4(in.at.interpolate_at_sample(sample), in.at.interpolate_at_centroid()); return c;\n"
"}\n";

enum { N = 4096, OUTPUTS = 12, SIDE = 16 };

static void reference(int64_t a, int64_t b, uint64_t o[OUTPUTS]) {
    uint64_t ua = a, ub = b; union { float f; uint32_t u; } f = {(float)a};
    o[0] = ua + ub; o[1] = ua - ub; o[2] = ua * ub; o[3] = a / b; o[4] = a % b; o[5] = ua / ub; o[6] = ua % ub;
    o[7] = a >> (ub & 63); o[8] = ua << (ub & 63);
    o[9] = (a < b) | (uint64_t)(ua < ub) << 1 | (uint64_t)(ua ? __builtin_clzll(ua) : 64) << 8 | (uint64_t)__builtin_popcountll(ua) << 16;
    o[10] = f.u; o[11] = (int64_t)(float)(a >> 2);
}
static BOOL finish(id<MTLCommandBuffer> c, BOOL run, const char *name) {
    if (!run) { printf("%-6s pipeline and encoding ok (not executed)\n", name); return NO; }
    [c commit]; [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) { printf("%-6s GPU: %s\n", name, c.error.localizedDescription.UTF8String); exit(1); }
    return YES;
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        BOOL run = argc > 1 && !strcmp(argv[1], "run");
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        NSError *e = nil;
        if (argc > 1 && !strcmp(argv[1], "dylib")) {
            MTLCompileOptions *o = [MTLCompileOptions new]; o.libraryType = MTLLibraryTypeDynamic; o.installName = @"@executable_path/probe.metallib";
            id<MTLLibrary> l = [d newLibraryWithSource:[NSString stringWithFormat:@"int twice(int x) { return 2 * x + %u; }", arc4random()] options:o error:&e];
            id y = l ? [d newDynamicLibrary:l error:&e] : nil;
            printf("dylib  reported %d, built %d%s%s\n", d.supportsDynamicLibraries, y != nil, y ? "" : ": ", y ? "" : e.localizedDescription.UTF8String);
            return 0;
        }
        id<MTLLibrary> l = [d newLibraryWithSource:SOURCE options:nil error:&e];
        if (!l) { printf("library: %s\n", e.localizedDescription.UTF8String); return 1; }
        id<MTLCommandQueue> q = [d newCommandQueue];
        int bad = 0;
        printf("reported: int64 %d, pull-model interpolation %d\n", [[(id)d valueForKey:@"supportsInt64"] boolValue], d.supportsPullModelInterpolation);

        id<MTLComputePipelineState> wide = [d newComputePipelineStateWithFunction:[l newFunctionWithName:@"wide"] error:&e];
        if (!wide) { printf("int64  pipeline: %s\n", e.localizedDescription.UTF8String); return 1; }
        id<MTLBuffer> in = [d newBufferWithLength:N * 16 options:0], out = [d newBufferWithLength:N * OUTPUTS * 8 options:0];
        int64_t *v = in.contents;
        const int64_t edge[] = {0, 1, -1, 2, 63, 0x7fffffff, 0x80000000LL, 0xffffffffLL, 0x100000000LL, INT64_MAX, INT64_MIN, 0x0123456789abcdefLL, -1000000007LL};
        const int edges = sizeof edge / sizeof *edge;
        srandom(1);
        for (int i = 0; i < N; i++) {
            uint64_t a = (uint64_t)random() << 40 ^ (uint64_t)random() << 20 ^ random(), b = (uint64_t)random() << 40 ^ (uint64_t)random() << 20 ^ random();
            if (i < edges * edges) { a = edge[i / edges]; b = edge[i % edges]; } else b = (int64_t)b >> (random() % 64);
            if (b == 0 || (a == (uint64_t)INT64_MIN && b == (uint64_t)-1)) b = 7;      // undefined in both languages
            v[2 * i] = a; v[2 * i + 1] = b;
        }
        id<MTLCommandBuffer> c = [q commandBuffer];
        id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
        [k setComputePipelineState:wide]; [k setBuffer:in offset:0 atIndex:0]; [k setBuffer:out offset:0 atIndex:1];
        [k dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)]; [k endEncoding];
        if (finish(c, run, "int64")) {
            const char *names[OUTPUTS] = {"add", "sub", "mul", "sdiv", "srem", "udiv", "urem", "ashr", "shl", "compare/clz/popcount", "to float", "from float"};
            int wrong[OUTPUTS] = {0}, total = 0;
            for (int i = 0; i < N; i++) {
                uint64_t want[OUTPUTS]; reference(v[2 * i], v[2 * i + 1], want);
                const uint64_t *got = (uint64_t *)out.contents + i * OUTPUTS;
                for (int j = 0; j < OUTPUTS; j++) if (got[j] != want[j]) {
                    if (!wrong[j]++) printf("int64  first wrong %s: a %lld b %lld got %llx wanted %llx\n", names[j], v[2 * i], v[2 * i + 1], got[j], want[j]);
                    total++;
                }
            }
            for (int j = 0; j < OUTPUTS; j++) if (wrong[j]) printf("int64  %s: %d of %d wrong\n", names[j], wrong[j], N);
            printf("int64  %d values, wrong %d\n", N * OUTPUTS, total); bad += total != 0;
        }

        MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
        p.vertexFunction = [l newFunctionWithName:@"big"]; p.fragmentFunction = [l newFunctionWithName:@"pull"]; p.rasterSampleCount = 4;
        p.colorAttachments[0].pixelFormat = p.colorAttachments[1].pixelFormat = MTLPixelFormatRGBA16Float;
        id<MTLRenderPipelineState> r = [d newRenderPipelineStateWithDescriptor:p error:&e];
        if (!r) { printf("pull   pipeline: %s\n", e.localizedDescription.UTF8String); return 1; }
        MTLSamplePosition at[4]; [d getDefaultSamplePositions:at count:4];
        const float offsets[4][2] = {{0.25, 0.75}, {0, 0}, {0.9375, 0.5}, {0.5, 0.0625}};
        for (int n = 0; n < 8; n++) @autoreleasepool {                  // second round with different w per vertex
            const float flat[3] = {1, 1, 1}, deep[3] = {1, 2, 4}, *w = n < 4 ? flat : deep;
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            id<MTLBuffer> back[2];
            id<MTLTexture> resolved[2];
            for (int t = 0; t < 2; t++) {
                MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:SIDE height:SIDE mipmapped:NO];
                td.usage = MTLTextureUsageRenderTarget; td.storageMode = MTLStorageModePrivate;
                resolved[t] = [d newTextureWithDescriptor:td]; td.textureType = MTLTextureType2DMultisample; td.sampleCount = 4;
                pass.colorAttachments[t].texture = [d newTextureWithDescriptor:td]; pass.colorAttachments[t].resolveTexture = resolved[t];
                pass.colorAttachments[t].loadAction = MTLLoadActionClear; pass.colorAttachments[t].storeAction = MTLStoreActionMultisampleResolve;
                back[t] = [d newBufferWithLength:SIDE * SIDE * 8 options:0];
            }
            uint32_t sample = n % 4;
            c = [q commandBuffer];
            id<MTLRenderCommandEncoder> enc = [c renderCommandEncoderWithDescriptor:pass];
            [enc setRenderPipelineState:r]; [enc setVertexBytes:w length:12 atIndex:0]; [enc setFragmentBytes:offsets[n % 4] length:8 atIndex:0]; [enc setFragmentBytes:&sample length:4 atIndex:1];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [enc endEncoding];
            id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
            for (int t = 0; t < 2; t++) [b copyFromTexture:resolved[t] sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(SIDE, SIDE, 1) toBuffer:back[t] destinationOffset:0 destinationBytesPerRow:SIDE * 8 destinationBytesPerImage:SIDE * SIDE * 8];
            [b endEncoding];
            if (!finish(c, run, "pull")) break;
            const char *names[4] = {"at_offset", "at_center", "at_sample", "at_centroid"};
            for (int m = 0; m < 4; m++) {
                int wrong = 0; float ox = m == 0 ? offsets[n % 4][0] : m == 2 ? at[n % 4].x : 0.5f, oy = m == 0 ? offsets[n % 4][1] : m == 2 ? at[n % 4].y : 0.5f;
                for (int y = 0; y < SIDE; y++) for (int x = 0; x < SIDE; x++) {
                    const __fp16 *got = (const __fp16 *)back[m / 2].contents + (y * SIDE + x) * 4 + (m % 2) * 2;
                    // perspective-correct value at that point of the screen, from the barycentrics of the covering triangle
                    float l1 = (x + ox) / 8 / 4, l2 = (2 - (y + oy) / 8) / 4, q0 = (1 - l1 - l2) / w[0], q1 = l1 / w[1], q2 = l2 / w[2], sum = q0 + q1 + q2;
                    float wantX = (q1 * 32) / sum, wantY = (q0 * 16 + q1 * 16 + q2 * -16) / sum;
                    if (fabsf(got[0] - wantX) > 0.03f || fabsf(got[1] - wantY) > 0.03f) if (!wrong++) printf("pull   %s first wrong at %d,%d: %.4f %.4f, wanted %.4f %.4f\n", names[m], x, y, (float)got[0], (float)got[1], wantX, wantY);
                }
                printf("pull   %-11s %s (offset %.4f %.4f): pixels %d, wrong %d\n", names[m], n < 4 ? "flat" : "deep", ox, oy, SIDE * SIDE, wrong); bad += wrong != 0;
            }
        }
        return bad != 0;
    }
}
