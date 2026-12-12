// Mesh draws for the TGL driver, which has none. Metal itself already turns mesh and object shaders into compute kernels
// and an emulation vertex shader; what is missing is encoding the draw. Nothing is touched until a process creates its
// first mesh pipeline; from then on every render encoder is a recorder. At endEncoding the object and mesh stages of the
// recorded mesh draws run in a compute encoder (Apple's emulation pipelines and prefix sum kernels, in the order the
// Intel Ice Lake driver uses), then the real render encoder replays the recorded calls, each mesh draw becoming an
// indirect draw with the emulation vertex shader.
// Limits: a mesh draw without an object stage takes at most 8192 threadgroups (indirect ones 1024, larger ones draw
// nothing); behind an object stage only the first 1024 mesh threadgroups of a draw are rasterised; every mesh draw
// allocates its own buffer of 13 MB or more; no parallel render encoders, no mesh draws in indirect command buffers,
// no function tables in the object and mesh stages; render encoders opened before the first mesh pipeline stay as they were.
// Built into the driver copy by bundle.sh; with -DWEXMESHTEST it hooks a single test process instead (../mesh/run.sh).
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <objc/message.h>

typedef void (^RenderOp)(id<MTLRenderCommandEncoder>);
typedef void (^ComputeOp)(id<MTLComputeCommandEncoder>);
typedef NSMutableDictionary<NSString *, NSArray<ComputeOp> *> Bindings;

static const NSUInteger PER_SCALE = 1024, MOST_SCALE = 8;   // meshlets one unit of the emulation buffer holds

__attribute__((noreturn)) static void fail(NSString *what) { fprintf(stderr, "wexmesh: unsupported: %s\n", what.UTF8String); abort(); }
static id get(id o, NSString *key) { return [o valueForKey:key]; }
static unsigned num(id o, NSString *key) { return [get(o, key) unsignedIntValue]; }

@class WexMeshDraw;
#ifdef WEXMESHTEST
static NSMutableArray *kept;                              // MESH_DUMP=1: what each draw left in its buffer, printed at exit
#endif
// how the application asked for the draw: threadgroups, threads, or threadgroups read from a buffer
@interface WexMeshDraw : NSObject { @public id pso; MTLSize grid, objectGroup, meshGroup; BOOL threads; id<MTLBuffer> indirect; NSUInteger indirectOffset, scale;
    NSArray<NSArray<ComputeOp> *> *objectOps, *meshOps; id<MTLBuffer> memory, guarded; id<MTLComputePipelineState> guard, totals; } @end
@implementation WexMeshDraw @end

@interface WexMeshEncoder : NSProxy {
    @public id<MTLCommandBuffer> commands; MTLRenderPassDescriptor *pass; IMP make; Class real; NSString *name; id pipeline;
    NSMutableArray<RenderOp> *render; NSMutableArray<ComputeOp> *before; Bindings *object, *mesh; NSMutableArray<WexMeshDraw *> *draws;
    NSMutableDictionary<NSNumber *, NSMutableArray<RenderOp> *> *vertex;
}
@end

// Our own kernels. guard: an indirect draw's grid is only known to the GPU; copy it where the emulation wants it, or
// nothing if it does not fit. totals: Apple's first prefix sum takes a group's total from the exclusive sum at its last
// meshlet, so the 1024th meshlet of a full group is never drawn; add its primitives back before the next kernel.
static NSString *const HELPERS =
    @"kernel void wexmesh_guard(constant uint &limit [[buffer(0)]], const device uint *in [[buffer(1)]], device uint *header [[buffer(2)]], device uint *out [[buffer(3)]]) {\n"
    "    uint x = in[0], y = in[1], z = in[2];\n"
    "    if (x > limit || y > limit || z > limit || x * y > limit || x * y * z > limit) x = y = z = 0;\n"
    "    header[1] = out[0] = x; header[2] = out[1] = y; header[3] = out[2] = z;\n}\n"
    "kernel void wexmesh_totals(device uchar *buffer [[buffer(0)]], uint group [[thread_position_in_grid]]) {\n"
    "    const device uint *header = (const device uint *)buffer; device uchar *data = buffer + 128;\n"
    "    const device uint *primitives = (const device uint *)(data + header[0x48 / 4]);\n"
    "    device uint *total = (device uint *)(data + header[0x58 / 4]) + 4 * group;\n"
    "    total[1] += primitives[group * 1024 + 1023]; total[2] = total[1] * header[0x44 / 4];\n}\n";
typedef struct { id<MTLComputePipelineState> guard, totals; } Helpers;
static Helpers helpers(id<MTLDevice> d) {
    static id<MTLComputePipelineState> guard, totals; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSError *e = nil;
        id<MTLLibrary> l = [d newLibraryWithSource:HELPERS options:nil error:&e];
        guard = [d newComputePipelineStateWithFunction:[l newFunctionWithName:@"wexmesh_guard"] error:&e];
        totals = [d newComputePipelineStateWithFunction:[l newFunctionWithName:@"wexmesh_totals"] error:&e];
        if (!guard || !totals) fail([@"no helper pipelines: " stringByAppendingString:e.localizedDescription ?: @""]);
    });
    return (Helpers){guard, totals};
}

static void apply(id<MTLComputeCommandEncoder> c, NSArray<NSArray<ComputeOp> *> *bindings) {
    for (NSArray<ComputeOp> *slot in bindings) for (ComputeOp op in slot) op(c);
}
static void run(id<MTLComputeCommandEncoder> c, WexMeshDraw *d, MTLSize group) {
    if (d->indirect) [c dispatchThreadgroupsWithIndirectBuffer:d->guarded indirectBufferOffset:0 threadsPerThreadgroup:group];
    else if (d->threads) [c dispatchThreads:d->grid threadsPerThreadgroup:group];
    else [c dispatchThreadgroups:d->grid threadsPerThreadgroup:group];
}
// Every step below reads what the step before it wrote, and each gets its own encoder. Inside one serial encoder the
// driver does not reliably order them: the object prefix sum read the grids as zero in about one draw in five, while the
// same buffer held them afterwards; with an encoder boundary in between, 200 draws in a row were right (GPU, mesh_check
// objects). Its memoryBarrier calls do nothing in a serial encoder. Which flush is missing has not been established.
static id<MTLComputeCommandEncoder> step(id<MTLCommandBuffer> commands, NSArray<ComputeOp> *before) {
    id<MTLComputeCommandEncoder> c = [commands computeCommandEncoder];
    c.label = @"mesh emulation";
    for (ComputeOp op in before) op(c);                   // residency and fences of the application
    return c;
}
// one emulated mesh draw, object and mesh stage
static void compute(id<MTLCommandBuffer> commands, NSArray<ComputeOp> *before, WexMeshDraw *d) {
    uint32_t *h = d->memory.contents;
    id objectPSO = get(d->pso, @"emulationObjectShaderPSO");
    id<MTLComputeCommandEncoder> c;
    if (d->indirect) {
        uint32_t limit = PER_SCALE;
        c = step(commands, before);
        [c setComputePipelineState:d->guard];
        [c setBytes:&limit length:sizeof limit atIndex:0];
        [c setBuffer:d->indirect offset:d->indirectOffset atIndex:1];
        [c setBuffer:d->memory offset:0 atIndex:2];
        [c setBuffer:d->guarded offset:0 atIndex:3];
        [c dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
        [c endEncoding];
    }
    if (objectPSO) {
        c = step(commands, before);
        [c setComputePipelineState:objectPSO];
        apply(c, d->objectOps);
        [c setBuffer:d->memory offset:0 atIndex:num(d->pso, @"emulationObjectShaderIntermediateBufferSlot")];
        run(c, d, d->objectGroup);
        [c endEncoding];
    }
    // turns the grid (ours, or the ones the object stage asked for) into dispatch arguments for the mesh stage
    c = step(commands, before);
    [c setComputePipelineState:get(d->pso, objectPSO ? @"emulationObjectPrefixSumPSO" : @"emulationNoObjectPrefixSumPSO")];
    [c setThreadgroupMemoryLength:0x2000 atIndex:0];
    [c setBuffer:d->memory offset:0 atIndex:30];
    [c dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(512, 1, 1)];
    [c endEncoding];

    c = step(commands, before);
    [c setComputePipelineState:get(d->pso, @"emulationMeshShaderPSO")];
    apply(c, d->meshOps);
    [c setBuffer:d->memory offset:0 atIndex:num(d->pso, @"emulationMeshShaderIntermediateBufferSlot")];
    if (objectPSO) [c dispatchThreadgroupsWithIndirectBuffer:d->memory indirectBufferOffset:h[0x34 / 4] + 128 threadsPerThreadgroup:d->meshGroup];
    else run(c, d, d->meshGroup);
    [c endEncoding];

    // counts the primitives each meshlet produced and writes the arguments of the draw
    NSString *keys[3] = {@"emulationMeshPrefixSum1PSO", @"emulationMeshPrefixSum2PSO", @"emulationMeshPrefixSum3PSO"};
    for (int i = 0; i < 3; i++) {
        c = step(commands, before);
        [c setComputePipelineState:get(d->pso, keys[i])];
        // the second kernel's 512 threads all write two words each, whatever the scale: the 32 * scale bytes the Ice Lake
        // driver gives it let them overwrite the running totals as soon as the scale is above 1
        [c setThreadgroupMemoryLength:i == 1 ? 0x1000 : 0x8000 atIndex:0];
        [c setBuffer:d->memory offset:0 atIndex:30];
        [c dispatchThreadgroups:MTLSizeMake(i == 1 ? 1 : d->scale, 1, 1) threadsPerThreadgroup:MTLSizeMake(512, 1, 1)];
        [c endEncoding];
        BOOL fix = i == 0;
#ifdef WEXMESHTEST
        fix &= !getenv("MESH_NOFIX");
#endif
        if (fix) {
            c = step(commands, before);
            [c setComputePipelineState:d->totals];
            [c setBuffer:d->memory offset:0 atIndex:0];
            [c dispatchThreads:MTLSizeMake(d->scale, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
            [c endEncoding];
        }
    }
}

#ifdef WEXMESHTEST
static void words(const char *what, const uint8_t *p, size_t at, int n) {
    printf("%s @%zu:", what, at);
    for (int i = 0; i < n; i++) printf(" %u", ((const uint32_t *)(p + at))[i]);
    puts("");
}
static void dump(void) {
    for (WexMeshDraw *d in kept) {
        const uint8_t *p = d->memory.contents; const uint32_t *h = (const uint32_t *)p; const uint8_t *data = p + 128;
        printf("-- draw %lux%lux%lu\n", d->grid.width, d->grid.height, d->grid.depth);
        uint32_t scale = h[0x10 / 4], nonzero = 0; unsigned long primitives = 0;
        const uint32_t *counts = (const uint32_t *)(data + h[0x48 / 4]), *entries = (const uint32_t *)(data + h[0x58 / 4]);
        for (uint32_t i = 0; i < 1024 * scale; i++) { nonzero += counts[i] != 0; primitives += counts[i]; }
        printf("scale %u: meshlets with primitives %u, primitives %lu, vertices to draw %u, running totals per 1024:", scale, nonzero, primitives, *(const uint32_t *)(data + h[0x60 / 4]));
        for (uint32_t i = 0; i < scale; i++) printf(" %u", entries[4 * i + 1]);
        puts("");
        if (getenv("MESH_DUMP")[0] == 's') continue;
        if (getenv("MESH_DUMP")[0] == 'l') {                       // the object stage's side
            words("grid", p, 4, 3);
            words("grids the objects asked for", data, h[0x2c / 4], 16);
            words("object running totals", data, h[0x30 / 4], 8);
            words("mesh dispatch arguments", data, h[0x34 / 4], 4);
            words("primitives per meshlet", data, h[0x48 / 4], 20);
            words("draw arguments", data, h[0x60 / 4], 4);
            continue;
        }
        words("header", p, 0, 32);
        words("grid per iteration", data, h[0x2c / 4], 8);
        words("mesh dispatch arguments", data, h[0x34 / 4], 8);
        words("primitive counts", data, h[0x48 / 4], 80);
        words("prefix groups", data, h[0x58 / 4], 8);
        words("draw arguments", data, h[0x60 / 4], 8);
        words("output vertex ids", data, h[0x5c / 4], 48);
        words("offset 0x64", data, h[0x64 / 4], 24);
        words("indices", data, h[0x50 / 4], 24);
    }
}
#endif

// what a binding call replaces: the kind of thing and the index; nil for a call this does not know
static NSString *slotOf(NSString *s, NSInvocation *i) {
    NSDictionary<NSString *, NSArray *> *known = @{ @"setBuffer:offset:atIndex:": @[@"b", @4], @"setBufferOffset:atIndex:": @[@"b", @3],
        @"setTexture:atIndex:": @[@"t", @3], @"setSamplerState:atIndex:": @[@"s", @3], @"setSamplerState:lodMinClamp:lodMaxClamp:atIndex:": @[@"s", @5],
        @"setThreadgroupMemoryLength:atIndex:": @[@"m", @3] };
    NSArray *k = known[s];
    if (!k) return nil;
    NSUInteger index; [i getArgument:&index atIndex:[k[1] integerValue]];
    return [NSString stringWithFormat:@"%@%lu", k[0], (unsigned long)index];
}

#define EACH for (NSUInteger i = 0; i < r.length; i++)
#define AT (r.location + i)
#define SELF ((id<MTLRenderCommandEncoder>)self)

@implementation WexMeshEncoder
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s {
    return [real instanceMethodSignatureForSelector:s] ?: [NSClassFromString(@"_MTLCommandEncoder") instanceMethodSignatureForSelector:s];
}
- (BOOL)respondsToSelector:(SEL)s { return [self methodSignatureForSelector:s] != nil; }
- (BOOL)conformsToProtocol:(Protocol *)p { return [real conformsToProtocol:p]; }
- (BOOL)isKindOfClass:(Class)c { return [real isSubclassOfClass:c]; }
- (id<MTLDevice>)device { return commands.device; }
- (NSString *)label { return name; }
- (void)setLabel:(NSString *)l { name = [l copy]; }

- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)s {
    pipeline = s;
    [render addObject:^(id<MTLRenderCommandEncoder> r) { [r setRenderPipelineState:s]; }];
}
// bytes and arrays are only borrowed for the duration of the call
- (void)bytes:(const void *)p length:(NSUInteger)n render:(void (^)(id<MTLRenderCommandEncoder>, const void *))op vertexIndex:(NSInteger)index {
    NSData *copy = p ? [NSData dataWithBytes:p length:n] : nil;
    RenderOp o = ^(id<MTLRenderCommandEncoder> r) { op(r, copy.bytes); };
    [render addObject:o];
    if (index >= 0) vertex[@(index)] = [NSMutableArray arrayWithObject:o];
}
- (void)setVertexBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)x {
    [self bytes:p length:n render:^(id<MTLRenderCommandEncoder> r, const void *b) { [r setVertexBytes:b length:n atIndex:x]; } vertexIndex:x];
}
- (void)setVertexBytes:(const void *)p length:(NSUInteger)n attributeStride:(NSUInteger)stride atIndex:(NSUInteger)x {
    [self bytes:p length:n render:^(id<MTLRenderCommandEncoder> r, const void *b) { [r setVertexBytes:b length:n attributeStride:stride atIndex:x]; } vertexIndex:x];
}
- (void)setFragmentBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)x {
    [self bytes:p length:n render:^(id<MTLRenderCommandEncoder> r, const void *b) { [r setFragmentBytes:b length:n atIndex:x]; } vertexIndex:-1];
}
- (void)meshBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)x into:(Bindings *)stage {
    NSData *copy = [NSData dataWithBytes:p length:n];
    stage[[NSString stringWithFormat:@"b%lu", (unsigned long)x]] = @[^(id<MTLComputeCommandEncoder> c) { [c setBytes:copy.bytes length:n atIndex:x]; }];
}
- (void)setMeshBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)x { [self meshBytes:p length:n atIndex:x into:mesh]; }
- (void)setObjectBytes:(const void *)p length:(NSUInteger)n atIndex:(NSUInteger)x { [self meshBytes:p length:n atIndex:x into:object]; }
- (void)setViewports:(const MTLViewport *)v count:(NSUInteger)n {
    [self bytes:v length:n * sizeof *v render:^(id<MTLRenderCommandEncoder> r, const void *b) { [r setViewports:b count:n]; } vertexIndex:-1];
}
- (void)setScissorRects:(const MTLScissorRect *)v count:(NSUInteger)n {
    [self bytes:v length:n * sizeof *v render:^(id<MTLRenderCommandEncoder> r, const void *b) { [r setScissorRects:b count:n]; } vertexIndex:-1];
}
- (void)setVertexAmplificationCount:(NSUInteger)n viewMappings:(const MTLVertexAmplificationViewMapping *)v {
    [self bytes:v length:n * sizeof *v render:^(id<MTLRenderCommandEncoder> r, const void *b) { [r setVertexAmplificationCount:n viewMappings:b]; } vertexIndex:-1];
}

// array forms, one element at a time (the calls without stages are deprecated, but applications make them)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#define BUFFERS(Stage) - (void)set##Stage##Buffers:(const id<MTLBuffer> __unsafe_unretained [])b offsets:(const NSUInteger [])o withRange:(NSRange)r { EACH [SELF set##Stage##Buffer:b[i] offset:o[i] atIndex:AT]; }
#define TEXTURES(Stage) - (void)set##Stage##Textures:(const id<MTLTexture> __unsafe_unretained [])t withRange:(NSRange)r { EACH [SELF set##Stage##Texture:t[i] atIndex:AT]; }
#define SAMPLERS(Stage) - (void)set##Stage##SamplerStates:(const id<MTLSamplerState> __unsafe_unretained [])s withRange:(NSRange)r { EACH [SELF set##Stage##SamplerState:s[i] atIndex:AT]; } \
    - (void)set##Stage##SamplerStates:(const id<MTLSamplerState> __unsafe_unretained [])s lodMinClamps:(const float [])lo lodMaxClamps:(const float [])hi withRange:(NSRange)r { EACH [SELF set##Stage##SamplerState:s[i] lodMinClamp:lo[i] lodMaxClamp:hi[i] atIndex:AT]; }
#define TABLES(Stage, Kind) - (void)set##Stage##Kind##FunctionTables:(const id<MTL##Kind##FunctionTable> __unsafe_unretained [])t withBufferRange:(NSRange)r { EACH [SELF set##Stage##Kind##FunctionTable:t[i] atBufferIndex:AT]; }
BUFFERS(Vertex) BUFFERS(Fragment) BUFFERS(Mesh) BUFFERS(Object)
TEXTURES(Vertex) TEXTURES(Fragment) TEXTURES(Mesh) TEXTURES(Object)
SAMPLERS(Vertex) SAMPLERS(Fragment) SAMPLERS(Mesh) SAMPLERS(Object)
TABLES(Vertex, Visible) TABLES(Vertex, Intersection) TABLES(Fragment, Visible) TABLES(Fragment, Intersection)
- (void)setVertexBuffers:(const id<MTLBuffer> __unsafe_unretained [])b offsets:(const NSUInteger [])o attributeStrides:(const NSUInteger [])s withRange:(NSRange)r { EACH [SELF setVertexBuffer:b[i] offset:o[i] attributeStride:s[i] atIndex:AT]; }
- (void)useResources:(const id<MTLResource> __unsafe_unretained [])x count:(NSUInteger)n usage:(MTLResourceUsage)u { for (NSUInteger i = 0; i < n; i++) [SELF useResource:x[i] usage:u]; }
- (void)useResources:(const id<MTLResource> __unsafe_unretained [])x count:(NSUInteger)n usage:(MTLResourceUsage)u stages:(MTLRenderStages)s { for (NSUInteger i = 0; i < n; i++) [SELF useResource:x[i] usage:u stages:s]; }
- (void)useHeaps:(const id<MTLHeap> __unsafe_unretained [])x count:(NSUInteger)n { for (NSUInteger i = 0; i < n; i++) [SELF useHeap:x[i]]; }
- (void)useHeaps:(const id<MTLHeap> __unsafe_unretained [])x count:(NSUInteger)n stages:(MTLRenderStages)s { for (NSUInteger i = 0; i < n; i++) [SELF useHeap:x[i] stages:s]; }
#pragma clang diagnostic pop
- (void)memoryBarrierWithResources:(const id<MTLResource> __unsafe_unretained [])x count:(NSUInteger)n afterStages:(MTLRenderStages)a beforeStages:(MTLRenderStages)b {
    NSArray *held = [NSArray arrayWithObjects:x count:n];
    [render addObject:^(id<MTLRenderCommandEncoder> r) {
        __unsafe_unretained id<MTLResource> list[held.count ?: 1]; [held getObjects:list range:NSMakeRange(0, held.count)];
        [r memoryBarrierWithResources:list count:held.count afterStages:a beforeStages:b];
    }];
}

- (void)draw:(MTLSize)grid threads:(BOOL)threads indirect:(id<MTLBuffer>)indirect offset:(NSUInteger)offset objectGroup:(MTLSize)og meshGroup:(MTLSize)mg {
    if (![get(pipeline, @"usesMeshShaderEmulation") boolValue]) fail(@"mesh draw without an emulated mesh pipeline");
    BOOL hasObject = get(pipeline, @"emulationObjectShaderPSO") != nil;
    MTLSize groups = grid;
    if (threads) {
        MTLSize g = hasObject ? og : mg;
        groups = MTLSizeMake((grid.width + g.width - 1) / g.width, (grid.height + g.height - 1) / g.height, (grid.depth + g.depth - 1) / g.depth);
    }
    NSUInteger scale = 1, count = groups.width * groups.height * groups.depth;
    if (!indirect && !count) return;
    if (!hasObject && !indirect) while (scale * PER_SCALE < count) scale *= 2;      // the second prefix sum needs a power of two
    if (scale > MOST_SCALE) fail([NSString stringWithFormat:@"%lu mesh threadgroups in one draw", (unsigned long)count]);
    WexMeshDraw *d = [WexMeshDraw new];
    d->pso = pipeline; d->grid = grid; d->threads = threads; d->objectGroup = og; d->meshGroup = mg; d->scale = scale;
    d->objectOps = object.allValues; d->meshOps = mesh.allValues;
    uint32_t header[32] = {0};
    id<MTLDevice> device = commands.device;
    ((void (*)(id, SEL, void *, id, NSUInteger))objc_msgSend)(device, sel_getUid("writeMeshShaderEmulatorDataStructureHeader:meshShaderPSO:scalingFactor:"), header, pipeline, scale);
    if (!indirect) { header[1] = (uint32_t)groups.width; header[2] = (uint32_t)groups.height; header[3] = (uint32_t)groups.depth; }
    d->memory = [device newBufferWithLength:(NSUInteger)header[0] + 128 + 4096 options:MTLResourceStorageModeShared];
    Helpers help = helpers(device); d->totals = help.totals;
    if (indirect) { d->indirect = indirect; d->indirectOffset = offset; d->guard = help.guard; d->guarded = [device newBufferWithLength:16 options:MTLResourceStorageModeShared]; }
    if (!d->memory || (indirect && !d->guarded)) fail(@"no memory for the emulation buffer");
    memcpy(d->memory.contents, header, sizeof header);
    if (getenv("MESH_LOG")) fprintf(stderr, "wexmesh: draw %lux%lux%lu%s, object %d, scale %lu, buffer %lu bytes, primitive %u\n", grid.width, grid.height, grid.depth,
        indirect ? " (indirect)" : threads ? " threads" : "", hasObject, (unsigned long)scale, (unsigned long)d->memory.length, num(pipeline, @"emulationPrimitiveTopology"));
    [draws addObject:d];
#ifdef WEXMESHTEST
    if (getenv("MESH_DUMP")) { if (!kept) { kept = [NSMutableArray array]; atexit(dump); } if (getenv("MESH_DUMP")[0] == 'l') [kept removeAllObjects]; [kept addObject:d]; }
#endif
    NSUInteger slot = num(pipeline, @"emulationVertexShaderIntermediateBufferSlot");
    // Apple's property holds the topology class (also the vertices per primitive), not the primitive type: only triangle has the same number in both
    MTLPrimitiveType type;
    switch ((MTLPrimitiveTopologyClass)num(pipeline, @"emulationPrimitiveTopology")) {
    case MTLPrimitiveTopologyClassPoint: type = MTLPrimitiveTypePoint; break;
    case MTLPrimitiveTopologyClassLine: type = MTLPrimitiveTypeLine; break;
    case MTLPrimitiveTopologyClassTriangle: type = MTLPrimitiveTypeTriangle; break;
    default: fail(@"unknown mesh output topology");
    }
    NSUInteger arguments = header[0x60 / 4] + 128;
    NSArray<RenderOp> *restore = [vertex[@(slot)] copy];
    id<MTLBuffer> memory = d->memory;
    [render addObject:^(id<MTLRenderCommandEncoder> r) {
        [r setVertexBuffer:memory offset:0 atIndex:slot];
        [r drawPrimitives:type indirectBuffer:memory indirectBufferOffset:arguments];
        for (RenderOp op in restore) op(r);          // what the application had bound there
    }];
}
- (void)drawMeshThreadgroups:(MTLSize)grid threadsPerObjectThreadgroup:(MTLSize)og threadsPerMeshThreadgroup:(MTLSize)mg {
    [self draw:grid threads:NO indirect:nil offset:0 objectGroup:og meshGroup:mg];
}
- (void)drawMeshThreads:(MTLSize)grid threadsPerObjectThreadgroup:(MTLSize)og threadsPerMeshThreadgroup:(MTLSize)mg {
    [self draw:grid threads:YES indirect:nil offset:0 objectGroup:og meshGroup:mg];
}
- (void)drawMeshThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)b indirectBufferOffset:(NSUInteger)o threadsPerObjectThreadgroup:(MTLSize)og threadsPerMeshThreadgroup:(MTLSize)mg {
    [self draw:MTLSizeMake(0, 0, 0) threads:NO indirect:b offset:o objectGroup:og meshGroup:mg];
}

- (void)endEncoding {
    for (WexMeshDraw *d in draws) compute(commands, before, d);
    id<MTLRenderCommandEncoder> r = ((id (*)(id, SEL, id))make)(commands, @selector(renderCommandEncoderWithDescriptor:), pass);
    if (name) r.label = name;
    for (RenderOp op in render) op(r);
    [r endEncoding];
    render = nil; draws = nil; before = nil;
}

// everything else: recorded as it is, with its object arguments retained
- (void)forwardInvocation:(NSInvocation *)i {
    NSString *s = NSStringFromSelector(i.selector);
    NSMethodSignature *sig = i.methodSignature;
    if (strcmp(sig.methodReturnType, "v")) fail([s stringByAppendingString:@" (returns a value)"]);
    for (NSUInteger a = 2; a < sig.numberOfArguments; a++) { const char *t = [sig getArgumentTypeAtIndex:a]; while (*t == 'r') t++; if (*t == '^' || *t == '*') fail(s); }
    if ([s hasPrefix:@"drawMesh"]) fail(s);
    i.target = nil;                                   // retaining it would keep this recorder alive through itself
    [i retainArguments];
    BOOL isMesh = [s hasPrefix:@"setMesh"], isObject = [s hasPrefix:@"setObject"];
    if (isMesh || isObject) {
        NSString *as = [@"set" stringByAppendingString:[s substringFromIndex:isMesh ? 7 : 9]];
        NSString *slot = slotOf(as, i);
        if (!slot) fail(s);
        i.selector = NSSelectorFromString(as);
        ComputeOp op = ^(id<MTLComputeCommandEncoder> c) { [i invokeWithTarget:c]; };
        Bindings *stage = isMesh ? mesh : object;
        // a new offset goes on top of the buffer it belongs to, replacing an earlier new offset
        stage[slot] = [as isEqualToString:@"setBufferOffset:atIndex:"] && stage[slot] ? @[stage[slot][0], op] : @[op];
        return;
    }
    RenderOp op = ^(id<MTLRenderCommandEncoder> r) { [i invokeWithTarget:r]; };
    [render addObject:op];
    // the object and mesh stages run in the compute encoder: it needs the same residency and fences
    if ([s hasPrefix:@"useResource:"] || [s hasPrefix:@"useHeap:"] || [s hasPrefix:@"waitForFence:"]) {
        __unsafe_unretained id what; [i getArgument:&what atIndex:2];
        id held = what; NSUInteger usage = 0;
        if ([s hasPrefix:@"useResource:"]) { [i getArgument:&usage atIndex:3]; [before addObject:^(id<MTLComputeCommandEncoder> c) { [c useResource:held usage:usage]; }]; }
        else if ([s hasPrefix:@"useHeap:"]) [before addObject:^(id<MTLComputeCommandEncoder> c) { [c useHeap:held]; }];
        else [before addObject:^(id<MTLComputeCommandEncoder> c) { [c waitForFence:held]; }];
    }
    NSUInteger index;
    if ([s isEqualToString:@"setVertexBuffer:offset:atIndex:"]) { [i getArgument:&index atIndex:4]; vertex[@(index)] = [NSMutableArray arrayWithObject:op]; }
    else if ([s isEqualToString:@"setVertexBuffer:offset:attributeStride:atIndex:"]) { [i getArgument:&index atIndex:5]; vertex[@(index)] = [NSMutableArray arrayWithObject:op]; }
    else if ([s isEqualToString:@"setVertexBufferOffset:atIndex:"]) { [i getArgument:&index atIndex:3]; [vertex[@(index)] addObject:op]; }
    else if ([s isEqualToString:@"setVertexBufferOffset:attributeStride:atIndex:"]) { [i getArgument:&index atIndex:4]; [vertex[@(index)] addObject:op]; }
}
@end

static IMP originalMake;
static id make(id commands, SEL cmd, MTLRenderPassDescriptor *pass) {
    // a real encoder class is only needed for method signatures
    static Class real;
    if (!real) real = NSClassFromString(@"MTLIGAccelRenderCommandEncoder");
    WexMeshEncoder *e = [WexMeshEncoder alloc];
    e->commands = commands; e->pass = [pass copy]; e->make = originalMake; e->real = real;
    e->render = [NSMutableArray array]; e->before = [NSMutableArray array]; e->object = [NSMutableDictionary dictionary]; e->mesh = [NSMutableDictionary dictionary];
    e->draws = [NSMutableArray array]; e->vertex = [NSMutableDictionary dictionary];
    return (id)e;
}
// from here on the render encoders of this process are recorders
static void record(id<MTLDevice> d) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @autoreleasepool {
            Class c = object_getClass([[d newCommandQueue] commandBuffer]);
            SEL s = @selector(renderCommandEncoderWithDescriptor:);
            Method m = class_getInstanceMethod(c, s);
            if (!m || !NSClassFromString(@"MTLIGAccelRenderCommandEncoder")) { fprintf(stderr, "wexmesh: this driver has changed, mesh draws left out\n"); return; }
            originalMake = method_getImplementation(m);
            class_replaceMethod(c, s, (IMP)make, method_getTypeEncoding(m));
            if (getenv("MESH_LOG") || getenv("RTVERBOSE")) fprintf(stderr, "wexmesh: mesh draws added to %s\n", class_getName(c));
        }
    });
}
static void hook(Class c, SEL s, id (^with)(IMP *old)) {
    Method m = class_getInstanceMethod(c, s);
    if (!m) return;
    static IMP slots[8]; static int used;
    IMP *old = &slots[used++];
    *old = method_getImplementation(m);
    class_replaceMethod(c, s, imp_implementationWithBlock(with(old)), method_getTypeEncoding(m));
}
// every way of making a mesh pipeline turns the recorder on first
void wexMeshInstall(Class c) {
    SEL a = @selector(newRenderPipelineStateWithMeshDescriptor:error:);
    hook(c, a, ^id(IMP *old) { return ^id(id self, id p, NSError **e) { record(self); return ((id (*)(id, SEL, id, NSError **))*old)(self, a, p, e); }; });
    SEL b = @selector(newRenderPipelineStateWithMeshDescriptor:options:reflection:error:);
    hook(c, b, ^id(IMP *old) { return ^id(id self, id p, NSUInteger o, id *r, NSError **e) { record(self); return ((id (*)(id, SEL, id, NSUInteger, id *, NSError **))*old)(self, b, p, o, r, e); }; });
    SEL x = @selector(newRenderPipelineStateWithMeshDescriptor:completionHandler:);
    hook(c, x, ^id(IMP *old) { return ^void(id self, id p, id h) { record(self); ((void (*)(id, SEL, id, id))*old)(self, x, p, h); }; });
    SEL y = @selector(newRenderPipelineStateWithMeshDescriptor:options:completionHandler:);
    hook(c, y, ^id(IMP *old) { return ^void(id self, id p, NSUInteger o, id h) { record(self); ((void (*)(id, SEL, id, NSUInteger, id))*old)(self, y, p, o, h); }; });
}

#ifdef WEXMESHTEST
static id<MTLDevice> device(void) {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();      // not redirected: interposing leaves this image alone
    static dispatch_once_t once; dispatch_once(&once, ^{ wexMeshInstall(object_getClass(d)); });
    return d;
}
__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *with, *of; } table[] = {
    {(const void *)device, (const void *)MTLCreateSystemDefaultDevice}};
#endif
