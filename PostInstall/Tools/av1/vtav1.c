// A VideoToolbox decoder around av1dec. Shape of the decoder object and its table after ArcXe's video/vt_abi.h and
// video/ArcXeVideoDecoder.c (MIT, github.com/ctytech/arcxe). Every sample's picture is given back before decodeFrame
// returns, as Apple's decoders do.
#include <VideoToolbox/VideoToolbox.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "av1dec.h"
#include "vtav1.h"

typedef struct OpaqueCMBaseObject *CMBaseObjectRef;
#pragma pack(push, 4)
typedef struct {
    uint32_t version; size_t derivedStorageSize;
    void *equal; OSStatus (*invalidate)(CMBaseObjectRef); void (*finalize)(CMBaseObjectRef);
    void *copyDebugDescription; OSStatus (*copyProperty)(CMBaseObjectRef, CFStringRef, CFAllocatorRef, void *);
    void *setProperty, *notificationBarrier, *protocolTable;
} BaseClass;
typedef struct {
    uint32_t version;
    OSStatus (*startSession)(CMBaseObjectRef, void *, CMVideoFormatDescriptionRef);
    OSStatus (*decodeFrame)(CMBaseObjectRef, void *, CMSampleBufferRef, VTDecodeFrameFlags, VTDecodeInfoFlags *);
    OSStatus (*copySupportedPropertyDictionary)(CMBaseObjectRef, CFDictionaryRef *);
    void *setProperties, *copySerializableProperties;
    Boolean (*canAcceptFormatDescription)(CMBaseObjectRef, CMFormatDescriptionRef);
    void *finishDelayedFrames, *unused[12];
} DecoderClass;
typedef struct { const void *reserved; const BaseClass *base; const DecoderClass *decoder; } VTable;
#pragma pack(pop)
extern OSStatus CMDerivedObjectCreate(CFAllocatorRef, const void *, uintptr_t, CMBaseObjectRef *);
extern void *CMBaseObjectGetDerivedStorage(CMBaseObjectRef);
extern uintptr_t VTVideoDecoderGetClassID(void);
extern OSStatus VTRegisterVideoDecoderWithInfo(FourCharCode, CFDictionaryRef,
                                               OSStatus (*)(FourCharCode, CFAllocatorRef, CMBaseObjectRef *));
extern OSStatus VTDecoderSessionSetPixelBufferAttributes(void *, CFDictionaryRef);
extern OSStatus VTDecoderSessionEmitDecodedFrame(void *, void *, OSStatus, VTDecodeInfoFlags, CVImageBufferRef);

typedef struct { void *session; Av1Dec *av1; int width, height; OSType format; } Dec;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;       // av1dec takes one thread at a time
static uint8_t cdf[4 * 15104];

static CFDictionaryRef attributes(OSType format, int width, int height) {
    CFNumberRef f = CFNumberCreate(0, kCFNumberSInt32Type, &format), w = CFNumberCreate(0, kCFNumberIntType, &width),
                h = CFNumberCreate(0, kCFNumberIntType, &height);
    CFDictionaryRef empty = CFDictionaryCreate(0, 0, 0, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    const void *k[] = {kCVPixelBufferPixelFormatTypeKey, kCVPixelBufferWidthKey, kCVPixelBufferHeightKey,
                       kCVPixelBufferIOSurfacePropertiesKey};
    const void *v[] = {f, w, h, empty};
    CFDictionaryRef d = CFDictionaryCreate(0, k, v, 4, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFRelease(f); CFRelease(w); CFRelease(h); CFRelease(empty);
    return d;
}

// Refuses here whatever av1dec cannot do and can be known now, so that VideoToolbox goes on to its next decoder.
static OSStatus start(CMBaseObjectRef o, void *session, CMVideoFormatDescriptionRef fd) {
    Dec *d = CMBaseObjectGetDerivedStorage(o);
    CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(fd);
    CFDictionaryRef atoms = CMFormatDescriptionGetExtension(fd, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
    CFDataRef record = atoms ? CFDictionaryGetValue(atoms, CFSTR("av1C")) : 0;
    if (!record || CFGetTypeID(record) != CFDataGetTypeID() || CFDataGetLength(record) < 4)
        return kVTVideoDecoderUnsupportedDataFormatErr;
    const uint8_t *r = CFDataGetBytePtr(record);
    if (r[1] >> 5 || r[2] & 0x30 || (r[2] & 0x0c) != 0x0c)         // main profile, 8 or 10 bit, colour, 4:2:0
        return kVTVideoDecoderUnsupportedDataFormatErr;
    pthread_mutex_lock(&lock);
    av1dec_stop(d->av1);
    const char *why = av1dec_start(&d->av1, cdf, r + 4, CFDataGetLength(record) - 4, size.width, size.height);
    pthread_mutex_unlock(&lock);
    if (why) { fprintf(stderr, "vtav1: not taken: %s\n", why); return kVTVideoDecoderNotAvailableNowErr; }
    CFTypeRef full = CMFormatDescriptionGetExtension(fd, kCMFormatDescriptionExtension_FullRangeVideo);
    d->session = session;
    d->width = size.width;
    d->height = size.height;
    if (r[2] & 0x40)
        d->format = full == kCFBooleanTrue ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                                           : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange;
    else
        d->format = full == kCFBooleanTrue ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                                           : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    CFDictionaryRef a = attributes(d->format, d->width, d->height);
    OSStatus err = VTDecoderSessionSetPixelBufferAttributes(session, a);
    CFRelease(a);
    return err;
}

static OSStatus decode(CMBaseObjectRef o, void *frame, CMSampleBufferRef sample, VTDecodeFrameFlags flags,
                       VTDecodeInfoFlags *info_out) {
    Dec *d = CMBaseObjectGetDerivedStorage(o);
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
    size_t n = block ? CMBlockBufferGetDataLength(block) : 0;
    uint8_t *data = n ? malloc(n) : 0;
    CVPixelBufferRef image = 0;
    OSStatus status = kVTVideoDecoderBadDataErr;
    VTDecodeInfoFlags info = 0;
    pthread_mutex_lock(&lock);
    if (data && d->av1 && !CMBlockBufferCopyDataBytes(block, 0, n, data)) {
        Av1Picture p;
        const char *why = av1dec_decode(d->av1, data, n, &p);
        if (why) fprintf(stderr, "vtav1: %s\n", why);
        else if (!p.base || flags & kVTDecodeFrame_DoNotOutputFrame) status = noErr, info = kVTDecodeInfo_FrameDropped;
        else {
            // ponytail: a new buffer each time; VideoToolbox's pool if allocation shows up in a profile
            CFDictionaryRef a = attributes(d->format, p.width, p.height);
            if (CVPixelBufferCreate(0, p.width, p.height, d->format, a, &image) || CVPixelBufferLockBaseAddress(image, 0))
                status = kVTAllocationFailedErr;
            else {
                av1dec_nv12(&p, CVPixelBufferGetBaseAddressOfPlane(image, 0), CVPixelBufferGetBytesPerRowOfPlane(image, 0),
                            CVPixelBufferGetBaseAddressOfPlane(image, 1), CVPixelBufferGetBytesPerRowOfPlane(image, 1));
                CVPixelBufferUnlockBaseAddress(image, 0);
                status = noErr;
            }
            CFRelease(a);
        }
    }
    pthread_mutex_unlock(&lock);
    free(data);
    if (info_out) *info_out = info;
    VTDecoderSessionEmitDecodedFrame(d->session, frame, status, info, status ? 0 : image);
    CVPixelBufferRelease(image);
    return noErr;
}

static Boolean accepts(CMBaseObjectRef o, CMFormatDescriptionRef fd) {
    Dec *d = CMBaseObjectGetDerivedStorage(o);
    CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(fd);
    return d->av1 && CMFormatDescriptionGetMediaSubType(fd) == 'av01' && size.width == d->width && size.height == d->height;
}

// the one property: browsers go back to their own software decoder unless this says yes
static OSStatus supported(CMBaseObjectRef o, CFDictionaryRef *out) {
    const void *k[] = {kVTPropertyTypeKey, kVTPropertyReadWriteStatusKey};
    const void *v[] = {kVTPropertyType_Boolean, kVTPropertyReadWriteStatus_ReadOnly};
    CFDictionaryRef about = CFDictionaryCreate(0, k, v, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    const void *name = kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder;
    *out = CFDictionaryCreate(0, &name, (const void **)&about, 1, &kCFTypeDictionaryKeyCallBacks,
                              &kCFTypeDictionaryValueCallBacks);
    CFRelease(about);
    return noErr;
}
static OSStatus property(CMBaseObjectRef o, CFStringRef key, CFAllocatorRef a, void *out) {
    if (!CFEqual(key, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder)) return kVTPropertyNotSupportedErr;
    *(CFTypeRef *)out = CFRetain(kCFBooleanTrue);
    return noErr;
}

static void finalize(CMBaseObjectRef o) {
    Dec *d = CMBaseObjectGetDerivedStorage(o);
    pthread_mutex_lock(&lock);
    av1dec_stop(d->av1);
    d->av1 = 0;
    pthread_mutex_unlock(&lock);
}
static OSStatus invalidate(CMBaseObjectRef o) { finalize(o); return noErr; }

static const BaseClass base = {.version = 1, .derivedStorageSize = sizeof(Dec), .invalidate = invalidate,
                               .finalize = finalize, .copyProperty = property};
static const DecoderClass decoder = {.version = 1, .startSession = start, .decodeFrame = decode,
                                     .copySupportedPropertyDictionary = supported, .canAcceptFormatDescription = accepts};
static const VTable table = {0, &base, &decoder};

static OSStatus factory(FourCharCode codec, CFAllocatorRef a, CMBaseObjectRef *out) {
    return CMDerivedObjectCreate(a, &table, VTVideoDecoderGetClassID(), out);
}

OSStatus vtav1_register_tables(const uint8_t *tables, size_t size) {
    if (size != sizeof cdf) return kVTParameterErr;
    memcpy(cdf, tables, size);
    int rating = 500;
    CFNumberRef n = CFNumberCreate(0, kCFNumberIntType, &rating);
    const void *k[] = {CFSTR("CMClassImplementationID"), CFSTR("CMClassImplementationName"),
                       CFSTR("VTIsHardwareAccelerated"), CFSTR("VTRating")};
    const void *v[] = {CFSTR("local.xeav1.decoder"), CFSTR("Tiger Lake AV1"), kCFBooleanTrue, n};
    CFDictionaryRef info = CFDictionaryCreate(0, k, v, 4, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    OSStatus err = VTRegisterVideoDecoderWithInfo('av01', info, factory);
    CFRelease(info);
    CFRelease(n);
    return err;
}

OSStatus vtav1_register(const char *cdf_path) {
    uint8_t data[sizeof cdf];
    FILE *f = fopen(cdf_path, "rb");
    size_t got = f ? fread(data, 1, sizeof data, f) : 0;
    if (f) fclose(f);
    return vtav1_register_tables(data, got);
}
