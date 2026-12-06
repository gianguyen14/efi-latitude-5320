// Can an ordinary process open the Tiger Lake video driver the way AppleGVA does: accelerator, renderer (three kernel
// video contexts) and one decode context? Allocates only, nothing is submitted to the GPU.
//   clang avdopen.c -o avdopen && ./avdopen [driver binary] [context type, hex]
// Call layout read from AppleIntelTGLGraphicsVADriver 16.0.32 and XeVP9's logs of AppleGVA's calls.
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct { uint32_t class_, pad0; uint64_t type; uint32_t engine, pad1; uint64_t one;
                 uint32_t width, height, raw, count, fourcc, pad2; void *next; } Request;     // 0x40 bytes
typedef struct { uint32_t n, pad; Request **requests; void **contexts; } Container;

int main(int argc, char **argv) {
    const char *path = argc > 1 ? argv[1]
        : "/Library/GPUBundles/AppleIntelTGLGraphicsVADriver.bundle/Contents/MacOS/AppleIntelTGLGraphicsVADriver";
    uint64_t type = argc > 2 ? strtoull(argv[2], 0, 16) : 0x800;
    void *h = dlopen(path, RTLD_NOW);
    if (!h) { printf("dlopen: %s\n", dlerror()); return 1; }
    int (*create)(void ***, const void *, void *) = (int (*)(void ***, const void *, void *))dlsym(h, "AVD_CreateAVDAccelerator");
    if (!create) { printf("no AVD_CreateAVDAccelerator\n"); return 1; }
    uint8_t params[0x28] = {0}, packet[0x200] = {0};
    void **table = 0;
    int r = create(&table, params, packet);
    printf("accelerator: %d %p, \"%.100s\"\n", r, (void *)table, (char *)packet + 0x1c);
    if (r || !table) return 1;

    struct { int32_t service, pad; void *user; } rp = {-1, 0, 0};             // -1: let the driver find IntelAccelerator
    void *renderer = 0;
    r = ((int (*)(void **, void *))table[1])(&renderer, &rp);
    printf("renderer: %d %p\n", r, renderer);
    if (r || !renderer) return 1;
    uint8_t *caps = *(uint8_t **)((uint8_t *)renderer + 0x68);
    uint32_t n = caps ? *(uint32_t *)(caps + 0x10) : 0;
    printf("capability groups: %u\n", n);
    for (uint32_t i = 0; i < n && i < 64; ++i) {
        uint8_t *g = (*(uint8_t ***)(caps + 0x18))[i];
        if (g) printf("  class %-3u type %#-6llx engine %#x\n", *(uint32_t *)g, *(unsigned long long *)(g + 8), *(uint32_t *)(g + 0x10));
    }

    // the request has to repeat a format pair of a capability group: print what the live groups offer and try each
    for (uint32_t i = 0; i < n && i < 64; ++i) {
        uint8_t *g = (*(uint8_t ***)(caps + 0x18))[i];
        if (!g || *(uint32_t *)g != 1 || *(uint64_t *)(g + 8) != type) continue;
        uint32_t *in = (uint32_t *)(g + 0x20), *out = (uint32_t *)(g + 0x224);
        void *next = *(void **)(g + 0x428);
        printf("group %u: next %p, %u input and %u output formats\n", i, next, in[0], out[0]);
        if (next || !in[0] || in[0] > 32 || out[0] > 32) continue;             // only a group that stands alone
        for (uint32_t k = 0; k < out[0]; ++k) {
            Request q = {.class_ = 1, .type = type, .engine = *(uint32_t *)(g + 0x10), .one = 1, .width = 640, .height = 360,
                         .raw = in[1], .count = in[2], .fourcc = out[1 + 2 * k], .pad2 = out[2 + 2 * k]};
            Request *requests[1] = {&q};
            void *contexts[1] = {0};
            Container c = {1, 0, requests, contexts}, *cp = &c;
            r = ((int (*)(void *, Container **))table[3])(renderer, &cp);
            printf("  input %.4s/%u output %.4s/%u -> %d %p\n", (char *)&q.raw, q.count, (char *)&q.fourcc, q.pad2, r, contexts[0]);
            fflush(stdout);
            if (!r && contexts[0]) _exit(0);                                   // the kernel releases everything
        }
    }
    printf("no decode context of type %#llx\n", (unsigned long long)type);
    fflush(stdout);
    _exit(1);
}
