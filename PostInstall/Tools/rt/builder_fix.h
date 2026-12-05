#import <Metal/Metal.h>
#import <objc/runtime.h>
#ifdef RTDIR   // directory holding link.py and builtins.ll
static IMP origData;
// the linked metallib, or nil when nothing in it uses ray tracing or linking failed
static NSData *relink(NSData *in) {
    if (in.length < 88 || memcmp(in.bytes, "MTLB", 4)) return nil;
    char dir[] = "/tmp/wexrt.XXXXXX"; if (!mkdtemp(dir)) return nil;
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
static id<MTLLibrary> fromBytes(id device, NSData *bytes, NSError **e) {
    dispatch_data_t d = dispatch_data_create(bytes.bytes, bytes.length, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    return ((id (*)(id, SEL, dispatch_data_t, NSError **))origData)(device, @selector(newLibraryWithData:error:), d, e);
}
// Apple's builder library calls RGB9E5 / RG11B10F unpack builtins the adapter does not have. Its kernels that keep
// those calls (primitive data, motion, curves) then fail to compile, so hand the framework a copy with them linked in.
static void fixBuilderLibrary(id<MTLDevice> d) {
    Class c = object_getClass(d);
    origData = method_getImplementation(class_getInstanceMethod(c, @selector(newLibraryWithData:error:)));
    SEL url = @selector(newLibraryWithURL:error:); Method m = class_getInstanceMethod(c, url);
    typedef id (*F)(id, SEL, NSURL *, NSError **);
    F orig = (F)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^id(id self, NSURL *u, NSError **e) {
        if (![u.lastPathComponent isEqualToString:@"MTLBVHBuilder.metallib"]) return orig(self, url, u, e);
        static NSData *fixed; static dispatch_once_t once;
        dispatch_once(&once, ^{ fixed = relink([NSData dataWithContentsOfURL:u]); });
        id out = fixed ? fromBytes(self, fixed, e) : nil;
        if (getenv("RTVERBOSE")) printf("builder library: %s\n", out ? "replaced" : "LEFT AS SHIPPED");
        return out ?: orig(self, url, u, e);
    }));
}
#endif
// The Xe compiler adapter rejects a compute descriptor that sets maxTotalThreadsPerThreadgroup, which Apple's
// BVH builder does. Retry without it: the builder passes its threadgroup size at dispatch anyway.
static __attribute__((unused)) void allowBuilderPipelines(id<MTLDevice> d) {
#ifdef RTDIR
    fixBuilderLibrary(d);
#endif
    SEL s = @selector(newComputePipelineStateWithDescriptor:options:reflection:error:);
    Method m = class_getInstanceMethod(object_getClass(d), s);
    typedef id (*F)(id, SEL, id, NSUInteger, id *, NSError **);
    F orig = (F)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^id(id self, MTLComputePipelineDescriptor *p, NSUInteger opt, id *r, NSError **e) {
        id out = orig(self, s, p, opt, r, e);
        if (out || !p.maxTotalThreadsPerThreadgroup) return out;
        NSUInteger want = p.maxTotalThreadsPerThreadgroup;
        MTLComputePipelineDescriptor *q = [p copy]; q.maxTotalThreadsPerThreadgroup = 0;
        if (e) *e = nil;
        id<MTLComputePipelineState> st = orig(self, s, q, opt, r, e);
        if (getenv("RTVERBOSE")) printf("builder pipeline %s: retried without the limit %lu -> %s (max %lu)\n", p.computeFunction.name.UTF8String,
               (unsigned long)want, st ? "ok" : "FAILED", (unsigned long)st.maxTotalThreadsPerThreadgroup);
        return st && st.maxTotalThreadsPerThreadgroup >= want ? st : nil;
    }));
}
