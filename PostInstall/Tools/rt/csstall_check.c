// Runs the patched code of csstall.py on a made-up encoder. CPU only: no Metal device is created.
// Must be built with the name WindowServer (or any other name to check that nothing is written there).
//   WindowServer <driver binary>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define DIE(...) do { printf(__VA_ARGS__); return 1; } while (0)

int main(int argc, char **argv) {
    int ws = !strcmp(getprogname(), "WindowServer"), before = _dyld_image_count();
    if (!dlopen(argv[1], RTLD_NOW | RTLD_LOCAL)) DIE("FAIL: %s\n", dlerror());
    uint8_t *base = NULL;
    for (uint32_t i = before; i < _dyld_image_count(); i++)
        if (strstr(_dyld_get_image_name(i), "AppleIntelTGLGraphicsMTLDriver")) base = (uint8_t *)_dyld_get_image_header(i);
    if (!base) DIE("FAIL: image not found\n");
    // the original function's body goes back to the caller at once: pop rax; pop rbx; pop rbp; ret
    static const uint8_t back[] = {0x58, 0x5b, 0x5d, 0xc3};
    vm_address_t page = (vm_address_t)(base + 0x62604) & ~0xfffUL;
    if (vm_protect(mach_task_self(), page, 0x1000, 0, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY)) DIE("FAIL: vm_protect\n");
    memcpy(base + 0x62604, back, sizeof back);
    if (vm_protect(mach_task_self(), page, 0x1000, 0, VM_PROT_READ | VM_PROT_EXECUTE)) DIE("FAIL: vm_protect\n");
    void (*hook)(void *) = (void (*)(void *))(base + 0x625fe);

    enum { SIZE = 0x4000 };
    uint8_t *enc = calloc(1, 0x20000), *buf = malloc(SIZE);
    uint8_t **wp = (uint8_t **)(enc + 0x1688), **end = (uint8_t **)(enc + 0x1690);
    static const uint32_t want[6] = {0x7a000004, 0x00100002};
    memset(buf, 0xaa, SIZE); *wp = buf; *end = buf + SIZE;
    int stalls = 0;
    for (int draw = 1; draw <= 35; draw++) {
        uint8_t *at = *wp; hook(enc);
        long wrote = *wp - at;
        if (wrote != (ws && draw % 10 == 0 ? 24 : 0)) DIE("FAIL: draw %d wrote %ld bytes\n", draw, wrote);
        if (wrote) { stalls++; if (memcmp(at, want, 24)) DIE("FAIL: wrong packet\n"); }
        if ((*wp)[0] != 0xaa) DIE("FAIL: wrote past the end of the packet\n");
    }
    // nearly full buffer: nothing written, then written at the first draw with room
    *end = *wp + 0x1ff; uint8_t *at = *wp;
    for (int i = 0; i < 20; i++) hook(enc);
    if (*wp != at) DIE("FAIL: wrote into a nearly full buffer\n");
    *end = *wp - 8; hook(enc);
    if (*wp != at) DIE("FAIL: wrote with the pointer past the end\n");
    *end = *wp + 0x200; hook(enc);
    if (*wp - at != (ws ? 24 : 0)) DIE("FAIL: did not catch up\n");
    // two encoders in turn keep their own counts
    if (ws) {
        uint8_t *a = calloc(1, 0x20000), *b = a;
        while ((((uintptr_t)a ^ (uintptr_t)b) >> 16 & 31) == 0) b = calloc(1, 0x20000);
        uint8_t *pa = malloc(SIZE), *pb = malloc(SIZE);
        *(uint8_t **)(a + 0x1688) = pa; *(uint8_t **)(a + 0x1690) = pa + SIZE;
        *(uint8_t **)(b + 0x1688) = pb; *(uint8_t **)(b + 0x1690) = pb + SIZE;
        // whatever count their slots hold now, 20 more draws give exactly 2 stalls each
        for (int i = 0; i < 20; i++) { hook(a); hook(b); }
        if (*(uint8_t **)(a + 0x1688) - pa != 48 || *(uint8_t **)(b + 0x1688) - pb != 48) DIE("FAIL: encoders share a count\n");
    }
    printf("ok: %s, 35 draws gave %d stalls\n", getprogname(), stalls);
    return 0;
}
