// Test-process-only stand-in for a fixed Xe compiler adapter. Apple's mesh shader emulation sends the object and mesh
// kernels with an empty compute state, which the adapter rejects ("unsupported serialized request"). When the compiler
// service answers that, build the same request in this process, give the adapter a default compute state where it got
// an empty one, and hand Metal that reply. Nothing installed is touched. MESH_LOG=1 prints the requests.
// MESH_ADAPTER=<adapter.dylib> gives the request, unchanged, to that adapter instead (to test rt/adapter.sh's copy).
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <xpc/xpc.h>
#include <string>

typedef int (*Build)(void *, const void *, size_t, unsigned, const void *, size_t, void **, size_t *, void **, void **, void **, void **, const char **);
static Build real;
#define LOG(...) do { if (getenv("MESH_LOG")) fprintf(stderr, __VA_ARGS__); } while (0)

static int logged(void *c, const void *state, size_t ssize, unsigned flags, const void *bc, size_t bcsize, void **reply, size_t *rsize, void **a, void **b, void **d, void **e, const char **err) {
    static const uint8_t compute[0xd8] = {3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
    uint8_t fake[0xd8]; memcpy(fake, compute, sizeof fake); fake[0xd7] = 1;
    if (getenv("MESH_ADAPTER")) {                                      // try a built adapter's own handling of the request
        static Build other = (Build)dlsym(dlopen(getenv("MESH_ADAPTER"), RTLD_NOW | RTLD_LOCAL), "MTLCompilerBuildRequestWithSerializedBitcode");
        if (!other) { fprintf(stderr, "mesh bridge: cannot load MESH_ADAPTER\n"); exit(1); }
        real = other;
    } else if (!ssize) { LOG("mesh bridge: empty state, using the default compute state (bitcode %zu bytes)\n", bcsize); state = fake; ssize = sizeof fake; }
    int r = real(c, state, ssize, flags, bc, bcsize, reply, rsize, a, b, d, e, err);
    LOG("mesh bridge: adapter -> %d %s\n", r, r && err && *err ? *err : "");
    return r;
}
static void *spy_dlsym(void *h, const char *name) {
    void *p = dlsym(h, name);
    if (p && !strcmp(name, "MTLCompilerBuildRequestWithSerializedBitcode")) { real = (Build)p; return (void *)logged; }
    return p;
}
static xpc_object_t here(xpc_object_t req) {
    size_t n = 0, tn = 0;
    const void *data = xpc_dictionary_get_data(req, "data", &n), *target = xpc_dictionary_get_data(req, "targetData", &tn);
    const char *path = xpc_dictionary_get_string(req, "pluginPath");
    void *m = dlopen("/System/Library/PrivateFrameworks/MTLCompiler.framework/Versions/32023/MTLCompiler", RTLD_NOW);
    void *(*create)(const std::string &) = (decltype(create))dlsym(m, "MTLCodeGenServiceCreate");
    void (*plugin)(void *, const char *, const void *, size_t) = (decltype(plugin))dlsym(m, "MTLCodeGenServiceSetPluginPath");
    void (*build)(void *, unsigned, unsigned, const void *, size_t, void (^)(unsigned, const void *, size_t, const char *)) = (decltype(build))dlsym(m, "MTLCodeGenServiceBuildRequest");
    static void *s;
    static NSLock *lock = [NSLock new];
    [lock lock];
    if (!s) { std::string name = "mesh-bridge"; s = create(name); plugin(s, path, target, tn); }
    __block xpc_object_t out = xpc_dictionary_create(NULL, NULL, 0);
    // second argument: index of the plugin inside this service object
    build(s, 0, (unsigned)xpc_dictionary_get_uint64(req, "requestType"), data, n, ^(unsigned error, const void *p, size_t len, const char *msg) {
        LOG("mesh bridge: in-process reply error %u, %zu bytes %s\n", error, len, msg ?: "");
        xpc_dictionary_set_uint64(out, "error", error);
        if (error) xpc_dictionary_set_string(out, "errorMessage", msg ?: "failed"); else xpc_dictionary_set_data(out, "reply", p, len);
    });
    [lock unlock];
    return out;
}
static xpc_object_t fix(xpc_object_t req, xpc_object_t rep) {
    if (!xpc_dictionary_get_value(req, "pluginPath") || xpc_get_type(rep) != XPC_TYPE_DICTIONARY) return rep;
    const char *msg = xpc_dictionary_get_string(rep, "errorMessage");
    return msg && strstr(msg, "unsupported serialized request") ? here(req) : rep;
}
static void send_reply(xpc_connection_t c, xpc_object_t m, dispatch_queue_t q, xpc_handler_t h) {
    if (xpc_get_type(m) != XPC_TYPE_DICTIONARY || !xpc_dictionary_get_value(m, "pluginPath")) { xpc_connection_send_message_with_reply(c, m, q, h); return; }
    xpc_retain(m);
    xpc_connection_send_message_with_reply(c, m, q, ^(xpc_object_t r) { xpc_object_t f = fix(m, r); h(f); if (f != r) xpc_release(f); xpc_release(m); });
}
static xpc_object_t send_sync(xpc_connection_t c, xpc_object_t m) {
    xpc_object_t r = xpc_connection_send_message_with_reply_sync(c, m);
    if (xpc_get_type(m) != XPC_TYPE_DICTIONARY) return r;
    xpc_object_t f = fix(m, r);
    if (f != r) xpc_release(r);
    return f;
}
__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *with, *of; } table[] = {
    {(const void *)send_reply, (const void *)xpc_connection_send_message_with_reply},
    {(const void *)send_sync, (const void *)xpc_connection_send_message_with_reply_sync},
    {(const void *)spy_dlsym, (const void *)dlsym}};
