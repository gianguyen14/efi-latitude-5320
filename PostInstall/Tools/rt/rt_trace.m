// Software ray tracing end to end: Apple's BVH builder plus a kernel linked by link.py.
//   rt_trace <linked.metallib>          encode only, nothing is sent to the GPU
//   rt_trace <linked.metallib> build    runs the BVH build on the GPU
//   rt_trace <linked.metallib> trace    build, then 256 rays against one triangle, checked against the analytic answer
// build and trace run unverified GPU code and can hang the GPU. Save your work first.
#import <Metal/Metal.h>
#import "builder_fix.h"
static BOOL run(id<MTLCommandBuffer> c, const char *what) {
    [c commit]; [c waitUntilCompleted];
    printf("%s: %s %s\n", what, c.status == MTLCommandBufferStatusCompleted ? "completed" : "FAILED", c.error.localizedDescription.UTF8String ?: "");
    return c.status == MTLCommandBufferStatusCompleted;
}
int main(int argc, char **argv) { @autoreleasepool {
    setbuf(stdout, NULL);
    if (argc < 2) return 2;
    const char *mode = argc > 2 ? argv[2] : "encode";
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> q = [d newCommandQueue];
    allowBuilderPipelines(d);
    float v[12] = {-1,-1,1,0, 1,-1,1,0, 0,1,1,0};
    MTLAccelerationStructureTriangleGeometryDescriptor *g = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    g.vertexBuffer = [d newBufferWithBytes:v length:sizeof v options:0]; g.vertexStride = 16; g.triangleCount = 1;
    MTLPrimitiveAccelerationStructureDescriptor *p = [MTLPrimitiveAccelerationStructureDescriptor descriptor]; p.geometryDescriptors = @[g];
    MTLAccelerationStructureSizes z = [d accelerationStructureSizesWithDescriptor:p];
    id<MTLAccelerationStructure> a = [d newAccelerationStructureWithSize:z.accelerationStructureSize];
    id<MTLBuffer> scratch = [d newBufferWithLength:MAX(z.buildScratchBufferSize, 4096) options:MTLResourceStorageModePrivate];
    id<MTLCommandBuffer> c = [q commandBuffer];
    id<MTLAccelerationStructureCommandEncoder> be = [c accelerationStructureCommandEncoder];
    [be buildAccelerationStructure:a descriptor:p scratchBuffer:scratch scratchBufferOffset:0]; [be endEncoding];
    printf("build encoded\n");
    NSError *err = nil;
    NSData *bytes = [NSData dataWithContentsOfFile:@(argv[1])];
    dispatch_data_t dd = dispatch_data_create(bytes.bytes, bytes.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    id<MTLLibrary> lib = [d newLibraryWithData:dd error:&err];
    id<MTLComputePipelineState> ps = [d newComputePipelineStateWithFunction:[lib newFunctionWithName:@"k"] error:&err];
    printf("trace pipeline: %s %s\n", ps ? "ok" : "FAILED", err.localizedDescription.UTF8String ?: "");
    if (!ps) _exit(1);
    if (!strcmp(mode, "encode")) {   // also encode the trace dispatch: the driver patches kernel data here
        id<MTLCommandBuffer> t = [q commandBuffer]; id<MTLComputeCommandEncoder> ce = [t computeCommandEncoder];
        [ce setComputePipelineState:ps]; [ce setAccelerationStructure:a atBufferIndex:0]; [ce setBuffer:[d newBufferWithLength:1024 options:0] offset:0 atIndex:1];
        if (getenv("GROUPS")) [ce dispatchThreadgroups:MTLSizeMake(1, 16, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        else [ce dispatchThreads:MTLSizeMake(16, 16, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
        printf("trace dispatch encoded; encode only: nothing committed\n"); _exit(0);
    }
    if (!run(c, "build") || !strcmp(mode, "build")) _exit(c.status != MTLCommandBufferStatusCompleted);
    id<MTLBuffer> out = [d newBufferWithLength:256 * 4 options:MTLResourceStorageModeShared];
    memset(out.contents, 0, out.length);
    id<MTLCommandBuffer> t = [q commandBuffer]; id<MTLComputeCommandEncoder> ce = [t computeCommandEncoder];
    [ce setComputePipelineState:ps]; [ce setAccelerationStructure:a atBufferIndex:0]; [ce useResource:a usage:MTLResourceUsageRead]; [ce setBuffer:out offset:0 atIndex:1];
    [ce dispatchThreads:MTLSizeMake(16, 16, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)]; [ce endEncoding];
    if (!run(t, "trace")) _exit(1);
    float *h = out.contents; int hits = 0, wrong = 0;
    for (int y = 0; y < 16; y++) for (int x = 0; x < 16; x++) {
        float px = -1 + 2 * (x + 0.5f) / 16, py = -1 + 2 * (y + 0.5f) / 16, r = h[y * 16 + x];
        BOOL inside = fabsf(px) < (1 - py) / 2, edge = fabsf(fabsf(px) - (1 - py) / 2) < 0.01f, hit = r >= 0;
        hits += hit; if (!edge && (hit != inside || (hit && fabsf(r - 1) > 1e-3f))) wrong++;
    }
    printf("rays 256, hits %d, wrong %d\n", hits, wrong);
    _exit(wrong != 0);
}}
