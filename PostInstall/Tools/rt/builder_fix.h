#import <Metal/Metal.h>
#import <objc/runtime.h>
#if defined(RTDIR) || defined(WEXNATIVE)   // RTDIR: directory holding link.py and builtins.ll; WEXNATIVE: wexlink.mm is built in
static IMP origData;
// anything to link at all? Names in a metallib's bitcode are plain bytes, so most libraries are passed over cheaply.
static BOOL needsLink(NSData *in) {
    static const char *const marks[] = {
        "air.intersect", "air.allocate_intersection_query", "_global_tensor", "air.tensor", "__tensorops_impl", "air.get_function_pointer_visible_function_table", "air.pack.unorm1x8",
        "air.pack.unorm2x8", "air.pack.unorm1x16", "air.pack.unorm4x16", "air.pack.snorm1x8",
        "air.pack.snorm2x8", "air.pack.snorm1x16", "air.pack.snorm4x16", "air.unpack.unorm1x8",
        "air.unpack.unorm2x8", "air.unpack.unorm1x16", "air.unpack.unorm4x16", "air.unpack.snorm1x8",
        "air.unpack.snorm2x8", "air.unpack.snorm1x16", "air.unpack.snorm4x16", "air.pack.unorm.rgb9e5",
        "air.pack.unorm.rg11b10f", "air.unpack.unorm.rgb9e5", "air.unpack.unorm.rg11b10f", "air.atomic.global.add.f32",
        "air.atomic.global.sub.f32", "air.atomic.global.load.f32", "air.atomic.global.store.f32", "air.atomic.global.xchg.f32",
        "air.atomic.global.cmpxchg.weak.f32"};
    for (size_t i = 0; i < sizeof marks / sizeof *marks; i++) if (memmem(in.bytes, in.length, marks[i], strlen(marks[i]))) return YES;
    return NO;
}
// the linked metallib, or nil when nothing in it needs linking or linking failed
#ifdef WEXNATIVE
#import "wexlink.h"
static NSData *relink(NSData *in) {
    if (in.length < 88 || memcmp(in.bytes, "MTLB", 4) || !needsLink(in)) return nil;
    NSMutableString *log = [NSMutableString new]; NSUInteger changed = 0;
    NSData *out = wexLink(in, log, NULL, &changed, NULL);
    if (!out) fprintf(stderr, "rtshim: linking failed, library left as it was:\n%s\n", log.UTF8String);
    else if (getenv("RTVERBOSE")) fprintf(stderr, "rtshim: linked in this process, %lu function(s) changed\n", (unsigned long)changed);
    return changed ? out : nil;
}
#else
static NSData *relink(NSData *in) {
    if (in.length < 88 || memcmp(in.bytes, "MTLB", 4) || !needsLink(in)) return nil;
    char dir[] = "/tmp/wexrt.XXXXXX"; if (!mkdtemp(dir)) { fprintf(stderr, "rtshim: cannot write /tmp, library left as it was\n"); return nil; }
    NSString *base = [@(dir) stringByAppendingPathComponent:@"l"]; [in writeToFile:[base stringByAppendingString:@".metallib"] atomically:NO];
    NSTask *t = [NSTask new]; t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
    t.arguments = @[@"-I", @RTDIR "/link.py", @RTDIR, base];
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy]; [env removeObjectForKey:@"DYLD_INSERT_LIBRARIES"]; t.environment = env;
    NSPipe *pipe = [NSPipe pipe]; t.standardOutput = pipe; t.standardError = pipe;
    NSData *out = nil;
    if ([t launchAndReturnError:nil]) {
        NSString *log = [[NSString alloc] initWithData:[pipe.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding];
        [t waitUntilExit];
        if (t.terminationStatus) fprintf(stderr, "rtshim: linking failed, library left as it was:\n%s\n", log.UTF8String);
        else if (![log containsString:@" linked 0 "]) out = [NSData dataWithContentsOfFile:[base stringByAppendingString:@".linked.metallib"]];
    }
    [NSFileManager.defaultManager removeItemAtPath:@(dir) error:nil];
    return out;
}
#endif
static id<MTLLibrary> fromBytes(id device, NSData *bytes, NSError **e) {
    dispatch_data_t d = dispatch_data_create(bytes.bytes, bytes.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    return ((id (*)(id, SEL, dispatch_data_t, NSError **))origData)(device, @selector(newLibraryWithData:error:), d, e);
}
// Apple's builder library calls RGB9E5 / RG11B10F unpack builtins the adapter does not have. Its kernels that keep
// those calls (primitive data, motion, curves) then fail to compile, so hand the framework a copy with them linked in.
static void fixBuilderLibrary(Class c) {
    origData = method_getImplementation(class_getInstanceMethod(c, @selector(newLibraryWithData:error:)));
    SEL url = @selector(newLibraryWithURL:error:); Method m = class_getInstanceMethod(c, url);
    typedef id (*F)(id, SEL, NSURL *, NSError **);
    F orig = (F)method_getImplementation(m);
    class_replaceMethod(c, url, imp_implementationWithBlock(^id(id self, NSURL *u, NSError **e) {
        if (![u.lastPathComponent isEqualToString:@"MTLBVHBuilder.metallib"]) return orig(self, url, u, e);
        static NSData *fixed; static dispatch_once_t once;
        dispatch_once(&once, ^{ fixed = relink([NSData dataWithContentsOfURL:u]); });
        id out = fixed ? fromBytes(self, fixed, e) : nil;
        if (getenv("RTVERBOSE")) printf("builder library: %s\n", out ? "replaced" : "LEFT AS SHIPPED");
        return out ?: orig(self, url, u, e);
    }), method_getTypeEncoding(m));
}
#endif
#ifdef WEXNATIVE
static NSData *bitcodeOf(id<MTLFunction> f) {      // a specialized function's bitcode already has its constants folded in
    SEL s = NSSelectorFromString(@"bitcodeData");
    if (![(id)f respondsToSelector:s]) return nil;
    return (NSData *)((dispatch_data_t (*)(id, SEL))[(id)f methodForSelector:s])(f, s);
}
static NSData *containerOf(id<MTLDevice> d, NSString *source) {
    id l = [d newLibraryWithSource:source options:nil error:nil]; SEL c = NSSelectorFromString(@"libraryDataContents");
    return [l respondsToSelector:c] ? ((NSData *(*)(id, SEL))[l methodForSelector:c])(l, c) : nil;
}
static NSData *emptyLibrary(id<MTLDevice> d) {     // the container wexJoin and wexLimit put their function into
    static NSData *empty; static dispatch_once_t once;
    dispatch_once(&once, ^{ empty = containerOf(d, @"kernel void wexrt_function() {}"); });
    return empty;
}
static id<MTLFunction> rebuilt(id<MTLDevice> d, NSData *lib, NSString *name, const char *what, NSString *log) {
    NSError *e = nil;
    id<MTLFunction> out = lib ? [fromBytes(d, lib, &e) newFunctionWithName:@"wexrt_function"] : nil;
    if (!out && (log.length || e)) fprintf(stderr, "rtshim: %s not applied to %s: %s\n", what, name.UTF8String, e ? e.localizedDescription.UTF8String : log.UTF8String);
    return out;
}
// the same function with the limit carried in its own bitcode, which the compiler does honour (it then picks a wider SIMD width)
static id<MTLFunction> limitedFunction(id<MTLDevice> d, id<MTLFunction> f, NSUInteger limit) {
    NSData *bc = bitcodeOf(f), *empty = emptyLibrary(d);
    if (!bc.length || !empty) return nil;
    NSMutableString *log = [NSMutableString new];
    return rebuilt(d, wexLimit(bc, f.name, limit, empty, log), f.name, "threadgroup limit", log);
}
#endif
// The Xe compiler adapter rejects a compute descriptor that sets maxTotalThreadsPerThreadgroup, which Apple's BVH
// builder and MetalFX do. First retry without it: often the pipeline reaches the limit anyway. If it does not, move
// the limit into the function.
static id retryLimited(id<MTLDevice> d, MTLComputePipelineDescriptor *p, id (^compile)(MTLComputePipelineDescriptor *), NSError **e) {
    NSUInteger want = p.maxTotalThreadsPerThreadgroup;
    MTLComputePipelineDescriptor *q = [p copy]; q.maxTotalThreadsPerThreadgroup = 0;
    if (e) *e = nil;
    id<MTLComputePipelineState> st = compile(q);
    if (st && st.maxTotalThreadsPerThreadgroup >= want) return st;
#ifdef WEXNATIVE
    if (st) {
        id<MTLFunction> f = limitedFunction(d, p.computeFunction, want);
        if (f) { q.computeFunction = f; st = compile(q); if (getenv("RTVERBOSE")) fprintf(stderr, "rtshim: %s rebuilt with its limit %lu: max %lu\n", p.computeFunction.name.UTF8String, (unsigned long)want, (unsigned long)st.maxTotalThreadsPerThreadgroup); }
    }
#endif
    if (getenv("RTVERBOSE") && (!st || st.maxTotalThreadsPerThreadgroup < want)) fprintf(stderr, "rtshim: %s cannot reach %lu threads\n", p.computeFunction.name.UTF8String, (unsigned long)want);
    return st && st.maxTotalThreadsPerThreadgroup >= want ? st : nil;
}
static __attribute__((unused)) void allowBuilderPipelinesOn(Class c) {
#if defined(RTDIR) || defined(WEXNATIVE)
    fixBuilderLibrary(c);
#endif
    SEL s = @selector(newComputePipelineStateWithDescriptor:options:reflection:error:);
    Method m = class_getInstanceMethod(c, s);
    typedef id (*F)(id, SEL, id, NSUInteger, id *, NSError **);
    F orig = (F)method_getImplementation(m);
    class_replaceMethod(c, s, imp_implementationWithBlock(^id(id self, MTLComputePipelineDescriptor *p, NSUInteger opt, id *r, NSError **e) {
        id out = orig(self, s, p, opt, r, e);
        if (out || !p.maxTotalThreadsPerThreadgroup) return out;
        NSError *__autoreleasing *error = e; id __autoreleasing *reflection = r;     // used before this call returns
        return retryLimited(self, p, ^id(MTLComputePipelineDescriptor *q) { return orig(self, s, q, opt, reflection, error); }, e);
    }), method_getTypeEncoding(m));
}
static __attribute__((unused)) void allowDescriptorLimitOn(Class c) {      // the shorter selector, used by MetalFX
    SEL s = @selector(newComputePipelineStateWithDescriptor:error:);
    Method m = class_getInstanceMethod(c, s);
    if (!m) return;
    typedef id (*F)(id, SEL, id, NSError **);
    F orig = (F)method_getImplementation(m);
    class_replaceMethod(c, s, imp_implementationWithBlock(^id(id self, MTLComputePipelineDescriptor *p, NSError **e) {
        id out = orig(self, s, p, e);
        if (out || !p.maxTotalThreadsPerThreadgroup) return out;
        NSError *__autoreleasing *error = e;
        return retryLimited(self, p, ^id(MTLComputePipelineDescriptor *q) { return orig(self, s, q, error); }, e);
    }), method_getTypeEncoding(m));
}
static __attribute__((unused)) void allowBuilderPipelines(id<MTLDevice> d) { allowBuilderPipelinesOn(object_getClass(d)); }
