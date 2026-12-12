// Speed of the linked software ray tracing against MPSRayIntersector: same triangles, same rays, nearest hit.
//   rt_bench <linked many.metallib> [run]
// Without "run" the software path is only encoded for the smallest scene. "run" uses the GPU (can hang it).
#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <simd/simd.h>
#import <mach/mach_time.h>
#import <QuartzCore/QuartzCore.h>
#import "builder_fix.h"
typedef struct { simd_float4 o, d; } Ray;           // o.w = min distance, d.w = max distance (MPS layout)
typedef struct { float t; int prim, inst, pad; } Hit;
typedef struct { float t; unsigned prim; } MpsHit;
enum { SIDE = 512, RAYS = SIDE * SIDE, REPEAT = 11 };
static float rnd(float a, float b) { return a + (b - a) * (float)drand48(); }
static int by(const void *a, const void *b) { double d = *(const double *)a - *(const double *)b; return d < 0 ? -1 : d > 0; }
static double finish(id<MTLCommandBuffer> c, const char *what) {   // GPU milliseconds
    [c commit]; [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) { printf("%s FAILED: %s\n", what, c.error.localizedDescription.UTF8String); _exit(1); }
    return (c.GPUEndTime - c.GPUStartTime) * 1000;
}
static double median(double *t) { qsort(t + 1, REPEAT - 1, sizeof *t, by); return t[1 + (REPEAT - 1) / 2]; }   // first run is warm-up
int main(int argc, char **argv) { @autoreleasepool {
    setbuf(stdout, NULL);
    if (argc < 2) return 2;
    BOOL go = argc > 2 && !strcmp(argv[2], "run");
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> q = [d newCommandQueue];
    allowBuilderPipelines(d);
    NSError *err = nil; NSData *bytes = [NSData dataWithContentsOfFile:@(argv[1])];
    id<MTLLibrary> lib = [d newLibraryWithData:dispatch_data_create(bytes.bytes, bytes.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT) error:&err];
    id<MTLComputePipelineState> ps = [d newComputePipelineStateWithFunction:[lib newFunctionWithName:@"k"] error:&err];
    if (!ps) { printf("no pipeline: %s\n", err.localizedDescription.UTF8String); return 1; }
    int sizes[] = {3000, 30000, 300000};
    for (int s = 0; s < (go ? 3 : 1); s++) { @autoreleasepool {
        int n = sizes[s]; float e = .12f * cbrtf(3000.f / n); srand48(5320);
        id<MTLBuffer> vb = [d newBufferWithLength:n * 3 * sizeof(simd_float3) options:MTLResourceStorageModeShared];
        simd_float3 *v = vb.contents;
        for (int i = 0; i < n; i++) { simd_float3 c = simd_make_float3(rnd(-1, 1), rnd(-1, 1), rnd(1, 3));
            for (int k = 0; k < 3; k++) v[i * 3 + k] = c + simd_make_float3(rnd(-e, e), rnd(-e, e), rnd(-e, e)); }
        MTLAccelerationStructureTriangleGeometryDescriptor *g = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
        g.vertexBuffer = vb; g.vertexStride = sizeof(simd_float3); g.triangleCount = n;
        MTLPrimitiveAccelerationStructureDescriptor *p = [MTLPrimitiveAccelerationStructureDescriptor descriptor]; p.geometryDescriptors = @[g];
        MTLAccelerationStructureSizes z = [d accelerationStructureSizesWithDescriptor:p];
        id<MTLAccelerationStructure> a = [d newAccelerationStructureWithSize:z.accelerationStructureSize];
        id<MTLBuffer> scratch = [d newBufferWithLength:MAX(z.buildScratchBufferSize, 4096) options:MTLResourceStorageModePrivate];
        id<MTLCommandBuffer> bc = [q commandBuffer]; id<MTLAccelerationStructureCommandEncoder> be = [bc accelerationStructureCommandEncoder];
        [be buildAccelerationStructure:a descriptor:p scratchBuffer:scratch scratchBufferOffset:0]; [be endEncoding];
        id<MTLBuffer> rb = [d newBufferWithLength:RAYS * sizeof(Ray) options:MTLResourceStorageModeShared];
        id<MTLBuffer> hb = [d newBufferWithLength:RAYS * sizeof(Hit) options:MTLResourceStorageModeShared];
        id<MTLBuffer> mb = [d newBufferWithLength:RAYS * sizeof(MpsHit) options:MTLResourceStorageModeShared];
        double buildSW = go ? finish(bc, "software build") : 0, buildMPS = 0;
        MPSTriangleAccelerationStructure *ma = nil; MPSRayIntersector *mi = nil;
        if (go) {
            ma = [[MPSTriangleAccelerationStructure alloc] initWithDevice:d]; ma.vertexBuffer = vb; ma.vertexStride = sizeof(simd_float3); ma.triangleCount = n;
            CFTimeInterval t0 = CACurrentMediaTime(); [ma rebuild]; buildMPS = (CACurrentMediaTime() - t0) * 1000;
            mi = [[MPSRayIntersector alloc] initWithDevice:d]; mi.rayDataType = MPSRayDataTypeOriginMinDistanceDirectionMaxDistance;
            mi.rayStride = sizeof(Ray); mi.intersectionDataType = MPSIntersectionDataTypeDistancePrimitiveIndex; mi.intersectionStride = sizeof(MpsHit);
            printf("%d triangles: build %.1f ms (software, GPU time), %.1f ms (MPS, wall time)\n", n, buildSW, buildMPS);
        }
        for (int coherent = 1; coherent >= 0; coherent--) {
            Ray *r = rb.contents;
            for (int i = 0; i < RAYS; i++) {
                if (coherent) { r[i].o = simd_make_float4(-1.2f + 2.4f * (i % SIDE + .5f) / SIDE, -1.2f + 2.4f * (i / SIDE + .5f) / SIDE, 0, 0); r[i].d = simd_make_float4(0, 0, 1, 100); }
                else { r[i].o = simd_make_float4(rnd(-1, 1), rnd(-1, 1), rnd(1, 3), 0); simd_float3 w = simd_normalize(simd_make_float3(rnd(-1, 1), rnd(-1, 1), rnd(-1, 1))); r[i].d = simd_make_float4(w, 100); }
            }
            double sw[REPEAT], mps[REPEAT];
            for (int k = 0; k < (go ? REPEAT : 1); k++) { @autoreleasepool {
                id<MTLCommandBuffer> c = [q commandBuffer]; id<MTLComputeCommandEncoder> ce = [c computeCommandEncoder];
                [ce setComputePipelineState:ps]; [ce setAccelerationStructure:a atBufferIndex:0]; [ce useResource:a usage:MTLResourceUsageRead];
                [ce setBuffer:rb offset:0 atIndex:1]; [ce setBuffer:hb offset:0 atIndex:2];
                [ce dispatchThreads:MTLSizeMake(RAYS, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [ce endEncoding];
                if (!go) { printf("encoded ok; nothing committed\n"); _exit(0); }
                sw[k] = finish(c, "software trace");
                id<MTLCommandBuffer> m = [q commandBuffer];
                [mi encodeIntersectionToCommandBuffer:m intersectionType:MPSIntersectionTypeNearest rayBuffer:rb rayBufferOffset:0 intersectionBuffer:mb intersectionBufferOffset:0 rayCount:RAYS accelerationStructure:ma];
                mps[k] = finish(m, "MPS trace");
            }}
            const Hit *h = hb.contents; const MpsHit *mh = mb.contents; int hits = 0, differ = 0;
            for (int i = 0; i < RAYS; i++) { BOOL x = h[i].t >= 0, y = mh[i].t >= 0; hits += x; differ += x != y || (x && fabsf(h[i].t - mh[i].t) > 1e-3f); }
            double a_ = median(sw), b_ = median(mps);
            printf("  %-10s %d rays, hits %d, differ from MPS %d | software %.2f ms = %.0f Mrays/s | MPS %.2f ms = %.0f Mrays/s\n",
                   coherent ? "coherent" : "incoherent", RAYS, hits, differ, a_, RAYS / a_ / 1000, b_, RAYS / b_ / 1000);
        }
    }}
    _exit(0);
}}
