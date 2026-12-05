// Recursion through a visible function table (unrolled by wexlink.mm), compared with the CPU.
//   check          build the pipeline and encode; nothing is sent to the GPU
//   check run      execute on the GPU
#import <Metal/Metal.h>
enum { N = 3072 };
static uint32_t fact(uint32_t n) { return n < 2 ? 1 : n * fact(n - 1) + 1; }
static uint32_t fib(uint32_t n) { return n < 2 ? n : fib(n - 1) * 3 + fib(n - 2); }
static uint32_t pong(uint32_t n);
static uint32_t ping(uint32_t n) { return n == 0 ? 5 : pong(n - 1) * 3 + 1; }
static uint32_t pong(uint32_t n) { return n == 0 ? 9 : ping(n - 1) * 5 + 2; }
static void die(NSString *what, NSError *e) { printf("%s: %s\n", what.UTF8String, e.localizedDescription.UTF8String ?: "nil"); exit(1); }
int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        BOOL run = argc > 2 && !strcmp(argv[2], "run");
        id<MTLDevice> d = MTLCreateSystemDefaultDevice();
        NSError *e = nil;
        NSString *src = [[NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:&e] stringByAppendingFormat:@"// %u\n", arc4random()];
        id<MTLLibrary> l = [d newLibraryWithSource:src options:nil error:&e]; if (!l) die(@"library", e);
        NSArray *names = @[@"fact", @"fib", @"ping"];
        NSMutableArray *linked = [NSMutableArray new];
        for (NSString *n in @[@"fact", @"fib", @"ping", @"pong"]) [linked addObject:[l newFunctionWithName:n]];
        MTLComputePipelineDescriptor *p = [MTLComputePipelineDescriptor new]; p.computeFunction = [l newFunctionWithName:@"k"];
        MTLLinkedFunctions *lf = [MTLLinkedFunctions new]; lf.functions = linked; p.linkedFunctions = lf;
        p.maxCallStackDepth = 100;
        id<MTLComputePipelineState> deep = [d newComputePipelineStateWithDescriptor:p options:0 reflection:nil error:&e];
        BOOL refused = !deep && [e.localizedDescription containsString:@"only unrolled"];
        printf("depth 100  %s\n", refused ? "refused as it should be" : "WRONG: not refused");
        p.maxCallStackDepth = 11;
        id<MTLComputePipelineState> s = [d newComputePipelineStateWithDescriptor:p options:0 reflection:nil error:&e]; if (!s) die(@"pipeline", e);
        MTLVisibleFunctionTableDescriptor *td = [MTLVisibleFunctionTableDescriptor new]; td.functionCount = 3;
        id<MTLVisibleFunctionTable> table = [s newVisibleFunctionTableWithDescriptor:td];
        for (int i = 0; i < 3; i++) [table setFunction:[s functionHandleWithFunction:[linked objectAtIndex:[@[@"fact", @"fib", @"ping", @"pong"] indexOfObject:names[i]]]] atIndex:i];
        id<MTLBuffer> out = [d newBufferWithLength:N * 4 options:0], in = [d newBufferWithLength:N * 4 options:0];
        uint32_t *v = in.contents; for (int i = 0; i < N; i++) v[i] = (i / 3) % 12;          // depths 0 to 11
        id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLComputeCommandEncoder> k = [c computeCommandEncoder];
        [k setComputePipelineState:s]; [k setBuffer:out offset:0 atIndex:0]; [k setBuffer:in offset:0 atIndex:1]; [k setVisibleFunctionTable:table atBufferIndex:2];
        [k dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(32, 1, 1)]; [k endEncoding];
        if (!run) { puts("recursion  pipeline and encoding ok (not executed)"); return !refused; }
        [c commit]; [c waitUntilCompleted];
        if (c.status != MTLCommandBufferStatusCompleted) die(@"GPU", c.error);
        int wrong[3] = {0};
        for (int i = 0; i < N; i++) { uint32_t (*f[3])(uint32_t) = {fact, fib, ping}; wrong[i % 3] += ((uint32_t *)out.contents)[i] != f[i % 3](v[i]); }
        for (int i = 0; i < 3; i++) printf("%-10s values %d, wrong %d\n", [names[i] UTF8String], N / 3, wrong[i]);
        return !refused || wrong[0] || wrong[1] || wrong[2];
    }
}
