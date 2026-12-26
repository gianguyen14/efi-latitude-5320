// Decodes an IVF file through VideoToolbox with the decoder of vtav1.c, registered in this process only.
//   AV1_DRY=1 ./vttest file.ivf cdf.bin           everything but the GPU submissions (pictures are blank)
//   ./vttest file.ivf cdf.bin out.yuv [samples]   writes the pictures as I420
// With - for cdf.bin nothing is registered here: the decoder must come from the Metal driver copy (rt/bundle.sh).
// AV1_TWIN=other.ivf decodes a second session at the same time, a sample of each in turn, into out.yuv.2.
#include <VideoToolbox/VideoToolbox.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "av1hdr.h"
#include "vtav1.h"
#include <unistd.h>
extern void *MTLCreateSystemDefaultDevice(void);

typedef struct {
    FILE *in, *out;
    CMVideoFormatDescriptionRef fd;
    VTDecompressionSessionRef session;
    int samples, pictures, errors, done;
} Stream;

static void got(void *a, void *b, OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime t, CMTime d) {
    Stream *s = a;
    FILE *out = s->out;
    if (status) { s->errors++; return; }
    if (!image) return;
    s->pictures++;
    if (!out || CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly)) return;
    for (int plane = 0; plane < 3; plane++) {
        const uint8_t *p = CVPixelBufferGetBaseAddressOfPlane(image, plane > 0);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(image, plane > 0);
        size_t w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image);
        if (plane) w = (w + 1) / 2, h = (h + 1) / 2;
        OSType format = CVPixelBufferGetPixelFormatType(image);
        int deep = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                   format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange;
        for (size_t y = 0; y < h; y++)
            for (size_t x = 0; x < w; x++) {
                size_t at = plane ? 2 * x + plane - 1 : x;
                if (!deep) { fputc(p[y * stride + at], out); continue; }
                int v = ((const uint16_t *)(p + y * stride))[at] >> 6;       // written as yuv420p10le
                fputc(v & 255, out);
                fputc(v >> 8, out);
            }
    }
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
}

static void die(const char *why, int code) { fprintf(stderr, "%s (%d)\n", why, code); exit(1); }

static void open_stream(Stream *s, const char *in, const char *out) {
    uint8_t head[32];
    if (!(s->in = fopen(in, "rb")) || fread(head, 1, 32, s->in) != 32 || memcmp(head, "DKIF", 4)) die("not an IVF file", 0);
    if (out && !(s->out = fopen(out, "wb"))) die("cannot write output", 0);
}

// one sample of the stream; sets done at its end
static void step(Stream *s, int limit) {
    uint8_t fh[12];
    OSStatus err;
    if (s->done || s->samples >= limit || fread(fh, 1, 12, s->in) != 12) { s->done = 1; return; }
    uint32_t n = fh[0] | fh[1] << 8 | fh[2] << 16 | (uint32_t)fh[3] << 24;
    uint8_t *data = malloc(n);
    if (!data || fread(data, 1, n, s->in) != n) die("short packet", s->samples);
    if (!s->session) {                 // the format description a demuxer would make, from the first sample's headers
        static Av1 p;
        memset(&p, 0, sizeof p);
        size_t pos = 0;
        if (av1_next(&p, data, n, &pos) != AV1_FRAME) die("first sample holds no frame", 0);
        uint8_t av1c[4 + 128] = {0x81, p.seq.profile << 5 | 8,
                                 (p.seq.bit_depth > 8) << 6 | p.seq.mono << 4 | p.seq.sub_x << 3 | p.seq.sub_y << 2};
        size_t length = 4;
        for (size_t at = 0; at + 2 <= n;) {                              // copy the sequence header OBU
            int type = data[at] >> 3 & 15;
            size_t h = 1 + (data[at] >> 2 & 1), size = 0;
            for (int i = 0; i < 8 && at + h < n; i++) {
                uint8_t b = data[at + h++];
                size |= (size_t)(b & 127) << (7 * i);
                if (!(b & 128)) break;
            }
            if (at + h + size > n) break;
            if (type == 1 && h + size <= sizeof av1c - 4) { memcpy(av1c + 4, data + at, h + size); length += h + size; break; }
            at += h + size;
        }
        CFDataRef record = CFDataCreate(0, av1c, length);
        CFDictionaryRef atoms = CFDictionaryCreate(0, (const void *[]){CFSTR("av1C")}, (const void *[]){record}, 1,
                &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFDictionaryRef ext = CFDictionaryCreate(0,
                (const void *[]){kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms}, (const void *[]){atoms}, 1,
                &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CMVideoFormatDescriptionCreate(0, 'av01', p.frame.width, p.frame.height, ext, &s->fd);
        CFDictionaryRef spec = CFDictionaryCreate(0,
                (const void *[]){kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder},
                (const void *[]){kCFBooleanTrue}, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        VTDecompressionOutputCallbackRecord cb = {got, s};
        if ((err = VTDecompressionSessionCreate(0, s->fd, spec, 0, &cb, &s->session))) die("session", err);
    }
    CMBlockBufferRef block = 0;
    CMSampleBufferRef sample = 0;
    if (CMBlockBufferCreateWithMemoryBlock(0, data, n, kCFAllocatorNull, 0, 0, n, 0, &block) ||
        CMSampleBufferCreateReady(0, block, s->fd, 1, 0, 0, 1, (size_t[]){n}, &sample)) die("no sample", s->samples);
    if ((err = VTDecompressionSessionDecodeFrame(s->session, sample, 0, 0, 0))) die("decode", err);
    VTDecompressionSessionWaitForAsynchronousFrames(s->session);
    CFRelease(sample);
    CFRelease(block);
    free(data);
    s->samples++;
    if (s->errors) s->done = 1;
}

int main(int argc, char **argv) {
    setvbuf(stdout, 0, _IONBF, 0);                        // the log must survive a hang
    if (argc < 3 || (argc < 4 && !getenv("AV1_DRY"))) die("usage: vttest file.ivf cdf.bin out.yuv [samples], or AV1_DRY=1", 0);
    int limit = argc > 4 ? atoi(argv[4]) : 1 << 30, errors = 0;
    OSStatus err = noErr;
    if (strcmp(argv[2], "-")) err = vtav1_register(argv[2]);
    else {                          // what a browser does before it decodes: get a Metal device, which loads the driver
        if (!MTLCreateSystemDefaultDevice()) die("no Metal device", 0);
        usleep(500000);
    }
    if (err) die("register", err);
    const char *twin = getenv("AV1_TWIN");
    char second[1024];
    snprintf(second, sizeof second, "%s.2", argc > 3 ? argv[3] : "");
    static Stream s[2];
    int count = twin ? 2 : 1;
    open_stream(&s[0], argv[1], argc > 3 ? argv[3] : 0);
    if (twin) open_stream(&s[1], twin, argc > 3 ? second : 0);
    while (!s[0].done || (count > 1 && !s[1].done))
        for (int i = 0; i < count; i++) step(&s[i], limit);
    for (int i = 0; i < count; i++) {
        if (s[i].session) VTDecompressionSessionInvalidate(s[i].session), CFRelease(s[i].session);
        if (s[i].out) fclose(s[i].out);
        printf("%d samples, %d pictures, %d errors%s\n", s[i].samples, s[i].pictures, s[i].errors,
               getenv("AV1_DRY") ? ", nothing submitted" : "");
        errors += s[i].errors;
    }
    return errors != 0;
}
