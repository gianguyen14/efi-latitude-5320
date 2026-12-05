// Insert into an ordinary Metal program so it can use ray tracing on this GPU (experiment, see app.sh):
//   DYLD_INSERT_LIBRARIES=rtshim.dylib program
// Reports supportsRaytracing, relinks the program's ray tracing libraries with link.py and lets Apple's BVH builder
// create its pipelines. Does not reach programs protected against library insertion or sandboxed ones.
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
static void bindTable(id<MTLComputeCommandEncoder> e, id table, NSUInteger i) {
    if (!table) { [e setBuffer:nil offset:0 atIndex:i]; return; }
    if (![table isKindOfClass:WexTable.class]) { fprintf(stderr, "rtshim: a function table this shim did not create\n"); abort(); }
    WexTable *t = table; [e setBuffer:t.buffer offset:0 atIndex:i];
    for (id<MTLBuffer> b in t.bound.allValues) [e useResource:b usage:MTLResourceUsageRead];
}
static MTLComputePipelineDescriptor *unlinked(MTLComputePipelineDescriptor *p) {
    NSArray<id<MTLFunction>> *f = p.linkedFunctions.functions;
    if (!f.count) return p;
    for (id<MTLFunction> x in f) if (x.functionType != MTLFunctionTypeIntersection) return p;   // visible functions: leave it to fail
    MTLComputePipelineDescriptor *q = [p copy]; q.linkedFunctions = [MTLLinkedFunctions new]; return q;
}
static void functionTables(id<MTLDevice> d) {
    NSError *err = nil;
    id<MTLLibrary> l = [d newLibraryWithSource:@"kernel void wexrt_probe() {}" options:nil error:&err];
    id<MTLComputePipelineState> any = [d newComputePipelineStateWithFunction:[l newFunctionWithName:@"wexrt_probe"] error:&err];
    if (!any) { fprintf(stderr, "rtshim: function tables left unsupported: %s\n", err.localizedDescription.UTF8String); return; }
    Class pc = object_getClass(any); SEL hs = @selector(functionHandleWithFunction:), ts = @selector(newIntersectionFunctionTableWithDescriptor:);
    IMP oh = method_getImplementation(class_getInstanceMethod(pc, hs));
    class_replaceMethod(pc, hs, imp_implementationWithBlock(^id(id self, id<MTLFunction> f) {
        if (f.functionType != MTLFunctionTypeIntersection) return ((id (*)(id, SEL, id))oh)(self, hs, f);
        WexHandle *h = [WexHandle new]; h.name = f.name; h.functionType = f.functionType; h.device = f.device; return h;
    }), "@@:@");
    class_replaceMethod(pc, ts, imp_implementationWithBlock(^id __attribute__((ns_returns_retained))(id<MTLComputePipelineState> self, MTLIntersectionFunctionTableDescriptor *desc) {
        WexTable *t = [WexTable new]; t.device = self.device; t.functionCount = desc.functionCount; t.bound = [NSMutableDictionary new];
        t.buffer = [self.device newBufferWithLength:256 + 4 * MAX(desc.functionCount, 1) options:MTLResourceStorageModeShared];
        memset(t.buffer.contents, 0, t.buffer.length); *(uint32_t *)t.buffer.contents = (uint32_t)desc.functionCount; return t;
    }), "@@:@");
    SEL withDesc = @selector(newComputePipelineStateWithDescriptor:options:reflection:error:);
    __block IMP odesc = replace(object_getClass(d), withDesc, ^id(id self, MTLComputePipelineDescriptor *p, NSUInteger o, id *r, NSError **e) {
        return ((id (*)(id, SEL, id, NSUInteger, id *, NSError **))odesc)(self, withDesc, unlinked(p), o, r, e);
    });
    SEL later = @selector(newComputePipelineStateWithDescriptor:options:completionHandler:);
    __block IMP olater = replace(object_getClass(d), later, ^void(id self, MTLComputePipelineDescriptor *p, NSUInteger o, id h) {
        ((void (*)(id, SEL, id, NSUInteger, id))olater)(self, later, unlinked(p), o, h);
    });
    // The Intel encoders have no (or non-working) function table setters; programs also bind empty visible tables.
    id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLComputeCommandEncoder> x = [c computeCommandEncoder];
    NSMutableArray<Class> *encoders = [NSMutableArray arrayWithObject:object_getClass(x)];
    if (NSClassFromString(@"MTLIGAccelComputeCommandEncoder")) [encoders addObject:NSClassFromString(@"MTLIGAccelComputeCommandEncoder")];
    [x endEncoding];
    for (Class e in encoders) {
        class_replaceMethod(e, @selector(setIntersectionFunctionTable:atBufferIndex:), imp_implementationWithBlock(^(id self, id t, NSUInteger i) { bindTable(self, t, i); }), "v@:@Q");
        class_replaceMethod(e, @selector(setIntersectionFunctionTables:withBufferRange:), imp_implementationWithBlock(^(id self, const __unsafe_unretained id *t, NSRange r) { for (NSUInteger i = 0; i < r.length; i++) bindTable(self, t[i], r.location + i); }), "v@:^@{_NSRange=QQ}");
        class_addMethod(e, @selector(setVisibleFunctionTable:atBufferIndex:), imp_implementationWithBlock(^(id self, id t, NSUInteger i) {
            if (t) { fprintf(stderr, "rtshim: visible function tables are not supported on this GPU\n"); abort(); }
        }), "v@:@Q");
        SEL use = @selector(useResource:usage:); Method m = class_getInstanceMethod(e, use);
        if (m) { IMP ou = method_getImplementation(m); class_replaceMethod(e, use, imp_implementationWithBlock(^(id self, id r, NSUInteger u) {
            ((void (*)(id, SEL, id, NSUInteger))ou)(self, use, [r isKindOfClass:WexTable.class] ? ((WexTable *)r).buffer : r, u); }), method_getTypeEncoding(m)); }
    }
}
static void tablesOnce(id<MTLDevice> d) {   // needs a working device and compiles a probe: only for ray tracing programs
    static dispatch_once_t once; dispatch_once(&once, ^{ functionTables(d); });
}
static id<MTLLibrary> relinked(id device, id<MTLLibrary> lib) {
    SEL s = NSSelectorFromString(@"libraryDataContents");
    if (!lib || ![(id)lib respondsToSelector:s]) return lib;
    NSData *n = relink(((NSData *(*)(id, SEL))[(id)lib methodForSelector:s])(lib, s));
    if (!n) return lib;
    NSError *e = nil; id<MTLLibrary> out = fromBytes(device, n, &e);
    if (!out) fprintf(stderr, "rtshim: linked library did not load: %s\n", e.localizedDescription.UTF8String);
    if (out) tablesOnce(device);
    return out ?: lib;
}
static void install(Class c) {
    allowBuilderPipelinesOn(c);
    replace(c, @selector(supportsRaytracing), ^BOOL(id self) { return YES; });
    replace(c, @selector(supportsRaytracingFromRender), ^BOOL(id self) { return YES; });
    SEL data = @selector(newLibraryWithData:error:);
    origData = method_getImplementation(class_getInstanceMethod(c, data));
    replace(c, data, ^id(id self, dispatch_data_t in, NSError **e) {
        id lib = ((id (*)(id, SEL, dispatch_data_t, NSError **))origData)(self, data, in, e);
        return lib ? relinked(self, lib) : nil;
    });
    SEL src = @selector(newLibraryWithSource:options:error:);
    __block IMP osrc = replace(c, src, ^id(id self, NSString *s, MTLCompileOptions *o, NSError **e) {
        id lib = ((id (*)(id, SEL, id, id, NSError **))osrc)(self, src, s, o, e);
        return lib && [s containsString:@"raytracing"] ? relinked(self, lib) : lib;
    });
    SEL later = @selector(newLibraryWithSource:options:completionHandler:);
    __block IMP olater = replace(c, later, ^void(id self, NSString *s, MTLCompileOptions *o, MTLNewLibraryCompletionHandler h) {
        ((void (*)(id, SEL, id, id, MTLNewLibraryCompletionHandler))olater)(self, later, s, o, ^(id<MTLLibrary> lib, NSError *e) {
            h(lib && [s containsString:@"raytracing"] ? relinked(self, lib) : lib, e);
        });
    });
    SEL url = @selector(newLibraryWithURL:error:);
    __block IMP ourl = replace(c, url, ^id(id self, NSURL *u, NSError **e) {
        id lib = ((id (*)(id, SEL, id, NSError **))ourl)(self, url, u, e);
        return lib && ![u.path hasPrefix:@"/System/"] ? relinked(self, lib) : lib;
    });
    SEL def = @selector(newDefaultLibrary);
    __block IMP odef = replace(c, def, ^id(id self) { return relinked(self, ((id (*)(id, SEL))odef)(self, def)); });
    SEL file = @selector(newLibraryWithFile:error:);
    __block IMP ofile = replace(c, file, ^id(id self, NSString *p, NSError **e) {
        id lib = ((id (*)(id, SEL, id, NSError **))ofile)(self, file, p, e);
        return lib && ![p hasPrefix:@"/System/"] ? relinked(self, lib) : lib;
    });
    SEL bundle = @selector(newDefaultLibraryWithBundle:error:);
    __block IMP obundle = replace(c, bundle, ^id(id self, NSBundle *b, NSError **e) {
        id lib = ((id (*)(id, SEL, id, NSError **))obundle)(self, bundle, b, e);
        return lib && ![b.bundlePath hasPrefix:@"/System/"] ? relinked(self, lib) : lib;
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
    if (getenv("RTVERBOSE")) fprintf(stderr, "wexrt: ray tracing added to %s\n", class_getImageName(c));
}}
#else
__attribute__((constructor)) static void start(void) { @autoreleasepool {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); if (d) install(object_getClass(d));
}}
#endif
