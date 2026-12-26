// Visible function tables inside argument buffers (cases/argtab.metal), written both ways programs do it:
// through an argument encoder and by storing gpuResourceID. Compared with the CPU.
//   check          build the pipeline and encode; nothing is sent to the GPU
//   check run      execute on the GPU
// MODE=binary: the functions are compiled to binary and given as binaryFunctions; MODE=added: the pipeline is made
// without them and they are added afterwards (newComputePipelineStateWithAdditionalBinaryFunctions).
#import <Metal/Metal.h>
enum { N = 3072 };
static uint32_t op(int f, uint32_t x) { return f == 0 ? x * 3 : f == 1 ? x + 7 : x ^ 0xffff; }
static void die(NSString *what, NSError *e) { printf("%s: %s\n", what.UTF8String, e.localizedDescription.UTF8String ?: "nil"); exit(1); }
int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        BOOL run = argc > 2 && !strcmp(argv[2], "run");
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        NSError *e = nil;
        NSString *src = [[NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:&e] stringByAppendingFormat:@"// %u\n", arc4random()];
        id<MTLLibrary> l = [d newLibraryWithSource:src options:nil error:&e]; if (!l) die(@"library", e);
        NSMutableArray<id<MTLFunction>> *linked = [NSMutableArray new];
        const char *mode = getenv("MODE"); BOOL binary = mode && !strcmp(mode, "binary"), added = mode && !strcmp(mode, "added");
        for (NSString *n in @[@"triple", @"plus7", @"flip"]) {
            MTLFunctionDescriptor *fd = [MTLFunctionDescriptor functionDescriptor]; fd.name = n; fd.options = (binary || added) ? MTLFunctionOptionCompileToBinary : 0;
            id<MTLFunction> f = [l newFunctionWithDescriptor:fd error:&e]; if (!f) die(@"function", e); [linked addObject:f];
        }
        id<MTLFunction> kernel = [l newFunctionWithName:@"k"];
        MTLComputePipelineDescriptor *p = [MTLComputePipelineDescriptor new]; p.computeFunction = kernel;
        MTLLinkedFunctions *lf = [MTLLinkedFunctions new];
        if (binary) lf.binaryFunctions = linked; else if (!added) lf.functions = linked;
        p.linkedFunctions = lf; p.supportAddingBinaryFunctions = added;
        id<MTLComputePipelineState> s = [d newComputePipelineStateWithDescriptor:p options:0 reflection:nil error:&e]; if (!s) die(@"pipeline", e);
        if (added) { s = [s newComputePipelineStateWithAdditionalBinaryFunctions:linked error:&e]; if (!s) die(@"adding functions", e); }
        id<MTLVisibleFunctionTable> t[3];                                  // table j holds the functions rotated by j
        MTLVisibleFunctionTableDescriptor *td = [MTLVisibleFunctionTableDescriptor new]; td.functionCount = 3;
        for (int j = 0; j < 3; j++) { t[j] = [s newVisibleFunctionTableWithDescriptor:td]; for (int f = 0; f < 3; f++) [t[j] setFunction:[s functionHandleWithFunction:linked[(f + j) % 3]] atIndex:f]; }
        id<MTLBuffer> in = [d newBufferWithLength:N * 4 options:0], out = [d newBufferWithLength:N * 4 options:0];
        uint32_t *v = in.contents; for (int i = 0; i < N; i++) v[i] = i * 17 + 3;
        int bad = 0;
        for (int way = 0; way < 2; way++) {
            const char *name = way ? "resourceID" : "encoder";
            id<MTLArgumentEncoder> a = [kernel newArgumentEncoderWithBufferIndex:1];
            if (!a) { printf("%-10s no argument encoder\n", name); return 1; }
            id<MTLBuffer> args = [d newBufferWithLength:MAX(a.encodedLength, 64) options:0];
            [a setArgumentBuffer:args offset:0];
            [a setBuffer:in offset:0 atIndex:1]; *(uint32_t *)[a constantDataAtIndex:4] = 5;
            if (!way) {
                [a setVisibleFunctionTable:t[0] atIndex:0];
                id<MTLVisibleFunctionTable> two[2] = {t[1], t[2]}; [a setVisibleFunctionTables:two withRange:NSMakeRange(2, 2)];
            } else {                            // members at 0, 8, 16, 24 (bytes): where a program using Metal 3 style writes
                uint64_t *w = args.contents; MTLResourceID r0 = t[0].gpuResourceID, r1 = t[1].gpuResourceID, r2 = t[2].gpuResourceID;
                memcpy(&w[0], &r0, 8); memcpy(&w[2], &r1, 8); memcpy(&w[3], &r2, 8);
            }
            printf("%-10s length %lu, words %llx %llx %llx %llx\n", name, a.encodedLength, ((uint64_t *)args.contents)[0], ((uint64_t *)args.contents)[1], ((uint64_t *)args.contents)[2], ((uint64_t *)args.contents)[3]);
            id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLComputeCommandEncoder> x = [c computeCommandEncoder];
            [x setComputePipelineState:s]; [x setBuffer:out offset:0 atIndex:0]; [x setBuffer:args offset:0 atIndex:1];
            [x useResource:in usage:MTLResourceUsageRead];
            for (int j = 0; j < 3; j++) [x useResource:t[j] usage:MTLResourceUsageRead];
            [x dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)]; [x endEncoding];
            if (!run) { printf("%-10s pipeline and encoding ok (not executed)\n", name); continue; }
            [c commit]; [c waitUntilCompleted];
            if (c.status != MTLCommandBufferStatusCompleted) die(@"GPU", c.error);
            int wrong = 0;
            for (int i = 0; i < N; i++) wrong += ((uint32_t *)out.contents)[i] != op(i % 3, v[i]) + 1000u * op(((i / 6) % 3 + 1 + ((i / 3) & 1)) % 3, v[i]) + 5;
            printf("%-10s values %d, wrong %d\n", name, N, wrong); bad += wrong;
        }
        return bad != 0;
    }
}
