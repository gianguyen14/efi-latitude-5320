// Measures what the Metal 3 features that "report supported" really do on this GPU. See run.sh.
//   metal3_check fx [run]         MetalFX spatial and temporal 2x upscaling: error against a supersampled reference
//   metal3_check io <dir> [run]   MTLIO loading speed against plain read(), from the disk and from the file cache,
//                                 contents compared; "io <dir> read" does only the read() half (CPU only)
// Without "run" everything is created and encoded but nothing is committed to the GPU.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <sys/mman.h>
#include <unistd.h>

enum { IW = 256, IH = 256, OW = 512, OH = 512, FRAMES = 48 };

static double now(void) {
    static mach_timebase_info_data_t b; if (!b.denom) mach_timebase_info(&b);
    return (double)mach_absolute_time() * b.numer / b.denom / 1e9;
}
static void need(BOOL ok, const char *what) { if (!ok) { printf("STOP: %s\n", what); exit(1); } }
static void finish(id<MTLCommandBuffer> c) {
    [c commit]; [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) { printf("STOP: GPU command failed: %s\n", c.error.localizedDescription.UTF8String); exit(1); }
}

// Test picture in output pixel coordinates: rings getting finer outwards, plus thin slanted lines. 0..1, grey.
static float picture(float x, float y) {
    float dx = x - OW * 0.5f, dy = y - OH * 0.5f, r2 = dx * dx + dy * dy;
    float rings = 0.5f + 0.5f * cosf(r2 * (float)M_PI / (OW * 2.2f));
    float line = fmodf(fabsf(x * 0.91f + y * 0.41f), 23.0f) < 1.6f ? 1.0f : 0.0f;
    return fmaxf(rings * 0.8f, line);
}
// input-resolution frame: one sample per pixel at its centre moved by (jx, jy), picture shifted by (sx, sy) output pixels
static void renderInput(float *rgba, float jx, float jy, float sx, float sy) {
    for (int y = 0; y < IH; y++) for (int x = 0; x < IW; x++) {
        float v = picture((x + 0.5f + jx) * OW / IW - sx, (y + 0.5f + jy) * OH / IH - sy);
        float *p = rgba + 4 * (y * IW + x); p[0] = p[1] = p[2] = v; p[3] = 1;
    }
}
static void renderReference(float *grey, float sx, float sy) {
    for (int y = 0; y < OH; y++) for (int x = 0; x < OW; x++) {
        float s = 0; for (int j = 0; j < 8; j++) for (int i = 0; i < 8; i++) s += picture(x + (i + 0.5f) / 8 - sx, y + (j + 0.5f) / 8 - sy);
        grey[y * OW + x] = s / 64;
    }
}
static double psnr(const float *grey, const float *ref) {
    double e = 0; int n = 0;
    for (int y = 16; y < OH - 16; y++) for (int x = 16; x < OW - 16; x++, n++) { double d = fmin(fmax(grey[y * OW + x], 0), 1) - ref[y * OW + x]; e += d * d; }
    return 10 * log10(n / fmax(e, 1e-12));
}
static void bilinear(const float *rgba, float *grey) {
    for (int y = 0; y < OH; y++) for (int x = 0; x < OW; x++) {
        float u = (x + 0.5f) * IW / OW - 0.5f, v = (y + 0.5f) * IH / OH - 0.5f;
        int x0 = (int)floorf(u), y0 = (int)floorf(v); float fx = u - x0, fy = v - y0, s = 0;
        for (int j = 0; j < 2; j++) for (int i = 0; i < 2; i++) {
            int a = MIN(MAX(x0 + i, 0), IW - 1), b = MIN(MAX(y0 + j, 0), IH - 1);
            s += rgba[4 * (b * IW + a)] * (i ? fx : 1 - fx) * (j ? fy : 1 - fy);
        }
        grey[y * OW + x] = s;
    }
}
static float halton(int i, int base) { float f = 1, r = 0; while (i > 0) { f /= base; r += f * (i % base); i /= base; } return r; }

static id<MTLTexture> texture(id<MTLDevice> d, MTLPixelFormat f, int w, int h, MTLTextureUsage use) {
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    t.storageMode = MTLStorageModePrivate; t.usage = use; id<MTLTexture> out = [d newTextureWithDescriptor:t]; need(out != nil, "no texture"); return out;
}
static void upload(id<MTLCommandBuffer> c, id<MTLBuffer> b, id<MTLTexture> t, int bpp) {
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    [e copyFromBuffer:b sourceOffset:0 sourceBytesPerRow:t.width * bpp sourceBytesPerImage:t.width * t.height * bpp sourceSize:MTLSizeMake(t.width, t.height, 1) toTexture:t destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [e endEncoding];
}
static void download(id<MTLCommandBuffer> c, id<MTLTexture> t, id<MTLBuffer> b) {
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(OW, OH, 1) toBuffer:b destinationOffset:0 destinationBytesPerRow:OW * 16 destinationBytesPerImage:OW * OH * 16];
    [e endEncoding];
}
static void greyOf(id<MTLBuffer> b, float *grey) { const float *p = b.contents; for (int i = 0; i < OW * OH; i++) grey[i] = p[4 * i]; }

static int fx(id<MTLDevice> d, BOOL run) {
    id<MTLCommandQueue> q = [d newCommandQueue];
    id<MTLBuffer> in = [d newBufferWithLength:IW * IH * 16 options:MTLResourceStorageModeShared];
    id<MTLBuffer> depthData = [d newBufferWithLength:IW * IH * 4 options:MTLResourceStorageModeShared];
    id<MTLBuffer> motionData = [d newBufferWithLength:IW * IH * 8 options:MTLResourceStorageModeShared];
    id<MTLBuffer> out = [d newBufferWithLength:OW * OH * 16 options:MTLResourceStorageModeShared];
    float *ref = malloc(OW * OH * 4), *grey = malloc(OW * OH * 4);
    for (int i = 0; i < IW * IH; i++) ((float *)depthData.contents)[i] = 0.5f;

    MTLFXSpatialScalerDescriptor *sd = [MTLFXSpatialScalerDescriptor new];
    sd.colorTextureFormat = sd.outputTextureFormat = MTLPixelFormatRGBA32Float;
    sd.inputWidth = IW; sd.inputHeight = IH; sd.outputWidth = OW; sd.outputHeight = OH;
    sd.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
    id<MTLFXSpatialScaler> sp = [sd newSpatialScalerWithDevice:d];
    if (!sp) printf("spatial: no scaler for RGBA32Float\n");

    MTLFXTemporalScalerDescriptor *td = [MTLFXTemporalScalerDescriptor new];
    td.colorTextureFormat = td.outputTextureFormat = MTLPixelFormatRGBA16Float;
    td.depthTextureFormat = MTLPixelFormatDepth32Float; td.motionTextureFormat = MTLPixelFormatRG32Float;
    td.inputWidth = IW; td.inputHeight = IH; td.outputWidth = OW; td.outputHeight = OH;
    id<MTLFXTemporalScaler> probe = [td newTemporalScalerWithDevice:d];
    need(probe != nil, "temporal: the device reports support but gives no scaler");
    printf("scalers created: spatial %s, temporal yes\n", sp ? "yes" : "no");

    // temporal input is half float
    id<MTLBuffer> half = [d newBufferWithLength:IW * IH * 8 options:MTLResourceStorageModeShared];
    id<MTLBuffer> outHalf = [d newBufferWithLength:OW * OH * 8 options:MTLResourceStorageModeShared];

    if (sp) {
        renderInput(in.contents, 0, 0, 0, 0); renderReference(ref, 0, 0);
        id<MTLTexture> color = texture(d, MTLPixelFormatRGBA32Float, IW, IH, sp.colorTextureUsage);
        id<MTLTexture> target = texture(d, MTLPixelFormatRGBA32Float, OW, OH, sp.outputTextureUsage);
        id<MTLCommandBuffer> c = [q commandBuffer]; upload(c, in, color, 16);
        sp.colorTexture = color; sp.outputTexture = target; [sp encodeToCommandBuffer:c]; download(c, target, out);
        if (run) {
            finish(c); greyOf(out, grey); double s = psnr(grey, ref); bilinear(in.contents, grey);
            printf("spatial: PSNR %.2f dB, plain bilinear %.2f dB\n", s, psnr(grey, ref));
        }
    }
    // With the stock driver, encoding the temporal scaler segfaults: MetalFX creates its two kernels with
    // maxTotalThreadsPerThreadgroup 512, which the Xe compiler adapter rejects ("unsupported compute state"), and does
    // not check for nil. The shim (rt/builder_fix.h) moves the limit into the function; "SHIM=1 sh run.sh" uses it.
    if (!getenv("TEMPORAL")) { printf("temporal: skipped, it crashes on the stock driver (SHIM=1 sh run.sh)\n"); if (!run) printf("fx: encoded ok; nothing committed\n"); return 0; }
    // The sign convention of the jitter offset is measured rather than assumed: all four are run, the right one wins.
    for (int moving = 0; moving < 2; moving++) {
        float vx = moving ? 1.5f : 0, vy = moving ? 0.75f : 0;            // output pixels per frame
        float *m = motionData.contents;                                    // current to previous, input pixels
        for (int i = 0; i < IW * IH; i++) { m[2 * i] = -vx * IW / OW; m[2 * i + 1] = -vy * IH / OH; }
        renderReference(ref, vx * (FRAMES - 1), vy * (FRAMES - 1));
        double best = 0;
        for (int sign = 0; sign < (run ? 4 : 1); sign++) { @autoreleasepool {
            id<MTLFXTemporalScaler> t = [td newTemporalScalerWithDevice:d];
            id<MTLTexture> color = texture(d, MTLPixelFormatRGBA16Float, IW, IH, t.colorTextureUsage);
            id<MTLTexture> depth = texture(d, MTLPixelFormatDepth32Float, IW, IH, t.depthTextureUsage);
            id<MTLTexture> motion = texture(d, MTLPixelFormatRG32Float, IW, IH, t.motionTextureUsage);
            id<MTLTexture> target = texture(d, MTLPixelFormatRGBA16Float, OW, OH, t.outputTextureUsage);
            double gpu = 0;
            for (int f = 0; f < (run ? FRAMES : 1); f++) { @autoreleasepool {
                float jx = halton(f % 32 + 1, 2) - 0.5f, jy = halton(f % 32 + 1, 3) - 0.5f;
                renderInput(in.contents, jx, jy, vx * f, vy * f);
                const float *src = in.contents; __fp16 *dst = half.contents; for (int i = 0; i < IW * IH * 4; i++) dst[i] = src[i];
                id<MTLCommandBuffer> c = [q commandBuffer];
                upload(c, half, color, 8); upload(c, depthData, depth, 4); upload(c, motionData, motion, 8);
                t.colorTexture = color; t.depthTexture = depth; t.motionTexture = motion; t.outputTexture = target;
                t.inputContentWidth = IW; t.inputContentHeight = IH; t.motionVectorScaleX = t.motionVectorScaleY = 1;
                t.jitterOffsetX = (sign & 1) ? jx : -jx; t.jitterOffsetY = (sign & 2) ? jy : -jy; t.reset = f == 0;
                [t encodeToCommandBuffer:c];
                id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
                [e copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(OW, OH, 1) toBuffer:outHalf destinationOffset:0 destinationBytesPerRow:OW * 8 destinationBytesPerImage:OW * OH * 8];
                [e endEncoding];
                if (run) { finish(c); gpu += c.GPUEndTime - c.GPUStartTime; }
            }}
            if (!run) continue;
            const __fp16 *p = outHalf.contents; for (int i = 0; i < OW * OH; i++) grey[i] = p[4 * i];
            double s = psnr(grey, ref); if (s > best) best = s;
            printf("temporal %s, jitter sign (%c,%c): PSNR %.2f dB, GPU %.2f ms/frame\n", moving ? "moving" : "static", (sign & 1) ? '+' : '-', (sign & 2) ? '+' : '-', s, gpu * 1000 / FRAMES);
        }}
        if (run) { bilinear(in.contents, grey); printf("temporal %s: best %.2f dB, plain bilinear of the last frame %.2f dB\n", moving ? "moving" : "static", best, psnr(grey, ref)); }
    }
    if (!run) printf("fx: encoded ok; nothing committed\n");
    return 0;
}

// F_NOCACHE does not keep a freshly written file out of the file cache (the first version of this measurement read
// faster than the SSD's PCIe link allows), so drop its pages explicitly and report how much is still resident.
static double resident(const char *path, size_t size, BOOL drop) {
    int f = open(path, O_RDONLY); need(f >= 0, "cannot open the test file");
    void *p = mmap(NULL, size, PROT_READ, MAP_SHARED, f, 0); need(p != MAP_FAILED, "cannot map the test file");
    if (drop) need(msync(p, size, MS_INVALIDATE) == 0, "cannot drop the cached pages");
    size_t page = getpagesize(), n = size / page, in = 0; char *v = malloc(n); need(mincore(p, size, v) == 0, "mincore failed");
    for (size_t i = 0; i < n; i++) in += (v[i] & MINCORE_INCORE) != 0;
    free(v); munmap(p, size); close(f);
    return 100.0 * in / n;
}
static double readRate(const char *path, uint8_t *got, size_t size, size_t chunk, BOOL keep) {
    int r = open(path, O_RDONLY); need(r >= 0, "cannot open the test file"); if (!keep) fcntl(r, F_NOCACHE, 1);
    double t = now(); for (size_t o = 0; o < size; o += chunk) need(pread(r, got + o, chunk, o) == (ssize_t)chunk, "read failed"); t = now() - t; close(r);
    return size / t / (1 << 20);
}
static double loadRate(id<MTLIOCommandQueue> q, id<MTLIOFileHandle> h, id<MTLBuffer> b, const uint8_t *want, size_t size, size_t chunk) {
    memset(b.contents, 0, size);
    id<MTLIOCommandBuffer> c = [q commandBuffer];
    for (size_t o = 0; o < size; o += chunk) [c loadBuffer:b offset:o size:MIN(chunk, size - o) sourceHandle:h sourceHandleOffset:o];
    double t = now(); [c commit]; [c waitUntilCompleted]; t = now() - t;
    need(c.status == MTLIOStatusComplete, c.error.localizedDescription.UTF8String ?: "MTLIO load failed");
    need(!memcmp(b.contents, want, size), "MTLIO CONTENTS DIFFER");
    return size / t / (1 << 20);
}
static int io(id<MTLDevice> d, NSString *dir, NSString *mode) {
    const size_t size = 256 << 20, chunk = 8 << 20;
    BOOL run = [mode isEqual:@"run"], cpu = [mode isEqual:@"read"];
    NSString *path = [dir stringByAppendingPathComponent:@"io.bin"]; const char *file = path.fileSystemRepresentation;
    uint8_t *want = malloc(size), *got = valloc(size);
    arc4random_buf(want, size); memset(got, 0, size);
    int w = open(file, O_WRONLY | O_CREAT | O_TRUNC, 0600); need(w >= 0, "cannot create the test file");
    need(write(w, want, size) == (ssize_t)size && fcntl(w, F_FULLFSYNC) == 0, "cannot write the test file"); close(w);

    id<MTLIOCommandQueue> q = nil; id<MTLIOFileHandle> h = nil; id<MTLBuffer> b = nil;
    if (!cpu) {
        NSError *e = nil;
        q = [d newIOCommandQueueWithDescriptor:[MTLIOCommandQueueDescriptor new] error:&e]; need(q != nil, e.localizedDescription.UTF8String ?: "no IO queue");
        h = [d newIOFileHandleWithURL:[NSURL fileURLWithPath:path] error:&e]; need(h != nil, e.localizedDescription.UTF8String ?: "no IO handle");
        b = [d newBufferWithLength:size options:MTLResourceStorageModeShared]; need(b != nil, "no buffer");
    }
    if (!run && !cpu) {
        id<MTLIOCommandBuffer> c = [q commandBuffer]; [c loadBuffer:b offset:0 size:chunk sourceHandle:h sourceHandleOffset:0];
        printf("io: queue, handle and loads created; nothing committed\n"); unlink(file); return 0;
    }
    if (run) loadRate(q, h, b, want, chunk, chunk);      // first use of the queue is not timed
    for (int round = 0; round < 3; round++) { @autoreleasepool {
        if (run) {
            double left = resident(file, size, YES), v = loadRate(q, h, b, want, size, chunk);
            printf("round %d, from disk:  MTLIO  %5.0f MiB/s (cached before: %.0f%%, contents match)\n", round + 1, v, left);
        }
        double left = resident(file, size, YES), v = readRate(file, got, size, chunk, NO);
        need(!memcmp(got, want, size), "read() contents differ");
        printf("round %d, from disk:  read() %5.0f MiB/s (cached before: %.0f%%)\n", round + 1, v, left);
        readRate(file, got, size, chunk, YES);            // fill the cache
        left = resident(file, size, NO);
        if (run) printf("round %d, from cache: MTLIO  %5.0f MiB/s (cached before: %.0f%%)\n", round + 1, loadRate(q, h, b, want, size, chunk), left);
        left = resident(file, size, NO);
        printf("round %d, from cache: read() %5.0f MiB/s (cached before: %.0f%%)\n", round + 1, readRate(file, got, size, chunk, YES), left);
    }}
    unlink(file);
    return 0;
}

int main(int argc, char **argv) { @autoreleasepool {
    setbuf(stdout, NULL);
    id<MTLDevice> d = MTLCreateSystemDefaultDevice(); need(d != nil, "no Metal device");
    if (argc >= 2 && !strcmp(argv[1], "fx")) return fx(d, argc > 2 && !strcmp(argv[2], "run"));
    if (argc >= 3 && !strcmp(argv[1], "io")) return io(d, @(argv[2]), argc > 3 ? @(argv[3]) : @"");
    printf("usage: metal3_check fx [run] | io <dir> [run|read]\n"); return 2;
}}
