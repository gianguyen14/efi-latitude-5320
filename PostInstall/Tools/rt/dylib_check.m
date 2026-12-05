// Dynamic libraries on this driver (emulated by dylib.h): programs that call into them, compared with the CPU.
//   check          build libraries and pipelines and encode; nothing is sent to the GPU
//   check run      execute on the GPU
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
