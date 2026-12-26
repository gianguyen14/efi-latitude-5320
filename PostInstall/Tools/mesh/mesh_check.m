// Emulated mesh shaders: draw known pictures and compare pixels.
//   check            build pipelines and encode; nothing is sent to the GPU
//   check run <case> [times] encode one case and execute it on the GPU, stopping at the first wrong picture
#import <Metal/Metal.h>

static NSString *const SOURCE = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"struct V { float4 p [[position]]; float4 c; };\n"
"static void rect(thread V *v, float2 a, float2 b, float4 c) {\n"
"    float2 p[4] = {a, float2(b.x, a.y), float2(a.x, b.y), b};\n"
"    for (uint i = 0; i < 4; i++) { v[i].p = float4(p[i], 0, 1); v[i].c = c; }\n"
"}\n"
"using Mesh = metal::mesh<V, void, 4, 2, topology::triangle>;\n"
"static void emit(Mesh out, thread V *v) {\n"
"    volatile uint fresh = SALT; if (fresh == 0) return;\n"       // never true; keeps pipelines out of Metal's cache
"    const uchar x[6] = {0, 1, 2, 2, 1, 3};\n"
"    out.set_primitive_count(2);\n"
"    for (uint i = 0; i < 4; i++) out.set_vertex(i, v[i]);\n"
"    for (uint i = 0; i < 6; i++) out.set_index(i, x[i]);\n"
"}\n"
"[[mesh]] void full(Mesh out, constant float4 &c [[buffer(0)]]) { V v[4]; rect(v, -1, 1, c); emit(out, v); }\n"
// 8x8 threadgroups, one cell each, colours from a buffer
"[[mesh]] void cells(Mesh out, device const float4 *table [[buffer(1)]], uint3 g [[threadgroup_position_in_grid]], uint3 t [[thread_position_in_threadgroup]]) {\n"
"    if (any(t != 0)) return;\n"
"    V v[4]; float2 a = float2(g.xy) / 4 - 1; rect(v, a, a + 0.25, table[g.y * 8 + g.x]); emit(out, v);\n"
"}\n"
"struct P { float4 c; uint row; };\n"
"[[object]] void spread(object_data P &p [[payload]], mesh_grid_properties m, constant float4 &c [[buffer(0)]], uint3 g [[threadgroup_position_in_grid]]) {\n"
"    p.c = c; p.row = g.x; m.set_threadgroups_per_grid(uint3(4, 1, 1));\n"
"}\n"
// column = mesh threadgroup, row = object threadgroup
"[[mesh]] void strip(Mesh out, const object_data P &p [[payload]], uint3 g [[threadgroup_position_in_grid]], uint3 t [[thread_position_in_threadgroup]]) {\n"
"    if (any(t != 0)) return;\n"
"    V v[4]; float2 a = float2(float(g.x) / 2 - 1, float(p.row) / 2 - 1);\n"
"    rect(v, a, a + 0.5, float4(p.c.x, float(g.x) / 4, float(p.row) / 4, 1)); emit(out, v);\n"
"}\n"
// 64x64 threadgroups, one pixel each
"[[mesh]] void dots(Mesh out, uint3 g [[threadgroup_position_in_grid]], uint3 t [[thread_position_in_threadgroup]]) {\n"
"    if (any(t != 0)) return;\n"
"    V v[4]; float2 a = float2(g.xy) / 32 - 1; rect(v, a, a + 1.0 / 32, float4(g.x * 4 / 255.0, g.y * 4 / 255.0, 0.5, 1)); emit(out, v);\n"
"}\n"
// an ordinary vertex shader, for a draw after a mesh draw in the same encoder
"vertex V plain(constant float2 *p [[buffer(0)]], uint i [[vertex_id]]) { V v; v.p = float4(p[i], 0, 1); v.c = float4(0, 1, 0, 1); return v; }\n"
"fragment float4 flat(V in [[stage_in]]) { return in.c; }\n"
// 8x8 threadgroups: two separate horizontal lines per cell, in pixel rows 1 and 5 from the cell's bottom
"using Lines = metal::mesh<V, void, 4, 2, topology::line>;\n"
"[[mesh]] void wires(Lines out, device const float4 *table [[buffer(1)]], uint3 g [[threadgroup_position_in_grid]], uint3 t [[thread_position_in_threadgroup]]) {\n"
"    if (any(t != 0)) return;\n"
"    volatile uint fresh = SALT; if (fresh == 0) return;\n"
"    out.set_primitive_count(2);\n"
"    for (uint i = 0; i < 4; i++) { V v; float2 at = float2(g.xy * 8) + float2((i & 1) ? 7.25 : 1.25, (i & 2) ? 5.5 : 1.5); v.p = float4(at / 32 - 1, 0, 1); v.c = table[g.y * 8 + g.x]; out.set_vertex(i, v); out.set_index(i, i); }\n"
"}\n"
// 8x8 threadgroups: one point of size 4 in the middle of each cell
"struct D { float4 p [[position]]; float4 c; float s [[point_size]]; };\n"
"using Points = metal::mesh<D, void, 1, 1, topology::point>;\n"
"[[mesh]] void pins(Points out, device const float4 *table [[buffer(1)]], uint3 g [[threadgroup_position_in_grid]], uint3 t [[thread_position_in_threadgroup]]) {\n"
"    if (any(t != 0)) return;\n"
"    volatile uint fresh = SALT; if (fresh == 0) return;\n"
"    D v; v.p = float4((float2(g.xy * 8) + 4) / 32 - 1, 0, 1); v.c = table[g.y * 8 + g.x]; v.s = 4;\n"
"    out.set_primitive_count(1); out.set_vertex(0, v); out.set_index(0, 0);\n"
"}\n";

// how the draw is made: threadgroups, threads, indirect, bindings through the array calls, or followed by an ordinary draw
typedef enum { GROUPS, THREADS, INDIRECT, ARRAYS, MIXED } How;
typedef enum { RED, CELLS, ONE_ROW, FOUR_ROWS, NOTHING, DOTS, HALF, LINES, POINTS } Picture;
typedef struct { const char *name; NSString *object, *mesh; MTLSize grid; How how; Picture picture; } Case;
static const int SIDE = 64;
static const uint8_t CLEAR[4] = {10, 20, 200, 255};

// the colour pixel (x, y) must have; y counts from the top
static void expected(Picture i, MTLSize grid, int x, int y, uint8_t out[4]) {
    int up = SIDE - 1 - y;
    memcpy(out, CLEAR, 4);
    if (i == RED) { uint8_t c[4] = {255, 51, 102, 255}; memcpy(out, c, 4); }
    if (i == CELLS || i == HALF) { int gx = x / 8, gy = up / 8; uint8_t c[4] = {gx * 32, gy * 32, (gx + gy) * 16, 255}; memcpy(out, c, 4); }
    if (i == HALF && x < SIDE / 2) { uint8_t c[4] = {0, 255, 0, 255}; memcpy(out, c, 4); }
    if (i == DOTS && x < grid.width && up < grid.height) { uint8_t c[4] = {x * 4, up * 4, 128, 255}; memcpy(out, c, 4); }
    if (i == LINES || i == POINTS) {
        int cx = x % 8, cy = up % 8, gx = x / 8, gy = up / 8; uint8_t c[4] = {gx * 32, gy * 32, (gx + gy) * 16, 255};
        if (i == LINES ? (cy == 1 || cy == 5) && cx >= 1 && cx <= 6 : cx >= 2 && cx <= 5 && cy >= 2 && cy <= 5) memcpy(out, c, 4);
    }
    if (i == ONE_ROW || i == FOUR_ROWS) {
        int column = x / 16, row = up / 16, rows = i == ONE_ROW ? 1 : 4;
        if (row < rows) { uint8_t c[4] = {255, column * 64, row * 64, 255}; memcpy(out, c, 4); }
    }
}

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        const char *only = argc > 2 && !strcmp(argv[1], "run") ? argv[2] : NULL;
        Case cases[] = {{"full", nil, @"full", {1, 1, 1}, GROUPS, RED}, {"cells", nil, @"cells", {8, 8, 1}, GROUPS, CELLS},
            {"object", @"spread", @"strip", {1, 1, 1}, GROUPS, ONE_ROW}, {"objects", @"spread", @"strip", {4, 1, 1}, GROUPS, FOUR_ROWS},
            {"threads", nil, @"cells", {251, 8, 1}, THREADS, CELLS}, {"indirect", nil, @"cells", {8, 8, 1}, INDIRECT, CELLS},
            {"indirectobject", @"spread", @"strip", {4, 1, 1}, INDIRECT, FOUR_ROWS}, {"toomany", nil, @"cells", {100, 100, 1}, INDIRECT, NOTHING},
            {"arrays", nil, @"cells", {8, 8, 1}, ARRAYS, CELLS}, {"mixed", nil, @"cells", {8, 8, 1}, MIXED, HALF},
            {"large", nil, @"dots", {64, 64, 1}, GROUPS, DOTS},
            {"full1024", nil, @"dots", {32, 32, 1}, GROUPS, DOTS}, {"odd", nil, @"dots", {50, 60, 1}, GROUPS, DOTS},
            {"lines", nil, @"wires", {8, 8, 1}, GROUPS, LINES}, {"points", nil, @"pins", {8, 8, 1}, GROUPS, POINTS}};
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        NSError *e = nil;
        NSString *source = [NSString stringWithFormat:@"#define SALT %uu\n%@", arc4random() | 1, SOURCE];
        id<MTLLibrary> l = [d newLibraryWithSource:source options:nil error:&e];
        if (!l) { printf("library: %s\n", e.localizedDescription.UTF8String); return 1; }
        id<MTLCommandQueue> q = [d newCommandQueue];
        int bad = 0, seen = 0;
        for (int i = 0; i < sizeof cases / sizeof *cases; i++) {
            if (only && strcmp(only, cases[i].name)) continue;
            seen++;
            int times = only && argc > 3 ? atoi(argv[3]) : 1, before = bad;
            for (int again = 0; again < times && bad == before; again++) @autoreleasepool {
            MTLMeshRenderPipelineDescriptor *p = [MTLMeshRenderPipelineDescriptor new];
            if (cases[i].object) { p.objectFunction = [l newFunctionWithName:cases[i].object]; p.payloadMemoryLength = 32; }
            p.meshFunction = [l newFunctionWithName:cases[i].mesh]; p.fragmentFunction = [l newFunctionWithName:@"flat"];
            p.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            id<MTLRenderPipelineState> s = [d newRenderPipelineStateWithMeshDescriptor:p options:0 reflection:nil error:&e];
            if (!s) { printf("%-8s pipeline: %s\n", cases[i].name, e.localizedDescription.UTF8String); bad++; continue; }
            MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:SIDE height:SIDE mipmapped:NO];
            t.usage = MTLTextureUsageRenderTarget; t.storageMode = MTLStorageModePrivate;
            id<MTLTexture> target = [d newTextureWithDescriptor:t];
            id<MTLBuffer> pixels = [d newBufferWithLength:SIDE * SIDE * 4 options:MTLResourceStorageModeShared];
            float colour[4] = {1, 0.2, 0.4, 1}, table[64][4];
            for (int k = 0; k < 64; k++) { int gx = k % 8, gy = k / 8; table[k][0] = gx * 32 / 255.0; table[k][1] = gy * 32 / 255.0; table[k][2] = (gx + gy) * 16 / 255.0; table[k][3] = 1; }
            MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = target; pass.colorAttachments[0].loadAction = MTLLoadActionClear; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            pass.colorAttachments[0].clearColor = MTLClearColorMake(CLEAR[0] / 255.0, CLEAR[1] / 255.0, CLEAR[2] / 255.0, 1);
            id<MTLCommandBuffer> commands = [q commandBuffer];
            id<MTLRenderCommandEncoder> r = [commands renderCommandEncoderWithDescriptor:pass];
            [r setRenderPipelineState:s];
            How how = cases[i].how;
            id<MTLBuffer> colours = [d newBufferWithLength:256 + sizeof table options:MTLResourceStorageModeShared];
            memcpy((char *)colours.contents + 256, table, sizeof table);
            const float half[12] = {-1, -1, 0, -1, -1, 1, -1, 1, 0, -1, 0, 1};
            if (how == MIXED) [r setVertexBuffer:[d newBufferWithBytes:half length:sizeof half options:MTLResourceStorageModeShared] offset:0 atIndex:0];
            if (how == ARRAYS) {
                id<MTLBuffer> list[1] = {colours}; NSUInteger at[1] = {0};
                [r useResource:colours usage:MTLResourceUsageRead stages:MTLRenderStageMesh];
                [r setMeshBuffers:list offsets:at withRange:NSMakeRange(1, 1)];
                [r setMeshBufferOffset:256 atIndex:1];
            } else if ([@[@"cells", @"wires", @"pins"] containsObject:cases[i].mesh]) [r setMeshBuffer:colours offset:256 atIndex:1];
            else if (cases[i].object) [r setObjectBytes:colour length:sizeof colour atIndex:0];
            else [r setMeshBytes:colour length:sizeof colour atIndex:0];
            MTLSize one = MTLSizeMake(1, 1, 1), mesh = MTLSizeMake(32, 1, 1);
            if (how == THREADS) [r drawMeshThreads:cases[i].grid threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:mesh];
            else if (how == INDIRECT) {
                uint32_t arguments[4] = {0, (uint32_t)cases[i].grid.width, (uint32_t)cases[i].grid.height, (uint32_t)cases[i].grid.depth};
                [r drawMeshThreadgroupsWithIndirectBuffer:[d newBufferWithBytes:arguments length:sizeof arguments options:MTLResourceStorageModeShared] indirectBufferOffset:4 threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:mesh];
            } else [r drawMeshThreadgroups:cases[i].grid threadsPerObjectThreadgroup:one threadsPerMeshThreadgroup:mesh];
            if (how == MIXED) {
                MTLRenderPipelineDescriptor *o = [MTLRenderPipelineDescriptor new];
                o.vertexFunction = [l newFunctionWithName:@"plain"]; o.fragmentFunction = [l newFunctionWithName:@"flat"]; o.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
                [r setRenderPipelineState:[d newRenderPipelineStateWithDescriptor:o error:&e]];
                [r drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
            }
            [r endEncoding];
            id<MTLBlitCommandEncoder> b = [commands blitCommandEncoder];
            [b copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(SIDE, SIDE, 1) toBuffer:pixels destinationOffset:0 destinationBytesPerRow:SIDE * 4 destinationBytesPerImage:SIDE * SIDE * 4];
            [b endEncoding];
            if (!only) { printf("%-8s pipeline and encoding ok (not executed)\n", cases[i].name); continue; }
            [commands commit];
            [commands waitUntilCompleted];
            if (commands.status != MTLCommandBufferStatusCompleted) { printf("%-8s GPU: %s\n", cases[i].name, commands.error.localizedDescription.UTF8String); bad++; continue; }
            const uint8_t *got = pixels.contents; int wrong = 0, cleared = 0;
            for (int y = 0; y < SIDE; y++) for (int x = 0; x < SIDE; x++) {
                uint8_t want[4]; expected(cases[i].picture, cases[i].grid, x, y, want); const uint8_t *g = got + (y * SIDE + x) * 4;
                for (int k = 0; k < 4; k++) if (abs(g[k] - want[k]) > 1) { if (!wrong++) printf("%-8s first wrong pixel %d,%d: %d %d %d %d, wanted %d %d %d %d\n", cases[i].name, x, y, g[0], g[1], g[2], g[3], want[0], want[1], want[2], want[3]); break; }
                cleared += !memcmp(g, CLEAR, 4);
            }
            if (wrong || again == times - 1) printf("%-8s run %d of %d: %.3f ms, wrong pixels %d, background pixels %d\n", cases[i].name, again + 1, times, (commands.GPUEndTime - commands.GPUStartTime) * 1000, wrong, cleared);
            bad += wrong != 0;
            if (wrong) for (int y = 4; y < SIDE; y += 8) {       // one character per 8x8 cell, at its centre: # right, . background, ? other
                for (int x = 4; x < SIDE; x += 8) { uint8_t want[4]; expected(cases[i].picture, cases[i].grid, x, y, want); const uint8_t *g = got + (y * SIDE + x) * 4;
                    int same = 1; for (int k = 0; k < 4; k++) same &= abs(g[k] - want[k]) <= 1;
                    putchar(same ? '#' : !memcmp(g, CLEAR, 4) ? '.' : '?'); }
                putchar('\n');
            }
            }
        }
        if (!seen) { puts("no such case: full, cells, object, objects, threads, indirect, indirectobject, toomany, arrays, mixed, large, full1024, odd, lines, points"); return 2; }
        return bad != 0;
    }
}
