// Program-scope globals on the stock driver, one mechanism per kernel, with the values that came back.
//   check          build and encode; nothing is sent to the GPU
//   check run      execute on the GPU
#import <Metal/Metal.h>
static NSString *const SOURCE = @
"#include <metal_stdlib>\n"
"using namespace metal;\n"
"constant int table[4] = {31, 41, 59, 26};\n"
"constant int one = 100, two = 200;\n"
"constant int * constant fixed = &two;\n"
"constant int * constant both[2] = {&one, &two};\n"
"device const int * constant extra [[buffer(3)]];\n"
// the baseline: plain constant data, no address stored anywhere
"kernel void plain(device long *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { volatile uint v = i; out[i] = table[v & 3]; }\n"
"kernel void stored(device long *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = *fixed; }\n"
"kernel void indexed(device long *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { volatile uint v = i; out[i] = *both[v & 1]; }\n"
// the address the program sees, without following it
"kernel void address(device long *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { volatile uint v = i; out[i] = (long)(uintptr_t)both[v & 1]; }\n"
"kernel void bound(device long *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = (long)(uintptr_t)extra; }\n";
int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        BOOL run = argc > 1 && !strcmp(argv[1], "run");
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        NSError *e = nil;
        MTLCompileOptions *o = [MTLCompileOptions new]; o.languageVersion = MTLLanguageVersion3_2;
        id<MTLLibrary> l = [d newLibraryWithSource:SOURCE options:o error:&e];
        if (!l) { printf("library: %s\n", e.localizedDescription.UTF8String); return 1; }
        id<MTLCommandQueue> q = [d newCommandQueue];
        const int extraData[4] = {31, 41, 59, 26};
        id<MTLBuffer> extra = [d newBufferWithBytes:extraData length:sizeof extraData options:0];
        for (NSString *name in @[@"plain", @"stored", @"indexed", @"address", @"bound"]) @autoreleasepool {
            id<MTLComputePipelineState> s = [d newComputePipelineStateWithFunction:[l newFunctionWithName:name] error:&e];
            if (!s) { printf("%-8s pipeline: %s\n", name.UTF8String, e.localizedDescription.UTF8String); continue; }
            id<MTLBuffer> out = [d newBufferWithLength:64 options:0]; memset(out.contents, 0xee, 64);
            id<MTLCommandBuffer> c = [q commandBuffer]; id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
            [k setComputePipelineState:s]; [k setBuffer:out offset:0 atIndex:0];
            if ([name isEqualToString:@"bound"]) [k setBuffer:extra offset:0 atIndex:3];
            [k dispatchThreads:MTLSizeMake(8, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 1, 1)]; [k endEncoding];
            if (!run) { printf("%-8s pipeline and encoding ok (not executed)\n", name.UTF8String); continue; }
            [c commit]; [c waitUntilCompleted];
            if (c.status != MTLCommandBufferStatusCompleted) { printf("%-8s GPU: %s\n", name.UTF8String, c.error.localizedDescription.UTF8String); return 1; }
            const unsigned long long *v = out.contents;
            printf("%-8s got %llx %llx %llx %llx", name.UTF8String, v[0], v[1], v[2], v[3]);
            if ([name isEqualToString:@"plain"]) printf("   wanted 1f 29 3b 1a\n");
            else if ([name isEqualToString:@"stored"]) printf("   wanted c8 c8 c8 c8\n");
            else if ([name isEqualToString:@"indexed"]) printf("   wanted 64 c8 64 c8\n");
            else if ([name isEqualToString:@"address"]) printf("   (two different non-zero addresses 4 bytes apart, alternating)\n");
            else printf("   wanted the buffer's address %llx\n", extra.gpuAddress);
        }
        return 0;
    }
}
