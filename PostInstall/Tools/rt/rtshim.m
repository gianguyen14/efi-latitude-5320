// Insert into an ordinary Metal program so it can use ray tracing on this GPU (experiment, see app.sh):
//   DYLD_INSERT_LIBRARIES=rtshim.dylib program
// Reports supportsRaytracing, relinks the program's ray tracing libraries with link.py and lets Apple's BVH builder
// create its pipelines. Does not reach programs protected against library insertion or sandboxed ones.
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import "builder_fix.h"
static IMP replace(Class c, SEL s, id block) {
    Method m = class_getInstanceMethod(c, s);
    return m ? method_setImplementation(m, imp_implementationWithBlock(block)) : NULL;
}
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
static id<MTLLibrary> relinked(id device, id<MTLLibrary> lib) {
    SEL s = NSSelectorFromString(@"libraryDataContents");
    if (!lib || ![(id)lib respondsToSelector:s]) return lib;
    NSData *n = relink(((NSData *(*)(id, SEL))[(id)lib methodForSelector:s])(lib, s));
    if (!n) return lib;
    NSError *e = nil; id<MTLLibrary> out = fromBytes(device, n, &e);
    if (!out) fprintf(stderr, "rtshim: linked library did not load: %s\n", e.localizedDescription.UTF8String);
    return out ?: lib;
}
__attribute__((constructor)) static void install(void) { @autoreleasepool {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); if (!d) return;
    Class c = object_getClass(d);
    allowBuilderPipelines(d);
    replace(c, @selector(supportsRaytracing), ^BOOL(id self) { return YES; });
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
}}
