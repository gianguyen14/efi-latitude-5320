// Software ray tracing against a CPU reference: random triangle scenes, every ray checked.
//   rt_cases <linked.metallib> <many|query|inst|refit|compact|box> [run]
// Built with -DPLAIN it is an ordinary program: it checks supportsRaytracing and compiles the .metal source itself,
// with no knowledge of the linking. That only works with rtshim.dylib inserted.
// Without "run" everything is only encoded. "run" executes unverified GPU code and can hang the GPU.
#import <Metal/Metal.h>
#import <simd/simd.h>
#import "builder_fix.h"
typedef struct { simd_float4 o, d; } Ray;
typedef struct { float t; int prim, inst, pad; } Hit;
enum { SIDE = 128, RAYS = SIDE * SIDE, TRIS = 3000, INST_TRIS = 300, INSTANCES = 8 };
static float rnd(float a, float b) { return a + (b - a) * (float)drand48(); }
static id<MTLAccelerationStructure> structure(id<MTLDevice> d, id<MTLCommandBuffer> c, MTLAccelerationStructureDescriptor *p) {
    MTLAccelerationStructureSizes z = [d accelerationStructureSizesWithDescriptor:p];
    id<MTLAccelerationStructure> a = [d newAccelerationStructureWithSize:z.accelerationStructureSize];
    id<MTLBuffer> s = [d newBufferWithLength:MAX(z.buildScratchBufferSize, 4096) options:MTLResourceStorageModePrivate];
    id<MTLAccelerationStructureCommandEncoder> e = [c accelerationStructureCommandEncoder];
    [e buildAccelerationStructure:a descriptor:p scratchBuffer:s scratchBufferOffset:0];
    for (id<MTLAccelerationStructure> child in [p isKindOfClass:MTLInstanceAccelerationStructureDescriptor.class] ? ((MTLInstanceAccelerationStructureDescriptor *)p).instancedAccelerationStructures : @[]) [e useResource:child usage:MTLResourceUsageRead];
    [e endEncoding];
    return a;
}
// Moller-Trumbore; margin is the smallest barycentric coordinate, negative outside the triangle
static BOOL cross_tri(const Ray *r, const simd_float3 *v, double *t, double *margin) {
    simd_double3 o = simd_double(r->o.xyz), d = simd_double(r->d.xyz), a = simd_double(v[0]), e1 = simd_double(v[1]) - a, e2 = simd_double(v[2]) - a;
    simd_double3 p = simd_cross(d, e2); double det = simd_dot(e1, p); if (fabs(det) < 1e-12) return NO;
    simd_double3 s = o - a, q = simd_cross(s, e1);
    double u = simd_dot(s, p) / det, w = simd_dot(d, q) / det; *t = simd_dot(e2, q) / det;
    *margin = fmin(fmin(u, w), 1 - u - w);
    return *t > 0 && *t < 100;
}
int main(int argc, char **argv) { @autoreleasepool {
    setbuf(stdout, NULL);
    if (argc < 3) return 2;
    NSString *kind = @(argv[2]); BOOL go = argc > 3 && !strcmp(argv[3], "run"), inst = [kind isEqual:@"inst"], refit = [kind isEqual:@"refit"], compact = [kind isEqual:@"compact"], box = [kind isEqual:@"box"];
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); id<MTLCommandQueue> q = [d newCommandQueue];
#ifdef PLAIN
    if (!d.supportsRaytracing) { printf("%s: supportsRaytracing is NO\n", argv[2]); _exit(3); }
#else
    allowBuilderPipelines(d);
#endif
    srand48(5320);
    int n = inst ? INST_TRIS : TRIS;
    simd_float3 *v = calloc(n * 3, sizeof *v);
    for (int i = 0; i < n; i++) {
        simd_float3 c = inst ? simd_make_float3(rnd(-.4f, .4f), rnd(-.4f, .4f), rnd(-.2f, .2f)) : simd_make_float3(rnd(-1, 1), rnd(-1, 1), rnd(1, 3));
        for (int k = 0; k < 3; k++) v[i * 3 + k] = c + simd_make_float3(rnd(-.12f, .12f), rnd(-.12f, .12f), rnd(-.12f, .12f));
    }
    MTLAccelerationStructureTriangleGeometryDescriptor *g = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
    g.vertexBuffer = [d newBufferWithBytes:v length:n * 3 * sizeof *v options:0]; g.vertexStride = sizeof *v; g.triangleCount = n;
    MTLPrimitiveAccelerationStructureDescriptor *p = [MTLPrimitiveAccelerationStructureDescriptor descriptor]; p.geometryDescriptors = @[g];
    if (refit) p.usage = MTLAccelerationStructureUsageRefit;
    enum { SPHERES = 500 };
    id<MTLBuffer> sb = [d newBufferWithLength:SPHERES * sizeof(simd_float4) options:MTLResourceStorageModeShared];
    simd_float4 *sph = sb.contents;
    if (box) {
        id<MTLBuffer> bb = [d newBufferWithLength:SPHERES * sizeof(MTLAxisAlignedBoundingBox) options:MTLResourceStorageModeShared];
        MTLAxisAlignedBoundingBox *b = bb.contents;
        for (int i = 0; i < SPHERES; i++) {
            float x = rnd(-1, 1), y = rnd(-1, 1), z = rnd(1, 3), r = rnd(.03f, .12f);
            sph[i] = simd_make_float4(x, y, z, r);
            b[i].min = (MTLPackedFloat3){{{x - r, y - r, z - r}}}; b[i].max = (MTLPackedFloat3){{{x + r, y + r, z + r}}};
        }
        MTLAccelerationStructureBoundingBoxGeometryDescriptor *bg = [MTLAccelerationStructureBoundingBoxGeometryDescriptor descriptor];
        bg.boundingBoxBuffer = bb; bg.boundingBoxStride = sizeof *b; bg.boundingBoxCount = SPHERES;
        p.geometryDescriptors = @[bg];
    }
    id<MTLCommandBuffer> build = [q commandBuffer];
    id<MTLAccelerationStructure> mesh = structure(d, build, p), top = mesh;
    // world-space triangles for the reference
    int copies = inst ? INSTANCES : 1; simd_float3 *world = calloc(n * 3 * copies, sizeof *world);
    id<MTLCommandBuffer> build2 = nil;
    if (inst) {
        id<MTLBuffer> ib = [d newBufferWithLength:INSTANCES * sizeof(MTLAccelerationStructureInstanceDescriptor) options:MTLResourceStorageModeShared];
        MTLAccelerationStructureInstanceDescriptor *in = ib.contents;
        for (int j = 0; j < INSTANCES; j++) {
            float ang = rnd(0, 6.28f), s = rnd(.6f, 1.2f), cs = cosf(ang) * s, sn = sinf(ang) * s;
            simd_float3 t = simd_make_float3(rnd(-.8f, .8f), rnd(-.8f, .8f), rnd(1.2f, 3));
            memset(&in[j], 0, sizeof in[j]);
            in[j].transformationMatrix.columns[0] = (MTLPackedFloat3){{{cs, sn, 0}}};
            in[j].transformationMatrix.columns[1] = (MTLPackedFloat3){{{-sn, cs, 0}}};
            in[j].transformationMatrix.columns[2] = (MTLPackedFloat3){{{0, 0, s}}};
            in[j].transformationMatrix.columns[3] = (MTLPackedFloat3){{{t.x, t.y, t.z}}};
            in[j].mask = 0xFF; in[j].options = MTLAccelerationStructureInstanceOptionOpaque;
            for (int i = 0; i < n * 3; i++) { simd_float3 x = v[i]; world[j * n * 3 + i] = simd_make_float3(cs * x.x - sn * x.y, sn * x.x + cs * x.y, s * x.z) + t; }
        }
        MTLInstanceAccelerationStructureDescriptor *id_ = [MTLInstanceAccelerationStructureDescriptor descriptor];
        id_.instancedAccelerationStructures = @[mesh]; id_.instanceCount = INSTANCES; id_.instanceDescriptorBuffer = ib;
        build2 = [q commandBuffer]; top = structure(d, build2, id_);
    } else memcpy(world, v, n * 3 * sizeof *v);
    if (refit) {   // move every vertex, then refit the built structure to the new positions
        for (int i = 0; i < n * 3; i++) v[i] += simd_make_float3(.07f, -.05f, .1f) + simd_make_float3(rnd(-.03f, .03f), rnd(-.03f, .03f), rnd(-.03f, .03f));
        g.vertexBuffer = [d newBufferWithBytes:v length:n * 3 * sizeof *v options:0];
        memcpy(world, v, n * 3 * sizeof *v);
        id<MTLBuffer> rs = [d newBufferWithLength:MAX([d accelerationStructureSizesWithDescriptor:p].refitScratchBufferSize, 4096) options:MTLResourceStorageModePrivate];
        id<MTLAccelerationStructureCommandEncoder> re = [build accelerationStructureCommandEncoder];
        [re refitAccelerationStructure:mesh descriptor:p destination:nil scratchBuffer:rs scratchBufferOffset:0]; [re endEncoding];
        printf("refit encoded\n");
    }
    id<MTLBuffer> csize = [d newBufferWithLength:8 options:MTLResourceStorageModeShared];
    if (compact) {
        id<MTLAccelerationStructureCommandEncoder> se = [build accelerationStructureCommandEncoder];
        [se writeCompactedAccelerationStructureSize:mesh toBuffer:csize offset:0]; [se endEncoding];
    }
    printf("build encoded\n");
    NSError *err = nil;
#ifdef PLAIN
    id<MTLLibrary> lib = [d newLibraryWithSource:[NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:nil] options:nil error:&err];
    NSString *fname = refit || compact ? @"many" : kind;
#else
    NSData *bytes = [NSData dataWithContentsOfFile:@(argv[1])];
    id<MTLLibrary> lib = [d newLibraryWithData:dispatch_data_create(bytes.bytes, bytes.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT) error:&err];
    NSString *fname = @"k";
#endif
    id<MTLComputePipelineState> ps = [d newComputePipelineStateWithFunction:[lib newFunctionWithName:fname] error:&err];
    if (!ps) { printf("%s: no trace pipeline: %s\n", argv[2], err.localizedDescription.UTF8String); _exit(1); }
    id<MTLBuffer> rb = [d newBufferWithLength:RAYS * sizeof(Ray) options:MTLResourceStorageModeShared];
    id<MTLBuffer> hb = [d newBufferWithLength:RAYS * sizeof(Hit) options:MTLResourceStorageModeShared];
    memset(hb.contents, 0xAB, hb.length);
    Ray *rays = rb.contents;
    for (int i = 0; i < RAYS; i++) {
        rays[i].o = simd_make_float4(-1.2f + 2.4f * (i % SIDE + .5f) / SIDE, -1.2f + 2.4f * (i / SIDE + .5f) / SIDE, 0, 0);
        rays[i].d = simd_make_float4(rnd(-.2f, .2f), rnd(-.2f, .2f), 1, 0);
    }
    if (go) {
        [build commit]; [build waitUntilCompleted];
        if (build.status != MTLCommandBufferStatusCompleted) { printf("%s: build FAILED %s\n", argv[2], build.error.localizedDescription.UTF8String); _exit(1); }
        if (build2) { [build2 commit]; [build2 waitUntilCompleted];
            if (build2.status != MTLCommandBufferStatusCompleted) { printf("%s: instance build FAILED %s\n", argv[2], build2.error.localizedDescription.UTF8String); _exit(1); } }
    }
    if (compact) {   // copy into a smaller structure and trace that one
        uint32_t want = go ? *(uint32_t *)csize.contents : (uint32_t)mesh.size;
        if (go) printf("compact: size %lu -> %u\n", (unsigned long)mesh.size, want);
        if (!want || want > mesh.size) { printf("compact: implausible compacted size\n"); _exit(1); }
        id<MTLAccelerationStructure> small = [d newAccelerationStructureWithSize:want];
        id<MTLCommandBuffer> cc = [q commandBuffer]; id<MTLAccelerationStructureCommandEncoder> ce = [cc accelerationStructureCommandEncoder];
        [ce copyAndCompactAccelerationStructure:mesh toAccelerationStructure:small]; [ce endEncoding];
        if (go) { [cc commit]; [cc waitUntilCompleted];
            if (cc.status != MTLCommandBufferStatusCompleted) { printf("compact: copy FAILED %s\n", cc.error.localizedDescription.UTF8String); _exit(1); } }
        top = small;
    }
    id<MTLCommandBuffer> c = [q commandBuffer]; id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:ps]; [e setAccelerationStructure:top atBufferIndex:0]; [e useResource:top usage:MTLResourceUsageRead];
    if (inst) [e useResource:mesh usage:MTLResourceUsageRead];
    [e setBuffer:rb offset:0 atIndex:1]; [e setBuffer:hb offset:0 atIndex:2];
    if (box) [e setBuffer:sb offset:0 atIndex:3];
    [e dispatchThreads:MTLSizeMake(RAYS, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)];
    [e endEncoding];
    if (!go) { printf("%s: encoded ok, simd %lu; nothing committed\n", argv[2], ps.threadExecutionWidth); _exit(0); }
    [c commit]; [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) { printf("%s: trace FAILED %s\n", argv[2], c.error.localizedDescription.UTF8String); _exit(1); }
    Hit *h = hb.contents; int cpuHits = 0, gpuHits = 0, wrong = 0, skipped = 0;
    for (int i = 0; i < RAYS; i++) {
        double best = 1e30; int bp = -1, bi = -1; BOOL grazing = NO;
        if (box) for (int k = 0; k < SPHERES; k++) {
            simd_double3 oc = simd_double(rays[i].o.xyz) - simd_double(sph[k].xyz), dir = simd_double(rays[i].d.xyz);
            double A = simd_dot(dir, dir), B = simd_dot(oc, dir), C = simd_dot(oc, oc) - (double)sph[k].w * sph[k].w, D = B * B - A * C;
            if (fabs(D) < 1e-6) grazing = YES;
            if (D < 0) continue;
            double t = (-B - sqrt(D)) / A;
            if (t > 0 && t < best) { best = t; bp = k; bi = 0; }
        }
        if (!box) for (int j = 0; j < copies; j++) for (int k = 0; k < n; k++) {
            double t, m; if (!cross_tri(&rays[i], &world[(j * n + k) * 3], &t, &m)) continue;
            if (fabs(m) < 1e-4) grazing = YES;
            if (m >= 0 && t < best) { best = t; bp = k; bi = j; }
        }
        cpuHits += bp >= 0; gpuHits += h[i].t >= 0;
        if (grazing) { skipped++; continue; }
        BOOL ok = bp < 0 ? h[i].t == -1 && h[i].prim == -1
                         : fabs(h[i].t - best) < 1e-3 && h[i].prim == bp && h[i].inst == bi;
        if (!ok && wrong++ < 5) printf("  ray %d: cpu t=%g prim=%d inst=%d, gpu t=%g prim=%d inst=%d\n", i, bp < 0 ? -1 : best, bp, bi, h[i].t, h[i].prim, h[i].inst);
    }
    printf("%s: rays %d, cpu hits %d, gpu hits %d, wrong %d, skipped (edge) %d\n", argv[2], RAYS, cpuHits, gpuHits, wrong, skipped);
    _exit(wrong != 0);
}}
