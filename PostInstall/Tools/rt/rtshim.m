// Insert into an ordinary Metal program so it can use ray tracing on this GPU (experiment, see app.sh):
//   DYLD_INSERT_LIBRARIES=rtshim.dylib program
// Reports supportsRaytracing, relinks the program's ray tracing libraries with link.py and lets Apple's BVH builder
// create its pipelines. Does not reach programs protected against library insertion or sandboxed ones.
#include <dlfcn.h>
#include <unistd.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <zlib.h>
#import "builder_fix.h"
static IMP replace(Class c, SEL s, id block) {
    Method m = class_getInstanceMethod(c, s);   // may be inherited: override it on c only
    if (!m) return NULL;
    IMP old = method_getImplementation(m);
    class_replaceMethod(c, s, imp_implementationWithBlock(block), method_getTypeEncoding(m));
    return old;
}
// Intersection function tables without function pointers (see tables.py): the table is a buffer holding function ids
// and the buffers bound to it, the functions are linked into the pipeline's kernel, so pipelines need no linking.
static uint32_t functionId(NSString *name) { return (uint32_t)crc32(0, (const Bytef *)name.UTF8String, (uInt)strlen(name.UTF8String)); }
@interface WexHandle : NSObject
@property(nonatomic, copy) NSString *name; @property(nonatomic) MTLFunctionType functionType; @property(nonatomic, strong) id<MTLDevice> device;
@end
@implementation WexHandle
@end
@interface WexTable : NSObject
@property(nonatomic, strong) id<MTLBuffer> buffer; @property(nonatomic, strong) NSMutableDictionary<NSNumber *, id<MTLBuffer>> *bound;
@property(nonatomic) NSUInteger functionCount; @property(nonatomic, copy) NSString *label; @property(nonatomic, strong) id<MTLDevice> device;
@end
@implementation WexTable
- (MTLResourceID)gpuResourceID { MTLResourceID r; uint64_t a = self.buffer.gpuAddress; memcpy(&r, &a, 8); return r; }   // for programs that write argument buffers themselves
- (void)put:(uint32_t)fid at:(NSUInteger)i { NSAssert(i < self.functionCount, @"table index out of range"); ((uint32_t *)self.buffer.contents)[64 + i] = fid; }
- (void)setFunction:(WexHandle *)h atIndex:(NSUInteger)i { [self put:h ? functionId(h.name) : 0 at:i]; }
- (void)setFunctions:(const __unsafe_unretained id[])h withRange:(NSRange)r { for (NSUInteger i = 0; i < r.length; i++) [self setFunction:h[i] atIndex:r.location + i]; }
- (void)setOpaqueTriangleIntersectionFunctionWithSignature:(NSUInteger)s atIndex:(NSUInteger)i { [self put:1 at:i]; }
- (void)setOpaqueTriangleIntersectionFunctionWithSignature:(NSUInteger)s withRange:(NSRange)r { for (NSUInteger i = 0; i < r.length; i++) [self put:1 at:r.location + i]; }
- (void)setBuffer:(id<MTLBuffer>)b offset:(NSUInteger)o atIndex:(NSUInteger)i {
    NSAssert(i < 31, @"buffer index out of range"); ((uint64_t *)self.buffer.contents)[1 + i] = b ? b.gpuAddress + o : 0; self.bound[@(i)] = b;
}
- (void)setBuffers:(const id<MTLBuffer> __unsafe_unretained[])b offsets:(const NSUInteger[])o withRange:(NSRange)r { for (NSUInteger i = 0; i < r.length; i++) [self setBuffer:b[i] offset:o[i] atIndex:r.location + i]; }
@end
static WexTable *newTable(id<MTLDevice> d, NSUInteger count) __attribute__((ns_returns_retained)) {
    WexTable *t = [WexTable new]; t.device = d; t.functionCount = count; t.bound = [NSMutableDictionary new];
    t.buffer = [d newBufferWithLength:256 + 4 * MAX(count, 1) options:MTLResourceStorageModeShared];
    memset(t.buffer.contents, 0, t.buffer.length); *(uint32_t *)t.buffer.contents = (uint32_t)count; return t;
}
static void bindTable(id<MTLComputeCommandEncoder> e, id table, NSUInteger i) {
    if (!table) { [e setBuffer:nil offset:0 atIndex:i]; return; }
    if (![table isKindOfClass:WexTable.class]) { fprintf(stderr, "rtshim: a function table this shim did not create\n"); abort(); }
    WexTable *t = table; [e setBuffer:t.buffer offset:0 atIndex:i];
    for (id<MTLBuffer> b in t.bound.allValues) [e useResource:b usage:MTLResourceUsageRead];
}
// names of the functions of every library that was relinked: their [[visible]] ones are already inside its kernels
static NSMutableSet<NSString *> *linkedNames(void) { static NSMutableSet *s; static dispatch_once_t once; dispatch_once(&once, ^{ s = [NSMutableSet new]; }); return s; }
static BOOL emulatedVisible(NSString *name) { @synchronized (linkedNames()) { return [linkedNames() containsObject:name]; } }
#ifdef WEXNATIVE
// Tables are emulated by linking their functions into the kernel when its library is loaded, which only sees that
// library. A kernel whose pipeline links functions from elsewhere is linked here instead, from its unchanged bitcode.
// For that every function remembers which library, as the program shipped it, it came from.
static char originalKey, originKey;
static NSArray *originOf(id<MTLFunction> f) { return objc_getAssociatedObject(f, &originKey); }          // @[library, constants or NSNull]
static id remembered(id<MTLLibrary> lib, id<MTLFunction> f, id constants) {
    if (f) objc_setAssociatedObject(f, &originKey, @[objc_getAssociatedObject(lib, &originalKey) ?: lib, constants ?: NSNull.null], OBJC_ASSOCIATION_RETAIN);
    return f;
}
static void trackFunctions(void) {
    Class c = NSClassFromString(@"_MTLLibrary");
    if (!c) return;
    SEL one = @selector(newFunctionWithName:), with = @selector(newFunctionWithName:constantValues:error:);
    __block IMP o1 = replace(c, one, ^id(id self, NSString *n) { return remembered(self, ((id (*)(id, SEL, id))o1)(self, one, n), nil); });
    __block IMP o2 = replace(c, with, ^id(id self, NSString *n, id v, NSError **e) { return remembered(self, ((id (*)(id, SEL, id, id, NSError **))o2)(self, with, n, v, e), [v copy]); });
}
static id<MTLFunction> asShipped(id<MTLFunction> f) {
    NSArray *o = originOf(f);
    if (!o) return f;
    id<MTLLibrary> l = o[0];
    return (o[1] == NSNull.null ? [l newFunctionWithName:f.name] : [l newFunctionWithName:f.name constantValues:o[1] error:nil]) ?: f;
}
static BOOL fromElsewhere(id<MTLFunction> stage, NSArray<id<MTLFunction>> *linked) {
    NSArray *home = originOf(stage);
    for (id<MTLFunction> x in linked) if (!home || !originOf(x) || originOf(x)[0] != home[0]) return YES;
    return NO;
}
// nil when the pipeline needs nothing beyond what loading the kernel's library did; p itself when it needs more than
// that and it cannot be done, so that creating it fails instead of running without those functions
// nil: nothing to do; the stage itself: it needs the functions and they cannot be linked; else the stage with them in it.
// The container says what kind of function it holds, so there is one per kind.
static id<MTLFunction> joinedStage(id<MTLFunction> stage, NSArray<id<MTLFunction>> *functions) {
    if (!fromElsewhere(stage, functions)) return nil;
    NSData *bc = bitcodeOf(asShipped(stage));
    static const char *const marks[] = {"air.get_function_pointer_visible_function_table", "air.intersection_function_table"};
    if (!memmem(bc.bytes, bc.length, marks[0], strlen(marks[0])) && !memmem(bc.bytes, bc.length, marks[1], strlen(marks[1]))) return nil;
    NSMutableArray *linked = [NSMutableArray new], *names = [NSMutableArray new];
    for (id<MTLFunction> x in functions) {
        NSData *b = bitcodeOf(asShipped(x));
        if (!b || (x.functionType != MTLFunctionTypeVisible && x.functionType != MTLFunctionTypeIntersection)) return stage;
        [linked addObject:@[x.name, b, @(x.functionType == MTLFunctionTypeIntersection)]]; [names addObject:x.name];
    }
    NSData *empty = stage.functionType == MTLFunctionTypeVertex ? containerOf(stage.device, @"vertex void wexrt_function() {}")
                  : stage.functionType == MTLFunctionTypeFragment ? containerOf(stage.device, @"fragment void wexrt_function() {}") : emptyLibrary(stage.device);
    if (!empty) return stage;
    NSMutableString *log = [NSMutableString new];
    id<MTLFunction> f = rebuilt(stage.device, wexJoin(bc, stage.name, linked, empty, log), stage.name, "linking functions from other libraries", log);
    if (!f) return stage;
    @synchronized (linkedNames()) { [linkedNames() addObjectsFromArray:names]; }
    if (getenv("RTVERBOSE")) fprintf(stderr, "rtshim: %s linked with %lu function(s) at pipeline creation\n", stage.name.UTF8String, (unsigned long)linked.count);
    return f;
}
// nil when the pipeline needs nothing beyond what loading the kernel's library did; p itself when it needs more than
// that and it cannot be done, so that creating it fails instead of running without those functions
static MTLComputePipelineDescriptor *joined(MTLComputePipelineDescriptor *p) {
    id<MTLFunction> f = joinedStage(p.computeFunction, p.linkedFunctions.functions);
    if (!f) return nil;
    if (f == p.computeFunction) return p;
    MTLComputePipelineDescriptor *q = [p copy]; q.computeFunction = f; q.linkedFunctions = [MTLLinkedFunctions new]; return q;
}
#endif
#ifdef WEXNATIVE
// a recursive kernel whose pipeline asks for more levels than were unrolled: refused, as it would compute something else
static BOOL tooDeep(MTLComputePipelineDescriptor *p, NSError **error) {
    NSUInteger levels = wexRecursionLimit(p.computeFunction.name);
    if (!levels || p.maxCallStackDepth <= levels) return NO;
    NSString *why = [NSString stringWithFormat:@"%@: maxCallStackDepth %lu, but recursion is only unrolled %lu levels on this GPU", p.computeFunction.name, (unsigned long)p.maxCallStackDepth, (unsigned long)levels];
    fprintf(stderr, "rtshim: %s\n", why.UTF8String);
    if (error) *error = [NSError errorWithDomain:MTLLibraryErrorDomain code:MTLLibraryErrorCompileFailure userInfo:@{NSLocalizedDescriptionKey: why}];
    return YES;
}
#else
static BOOL tooDeep(MTLComputePipelineDescriptor *p, NSError **error) { return NO; }
#endif
static MTLComputePipelineDescriptor *unlinked(MTLComputePipelineDescriptor *p) {
    NSArray<id<MTLFunction>> *f = p.linkedFunctions.functions;
    if (!f.count) return p;
#ifdef WEXNATIVE
    MTLComputePipelineDescriptor *j = joined(p);
    if (j) return j;
#endif
    for (id<MTLFunction> x in f) if (x.functionType != MTLFunctionTypeIntersection && !(x.functionType == MTLFunctionTypeVisible && emulatedVisible(x.name))) return p;   // from elsewhere: leave it to fail
    MTLComputePipelineDescriptor *q = [p copy]; q.linkedFunctions = [MTLLinkedFunctions new]; return q;
}
static MTLRenderPipelineDescriptor *unlinkedRender(MTLRenderPipelineDescriptor *p) {
    if (![p isKindOfClass:MTLRenderPipelineDescriptor.class]) return p;
#ifdef WEXNATIVE
    // a stage that calls functions of another library is rebuilt with them inside; when that fails the pipeline is left to fail
    id<MTLFunction> jv = joinedStage(p.vertexFunction, p.vertexLinkedFunctions.functions), jf = joinedStage(p.fragmentFunction, p.fragmentLinkedFunctions.functions);
    if ((jv && jv == p.vertexFunction) || (jf && jf == p.fragmentFunction)) return p;
    if (jv || jf) {
        MTLRenderPipelineDescriptor *q = [p copy];
        if (jv) { q.vertexFunction = jv; q.vertexLinkedFunctions = [MTLLinkedFunctions new]; }
        if (jf) { q.fragmentFunction = jf; q.fragmentLinkedFunctions = [MTLLinkedFunctions new]; }
        p = q;
    }
#endif
    BOOL (^ours)(MTLLinkedFunctions *) = ^BOOL(MTLLinkedFunctions *l) {
        NSArray<id<MTLFunction>> *all = [l.functions ?: @[] arrayByAddingObjectsFromArray:l.binaryFunctions ?: @[]];
        for (id<MTLFunction> x in all) if (x.functionType != MTLFunctionTypeIntersection && !(x.functionType == MTLFunctionTypeVisible && emulatedVisible(x.name))) return NO;
        return all.count > 0;
    };
    BOOL v = ours(p.vertexLinkedFunctions), f = ours(p.fragmentLinkedFunctions);
    if (!v && !f) return p;
    MTLRenderPipelineDescriptor *q = [p copy];
    if (v) q.vertexLinkedFunctions = [MTLLinkedFunctions new];
    if (f) q.fragmentLinkedFunctions = [MTLLinkedFunctions new];
    return q;
}
// the same for render pipelines and render encoders
// Function tables inside argument buffers: the driver's encoder has no setter for them. A slot holds the address of the
// shim's table, as the lowered kernels expect.
static void argumentTables(void) {
    Class c = NSClassFromString(@"MTLIGAccelIndirectArgumentEncoder");
    if (!c) { fprintf(stderr, "rtshim: function tables in argument buffers left unsupported: no argument encoder class\n"); return; }
    for (NSString *kind in @[@"Visible", @"Intersection"]) {
        void (^one)(id, id, NSUInteger) = ^(id self, id table, NSUInteger i) {
            if (table && ![table isKindOfClass:WexTable.class]) { fprintf(stderr, "rtshim: a function table this shim did not create\n"); abort(); }
            [(id<MTLArgumentEncoder>)self setBuffer:((WexTable *)table).buffer offset:0 atIndex:i];
        };
        class_replaceMethod(c, NSSelectorFromString([NSString stringWithFormat:@"set%@FunctionTable:atBufferIndex:", kind]), imp_implementationWithBlock(one), "v@:@Q");
        class_replaceMethod(c, NSSelectorFromString([NSString stringWithFormat:@"set%@FunctionTables:withBufferRange:", kind]), imp_implementationWithBlock(^(id self, const __unsafe_unretained id *t, NSRange r) {
            for (NSUInteger i = 0; i < r.length; i++) one(self, t[i], r.location + i);
        }), "v@:^@{_NSRange=QQ}");
    }
}
// useResources: with the shim's tables among them: the driver gets their buffers
static void useMany(Class e, SEL use) {
    Method m = class_getInstanceMethod(e, use); if (!m) return;
    IMP old = method_getImplementation(m); BOOL stages = sel_isEqual(use, @selector(useResources:count:usage:stages:));
    void (^forward)(id, const __unsafe_unretained id *, NSUInteger, NSUInteger, NSUInteger) = ^(id self, const __unsafe_unretained id *r, NSUInteger n, NSUInteger u, NSUInteger s) {
        __unsafe_unretained id *real = (__unsafe_unretained id *)calloc(MAX(n, 1), sizeof(id));
        for (NSUInteger i = 0; i < n; i++) real[i] = [r[i] isKindOfClass:WexTable.class] ? ((WexTable *)r[i]).buffer : r[i];
        if (stages) ((void (*)(id, SEL, const __unsafe_unretained id *, NSUInteger, NSUInteger, NSUInteger))old)(self, use, real, n, u, s);
        else ((void (*)(id, SEL, const __unsafe_unretained id *, NSUInteger, NSUInteger))old)(self, use, real, n, u);
        free(real);
    };
    IMP new = stages ? imp_implementationWithBlock(^(id self, const __unsafe_unretained id *r, NSUInteger n, NSUInteger u, NSUInteger s) { forward(self, r, n, u, s); })
                     : imp_implementationWithBlock(^(id self, const __unsafe_unretained id *r, NSUInteger n, NSUInteger u) { forward(self, r, n, u, 0); });
    class_replaceMethod(e, use, new, method_getTypeEncoding(m));
}
static char renderAddableKey;
static id renderAddable(id state, MTLRenderPipelineDescriptor *p) {
    if (state && [p isKindOfClass:MTLRenderPipelineDescriptor.class] && (p.supportAddingVertexBinaryFunctions || p.supportAddingFragmentBinaryFunctions))
        objc_setAssociatedObject(state, &renderAddableKey, [p copy], OBJC_ASSOCIATION_RETAIN);
    return state;
}
static MTLLinkedFunctions *grown(MTLLinkedFunctions *old, NSArray<id<MTLFunction>> *more) {
    MTLLinkedFunctions *l = [old copy] ?: [MTLLinkedFunctions new];
    if (more.count) l.binaryFunctions = [l.binaryFunctions ?: @[] arrayByAddingObjectsFromArray:more];
    return l;
}
static void renderTables(id<MTLDevice> d, id<MTLLibrary> l, Class device) {
    NSError *err = nil;
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [l newFunctionWithName:@"wexrt_probe_v"]; pd.fragmentFunction = [l newFunctionWithName:@"wexrt_probe_f"]; pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    id<MTLRenderPipelineState> any = [d newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!any) { fprintf(stderr, "rtshim: render function tables left unsupported: %s\n", err.localizedDescription.UTF8String); return; }
    Class pc = object_getClass(any); SEL hs = @selector(functionHandleWithFunction:stage:);
    Method hm = class_getInstanceMethod(pc, hs); IMP oh = hm ? method_getImplementation(hm) : NULL;
    class_replaceMethod(pc, hs, imp_implementationWithBlock(^id(id self, id<MTLFunction> f, MTLRenderStages stage) {
        if (f.functionType != MTLFunctionTypeIntersection && !(f.functionType == MTLFunctionTypeVisible && emulatedVisible(f.name))) return oh ? ((id (*)(id, SEL, id, MTLRenderStages))oh)(self, hs, f, stage) : nil;
        WexHandle *h = [WexHandle new]; h.name = f.name; h.functionType = f.functionType; h.device = f.device; return h;
    }), "@@:@Q");
    class_replaceMethod(pc, @selector(newIntersectionFunctionTableWithDescriptor:stage:), imp_implementationWithBlock(^id __attribute__((ns_returns_retained))(id<MTLRenderPipelineState> self, MTLIntersectionFunctionTableDescriptor *desc, MTLRenderStages stage) {
        return newTable(self.device, desc.functionCount);
    }), "@@:@Q");
    class_replaceMethod(pc, @selector(newVisibleFunctionTableWithDescriptor:stage:), imp_implementationWithBlock(^id __attribute__((ns_returns_retained))(id<MTLRenderPipelineState> self, MTLVisibleFunctionTableDescriptor *desc, MTLRenderStages stage) {
        return newTable(self.device, desc.functionCount);
    }), "@@:@Q");
    class_replaceMethod(pc, @selector(newRenderPipelineStateWithAdditionalBinaryFunctions:error:), imp_implementationWithBlock(^id __attribute__((ns_returns_retained))(id<MTLRenderPipelineState> self, MTLRenderPipelineFunctionsDescriptor *more, NSError **e) {
        MTLRenderPipelineDescriptor *first = objc_getAssociatedObject(self, &renderAddableKey);
        if (!first || more.tileAdditionalBinaryFunctions.count) {
            if (e) *e = [NSError errorWithDomain:MTLLibraryErrorDomain code:MTLLibraryErrorUnsupported userInfo:@{NSLocalizedDescriptionKey: @"wexrt: binary functions can only be added to vertex and fragment stages of a pipeline that asked for it"}];
            return nil;
        }
        MTLRenderPipelineDescriptor *p = [first copy];
        p.vertexLinkedFunctions = grown(p.vertexLinkedFunctions, more.vertexAdditionalBinaryFunctions);
        p.fragmentLinkedFunctions = grown(p.fragmentLinkedFunctions, more.fragmentAdditionalBinaryFunctions);
        return [self.device newRenderPipelineStateWithDescriptor:p error:e];                  // through the hooks below
    }), "@@:@^@");
    SEL one = @selector(newRenderPipelineStateWithDescriptor:error:);
    __block IMP o1 = replace(device, one, ^id(id self, MTLRenderPipelineDescriptor *p, NSError **e) { return renderAddable(((id (*)(id, SEL, id, NSError **))o1)(self, one, unlinkedRender(p), e), p); });
    SEL four = @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:);
    __block IMP o4 = replace(device, four, ^id(id self, MTLRenderPipelineDescriptor *p, NSUInteger o, id *r, NSError **e) { return renderAddable(((id (*)(id, SEL, id, NSUInteger, id *, NSError **))o4)(self, four, unlinkedRender(p), o, r, e), p); });
    SEL a2 = @selector(newRenderPipelineStateWithDescriptor:completionHandler:);
    __block IMP oa = replace(device, a2, ^void(id self, MTLRenderPipelineDescriptor *p, id h) { MTLRenderPipelineDescriptor *asked = [p copy];
        ((void (*)(id, SEL, id, id))oa)(self, a2, unlinkedRender(p), ^(id state, NSError *error) { ((void (^)(id, NSError *))h)(renderAddable(state, asked), error); }); });
    SEL a3 = @selector(newRenderPipelineStateWithDescriptor:options:completionHandler:);
    __block IMP ob = replace(device, a3, ^void(id self, MTLRenderPipelineDescriptor *p, NSUInteger o, id h) { MTLRenderPipelineDescriptor *asked = [p copy];
        ((void (*)(id, SEL, id, NSUInteger, id))ob)(self, a3, unlinkedRender(p), o, ^(id state, id reflection, NSError *error) { ((void (^)(id, id, NSError *))h)(renderAddable(state, asked), reflection, error); }); });
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:1 height:1 mipmapped:NO]; td.usage = MTLTextureUsageRenderTarget;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor]; pass.colorAttachments[0].texture = [d newTextureWithDescriptor:td];
    id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLRenderCommandEncoder> x = [c renderCommandEncoderWithDescriptor:pass];   // never committed
    NSMutableArray<Class> *encoders = [NSMutableArray arrayWithObject:object_getClass(x)];
    if (NSClassFromString(@"MTLIGAccelRenderCommandEncoder")) [encoders addObject:NSClassFromString(@"MTLIGAccelRenderCommandEncoder")];
    [x endEncoding];
    for (Class e in encoders) {
        for (int fragment = 0; fragment < 2; fragment++) {
            void (^bind)(id, id, NSUInteger) = ^(id<MTLRenderCommandEncoder> self, id table, NSUInteger i) {
                if (table && ![table isKindOfClass:WexTable.class]) { fprintf(stderr, "rtshim: a function table this shim did not create\n"); abort(); }
                WexTable *t = table;
                if (fragment) [self setFragmentBuffer:t.buffer offset:0 atIndex:i]; else [self setVertexBuffer:t.buffer offset:0 atIndex:i];
                for (id<MTLBuffer> b in t.bound.allValues) [self useResource:b usage:MTLResourceUsageRead stages:fragment ? MTLRenderStageFragment : MTLRenderStageVertex];
            };
            void (^many)(id, const __unsafe_unretained id *, NSRange) = ^(id self, const __unsafe_unretained id *t, NSRange r) { for (NSUInteger i = 0; i < r.length; i++) bind(self, t[i], r.location + i); };
            NSString *stage = fragment ? @"Fragment" : @"Vertex";
            for (NSString *kind in @[@"Intersection", @"Visible"]) {
                class_replaceMethod(e, NSSelectorFromString([NSString stringWithFormat:@"set%@%@FunctionTable:atBufferIndex:", stage, kind]), imp_implementationWithBlock(bind), "v@:@Q");
                class_replaceMethod(e, NSSelectorFromString([NSString stringWithFormat:@"set%@%@FunctionTables:withBufferRange:", stage, kind]), imp_implementationWithBlock(many), "v@:^@{_NSRange=QQ}");
            }
        }
        SEL use = @selector(useResource:usage:stages:); Method m = class_getInstanceMethod(e, use);
        if (m) { IMP ou = method_getImplementation(m); class_replaceMethod(e, use, imp_implementationWithBlock(^(id self, id r, NSUInteger u, MTLRenderStages s) {
            ((void (*)(id, SEL, id, NSUInteger, MTLRenderStages))ou)(self, use, [r isKindOfClass:WexTable.class] ? ((WexTable *)r).buffer : r, u, s); }), method_getTypeEncoding(m)); }
        useMany(e, @selector(useResources:count:usage:stages:));
    }
}
// Adding binary functions to a pipeline: the driver does not implement it. Functions are linked into the kernel here, so
// the larger pipeline is simply built again from the first one's descriptor; tables hold names and carry over.
static char addableKey;
static id addable(id state, MTLComputePipelineDescriptor *p) {
    if (state && p.supportAddingBinaryFunctions) objc_setAssociatedObject(state, &addableKey, [p copy], OBJC_ASSOCIATION_RETAIN);
    return state;
}
static void addingFunctions(Class pc) {
    class_replaceMethod(pc, @selector(newComputePipelineStateWithAdditionalBinaryFunctions:error:), imp_implementationWithBlock(^id __attribute__((ns_returns_retained))(id<MTLComputePipelineState> self, NSArray<id<MTLFunction>> *more, NSError **e) {
        MTLComputePipelineDescriptor *first = objc_getAssociatedObject(self, &addableKey);
        if (!first) {
            if (e) *e = [NSError errorWithDomain:MTLLibraryErrorDomain code:MTLLibraryErrorUnsupported userInfo:@{NSLocalizedDescriptionKey: @"wexrt: this pipeline was not made from a descriptor with supportAddingBinaryFunctions"}];
            return nil;
        }
        MTLComputePipelineDescriptor *p = [first copy];
        MTLLinkedFunctions *l = [p.linkedFunctions copy] ?: [MTLLinkedFunctions new];
        l.functions = [l.functions ?: @[] arrayByAddingObjectsFromArray:more]; p.linkedFunctions = l;   // where the linking below looks
        return [self.device newComputePipelineStateWithDescriptor:p options:0 reflection:nil error:e];     // through the hooks below
    }), "@@:@^@");
}
static void functionTables(id<MTLDevice> d) {
    NSError *err = nil;
    id<MTLLibrary> l = [d newLibraryWithSource:@"kernel void wexrt_probe() {} vertex float4 wexrt_probe_v() { return 0; } fragment float4 wexrt_probe_f() { return 0; }" options:nil error:&err];
    id<MTLComputePipelineState> any = [d newComputePipelineStateWithFunction:[l newFunctionWithName:@"wexrt_probe"] error:&err];
    if (!any) { fprintf(stderr, "rtshim: function tables left unsupported: %s\n", err.localizedDescription.UTF8String); return; }
    Class pc = object_getClass(any); SEL hs = @selector(functionHandleWithFunction:), ts = @selector(newIntersectionFunctionTableWithDescriptor:);
    IMP oh = method_getImplementation(class_getInstanceMethod(pc, hs));
    class_replaceMethod(pc, hs, imp_implementationWithBlock(^id(id self, id<MTLFunction> f) {
        if (f.functionType != MTLFunctionTypeIntersection && !(f.functionType == MTLFunctionTypeVisible && emulatedVisible(f.name))) return ((id (*)(id, SEL, id))oh)(self, hs, f);
        WexHandle *h = [WexHandle new]; h.name = f.name; h.functionType = f.functionType; h.device = f.device; return h;
    }), "@@:@");
    class_replaceMethod(pc, ts, imp_implementationWithBlock(^id __attribute__((ns_returns_retained))(id<MTLComputePipelineState> self, MTLIntersectionFunctionTableDescriptor *desc) {
        return newTable(self.device, desc.functionCount);
    }), "@@:@");
    SEL vs = @selector(newVisibleFunctionTableWithDescriptor:);
    renderTables(d, l, object_getClass(d));
    addingFunctions(pc);
    class_replaceMethod(pc, vs, imp_implementationWithBlock(^id __attribute__((ns_returns_retained))(id<MTLComputePipelineState> self, MTLVisibleFunctionTableDescriptor *desc) {
        return newTable(self.device, desc.functionCount);
    }), "@@:@");
    SEL withDesc = @selector(newComputePipelineStateWithDescriptor:options:reflection:error:);
    __block IMP odesc = replace(object_getClass(d), withDesc, ^id(id self, MTLComputePipelineDescriptor *p, NSUInteger o, id *r, NSError **e) {
        if (tooDeep(p, e)) return nil;
        return addable(((id (*)(id, SEL, id, NSUInteger, id *, NSError **))odesc)(self, withDesc, unlinked(p), o, r, e), p);
    });
    SEL plain = @selector(newComputePipelineStateWithDescriptor:error:);
    __block IMP oplain = replace(object_getClass(d), plain, ^id(id self, MTLComputePipelineDescriptor *p, NSError **e) {
        if (tooDeep(p, e)) return nil;
        return addable(((id (*)(id, SEL, id, NSError **))oplain)(self, plain, unlinked(p), e), p);
    });
    SEL later = @selector(newComputePipelineStateWithDescriptor:options:completionHandler:);
    __block IMP olater = replace(object_getClass(d), later, ^void(id self, MTLComputePipelineDescriptor *p, NSUInteger o, id h) {
        NSError *why = nil;
        if (tooDeep(p, &why)) { ((void (^)(id, id, NSError *))h)(nil, nil, why); return; }
        MTLComputePipelineDescriptor *asked = [p copy];
        ((void (*)(id, SEL, id, NSUInteger, id))olater)(self, later, unlinked(p), o, ^(id state, id reflection, NSError *error) { ((void (^)(id, id, NSError *))h)(addable(state, asked), reflection, error); });
    });
    // The Intel encoders have no (or non-working) function table setters; programs also bind empty visible tables.
    id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLComputeCommandEncoder> x = [c computeCommandEncoder];
    NSMutableArray<Class> *encoders = [NSMutableArray arrayWithObject:object_getClass(x)];
    if (NSClassFromString(@"MTLIGAccelComputeCommandEncoder")) [encoders addObject:NSClassFromString(@"MTLIGAccelComputeCommandEncoder")];
    [x endEncoding];
    for (Class e in encoders) {
        class_replaceMethod(e, @selector(setIntersectionFunctionTable:atBufferIndex:), imp_implementationWithBlock(^(id self, id t, NSUInteger i) { bindTable(self, t, i); }), "v@:@Q");
        class_replaceMethod(e, @selector(setIntersectionFunctionTables:withBufferRange:), imp_implementationWithBlock(^(id self, const __unsafe_unretained id *t, NSRange r) { for (NSUInteger i = 0; i < r.length; i++) bindTable(self, t[i], r.location + i); }), "v@:^@{_NSRange=QQ}");
        class_replaceMethod(e, @selector(setVisibleFunctionTable:atBufferIndex:), imp_implementationWithBlock(^(id self, id t, NSUInteger i) { bindTable(self, t, i); }), "v@:@Q");
        class_replaceMethod(e, @selector(setVisibleFunctionTables:withBufferRange:), imp_implementationWithBlock(^(id self, const __unsafe_unretained id *t, NSRange r) { for (NSUInteger i = 0; i < r.length; i++) bindTable(self, t[i], r.location + i); }), "v@:^@{_NSRange=QQ}");
        SEL use = @selector(useResource:usage:); Method m = class_getInstanceMethod(e, use);
        if (m) { IMP ou = method_getImplementation(m); class_replaceMethod(e, use, imp_implementationWithBlock(^(id self, id r, NSUInteger u) {
            ((void (*)(id, SEL, id, NSUInteger))ou)(self, use, [r isKindOfClass:WexTable.class] ? ((WexTable *)r).buffer : r, u); }), method_getTypeEncoding(m)); }
        useMany(e, @selector(useResources:count:usage:));
    }
    argumentTables();
}
static void tablesOnce(id<MTLDevice> d) {   // needs a working device and compiles a probe: only for ray tracing programs
    static dispatch_once_t once; dispatch_once(&once, ^{ functionTables(d); });
}
#ifdef WEXNATIVE
#import "wexlink.h"
#include "dylib.h"
#endif
static id<MTLLibrary> relinked(id device, id<MTLLibrary> lib, NSError **error) {
#ifdef WEXNATIVE
    lib = withDylibs(device, lib, error);
#endif
    SEL s = NSSelectorFromString(@"libraryDataContents");
    if (!lib || ![(id)lib respondsToSelector:s]) return lib;
    NSData *in = ((NSData *(*)(id, SEL))[(id)lib methodForSelector:s])(lib, s);
    if (!needsLink(in)) return lib;
    tablesOnce(device);                         // also for a library left as it is: its pipelines may link functions
    NSData *n = relink(in);
    if (!n) return lib;
    NSError *e = nil; id<MTLLibrary> out = fromBytes(device, n, &e);
    if (!out) fprintf(stderr, "rtshim: linked library did not load: %s\n", e.localizedDescription.UTF8String);
    if (out) {
#ifdef WEXNATIVE
        objc_setAssociatedObject(out, &originalKey, lib, OBJC_ASSOCIATION_RETAIN);
#endif
        @synchronized (linkedNames()) { [linkedNames() addObjectsFromArray:out.functionNames]; }
    }
    return out ?: lib;
}
#ifdef WEXDRIVER
void wexMeshInstall(Class c);                              // meshdraw.m
void wexMetal4Install(Class c);                            // metal4.mm
#endif
// On request only: WEXRT_METAL3 in the environment (0 turns it off), or else, for a driver copy, the file WexRT.metal3
// next to the copy's directory, which installing another copy leaves in place. A process that may not look there goes without.
static BOOL metal3Wanted(void) {
    const char *env = getenv("WEXRT_METAL3");
    if (env) return strcmp(env, "0") != 0;
#ifdef WEXDRIVER
    Dl_info self;
    if (!dladdr((const void *)metal3Wanted, &self) || !self.dli_fname) return NO;
    NSString *dir = @(self.dli_fname);
    for (int i = 0; i < 5; i++) dir = dir.stringByDeletingLastPathComponent;     // WexRT/<bundle>/Contents/MacOS/impostor.dylib
    return access([dir stringByAppendingPathComponent:@"WexRT.metal3"].fileSystemRepresentation, F_OK) == 0;
#else
    return NO;
#endif
}
static void install(Class c) {
    allowBuilderPipelinesOn(c);
    allowDescriptorLimitOn(c);
#ifdef WEXNATIVE
    trackFunctions();
    dynamicLibraries(c);
#endif
    replace(c, @selector(supportsRaytracing), ^BOOL(id self) { return YES; });
    replace(c, @selector(supportsRaytracingFromRender), ^BOOL(id self) { return YES; });
    // reported as missing by the Tiger Lake driver, but both compile and compute correctly (metal3/flags.sh)
    for (NSString *name in @[@"supportsInt64", @"supportsPullModelInterpolation", @"supportsAtomicFloat",
                             @"supportsRenderDynamicLibraries"])      // metal3/features.sh
        replace(c, NSSelectorFromString(name), ^BOOL(id self) { return YES; });
    // The Metal 3 family only on request (metal3Wanted): parts of it are emulated with limits, parts are missing
    // (sparse textures, barycentric coordinates), and a program asking for the family expects all of it.
    if (metal3Wanted()) {
        SEL family = @selector(supportsFamily:);
        __block IMP ofamily = replace(c, family, ^BOOL(id self, NSInteger f) { return f == 5001 || ((BOOL (*)(id, SEL, NSInteger))ofamily)(self, family, f); });
        replace(c, @selector(supportsFunctionPointers), ^BOOL(id self) { return YES; });        // rt/argtab.sh, rec.sh, vis.sh
        // Once function pointers are reported, Metal sends a function asked for "compiled to binary" down a path this
        // driver lacks, and crashes. Functions are linked into their kernels here, so the request is dropped.
        Class library = NSClassFromString(@"_MTLLibrary");
        MTLFunctionDescriptor *(^linkable)(MTLFunctionDescriptor *) = ^(MTLFunctionDescriptor *d) {
            MTLFunctionDescriptor *copy = [d copy]; copy.options &= ~(MTLFunctionOptions)MTLFunctionOptionCompileToBinary; return copy;
        };
        SEL plain = @selector(newFunctionWithDescriptor:error:), later = @selector(newFunctionWithDescriptor:completionHandler:);
        __block IMP oplain = replace(library, plain, ^id(id self, MTLFunctionDescriptor *d, NSError **e) { return ((id (*)(id, SEL, id, NSError **))oplain)(self, plain, linkable(d), e); });
        __block IMP olater = replace(library, later, ^void(id self, MTLFunctionDescriptor *d, id h) { ((void (*)(id, SEL, id, id))olater)(self, later, linkable(d), h); });
    }
    SEL data = @selector(newLibraryWithData:error:);
    origData = method_getImplementation(class_getInstanceMethod(c, data));
    replace(c, data, ^id(id self, dispatch_data_t in, NSError **e) {
        id lib = ((id (*)(id, SEL, dispatch_data_t, NSError **))origData)(self, data, in, e);
        return lib ? relinked(self, lib, e) : nil;
    });
    SEL src = @selector(newLibraryWithSource:options:error:);
    __block IMP osrc = replace(c, src, ^id(id self, NSString *s, MTLCompileOptions *o, NSError **e) {
        id lib = ((id (*)(id, SEL, id, id, NSError **))osrc)(self, src, s, o, e);
        return lib ? relinked(self, lib, e) : nil;
    });
    SEL later = @selector(newLibraryWithSource:options:completionHandler:);
    __block IMP olater = replace(c, later, ^void(id self, NSString *s, MTLCompileOptions *o, MTLNewLibraryCompletionHandler h) {
        ((void (*)(id, SEL, id, id, MTLNewLibraryCompletionHandler))olater)(self, later, s, o, ^(id<MTLLibrary> lib, NSError *e) {
            NSError *bad = nil; id out = lib ? relinked(self, lib, &bad) : nil;
            h(out, bad ?: e);
        });
    });
    SEL url = @selector(newLibraryWithURL:error:);
    __block IMP ourl = replace(c, url, ^id(id self, NSURL *u, NSError **e) {
        id lib = ((id (*)(id, SEL, id, NSError **))ourl)(self, url, u, e);
        return lib && ![u.path hasPrefix:@"/System/"] ? relinked(self, lib, e) : lib;
    });
    SEL def = @selector(newDefaultLibrary);
    __block IMP odef = replace(c, def, ^id(id self) { return relinked(self, ((id (*)(id, SEL))odef)(self, def), NULL); });
    SEL file = @selector(newLibraryWithFile:error:);
    __block IMP ofile = replace(c, file, ^id(id self, NSString *p, NSError **e) {
        id lib = ((id (*)(id, SEL, id, NSError **))ofile)(self, file, p, e);
        return lib && ![p hasPrefix:@"/System/"] ? relinked(self, lib, e) : lib;
    });
    SEL bundle = @selector(newDefaultLibraryWithBundle:error:);
    __block IMP obundle = replace(c, bundle, ^id(id self, NSBundle *b, NSError **e) {
        id lib = ((id (*)(id, SEL, id, NSError **))obundle)(self, bundle, b, e);
        return lib && ![b.bundlePath hasPrefix:@"/System/"] ? relinked(self, lib, e) : lib;
    });
}
#ifdef WEXDRIVER
// Built into a copy of the driver bundle (see bundle.sh): runs while the driver loads, before any device exists.
__attribute__((constructor)) static void start(void) { @autoreleasepool {
    // the compositor never traces rays; leave it exactly as it is
    if (!strcmp(getprogname(), "WindowServer") || !strcmp(getprogname(), "loginwindow") || getenv("WEXRT_DISABLE")) return;
    Class c = NSClassFromString(@"MTLIGAccelDevice");
    if (!c) { fprintf(stderr, "wexrt: no MTLIGAccelDevice, ray tracing left off\n"); return; }
    install(c);
    wexMeshInstall(c);
    wexMetal4Install(c);
    if (getenv("RTVERBOSE")) fprintf(stderr, "wexrt: ray tracing added to %s\n", class_getImageName(c));
}}
#else
__attribute__((constructor)) static void start(void) { @autoreleasepool {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); if (d) install(object_getClass(d));
}}
#endif
