// Decodes an IVF file through VideoToolbox with the decoder of vtav1.c, registered in this process only.
//   AV1_DRY=1 ./vttest file.ivf cdf.bin           everything but the GPU submissions (pictures are blank)
//   ./vttest file.ivf cdf.bin out.yuv [samples]   writes the pictures as I420
#include <VideoToolbox/VideoToolbox.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "av1hdr.h"
#include "vtav1.h"

static FILE *out;
static int pictures, errors;

static void got(void *a, void *b, OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime t, CMTime d) {
    if (status) { errors++; return; }
    if (!image) return;
    pictures++;
    if (!out || CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly)) return;
    for (int plane = 0; plane < 3; plane++) {
        const uint8_t *p = CVPixelBufferGetBaseAddressOfPlane(image, plane > 0);
        size_t stride = CVPixelBufferGetBytesPerRowOfPlane(image, plane > 0);
        size_t w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image);
        if (plane) w = (w + 1) / 2, h = (h + 1) / 2;
        for (size_t y = 0; y < h; y++)
            for (size_t x = 0; x < w; x++) fputc(p[y * stride + (plane ? 2 * x + plane - 1 : x)], out);
    }
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
}

static void die(const char *why, int code) { fprintf(stderr, "%s (%d)\n", why, code); exit(1); }

int main(int argc, char **argv) {
    setvbuf(stdout, 0, _IONBF, 0);                        // the log must survive a hang
    if (argc < 3 || (argc < 4 && !getenv("AV1_DRY"))) die("usage: vttest file.ivf cdf.bin out.yuv [samples], or AV1_DRY=1", 0);
    FILE *in = fopen(argv[1], "rb");
    uint8_t head[32];
    if (!in || fread(head, 1, 32, in) != 32 || memcmp(head, "DKIF", 4)) die("not an IVF file", 0);
    if (argc > 3 && !(out = fopen(argv[3], "wb"))) die("cannot write output", 0);
    int limit = argc > 4 ? atoi(argv[4]) : 1 << 30, samples = 0;
    OSStatus err = vtav1_register(argv[2]);
    if (err) die("register", err);

    CMVideoFormatDescriptionRef fd = 0;
    VTDecompressionSessionRef session = 0;
    uint8_t fh[12];
    while (samples < limit && fread(fh, 1, 12, in) == 12) {
        uint32_t n = fh[0] | fh[1] << 8 | fh[2] << 16 | (uint32_t)fh[3] << 24;
        uint8_t *data = malloc(n);
        if (!data || fread(data, 1, n, in) != n) die("short packet", samples);
        if (!session) {                 // the format description a demuxer would make, from the first sample's headers
            static Av1 p;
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
            CMVideoFormatDescriptionCreate(0, 'av01', p.frame.width, p.frame.height, ext, &fd);
            CFDictionaryRef spec = CFDictionaryCreate(0,
                    (const void *[]){kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder},
                    (const void *[]){kCFBooleanTrue}, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            VTDecompressionOutputCallbackRecord cb = {got, 0};
            if ((err = VTDecompressionSessionCreate(0, fd, spec, 0, &cb, &session))) die("session", err);
        }
        CMBlockBufferRef block = 0;
        CMSampleBufferRef sample = 0;
        if (CMBlockBufferCreateWithMemoryBlock(0, data, n, kCFAllocatorNull, 0, 0, n, 0, &block) ||
            CMSampleBufferCreateReady(0, block, fd, 1, 0, 0, 1, (size_t[]){n}, &sample)) die("no sample", samples);
        if ((err = VTDecompressionSessionDecodeFrame(session, sample, 0, 0, 0))) die("decode", err);
        VTDecompressionSessionWaitForAsynchronousFrames(session);
        CFRelease(sample);
        CFRelease(block);
        free(data);
        samples++;
        if (errors) break;
    }
    if (session) VTDecompressionSessionInvalidate(session);
    if (out) fclose(out);
    printf("%d samples, %d pictures, %d errors%s\n", samples, pictures, errors, getenv("AV1_DRY") ? ", nothing submitted" : "");
    return errors != 0;
}
