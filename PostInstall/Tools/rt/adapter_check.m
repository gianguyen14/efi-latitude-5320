// Does one failed compile break the Xe compiler adapter for good? Nothing here runs on the GPU.
//   check direct <directory>    load adapter.dylib from that directory into this process and call it
//   check service [adapter]     compile through MTLCompilerService, optionally with another adapter.dylib
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <dlfcn.h>

static const char *other;
static uint8_t target[0x80];          // the device description the driver gives its compiler
static IMP original;
static size_t targetSize; static const char *targetClass;
static id hooked(id self, SEL cmd, id t, void *uuid, NSString *path, id device, uint64_t flags) {
    targetSize = [(NSData *)t length]; targetClass = object_getClassName(t);
    [(NSData *)t getBytes:target length:sizeof target];
    if (other) path = @(other);
    printf("compiler plugin: %s\n", path.UTF8String);
    return ((id (*)(id, SEL, id, void *, NSString *, id, uint64_t))original)(self, cmd, t, uuid, path, device, flags);
}
static id<MTLDevice> device(void) {
    dlopen("/System/Library/Frameworks/Metal.framework/Metal", RTLD_NOW);
    Method m = class_getInstanceMethod(NSClassFromString(@"MTLCompiler"), NSSelectorFromString(@"initWithTargetData:cacheUUID:pluginPath:device:compilerFlags:"));
    if (!m) { puts("STOP: MTLCompiler has changed"); exit(1); }
    original = method_setImplementation(m, (IMP)hooked);
    return MTLCreateSystemDefaultDevice();
}
// new constants every time, so that no pipeline comes out of a cache
static NSString *source(BOOL fine) {
    NSString *body = fine ? [NSString stringWithFormat:@"kernel void k(device float *a [[buffer(0)]]) { a[0] = a[0] * %u.0 + 1; }", arc4random() % 100000]
        : @"kernel void k(device float *a [[buffer(0)]], device r8unorm<float> *p [[buffer(1)]]) { a[0] = p[0]; }";   // not in Apple's Xe runtime library
    return [NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\n%@ // %u", body, arc4random()];
}
static id<MTLFunction> function(id<MTLDevice> d, BOOL fine) {
    NSError *e = nil;
    id<MTLFunction> f = [[d newLibraryWithSource:source(fine) options:nil error:&e] newFunctionWithName:@"k"];
    if (!f) { printf("front end: %s\n", e.localizedDescription.UTF8String); exit(1); }
    return f;
}

typedef void *(*Create)(const void *);
typedef int (*Build)(void *, const void *, size_t, int, const void *, size_t, void **, size_t *, void **, void **, void **, void **, const char **);
static Build build;
static const char *request(void *compiler, const void *state, size_t stateSize, int flags, NSData *code) {          // NULL when it compiled
    void *reply = NULL, *unused[4] = {0}; size_t size = 0; const char *error = NULL;
    int failed = build(compiler, state, stateSize, flags, code.bytes, code.length, &reply, &size, &unused[0], &unused[1], &unused[2], &unused[3], &error);
    return failed ? (error ?: "failed") : NULL;
}
static const char *compile(void *compiler, NSData *code) {
    uint8_t state[0xd8] = {3};                                         // a compute request with default state
    state[0xd7] = 1;
    return request(compiler, state, sizeof state, 0, code);
}
static NSData *bitcode(id<MTLFunction> f) {
    SEL s = NSSelectorFromString(@"bitcodeData");
    return (NSData *)((dispatch_data_t (*)(id, SEL))[(id)f methodForSelector:s])(f, s);
}
static int direct(const char *directory, int repetitions) {
    id<MTLDevice> d = device();
    NSData *good = bitcode(function(d, YES)), *bad = bitcode(function(d, NO));
    void *adapter = dlopen([@(directory) stringByAppendingString:@"/adapter.dylib"].fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    if (!adapter) { puts(dlerror()); return 1; }
    Create create = (Create)dlsym(adapter, "MTLCompilerCreate");
    build = (Build)dlsym(adapter, "MTLCompilerBuildRequestWithSerializedBitcode");
    printf("target %zu bytes, first word 0x%x, class %s\n", targetSize, *(uint32_t *)target, targetClass);
    void *c = create(target);
    const char *first = compile(c, good), *broken = compile(c, bad), *after = compile(c, good);
    printf("good: %s\nbad: %s\ngood again: %s\n", first ?: "ok", broken ?: "ok", after ?: "ok");
    int wrong = 0;
    for (int i = 0; i < repetitions; i++) wrong += !compile(c, bad) + !!compile(c, good);
    printf("%d more bad/good pairs on the same compiler, unexpected results: %d\n", repetitions, wrong);
    // mesh emulation sends no compute state at all; anything else that is not a whole state stays rejected
    uint8_t state[0xd8] = {3}; state[0xd7] = 1;
    const char *empty = request(c, state, 0, 0, good), *flagged = request(c, state, 0, 1, good), *half = request(c, state, 8, 0, good);
    printf("empty compute state: %s\nempty with flags: %s\n8 byte state: %s\n", empty ?: "ok", flagged ?: "ok", half ?: "ok");
    wrong += !!empty + !flagged + !half;
    uint32_t unsupported[32] = {0x20};                                 // creation must still fail, and stay failed
    void *dead = create(unsupported);
    const char *why = compile(dead, good);
    printf("compiler for another GPU: %s\n", why ?: "ok");
    return first || !broken || after || wrong || !why;
}
static int service(const char *adapter) {
    other = adapter;
    id<MTLDevice> d = device();
    BOOL fine[] = {YES, NO, YES, NO, YES};
    int unexpected = 0;
    for (int i = 0; i < 5; i++) {
        NSError *e = nil;
        id<MTLComputePipelineState> p = [d newComputePipelineStateWithFunction:function(d, fine[i]) error:&e];
        printf("%-5s %s\n", fine[i] ? "good" : "bad", p ? "ok" : e.localizedDescription.UTF8String);
        unexpected += (p != nil) != fine[i];
    }
    NSError *e = nil;
    NSString *mesh = [NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\nstruct V { float4 p [[position]]; };\n"
        "[[mesh]] void m(metal::mesh<V, void, 3, 1, topology::triangle> out) { out.set_primitive_count(0); }\n"
        "fragment float4 f() { return %u; }", arc4random() % 100000];
    id<MTLLibrary> l = [d newLibraryWithSource:mesh options:nil error:&e];
    MTLMeshRenderPipelineDescriptor *r = [MTLMeshRenderPipelineDescriptor new];
    r.meshFunction = [l newFunctionWithName:@"m"]; r.fragmentFunction = [l newFunctionWithName:@"f"];
    r.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    id s = l ? [d newRenderPipelineStateWithMeshDescriptor:r options:0 reflection:nil error:&e] : nil;
    printf("mesh  %s\n", s ? "ok" : e.localizedDescription.UTF8String);
    unexpected += !s;
    printf("unexpected results: %d\n", unexpected);
    return unexpected != 0;
}
int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        if (argc == 3 && !strcmp(argv[1], "direct")) return direct(argv[2], 300);
        if (argc == 3 && !strcmp(argv[1], "direct-smoke")) return direct(argv[2], 3);
        if (argc >= 2 && !strcmp(argv[1], "service")) return service(argc > 2 ? argv[2] : NULL);
        puts("usage: check {direct|direct-smoke} <directory> | check service [adapter.dylib]");
        return 2;
    }
}
