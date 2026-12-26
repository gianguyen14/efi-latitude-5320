// Can an ordinary process submit a batch of its own to the video engine through the Tiger Lake video driver? The batch
// only makes the engine store one number in a buffer of ours. This is the path an AV1 decoder in a process would use.
//   clang -Wall avdsend.c -o avdsend && ./avdsend        builds everything, submits nothing
//                                        ./avdsend send   submits the batch to the GPU and waits for the number
// Context object, relocation token and driver offsets after XeVP9 (MIT, github.com/rodgod-rr/XeVP9): base class of the
// HEVC context, our own size and fill methods. Only for AppleIntelTGLGraphicsVADriver 16.0.32, checked before use.
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define DRIVER "/Library/GPUBundles/AppleIntelTGLGraphicsVADriver.bundle.beforevp9/Contents/MacOS/AppleIntelTGLGraphicsVADriver"
enum { AT_CREATE = 0x2b903, AT_CTOR = 0x21756, AT_INIT = 0x2180a, AT_EXEC = 0x2190a, AT_WAIT = 0x226e6, AT_ALLOC = 0x9710 };
enum { MAGIC = 0x41563031 };

typedef struct { uint32_t class_, pad0; uint64_t type; uint32_t engine, pad1; uint64_t one;
                 uint32_t width, height, raw, count, fourcc, five; void *next; } Request;     // 0x40 bytes
typedef struct { uint32_t n, pad; Request **requests; void **contexts; } Container;
typedef struct { uint64_t cpu; void *resource, *shared, *private_; } Entry;
typedef struct { uint32_t external, count, size, allocated; Entry e[1]; } Buffer;

// MI_FORCE_WAKEUP and MI_FLUSH_DW as Apple's HEVC batches begin, MI_STORE_DATA_IMM, MI_FLUSH_DW, MI_BATCH_BUFFER_END
static const uint32_t batch[] = {0x0e800000, 0x03000100, 0x13000082, 0, 0, 0,
                                 0x10000002, 0, 0, MAGIC,
                                 0x13000002, 0, 0, 0, 0x05000000, 0};
enum { N = sizeof batch / 4, ADDRESS = 7, TOKEN = 3 + 5 + 5 };
static uint32_t resource_id;
static int filled;

static long size_of(void *o, void *a1, uint32_t *data, uint32_t *side) { *data = N; *side = TOKEN; return 0; }
static long nothing(void) { return 0; }
static long fill(void *o, void *a1, uint8_t *s) {
    uint32_t *cmd = *(uint32_t **)(s + 0x70), *base = *(uint32_t **)(s + 0x10), *t = *(uint32_t **)(s + 0x78);
    if (!cmd || !base || !t) return 7;
    memcpy(cmd, batch, sizeof batch);
    *(uint32_t **)(s + 0x70) = cmd + N;
    memset(t, 0, 4 * TOKEN);
    t[0] = 0x8200u | TOKEN << 16;                          // CodecHAL side band token: patch our own batch
    t[1] = (uint32_t)(cmd - base);
    t[3] = 1u | 1u << 4 | ADDRESS << 5;                    // valid, 64 bit address, written by the GPU
    t[4] = resource_id;
    *(uint32_t **)(s + 0x78) = t + TOKEN;
    filled = 1;
    return 0;
}

static int starts(uint8_t *base, uintptr_t at, const char *bytes, size_t n) { return !memcmp(base + at, bytes, n); }

int main(int argc, char **argv) {
    int send = argc > 1 && !strcmp(argv[1], "send");
    setvbuf(stdout, 0, _IONBF, 0);
    void *h = dlopen(DRIVER, RTLD_NOW);
    if (!h) { printf("dlopen: %s\n", dlerror()); return 1; }
    int (*create)(void ***, const void *, void *) = (int (*)(void ***, const void *, void *))dlsym(h, "AVD_CreateAVDAccelerator");
    Dl_info info;
    if (!create || !dladdr((void *)create, &info)) { printf("no driver entry\n"); return 1; }
    uint8_t *drv = info.dli_fbase;
    if ((uint8_t *)create - drv != AT_CREATE ||
        !starts(drv, AT_CTOR, "\x55\x48\x89\xe5\x41\x56\x53\x49\x89\xfe", 10) ||
        !starts(drv, AT_INIT, "\x55\x48\x89\xe5\x41\x57\x41\x56\x53\x50\x49\x89\xd7", 13) ||
        !starts(drv, AT_EXEC, "\x55\x48\x89\xe5\x41\x57\x41\x56\x41\x55\x41\x54\x53\x48", 14) ||
        !starts(drv, AT_WAIT, "\x55\x48\x89\xe5", 4) ||
        !starts(drv, AT_ALLOC, "\x55\x48\x89\xe5\x41\x57\x41\x56\x41\x55\x41\x54\x53\x50", 14)) {
        printf("this is not the driver build the offsets come from\n");
        return 1;
    }
    uint8_t params[0x28] = {0}, packet[0x200] = {0};
    void **table = 0;
    if (create(&table, params, packet) || !table) { printf("no accelerator\n"); return 1; }
    struct { int32_t service, pad; void *user; } rp = {-1, 0, 0};
    uint8_t *renderer = 0;
    if (((int (*)(uint8_t **, void *))table[1])(&renderer, &rp) || !renderer) { printf("no renderer\n"); return 1; }

    Request q = {.class_ = 1, .type = 0x800, .engine = 0x3e9, .one = 1, .width = 640, .height = 360,
                 .raw = 0x72617762, .count = 1, .fourcc = 0x4e563132, .five = 5};
    Request *requests[1] = {&q};
    void *contexts[1] = {0};
    Container c = {1, 0, requests, contexts}, *cp = &c;
    int r = ((int (*)(void *, Container **))table[3])(renderer, &cp);     // also runs the driver's capability check
    printf("driver's HEVC context: %d %p\n", r, contexts[0]);
    if (r || !contexts[0]) return 1;

    static void *methods[2 + 13];
    for (int i = 2; i < 15; i++) methods[i] = (void *)nothing;
    methods[2 + 6] = (void *)size_of;
    methods[2 + 12] = (void *)fill;
    uint8_t *o = calloc(1, 0x1000);
    ((void (*)(void *))(drv + AT_CTOR))(o);
    *(void ***)o = &methods[2];
    r = (int)((long (*)(void *, void *, void *))(drv + AT_INIT))(o, renderer, &q);
    void *queue = *(void **)(o + 0x10), *device = *(void **)(renderer + 0x38);
    printf("our context: %d, queue %p\n", r, queue);
    if (r || !queue || !device) return 1;

    static Buffer state = {0, 1, 4096, 0, {{0}}};
    r = ((int (*)(void *, Buffer *))(drv + AT_ALLOC))(device, &state);
    if (r || !state.allocated || !state.e[0].shared || !state.e[0].cpu) { printf("no buffer: %d\n", r); return 1; }
    resource_id = *(uint32_t *)((uint8_t *)state.e[0].shared + 0x100);
    volatile uint32_t *word = (volatile uint32_t *)state.e[0].cpu;
    *word = 0;
    printf("buffer: id %u, holds %#x\n", resource_id, *word);
    if (!resource_id) return 1;
    if (!send) { printf("nothing submitted (run with \"send\")\n"); _exit(0); }

    uint32_t *fence = 0;
    r = (int)((long (*)(void *, void *, uint32_t **))(drv + AT_EXEC))(o, 0, &fence);
    printf("submit: %d, batch filled %d, fence %p\n", r, filled, (void *)fence);
    if (r || !fence) _exit(1);
    r = ((int (*)(void *, uint32_t, uint32_t, uint32_t))(drv + AT_WAIT))(queue, fence[1], 0, 1000000);
    for (int i = 0; i < 1000 && *word != MAGIC; i++) usleep(1000);
    printf("wait: %#x, buffer holds %#x: %s\n", r, *word, *word == MAGIC ? "the engine ran our batch" : "FAILED");
    _exit(*word != MAGIC);
}
