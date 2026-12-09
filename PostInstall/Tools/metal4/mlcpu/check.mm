// For each case: run X.mlpackage with Core ML on the CPU only, run X.mtlpackage with our reader, compare.
// Core ML is the reference a GPU implementation will be checked against too.
#import <CoreML/CoreML.h>
#import "../../rt/mlgpu.h"

// flat row-order index -> element, whatever the array's own strides are
static float element(MLMultiArray *a, long i) {
    NSMutableArray *index = [NSMutableArray array];
    for (long d = a.shape.count - 1; d >= 0; d--) {
        [index insertObject:@(i % a.shape[d].longValue) atIndex:0];
        i /= a.shape[d].longValue;
    }
    return [a objectForKeyedSubscript:index].floatValue;
}

static bool gpu;  // run the graph with our kernels instead of the CPU runner

static NSData *onGPU(NSURL *package, NSData *x, unsigned long outLength, NSString **why) {
    static id<MTLDevice> dev;
    static id<MTLCommandQueue> queue;
    static id<MTLLibrary> kernels;
    NSError *e = nil;
    if (!dev) {
        dev = MTLCreateSystemDefaultDevice();
        queue = [dev newCommandQueue];
        kernels = graphKernels(dev, &e);
    }
    if (!kernels) { *why = e.localizedDescription; return nil; }
    Graph g;
    if ((*why = graphParse(package, g))) return nil;
    if (!graphFitsGPU(g)) { *why = @"too large for the GPU runner"; return nil; }
    id<MTLBuffer> in = [dev newBufferWithBytes:x.bytes length:x.length options:MTLResourceStorageModeShared];
    id<MTLBuffer> out = [dev newBufferWithLength:outLength options:MTLResourceStorageModeShared];
    std::map<std::string, GraphTensor> io;
    io[g.inputs[0].first] = {in, 0, wexml::packedStrides(g.nodes[g.inputs[0].second].t.shape)};
    io[g.outputs[0].first] = {out, 0, wexml::packedStrides(g.nodes[g.outputs[0].second].t.shape)};
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [cb computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
    __block id<MTLCommandBuffer> live = cb;
    __block id<MTLComputeCommandEncoder> last = encoder;
    __block int cuts = 0;
    NSMutableArray *earlier = [NSMutableArray array];
    double budget = getenv("WEXML_BUDGET") ? atof(getenv("WEXML_BUDGET")) : 1e8;
    *why = graphEncode(g, kernels, encoder, io, [NSMutableDictionary dictionary], ^(id<MTLComputeCommandEncoder> old) {
        [old endEncoding];
        [live commit];
        [earlier addObject:live];
        live = [queue commandBuffer];
        cuts++;
        return last = [live computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
    }, budget);
    [last endEncoding];
    if (*why) return nil;
    cb = live;
    [cb commit];
    [cb waitUntilCompleted];
    if (getenv("WEXML_TIME")) {   // what the graph is made of
        std::map<std::string, int> ops; for (auto &n : g.nodes) ops[n.op.UTF8String]++;
        for (auto &n : g.nodes) {
            if ([n.op isEqual:@"constant"] || [n.op isEqual:@"argument"]) continue;
            if (wexml::count(n.t.shape) < 20000 && ![n.op isEqual:@"matmul"]) continue;
            printf("  %s", n.op.UTF8String); for (long d : n.t.shape) printf(" %ld", d);
            if ([n.op isEqual:@"matmul"]) printf("  (inner %ld)", g.nodes[n.in[0]].t.shape.back());
            printf("\n");
        }
        printf("%zu nodes:", g.nodes.size()); for (auto &kv : ops) printf(" %s=%d", kv.first.c_str(), kv.second); printf("\n");
    }
    if (getenv("WEXML_TIME")) {   // all the command buffers: first start to last end, and what the GPU spent in them
        double busy = cb.GPUEndTime - cb.GPUStartTime, from = earlier.count ? [earlier[0] GPUStartTime] : cb.GPUStartTime;
        for (id<MTLCommandBuffer> b in earlier) busy += b.GPUEndTime - b.GPUStartTime;
        printf("GPU time %.1f ms (first start to last end %.1f ms)\n", 1000 * busy, 1000 * (cb.GPUEndTime - from));
        if (getenv("WEXML_PROFILE")) {   // with WEXML_BUDGET=1 every dispatch is a command buffer of its own: its time, in order
            NSMutableArray *all = [earlier mutableCopy]; [all addObject:cb];
            for (NSUInteger k = 0; k < all.count; k++) { id<MTLCommandBuffer> b = all[k]; printf("  step %lu: %.0f us\n", (unsigned long)k, 1e6 * (b.GPUEndTime - b.GPUStartTime)); }
        }
    }
    for (id<MTLCommandBuffer> b in earlier)
        if (b.error) { *why = b.error.localizedDescription; return nil; }
    if (getenv("WEXML_TIME") && cuts) printf("cut into %d command buffers\n", cuts + 1);
    if (cb.error) { *why = cb.error.localizedDescription; return nil; }
    return [NSData dataWithBytes:out.contents length:out.length];
}

static bool check(NSString *dir, NSString *name) {
    NSError *e = nil;
    NSURL *source = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%@/%@.mlpackage", dir, name]];
    NSURL *built = [MLModel compileModelAtURL:source error:&e];
    MLModelConfiguration *config = [MLModelConfiguration new];
    config.computeUnits = MLComputeUnitsCPUOnly;
    MLModel *model = built ? [MLModel modelWithContentsOfURL:built configuration:config error:&e] : nil;
    if (!model) { printf("FAIL %s load: %s\n", name.UTF8String, e.localizedDescription.UTF8String); return false; }

    NSString *inName = model.modelDescription.inputDescriptionsByName.allKeys.firstObject;
    NSString *outName = model.modelDescription.outputDescriptionsByName.allKeys.firstObject;
    MLMultiArrayConstraint *c = model.modelDescription.inputDescriptionsByName[inName].multiArrayConstraint;
    bool half = c.dataType == MLMultiArrayDataTypeFloat16, ids = c.dataType == MLMultiArrayDataTypeInt32;
    MLMultiArray *x = [[MLMultiArray alloc] initWithShape:c.shape dataType:c.dataType error:&e];
    NSMutableData *raw = [NSMutableData dataWithLength:x.count * (half ? 2 : 4)];
    for (long i = 0; i < x.count; i++) {
        float f = (i % 13) * 0.25f - 1.5f;
        if (ids) f = i % 7;
        if (getenv("WEXML_REAL")) f *= 0.002f;
        // models of others end their features with ids into tables: whole numbers there
        if (getenv("WEXML_REAL") && i >= x.count - 2) f = i == x.count - 2 ? 7 : 1234;
        x[i] = @(f);
        if (ids) ((int32_t *)raw.mutableBytes)[i] = (int32_t)f;
        else if (half) ((_Float16 *)raw.mutableBytes)[i] = f;
        else ((float *)raw.mutableBytes)[i] = f;
    }
    id<MLFeatureProvider> in = [[MLDictionaryFeatureProvider alloc] initWithDictionary:@{inName: x} error:&e];
    id<MLFeatureProvider> result = [model predictionFromFeatures:in error:&e];
    if (getenv("WEXML_TIME")) {   // wall clock of the reference, best of 3
        double best = 1e9;
        for (int k = 0; k < 3; k++) { CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent(); [model predictionFromFeatures:in error:&e]; best = MIN(best, CFAbsoluteTimeGetCurrent() - t0); }
        printf("Core ML (CPU only) %.1f ms\n", 1000 * best);
    }
    MLMultiArray *y = [[result featureValueForName:outName] multiArrayValue];
    // a classifier answers with probabilities by label; the graph has them in a row of its own order: compare them sorted
    bool classes = false;
    for (NSString *key in result.featureNames) {
        NSDictionary *byLabel = [result featureValueForName:key].dictionaryValue;
        if (!byLabel.count) continue;
        NSArray *sorted = [byLabel.allValues sortedArrayUsingSelector:@selector(compare:)];
        y = [[MLMultiArray alloc] initWithShape:@[@(sorted.count)] dataType:MLMultiArrayDataTypeFloat32 error:&e];
        for (NSUInteger i = 0; i < sorted.count; i++) y[i] = sorted[i];
        outName = @"Identity";
        classes = true;
    }
    if (!y) { printf("FAIL %s run: %s\n", name.UTF8String, e.localizedDescription.UTF8String); return false; }

    NSString *why = nil;
    NSURL *package = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%@/%@.mtlpackage", dir, name]];
    if (getenv("WEXML_TIME") && !gpu) {
        double best = 1e9;
        for (int k = 0; k < 3; k++) { CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent(); NSString *w = nil; runGraph(package, @{inName: raw}, &w); best = MIN(best, CFAbsoluteTimeGetCurrent() - t0); }
        printf("our CPU runner (includes reading the package) %.1f ms\n", 1000 * best);
    }
    NSData *ours = gpu ? onGPU(package, raw, y.count * (half ? 2 : 4), &why) : runGraph(package, @{inName: raw}, &why)[outName];
    if (ours && gpu && getenv("WEXML_STRESS")) {   // the same graph again and again: does the answer ever change?
        int runs = atoi(getenv("WEXML_STRESS")), differ = 0;
        for (int k = 0; k < runs; k++) {
            NSString *w = nil;
            NSData *again = onGPU(package, raw, y.count * (half ? 2 : 4), &w);
            if (![again isEqualToData:ours]) {
                if (!differ) { const float *a = (const float *)ours.bytes, *b = (const float *)again.bytes; for (NSUInteger q = 0; q < ours.length / 4 && !half; q++) if (a[q] != b[q]) { printf("  run %d, element %lu: %g first, %g now\n", k, (unsigned long)q, a[q], b[q]); break; } }
                differ++;
            }
        }
        printf("STRESS %s: %d of %d runs differ from the first\n", name.UTF8String, differ, runs);
    }
    if (!ours && gpu && [why containsString:@"too large for the GPU runner"]) { printf("SKIP %s: %s (the driver runs it on the CPU)\n", name.UTF8String, why.UTF8String); return true; }
    if (!ours) { printf("FAIL %s reader: %s\n", name.UTF8String, why.UTF8String); return false; }
    bool whole = y.dataType == MLMultiArrayDataTypeInt32;
    if ((long)ours.length != y.count * (half ? 2 : 4)) { printf("FAIL %s: result size\n", name.UTF8String); return false; }
    if (classes) {
        NSMutableData *sorted = [ours mutableCopy];
        std::sort((float *)sorted.mutableBytes, (float *)sorted.mutableBytes + sorted.length / 4);
        ours = sorted;
    }
    int bad = 0;
    float worst = 0, largest = 0;
    for (long i = 0; i < y.count; i++) {
        float want = element(y, i), got = whole ? (float)((const int32_t *)ours.bytes)[i] :
            half ? (float)((const _Float16 *)ours.bytes)[i] : ((const float *)ours.bytes)[i];
        float off = fabsf(got - want) / MAX(1, fabsf(want));
        worst = MAX(worst, off);
        largest = MAX(largest, fabsf(want));
        if (!(off <= (half ? 1e-2 : 1e-4)) && bad++ < 3) printf("  element %ld: Core ML %g, ours %g\n", i, want, got);
    }
    printf("%s %s: %d/%ld wrong, worst error %g, largest value %g\n", bad ? "FAIL" : "PASS", name.UTF8String, bad, y.count,
           worst, largest);
    return !bad;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        int failed = 0;
        gpu = getenv("WEXML_GPU") != NULL;
        for (int i = 2; i < argc; i++) failed += !check(@(argv[1]), @(argv[i]));
        return failed != 0;
    }
}
