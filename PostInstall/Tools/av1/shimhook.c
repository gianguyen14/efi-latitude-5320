// Built into the Metal driver copy (rt/bundle.sh): once VideoToolbox is in a process that has the driver, loads
// wexav1.dylib from beside it, which registers the AV1 decoder there. VideoToolbox is not linked and never loaded from
// here. After ArcXe's video/ArcXeVideoRegister.c (MIT, github.com/ctytech/arcxe).
// Off unless the file WexRT.av1 lies next to the copy's directory, or WEXRT_AV1=1 (WEXRT_AV1=0 always keeps it off).
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static atomic_int started;
static dispatch_semaphore_t done;

// beside this library; or, for WEXRT_AV1 without a flag file, nothing else
static int beside(char *out, const char *name, int up) {
    Dl_info me;
    if (!dladdr((void *)&beside, &me) || !me.dli_fname || strlcpy(out, me.dli_fname, PATH_MAX) >= PATH_MAX) return 0;
    for (int i = 0; i < up; i++) {
        char *slash = strrchr(out, '/');
        if (!slash) return 0;
        *slash = 0;
    }
    return strlcat(out, "/", PATH_MAX) < PATH_MAX && strlcat(out, name, PATH_MAX) < PATH_MAX;
}

static void load(void *unused) {
    char path[PATH_MAX];
    if (beside(path, "wexav1.dylib", 1) && !dlopen(path, RTLD_NOW | RTLD_LOCAL) && getenv("WEXAV1_LOG"))
        fprintf(stderr, "wexav1: %s\n", dlerror());
    dispatch_semaphore_signal(done);
}

static void added(const struct mach_header *mh, intptr_t slide) {          // under the loader's lock
    Dl_info info;
    if (atomic_load(&started) || !dladdr(mh, &info) || !info.dli_fname ||
        !strstr(info.dli_fname, "/VideoToolbox.framework/Versions/A/VideoToolbox") || atomic_exchange(&started, 1))
        return;
    dispatch_async_f(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), 0, load);
}

__attribute__((constructor)) static void hook(void) {
    static const char *never[] = {"WindowServer", "loginwindow", "VTDecoderXPCService", "VTEncoderXPCService"};
    for (int i = 0; i < 4; i++)
        if (!strcmp(getprogname(), never[i])) return;
    const char *env = getenv("WEXRT_AV1");
    char flag[PATH_MAX];
    // .../<dir>/WexRT/<bundle>/Contents/MacOS/impostor.dylib: five up is <dir>
    if (env ? !strcmp(env, "0") : !(beside(flag, "WexRT.av1", 5) && !access(flag, F_OK))) return;
    done = dispatch_semaphore_create(0);
    _dyld_register_func_for_add_image(added);       // also calls for what is loaded already
    // VideoToolbox was here: the caller may be about to make a session, give the registration a moment
    if (atomic_load(&started)) dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC));
}
