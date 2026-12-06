// Dynamic libraries without a compiler that can build them (the Xe adapter rejects the request although the driver
// says supportsDynamicLibraries). Metal only needs a dynamic library's AIR to compile a program against it, so the
// library object is made with a placeholder binary, and every library that calls into it gets the code linked into
// its own functions when it is created. Not supported: insertLibraries (replacing symbols per pipeline) aborts, and
// variables a program reads directly from a dynamic library stay unresolved, which fails the program's library.
static char dylibKey;                                           // on a dynamic library made here: its metallib
static NSMutableDictionary<NSString *, NSData *> *dylibs(void) { static NSMutableDictionary *d; static dispatch_once_t once; dispatch_once(&once, ^{ d = [NSMutableDictionary new]; }); return d; }
static NSData *contentsOf(id<MTLLibrary> lib) {
    SEL s = NSSelectorFromString(@"libraryDataContents");
    return lib && [(id)lib respondsToSelector:s] ? ((NSData *(*)(id, SEL))[(id)lib methodForSelector:s])(lib, s) : nil;
}
@interface NSObject (WexDynamicLibrary)
- (instancetype)initWithLibrary:(id)library binaryData:(id)binary device:(id)device error:(NSError **)error;   // _MTLDynamicLibrary
@end
// a hook of a new... method hands its caller an owned object; ARC does not know that of a block
static id owned(id x) { if (x) (void)CFBridgingRetain(x); return x; }
static id standIn(id<MTLDevice> device, id<MTLLibrary> lib, NSError **e) {
    NSData *data = [contentsOf(lib) copy]; NSString *name = lib.installName;
    SEL s = @selector(initWithLibrary:binaryData:device:error:); Class c = NSClassFromString(@"_MTLDynamicLibrary");
    if (!data || !name.length || ![c instancesRespondToSelector:s]) return nil;
    dispatch_data_t none = dispatch_data_create("none", 4, nil, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    id made = [(NSObject *)[c alloc] initWithLibrary:lib binaryData:(id)none device:device error:e];
    if (!made) return nil;
    objc_setAssociatedObject(made, &dylibKey, data, OBJC_ASSOCIATION_RETAIN);
    @synchronized (dylibs()) { dylibs()[name] = data; }
    if (getenv("RTVERBOSE")) fprintf(stderr, "rtshim: dynamic library %s kept as AIR\n", name.UTF8String);
    return made;
}
// the metallib of the dynamic library with this install name: one made here, else the file the name points to
static NSData *dylibNamed(NSString *name) {
    @synchronized (dylibs()) { if (dylibs()[name]) return dylibs()[name]; }
    NSString *dir = NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent;
    NSString *path = [name hasPrefix:@"@executable_path/"] ? [dir stringByAppendingPathComponent:[name substringFromIndex:17]] : name.absolutePath ? name : nil;
    NSData *d = path ? [NSData dataWithContentsOfFile:path] : nil;
    return d.length > 4 && !memcmp(d.bytes, "MTLB", 4) ? d : nil;
}
static id<MTLLibrary> refused(NSError **error, NSString *why) {
    fprintf(stderr, "rtshim: %s\n", why.UTF8String);
    if (error) *error = [NSError errorWithDomain:MTLLibraryErrorDomain code:MTLLibraryErrorCompileFailure userInfo:@{NSLocalizedDescriptionKey: why}];
    return nil;
}
// This GPU never writes an address into constant data: a program with such a table would read zeros and not know.
// WEXRT_ALLOW_ADDRESS_TABLES=1 lets it run anyway (for a program that never reads its table).
static id<MTLLibrary> checked(id<MTLLibrary> lib, NSError **error) {
    NSString *table = getenv("WEXRT_ALLOW_ADDRESS_TABLES") ? nil : wexAddressTable(contentsOf(lib));
    return table ? refused(error, [NSString stringWithFormat:@"constant data holding addresses (%@) is not supported on this GPU", table]) : lib;
}
// The library with what needs preparing prepared: calls into dynamic libraries linked in, program-scope bindings turned
// into arguments. lib itself when there is nothing to do; nil, never lib, when it cannot be done.
static id<MTLLibrary> withDylibs(id device, id<MTLLibrary> lib, NSError **error) {
    NSData *in = contentsOf(lib);
    if (!in || lib.type == MTLLibraryTypeDynamic) return lib;
    if (!memmem(in.bytes, in.length, "air.dyld_", 9) && !memmem(in.bytes, in.length, "air.global_binding", 18) &&
        (getenv("WEXRT_ALLOW_ADDRESS_TABLES") || !wexAddressTable(in))) return lib;
    NSMutableString *log = [NSMutableString new]; NSUInteger changed = 0;
    NSData *out = wexStatic(in, ^NSData *(NSString *n) { return dylibNamed(n); }, log, &changed);
    id<MTLLibrary> made = out ? fromBytes(device, out, error) : nil;
    if (getenv("RTVERBOSE") && made) fprintf(stderr, "rtshim: %lu function(s) prepared (dynamic libraries, global bindings)\n", (unsigned long)changed);
    if (made) return checked(made, error);
    if (out) { fprintf(stderr, "rtshim: the prepared library did not load\n"); return nil; }
    return refused(error, [@"dynamic libraries or global bindings could not be prepared: " stringByAppendingString:log]);
}
static void dynamicLibraries(Class device) {
    SEL make = @selector(newDynamicLibrary:error:);
    __block IMP omake = replace(device, make, ^id(id self, id<MTLLibrary> lib, NSError **e) {
        NSError *why = nil; id real = ((id (*)(id, SEL, id, NSError **))omake)(self, make, lib, &why);
        if (real) return real;                                  // an adapter that can build them: leave it to Apple
        NSError *mine = nil; id made = standIn(self, lib, &mine);
        if (!made && e) *e = why ?: mine;
        return owned(made);
    });
    for (NSString *n in @[@"newDynamicLibraryWithURL:error:", @"newDynamicLibraryWithURL:options:error:"]) {
        SEL s = NSSelectorFromString(n); BOOL plain = ![n containsString:@"options"];
        __block IMP old;
        id (^open)(id, NSURL *, NSError **) = ^id(id self, NSURL *u, NSError **e) {
            id<MTLDevice> d = self; id<MTLLibrary> lib = [d newLibraryWithURL:u error:nil];
            id made = lib && lib.type == MTLLibraryTypeDynamic ? standIn(d, lib, e) : nil;
            return owned(made);
        };
        old = plain ? replace(device, s, ^id(id self, NSURL *u, NSError **e) { return open(self, u, e) ?: ((id (*)(id, SEL, id, NSError **))old)(self, s, u, e); })
                    : replace(device, s, ^id(id self, NSURL *u, NSUInteger o, NSError **e) { return open(self, u, e) ?: ((id (*)(id, SEL, id, NSUInteger, NSError **))old)(self, s, u, o, e); });
    }
    Class dc = NSClassFromString(@"_MTLDynamicLibrary");
    SEL ser = @selector(serializeToURL:error:);
    __block IMP oser = replace(dc, ser, ^BOOL(id self, NSURL *u, NSError **e) {
        NSData *data = objc_getAssociatedObject(self, &dylibKey);
        return data ? [data writeToURL:u options:NSDataWritingAtomic error:e] : ((BOOL (*)(id, SEL, id, NSError **))oser)(self, ser, u, e);
    });
    // The placeholder binary must never reach a pipeline: preloading is redundant (the code is already inside), and
    // inserting (to replace symbols) cannot be honoured.
    BOOL (^ours)(NSArray *) = ^BOOL(NSArray *a) { for (id y in a) if (objc_getAssociatedObject(y, &dylibKey)) return YES; return NO; };
    NSArray *descriptors = @[[MTLComputePipelineDescriptor new], [MTLRenderPipelineDescriptor new]];
    for (id d in descriptors) for (NSString *n in @[@"setPreloadedLibraries:", @"setInsertLibraries:", @"setVertexPreloadedLibraries:", @"setFragmentPreloadedLibraries:"]) {
        SEL s = NSSelectorFromString(n);
        if (![d respondsToSelector:s]) continue;
        BOOL insert = [n containsString:@"Insert"];
        __block IMP old = replace(object_getClass(d), s, ^void(id self, NSArray *a) {
            if (ours(a)) {
                if (insert) { fprintf(stderr, "rtshim: unsupported: insertLibraries with an emulated dynamic library\n"); abort(); }
                NSMutableArray *rest = [NSMutableArray new];
                for (id y in a) if (!objc_getAssociatedObject(y, &dylibKey)) [rest addObject:y];
                a = rest;
            }
            ((void (*)(id, SEL, id))old)(self, s, a);
        });
    }
}
