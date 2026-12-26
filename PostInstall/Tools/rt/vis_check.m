// A program using visible function tables, checked against the CPU. Built plain: it compiles cases/vis.metal itself.
//   vis_check <vis.metal> [run] [split]   without "run" the pipeline, tables and dispatch are created and nothing is
//   committed; "split" compiles the kernel and the visible functions as two separate libraries
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
static void need(BOOL ok, const char *what, NSError *e) { if (!ok) { printf("vis: %s %s\n", what, e.localizedDescription.UTF8String ?: ""); exit(1); } }
int main(int argc, char **argv) { @autoreleasepool {
    setbuf(stdout, NULL);
    if (argc < 2) return 2;
    BOOL go = NO, split = NO; for (int a = 2; a < argc; a++) { go |= !strcmp(argv[a], "run"); split |= !strcmp(argv[a], "split"); }
    enum { N = 6000 };
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); NSError *err = nil;
    NSString *source = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:nil];
    NSString *kernelSource = source, *functionSource = source;
    if (split) {                                   // functions: all above the kernel; kernel: all but the [[visible]] lines
        functionSource = [source substringToIndex:[source rangeOfString:@"kernel void"].location];
        NSMutableArray *keep = [NSMutableArray new];
        for (NSString *line in [source componentsSeparatedByString:@"\n"]) if (![line hasPrefix:@"[[visible]]"]) [keep addObject:line];
        kernelSource = [keep componentsJoinedByString:@"\n"];
    }
    id<MTLLibrary> lib = [d newLibraryWithSource:functionSource options:nil error:&err];
    need(lib != nil, "no library", err);
    id<MTLLibrary> kernels = split ? [d newLibraryWithSource:kernelSource options:nil error:&err] : lib;
    need(kernels != nil, "no kernel library", err);
    NSArray<NSString *> *ops = @[@"negK", @"addK", @"mulK"], *edits = @[@"twice", @"swizzle"];      // table order, not source order
    NSMutableArray<id<MTLFunction>> *all = [NSMutableArray new]; for (NSString *n in [ops arrayByAddingObjectsFromArray:edits]) [all addObject:[lib newFunctionWithName:n]];
    MTLComputePipelineDescriptor *cd = [MTLComputePipelineDescriptor new]; cd.computeFunction = [kernels newFunctionWithName:@"vis"];
    cd.linkedFunctions = [MTLLinkedFunctions new]; cd.linkedFunctions.functions = all;
    id<MTLComputePipelineState> ps = [d newComputePipelineStateWithDescriptor:cd options:0 reflection:nil error:&err];
    need(ps != nil, "no pipeline:", err);
    id<MTLVisibleFunctionTable> table[2];
    for (int t = 0; t < 2; t++) {
        NSArray<NSString *> *names = t ? edits : ops;
        MTLVisibleFunctionTableDescriptor *td = [MTLVisibleFunctionTableDescriptor new]; td.functionCount = names.count;
        table[t] = [ps newVisibleFunctionTableWithDescriptor:td]; need(table[t] != nil, "no table", nil);
        for (NSUInteger i = 0; i < names.count; i++) {
            id<MTLFunctionHandle> h = [ps functionHandleWithFunction:[lib newFunctionWithName:names[i]]]; need(h != nil, "no function handle", nil);
            [table[t] setFunction:h atIndex:i];
        }
    }
    id<MTLBuffer> in = [d newBufferWithLength:N * 4 options:MTLResourceStorageModeShared], out = [d newBufferWithLength:N * 4 options:MTLResourceStorageModeShared];
    float k = 7; id<MTLBuffer> p = [d newBufferWithBytes:&k length:4 options:MTLResourceStorageModeShared];
    for (int i = 0; i < N; i++) ((float *)in.contents)[i] = i % 101 - 50;
    memset(out.contents, 0xAB, out.length);
    id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLComputeCommandEncoder> e = [c computeCommandEncoder];
    [e setComputePipelineState:ps]; [e setBuffer:in offset:0 atIndex:0]; [e setBuffer:out offset:0 atIndex:1]; [e setBuffer:p offset:0 atIndex:2];
    [e setVisibleFunctionTable:table[0] atBufferIndex:3]; [e setVisibleFunctionTable:table[1] atBufferIndex:4];
    [e dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(16, 1, 1)]; [e endEncoding];
    if (!go) { printf("vis%s: encoded ok, simd %lu; nothing committed\n", split ? " split" : "", (unsigned long)ps.threadExecutionWidth); return 0; }
    [c commit]; [c waitUntilCompleted]; need(c.status == MTLCommandBufferStatusCompleted, "dispatch FAILED", c.error);
    int wrong = 0;
    for (int i = 0; i < N; i++) {
        float x = i % 101 - 50, r = i % 3 == 0 ? k - x : i % 3 == 1 ? x + k : x * k, v[4] = {r, 1, 2, 3};
        if ((i / 3) % 2 == 0) for (int j = 0; j < 4; j++) v[j] *= 2;
        else { float w[4] = {v[3], v[2], v[1], v[0]}; memcpy(v, w, sizeof v); }
        float want = v[0] + 10 * v[1] + 100 * v[2] + 1000 * v[3], got = ((float *)out.contents)[i];
        if (got != want && wrong++ < 5) printf("  %d: want %g got %g\n", i, want, got);
    }
    printf("vis%s: threads %d, wrong %d\n", split ? " split" : "", N, wrong);
    return wrong != 0;
}}
