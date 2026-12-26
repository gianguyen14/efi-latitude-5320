// A visible function added to a render pipeline after it was made, called from the fragment shader through a table.
//   check          build the pipelines and encode; nothing is sent to the GPU
//   check run      execute on the GPU
#import <Metal/Metal.h>
enum { SIDE = 64 };
static void die(NSString *what, NSError *e) { printf("%s: %s\n", what.UTF8String, e.localizedDescription.UTF8String ?: "nil"); exit(1); }
int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        BOOL run = argc > 1 && !strcmp(argv[1], "run");
        id<MTLDevice> d = MTLCreateSystemDefaultDevice(); NSError *e = nil;
        id<MTLLibrary> l = [d newLibraryWithSource:[NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\nusing Op = uint(uint);\n"
            "[[visible]] uint triple(uint x) { return x * 3; }\n[[visible]] uint plus7(uint x) { return x + 7; }\n"
            "vertex float4 v(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }\n"
            "fragment uint f(float4 p [[position]], visible_function_table<Op> t [[buffer(0)]]) { uint n = uint(p.y) * 64 + uint(p.x); return t[n & 1](n); }\n// %u\n", arc4random()] options:nil error:&e];
        if (!l) die(@"library", e);
        NSMutableArray<id<MTLFunction>> *fns = [NSMutableArray new];
        for (NSString *n in @[@"triple", @"plus7"]) {
            MTLFunctionDescriptor *fd = [MTLFunctionDescriptor functionDescriptor]; fd.name = n; fd.options = MTLFunctionOptionCompileToBinary;
            id<MTLFunction> f = [l newFunctionWithDescriptor:fd error:&e]; if (!f) die(@"function", e); [fns addObject:f];
        }
        MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new]; p.vertexFunction = [l newFunctionWithName:@"v"]; p.fragmentFunction = [l newFunctionWithName:@"f"];
        p.colorAttachments[0].pixelFormat = MTLPixelFormatR32Uint; p.supportAddingFragmentBinaryFunctions = YES;
        id<MTLRenderPipelineState> first = [d newRenderPipelineStateWithDescriptor:p error:&e]; if (!first) die(@"pipeline", e);
        MTLRenderPipelineFunctionsDescriptor *more = [MTLRenderPipelineFunctionsDescriptor new]; more.fragmentAdditionalBinaryFunctions = fns;
        id<MTLRenderPipelineState> s = [first newRenderPipelineStateWithAdditionalBinaryFunctions:more error:&e]; if (!s) die(@"adding functions", e);
        MTLVisibleFunctionTableDescriptor *td = [MTLVisibleFunctionTableDescriptor new]; td.functionCount = 2;
        id<MTLVisibleFunctionTable> table = [s newVisibleFunctionTableWithDescriptor:td stage:MTLRenderStageFragment];
        for (int i = 0; i < 2; i++) [table setFunction:[s functionHandleWithFunction:fns[i] stage:MTLRenderStageFragment] atIndex:i];
        MTLTextureDescriptor *xd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Uint width:SIDE height:SIDE mipmapped:NO]; xd.usage = MTLTextureUsageRenderTarget; xd.storageMode = MTLStorageModeShared;
        id<MTLTexture> target = [d newTextureWithDescriptor:xd];
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor]; pass.colorAttachments[0].texture = target; pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLRenderCommandEncoder> x = [c renderCommandEncoderWithDescriptor:pass];
        [x setRenderPipelineState:s]; [x setFragmentVisibleFunctionTable:table atBufferIndex:0];
        [x drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [x endEncoding];
        if (!run) { puts("render add  pipeline and encoding ok (not executed)"); return 0; }
        [c commit]; [c waitUntilCompleted];
        if (c.status != MTLCommandBufferStatusCompleted) die(@"GPU", c.error);
        static uint32_t px[SIDE * SIDE]; [target getBytes:px bytesPerRow:SIDE * 4 fromRegion:MTLRegionMake2D(0, 0, SIDE, SIDE) mipmapLevel:0];
        int wrong = 0; for (uint32_t n = 0; n < SIDE * SIDE; n++) wrong += px[n] != (n & 1 ? n + 7 : n * 3);
        printf("render add  pixels %d, wrong %d\n", SIDE * SIDE, wrong);
        return wrong != 0;
    }
}
