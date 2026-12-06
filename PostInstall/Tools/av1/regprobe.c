// Can a process give VideoToolbox an AV1 "hardware" decoder of its own? Registers a stand-in that decodes nothing and
// reports what VideoToolbox then says and calls. Nothing reaches the GPU.
//   clang regprobe.c -o regprobe -framework VideoToolbox -framework CoreMedia -framework CoreFoundation && ./regprobe
// The table layout follows ArcXe's video/vt_abi.h (MIT, github.com/ctytech/arcxe), read off macOS 26.
#include <VideoToolbox/VideoToolbox.h>
#include <stdint.h>
#include <stdio.h>

typedef struct OpaqueCMBaseObject *CMBaseObjectRef;
#pragma pack(push, 4)
typedef struct {
    uint32_t version; size_t derivedStorageSize;
    void *equal; OSStatus (*invalidate)(CMBaseObjectRef); void (*finalize)(CMBaseObjectRef);
    void *copyDebugDescription, *copyProperty, *setProperty, *notificationBarrier, *protocolTable;
} BaseClass;
typedef struct {
    uint32_t version;
    OSStatus (*startSession)(void *, void *, CMVideoFormatDescriptionRef);
    OSStatus (*decodeFrame)(void *, void *, CMSampleBufferRef, uint32_t, uint32_t *);
    void *copySupportedPropertyDictionary, *setProperties, *copySerializableProperties, *canAcceptFormatDescription,
         *finishDelayedFrames, *unused[12];
} DecoderClass;
typedef struct { const void *reserved; const BaseClass *base; const DecoderClass *decoder; } VTable;
#pragma pack(pop)
extern OSStatus CMDerivedObjectCreate(CFAllocatorRef, const void *, uintptr_t, CMBaseObjectRef *);
extern uintptr_t VTVideoDecoderGetClassID(void);
extern OSStatus VTRegisterVideoDecoderWithInfo(FourCharCode, CFDictionaryRef,
                                               OSStatus (*)(FourCharCode, CFAllocatorRef, CMBaseObjectRef *));

static int made, started;
static OSStatus invalidate(CMBaseObjectRef o) { return 0; }
static void finalize(CMBaseObjectRef o) {}
static OSStatus start(void *d, void *s, CMVideoFormatDescriptionRef f) {
    CMVideoDimensions v = CMVideoFormatDescriptionGetDimensions(f);
    printf("  stand-in: startSession %dx%d\n", v.width, v.height); started = 1; return 0;
}
static OSStatus decode(void *d, void *f, CMSampleBufferRef s, uint32_t flags, uint32_t *info) { return kVTVideoDecoderBadDataErr; }
static const BaseClass base = {.version = 1, .derivedStorageSize = 16, .invalidate = invalidate, .finalize = finalize};
static const DecoderClass dec = {.version = 1, .startSession = start, .decodeFrame = decode};
static const VTable table = {0, &base, &dec};
static OSStatus factory(FourCharCode codec, CFAllocatorRef a, CMBaseObjectRef *out) {
    made++; return CMDerivedObjectCreate(a, &table, VTVideoDecoderGetClassID(), out);
}

static OSStatus session(void) {
    uint8_t av1c[] = {0x81, 0x08, 0x0c, 0x00};           // main profile, level 4.0, 8 bit 4:2:0
    CFDataRef data = CFDataCreate(0, av1c, sizeof av1c);
    CFDictionaryRef atoms = CFDictionaryCreate(0, (const void *[]){CFSTR("av1C")}, (const void *[]){data}, 1,
                                               &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionaryRef ext = CFDictionaryCreate(0, (const void *[]){kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms},
                                             (const void *[]){atoms}, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CMVideoFormatDescriptionRef fd = 0;
    CMVideoFormatDescriptionCreate(0, 'av01', 1920, 1080, ext, &fd);
    CFDictionaryRef spec = CFDictionaryCreate(0, (const void *[]){kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder},
                                              (const void *[]){kCFBooleanTrue}, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    VTDecompressionSessionRef s = 0;
    VTDecompressionOutputCallbackRecord cb = {0};
    OSStatus r = VTDecompressionSessionCreate(0, fd, spec, 0, &cb, &s);
    if (s) { VTDecompressionSessionInvalidate(s); CFRelease(s); }
    return r;
}

int main(void) {
    OSStatus s0 = session();
    printf("before: VTIsHardwareDecodeSupported(av01)=%d, hardware session: %d\n", VTIsHardwareDecodeSupported('av01'), (int)s0);
    int rating = 500;
    CFNumberRef n = CFNumberCreate(0, kCFNumberIntType, &rating);
    const void *k[] = {CFSTR("CMClassImplementationID"), CFSTR("CMClassImplementationName"), CFSTR("VTIsHardwareAccelerated"), CFSTR("VTRating")};
    const void *v[] = {CFSTR("local.xeav1.probe"), CFSTR("AV1 stand-in"), kCFBooleanTrue, n};
    CFDictionaryRef info = CFDictionaryCreate(0, k, v, 4, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    printf("register: %d\n", (int)VTRegisterVideoDecoderWithInfo('av01', info, factory));
    printf("after: VTIsHardwareDecodeSupported(av01)=%d\n", VTIsHardwareDecodeSupported('av01'));
    OSStatus s1 = session();
    printf("hardware session: %d, factory called %d time(s), session started: %d\n", (int)s1, made, started);
    return !(s1 == 0 && made && VTIsHardwareDecodeSupported('av01'));
}
