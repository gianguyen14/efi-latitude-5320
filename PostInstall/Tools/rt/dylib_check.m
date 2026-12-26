// Dynamic libraries on this driver (emulated by dylib.h): programs that call into them, compared with the CPU.
//   check          build libraries and pipelines and encode; nothing is sent to the GPU
//   check run      execute on the GPU
// Also global bindings ([[buffer(n)]] on a global; dylib.h turns them into arguments) and constant tables of addresses,
// which this GPU cannot have and which must be refused.
#import <Metal/Metal.h>
enum { N = 1024 };
static id<MTLDevice> d;
static void die(NSString *what, NSError *e) { printf("%s: %s\n", what.UTF8String, e.localizedDescription.UTF8String ?: "nil"); exit(1); }
static id<MTLLibrary> source(NSString *s, NSString *installName, NSArray *uses) {
    MTLCompileOptions *o = [MTLCompileOptions new]; o.libraries = uses;
    if (installName) { o.libraryType = MTLLibraryTypeDynamic; o.installName = installName; }
    NSError *e = nil; id<MTLLibrary> l = [d newLibraryWithSource:s options:o error:&e];
    if (!l) die(installName ?: @"program library", e);
    SEL data = NSSelectorFromString(@"libraryDataContents");
    NSData *bytes = ((NSData *(*)(id, SEL))[(id)l methodForSelector:data])(l, data);
    if (!installName && uses.count && memmem(bytes.bytes, bytes.length, "air.dyld_flat_table", 19)) { puts("STOP: the program library still calls out of itself; not creating pipelines from it"); exit(1); }
    return l;
}
static id<MTLDynamicLibrary> dynamic(id<MTLLibrary> l) {
    NSError *e = nil; id<MTLDynamicLibrary> y = [d newDynamicLibrary:l error:&e];
    if (!y) die(@"dynamic library", e);
    return y;
}
static int kernelCase(id<MTLCommandQueue> q, NSString *name, id<MTLLibrary> l, NSArray *preload, int (^want)(int), BOOL run) {
    MTLComputePipelineDescriptor *p = [MTLComputePipelineDescriptor new]; p.computeFunction = [l newFunctionWithName:@"k"];
    if (preload) p.preloadedLibraries = preload;
    NSError *e = nil; id<MTLComputePipelineState> s = [d newComputePipelineStateWithDescriptor:p options:0 reflection:nil error:&e];
    if (!s) die(name, e);
    id<MTLBuffer> in = [d newBufferWithLength:N * 4 options:0], out = [d newBufferWithLength:N * 4 options:0];
    for (int i = 0; i < N; i++) ((int *)in.contents)[i] = i * 37 - 5000;
    id<MTLCommandBuffer> c = [q commandBuffer]; id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
    if ([name hasSuffix:@"binding"]) {
        static const int extra[4] = {31, 41, 59, 26}, scale = 1000;
        MTLComputePipelineReflection *r = nil; BOOL known = NO;
        (void)[d newComputePipelineStateWithDescriptor:p options:MTLPipelineOptionBindingInfo reflection:&r error:&e];
        BOOL own = [name hasPrefix:@"own"]; int found = 0;
        for (id<MTLBinding> b in r.bindings) found |= b.index == 3 ? 1 : b.index == 4 ? 2 : 0;
        known = found == (own ? 3 : 1);
        if (!known) { puts("STOP: the pipeline lost a global binding; not executing it"); exit(1); }
        [k setBytes:extra length:sizeof extra atIndex:3];
        if (own) [k setBytes:&scale length:sizeof scale atIndex:4];
    }
    [k setComputePipelineState:s]; [k setBuffer:in offset:0 atIndex:0]; [k setBuffer:out offset:0 atIndex:1];
    [k dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)]; [k endEncoding];
    if (!run) { printf("%-9s pipeline and encoding ok (not executed)\n", name.UTF8String); return 0; }
    [c commit]; [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) die(name, c.error);
    int wrong = 0;
    for (int i = 0; i < N; i++) wrong += ((int *)out.contents)[i] != want(((int *)in.contents)[i]);
    printf("%-9s values %d, wrong %d\n", name.UTF8String, N, wrong);
    return wrong != 0;
}
static int refused(NSString *name, NSString *s, NSArray *uses) {
    MTLCompileOptions *o = [MTLCompileOptions new]; o.libraries = uses;
    NSError *e = nil; id<MTLLibrary> l = [d newLibraryWithSource:s options:o error:&e];
    BOOL ok = !l && [e.localizedDescription containsString:@"constant data holding addresses"];
    printf("%-9s %s\n", name.UTF8String, ok ? "refused as it should be" : l ? "WRONG: the library was accepted" : e.localizedDescription.UTF8String);
    return !ok;
}
// global bindings of every kind, read by a kernel and by a vertex and a fragment shader
static int boundTextures(id<MTLCommandQueue> q, int salt, BOOL run) {
    id<MTLLibrary> l = source([NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\n"
        "constant texture2d<int> table [[texture(2)]]; constant texture2d<int, access::write> sink [[texture(3)]];\n"
        "constant sampler chosen [[sampler(1)]]; device const int * constant extra [[buffer(3)]];\n"
        "kernel void k(uint i [[thread_position_in_grid]]) { sink.write(int4(table.sample(chosen, float2((i + 0.5) / 8 + 1, 0.5)).x * 1000 + extra[i & 3] + %d), uint2(i, 0)); }\n"
        "struct O { float4 p [[position]]; int add; };\n"
        "vertex O v(uint i [[vertex_id]]) { O o; o.p = float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); o.add = extra[3]; return o; }\n"
        "fragment int f(O o [[stage_in]]) { return table.read(uint2(uint(o.p.x) & 7, 0)).x * 100 + o.add + extra[uint(o.p.y) & 3] + %d; }", salt, salt], nil, nil);
    NSError *e = nil;
    MTLComputePipelineReflection *r = nil;
    id<MTLComputePipelineState> s = [d newComputePipelineStateWithFunction:[l newFunctionWithName:@"k"] options:MTLPipelineOptionBindingInfo reflection:&r error:&e];
    if (!s) die(@"textures", e);
    MTLRenderPipelineDescriptor *rp = [MTLRenderPipelineDescriptor new]; rp.vertexFunction = [l newFunctionWithName:@"v"]; rp.fragmentFunction = [l newFunctionWithName:@"f"];
    rp.colorAttachments[0].pixelFormat = MTLPixelFormatR32Sint;
    MTLRenderPipelineReflection *rr = nil;
    id<MTLRenderPipelineState> rs = [d newRenderPipelineStateWithDescriptor:rp options:MTLPipelineOptionBindingInfo reflection:&rr error:&e];
    if (!rs) die(@"textures render", e);
    if (r.bindings.count < 4 || rr.vertexBindings.count < 1 || rr.fragmentBindings.count < 2) { puts("STOP: a pipeline lost global bindings; not executing it"); exit(1); }
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Sint width:8 height:1 mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite; td.storageMode = MTLStorageModeShared;
    id<MTLTexture> table = [d newTextureWithDescriptor:td], sink = [d newTextureWithDescriptor:td];
    int values[8], got[8]; for (int i = 0; i < 8; i++) values[i] = i * 13 + 2;
    [table replaceRegion:MTLRegionMake2D(0, 0, 8, 1) mipmapLevel:0 withBytes:values bytesPerRow:32];
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new]; sd.sAddressMode = MTLSamplerAddressModeRepeat;
    id<MTLSamplerState> sampler = [d newSamplerStateWithDescriptor:sd];
    static const int extra[4] = {31, 41, 59, 26};
    td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Sint width:16 height:16 mipmapped:NO]; td.usage = MTLTextureUsageRenderTarget; td.storageMode = MTLStorageModeShared;
    id<MTLTexture> target = [d newTextureWithDescriptor:td];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor]; pass.colorAttachments[0].texture = target; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> c = [q commandBuffer]; id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
    [k setComputePipelineState:s]; [k setTexture:table atIndex:2]; [k setTexture:sink atIndex:3]; [k setSamplerState:sampler atIndex:1]; [k setBytes:extra length:sizeof extra atIndex:3];
    [k dispatchThreads:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)]; [k endEncoding];
    id<MTLRenderCommandEncoder> x = [c renderCommandEncoderWithDescriptor:pass];
    [x setRenderPipelineState:rs]; [x setVertexBytes:extra length:sizeof extra atIndex:3]; [x setFragmentBytes:extra length:sizeof extra atIndex:3]; [x setFragmentTexture:table atIndex:2];
    [x drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [x endEncoding];
    if (!run) { puts("textures  pipelines and encoding ok (not executed)"); return 0; }
    [c commit]; [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) die(@"textures", c.error);
    [sink getBytes:got bytesPerRow:32 fromRegion:MTLRegionMake2D(0, 0, 8, 1) mipmapLevel:0];
    int wrong = 0;
    for (int i = 0; i < 8; i++) wrong += got[i] != values[i] * 1000 + extra[i & 3] + salt;
    int pixels[256], bad = 0; [target getBytes:pixels bytesPerRow:64 fromRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0];
    for (int y = 0; y < 16; y++) for (int i = 0; i < 16; i++) bad += pixels[y * 16 + i] != values[i & 7] * 100 + extra[3] + extra[y & 3] + salt;
    printf("textures  kernel values 8, wrong %d; vertex and fragment pixels 256, wrong %d\n", wrong, bad);
    return wrong || bad;
}
static int pick(int x) { const int t[4] = {7, 11, 13, 17}; return t[x & 3]; }
int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        BOOL run = argc > 1 && !strcmp(argv[1], "run");
        d = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> q = [d newCommandQueue];
        int salt = arc4random() % 1000, bad = 0;                 // keeps everything out of Metal's caches
        NSString *base = [NSString stringWithFormat:@"@executable_path/base%d.metallib", salt], *top = [NSString stringWithFormat:@"@executable_path/top%d.metallib", salt];
        // two exported functions sharing a constant table and a private helper
        id<MTLLibrary> bl = source([NSString stringWithFormat:@"constant int table[4] = {7, 11, 13, 17};\n__attribute__((noinline)) static int hidden(int x) { return table[x & 3]; }\n"
            "int twice(int x) { return 2 * x + hidden(x) + %d; }\nint thrice(int x) { return 3 * x - hidden(x + 1); }", salt], base, nil);
        id<MTLDynamicLibrary> by = dynamic(bl);
        NSString *user = @"int twice(int); int thrice(int);\nkernel void k(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = twice(in[i]) ^ thrice(in[i]); }";
        int (^both)(int) = ^int(int x) { return (2 * x + pick(x) + salt) ^ (3 * x - pick(x + 1)); };
        bad += kernelCase(q, @"link", source(user, nil, @[by]), nil, both, run);
        bad += kernelCase(q, @"preload", source(user, nil, @[by]), @[by], both, run);
        // a dynamic library that itself calls into another one
        id<MTLDynamicLibrary> ty = dynamic(source(@"int twice(int);\nint nested(int x) { return twice(twice(x)) + 1; }", top, @[by]));
        bad += kernelCase(q, @"nested", source(@"int nested(int);\nkernel void k(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = nested(in[i]); }", nil, @[ty, by]), nil,
            ^int(int x) { int y = 2 * x + pick(x) + salt; return 2 * y + pick(y) + salt + 1; }, run);
        // written to a file and read back
        NSURL *file = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%@/dylib%d.metallib", NSTemporaryDirectory(), salt]];
        NSError *e = nil;
        if (![by serializeToURL:file error:&e]) die(@"serialize", e);
        id<MTLDynamicLibrary> again = [d newDynamicLibraryWithURL:file error:&e];
        if (!again) die(@"load from file", e);
        bad += kernelCase(q, @"file", source(user, nil, @[again]), nil, both, run);
        [NSFileManager.defaultManager removeItemAtURL:file error:nil];
        // variables of a dynamic library: read through its function and read directly
        id<MTLDynamicLibrary> vy = dynamic(source([NSString stringWithFormat:@"extern constant int shared[4]; constant int shared[4] = {%d, 5, 7, 11};\n"
            "int through(int i) { return shared[i & 3]; }", salt], [NSString stringWithFormat:@"@executable_path/vars%d.metallib", salt], nil));
        int (^table)(int) = ^int(int x) { const int t[4] = {salt, 5, 7, 11}; return t[x & 3]; };
        bad += kernelCase(q, @"variable", source(@"int through(int); extern constant int shared[4];\nkernel void k(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = through(in[i]) * 1000 + shared[(in[i] + 1) & 3]; }", nil, @[vy]), nil,
            ^int(int x) { return table(x) * 1000 + table(x + 1); }, run);
        bad += kernelCase(q, @"var only", source(@"extern constant int shared[4];\nkernel void k(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = shared[in[i] & 3]; }", nil, @[vy]), nil, table, run);
        // a buffer bound to a global of the dynamic library, used by two of its functions
        id<MTLDynamicLibrary> gy = dynamic(source([NSString stringWithFormat:@"device const int * constant extra [[buffer(3)]];\nint plus(int x) { return x + extra[x & 3]; }\nint minus(int x) { return x - extra[(x + 1) & 3] + %d; }", salt],
            [NSString stringWithFormat:@"@executable_path/bound%d.metallib", salt], nil));
        bad += kernelCase(q, @"binding", source(@"int plus(int); int minus(int);\nkernel void k(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = plus(in[i]) ^ minus(in[i]); }", nil, @[gy]), nil,
            ^int(int x) { const int t[4] = {31, 41, 59, 26}; return (x + t[x & 3]) ^ (x - t[(x + 1) & 3] + salt); }, run);
        // the program's own global bindings, one of them used by a function that was not to be inlined
        bad += kernelCase(q, @"own binding", source([NSString stringWithFormat:@"device const int * constant extra [[buffer(3)]]; constant int * constant scale [[buffer(4)]];\n"
            "__attribute__((noinline)) static int plus(int x) { return x + extra[x & 3]; }\nkernel void other(device int *out [[buffer(0)]]) { out[0] = extra[0]; }\n"
            "kernel void k(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = plus(in[i]) * *scale + %d; }", salt], nil, nil), nil,
            ^int(int x) { const int t[4] = {31, 41, 59, 26}; return (x + t[x & 3]) * 1000 + salt; }, run);
        // textures and a sampler bound to globals, in a kernel
        bad += boundTextures(q, salt, run);
        // constant tables of addresses indexed at run time: rewritten as a choice among their elements
        NSString *addresses = [NSString stringWithFormat:@"constant int one = %d, two = 200, three = 300; constant int r1[3] = {1, 2, 3}, r2[2] = {4, 5};\n"
            "constant int * constant addresses[3] = {&one, &two, &three}; constant int * constant rows[2] = {r1, &r2[1]};\n"
            "struct E { constant int *p; int n; }; constant E entries[2] = {{r1, 3}, {r2, 2}};\n"
            "__attribute__((noinline)) static int helper(constant int * constant *t, uint i) { return *t[i]; }\n", salt];
        NSString *head = @"kernel void k(device const int *in [[buffer(0)]], device int *out [[buffer(1)]], uint i [[thread_position_in_grid]]) { uint v = uint(in[i] + 5000); ";
        int (^third)(uint) = ^int(uint v) { const int t[3] = {salt, 200, 300}; return t[v % 3]; };
        bad += kernelCase(q, @"table", source([NSString stringWithFormat:@"%@%@ out[i] = *addresses[v %% 3] * 100 + rows[v & 1][0]; }", addresses, head], nil, nil), nil,
            ^int(int x) { uint v = x + 5000; return third(v) * 100 + (v & 1 ? 5 : 1); }, run);
        bad += kernelCase(q, @"struct", source([NSString stringWithFormat:@"%@%@ E e = entries[v & 1]; out[i] = e.p[v %% e.n] * 10 + e.n; }", addresses, head], nil, nil), nil,
            ^int(int x) { uint v = x + 5000; return v & 1 ? (v % 2 ? 5 : 4) * 10 + 2 : (int)(v % 3 + 1) * 10 + 3; }, run);
        bad += kernelCase(q, @"helper", source([NSString stringWithFormat:@"%@%@ out[i] = helper(addresses, v %% 3); }", addresses, head], nil, nil), nil,
            ^int(int x) { return third(x + 5000); }, run);
        bad += kernelCase(q, @"loop", source([NSString stringWithFormat:@"%@%@ int t = 0; for (uint j = 0; j <= v %% 3; j++) t += *addresses[j]; out[i] = t; }", addresses, head], nil, nil), nil,
            ^int(int x) { int t = 0; for (uint j = 0; j <= (uint)(x + 5000) % 3; j++) t += third(j); return t; }, run);
        id<MTLDynamicLibrary> ay = dynamic(source([addresses stringByAppendingString:@"int pointed(uint i) { return *addresses[i % 3]; }"], [NSString stringWithFormat:@"@executable_path/addr%d.metallib", salt], nil));
        bad += kernelCase(q, @"dylib tab", source([NSString stringWithFormat:@"int pointed(uint);\n%@ out[i] = pointed(v); }", head], nil, @[ay]), nil, ^int(int x) { return third(x + 5000); }, run);
        // two indices known only at run time
        NSString *grid = @"constant int * constant grid[2][3] = {{&one, &two, &three}, {&two, &three, &one}};\n";
        bad += kernelCase(q, @"2-d table", source([NSString stringWithFormat:@"%@%@%@ out[i] = *grid[v & 1][(v >> 1) %% 3] + 7 * *grid[(v >> 3) & 1][2]; }", addresses, grid, head], nil, nil), nil,
            ^int(int x) { uint v = x + 5000; const int g[2][3] = {{salt, 200, 300}, {200, 300, salt}}; return g[v & 1][(v >> 1) % 3] + 7 * g[(v >> 3) & 1][2]; }, run);
        // more elements than are worth choosing among: refused
        bad += refused(@"big table", [addresses stringByAppendingString:@"constant int * constant many[65] = {&one, &two};\nkernel void k(device int *out [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = *many[i % 2]; }"], nil);
        // from a fragment shader
        id<MTLLibrary> r = source(@"int twice(int);\nvertex float4 v(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }\n"
            "fragment int f(float4 p [[position]]) { return twice(int(p.y) * 64 + int(p.x)); }", nil, @[by]);
        MTLRenderPipelineDescriptor *rp = [MTLRenderPipelineDescriptor new]; rp.vertexFunction = [r newFunctionWithName:@"v"]; rp.fragmentFunction = [r newFunctionWithName:@"f"];
        rp.colorAttachments[0].pixelFormat = MTLPixelFormatR32Sint;
        id<MTLRenderPipelineState> rs = [d newRenderPipelineStateWithDescriptor:rp error:&e];
        if (!rs) die(@"fragment", e);
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Sint width:64 height:64 mipmapped:NO]; td.usage = MTLTextureUsageRenderTarget; td.storageMode = MTLStorageModePrivate;
        id<MTLTexture> target = [d newTextureWithDescriptor:td]; id<MTLBuffer> back = [d newBufferWithLength:64 * 64 * 4 options:0];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor]; pass.colorAttachments[0].texture = target; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> c = [q commandBuffer]; id<MTLRenderCommandEncoder> x = [c renderCommandEncoderWithDescriptor:pass];
        [x setRenderPipelineState:rs]; [x drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [x endEncoding];
        id<MTLBlitCommandEncoder> b = [c blitCommandEncoder];
        [b copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(64, 64, 1) toBuffer:back destinationOffset:0 destinationBytesPerRow:256 destinationBytesPerImage:64 * 64 * 4];
        [b endEncoding];
        if (!run) puts("fragment  pipeline and encoding ok (not executed)");
        else {
            [c commit]; [c waitUntilCompleted];
            if (c.status != MTLCommandBufferStatusCompleted) die(@"fragment", c.error);
            int wrong = 0;
            for (int i = 0; i < 64 * 64; i++) wrong += ((int *)back.contents)[i] != 2 * i + pick(i) + salt;
            printf("fragment  pixels %d, wrong %d\n", 64 * 64, wrong); bad += wrong != 0;
        }
        return bad != 0;
    }
}
