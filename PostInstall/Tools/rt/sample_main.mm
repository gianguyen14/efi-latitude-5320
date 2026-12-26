// Runs the renderer of Apple's "Accelerating ray tracing using Metal" sample (not part of this repository) in a
// window. SPHERES=0 turns the sample's custom intersection functions off (useIntersectionFunctions:NO). See sample.sh.
//   sample check            create the ray tracing pipeline only, nothing is sent to the GPU
//   sample <out.png>        render 120 frames on the GPU and save the accumulated image
//   sample                  render until the window is closed (how the .app from "sample.sh app" starts)
#import <Cocoa/Cocoa.h>
#import <MetalKit/MetalKit.h>
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import "Renderer.h"
#import "Scene.h"
enum { W = 800, H = 600, FRAMES = 120 };
static void save(id<MTLDevice> d, id<MTLCommandQueue> q, id<MTLTexture> t, const char *path) {
    NSUInteger w = t.width, h = t.height;
    id<MTLBuffer> b = [d newBufferWithLength:w * h * 16 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> c = [q commandBuffer]; id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1) toBuffer:b destinationOffset:0 destinationBytesPerRow:w * 16 destinationBytesPerImage:w * h * 16];
    [e endEncoding]; [c commit]; [c waitUntilCompleted];
    const float *p = (const float *)b.contents; uint8_t *o = (uint8_t *)malloc(w * h * 4); double sum = 0;
    for (NSUInteger y = 0; y < h; y++) for (NSUInteger x = 0; x < w; x++) for (int k = 0; k < 4; k++) {
        float v = p[((h - 1 - y) * w + x) * 4 + k]; v = k == 3 ? 1 : v / (1 + v); if (!(v >= 0)) v = 0; if (k < 3) sum += v;
        o[(y * w + x) * 4 + k] = (uint8_t)(fminf(powf(v, k == 3 ? 1 : 1 / 2.2f), 1) * 255);
    }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef x = CGBitmapContextCreate(o, w, h, 8, w * 4, cs, kCGImageAlphaNoneSkipLast); CGImageRef img = CGBitmapContextCreateImage(x);
    CGImageDestinationRef out = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:@(path)], CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(out, img, NULL); CGImageDestinationFinalize(out);
    printf("image %lux%lu mean brightness %.3f -> %s\n", w, h, sum / (w * h * 3), path);
}
int main(int argc, char **argv) { @autoreleasepool {
    setbuf(stdout, NULL);
    const bool show = argc < 2;
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    if (!d.supportsRaytracing) { printf("supportsRaytracing is NO (shim missing)\n"); return 3; }
    const bool custom = !getenv("SPHERES") || strcmp(getenv("SPHERES"), "0");
    if (!show && !strcmp(argv[1], "check")) {
        NSError *e = nil; id<MTLLibrary> l = [d newDefaultLibrary];
        uint32_t stride = 32; bool use = custom;
#ifdef SUPPORTS_METAL_3
        bool perPrimitive = true;
#else
        bool perPrimitive = false;
#endif
        MTLFunctionConstantValues *v = [MTLFunctionConstantValues new];
        [v setConstantValue:&stride type:MTLDataTypeUInt atIndex:0]; [v setConstantValue:&use type:MTLDataTypeBool atIndex:1]; [v setConstantValue:&perPrimitive type:MTLDataTypeBool atIndex:2];
        id<MTLFunction> f = [l newFunctionWithName:@"raytracingKernel" constantValues:v error:&e];
        MTLComputePipelineDescriptor *pd = [MTLComputePipelineDescriptor new]; pd.computeFunction = f;
        id<MTLFunction> sphere = custom ? [l newFunctionWithName:@"sphereIntersectionFunction" constantValues:v error:&e] : nil;
        if (custom) { if (!sphere) { printf("intersection function FAILED %s\n", e.localizedDescription.UTF8String ?: ""); _exit(1); }
            pd.linkedFunctions = [MTLLinkedFunctions new]; pd.linkedFunctions.functions = @[sphere]; }
        id<MTLComputePipelineState> p = f ? [d newComputePipelineStateWithDescriptor:pd options:0 reflection:nil error:&e] : nil;
        if (!p) { printf("pipeline FAILED %s\n", e.localizedDescription.UTF8String ?: ""); _exit(1); }
        // encode the dispatch the way the renderer binds it, including the empty function table; never committed
        id<MTLCommandBuffer> c = [[d newCommandQueue] commandBuffer]; id<MTLComputeCommandEncoder> x = [c computeCommandEncoder];
        id<MTLBuffer> b = [d newBufferWithLength:65536 options:0];
        for (int i = 0; i < 4; i++) [x setBuffer:b offset:0 atIndex:i];
        [x setAccelerationStructure:[d newAccelerationStructureWithSize:4096] atBufferIndex:4];
        id<MTLIntersectionFunctionTable> table = nil;
        if (custom) { MTLIntersectionFunctionTableDescriptor *td0 = [MTLIntersectionFunctionTableDescriptor new]; td0.functionCount = 2;
            table = [p newIntersectionFunctionTableWithDescriptor:td0]; [table setBuffer:b offset:0 atIndex:0]; [table setFunction:[p functionHandleWithFunction:sphere] atIndex:1]; }
        [x setIntersectionFunctionTable:table atBufferIndex:5];
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:8 height:8 mipmapped:NO]; td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
        for (int i = 1; i < 3; i++) [x setTexture:[d newTextureWithDescriptor:td] atIndex:i];
        td.pixelFormat = MTLPixelFormatR32Uint; [x setTexture:[d newTextureWithDescriptor:td] atIndex:0];
        [x setComputePipelineState:p]; [x dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)]; [x endEncoding];
        printf("pipeline ok, dispatch encoded; nothing sent to the GPU\n");
        _exit(0);
    }
    [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, W, H) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable backing:NSBackingStoreBuffered defer:NO];
    MTKView *view = [[MTKView alloc] initWithFrame:NSMakeRect(0, 0, W, H) device:d];
    view.colorPixelFormat = MTLPixelFormatRGBA16Float; view.paused = YES; view.enableSetNeedsDisplay = NO; view.autoResizeDrawable = NO; view.drawableSize = CGSizeMake(W, H);
    win.releasedWhenClosed = NO; win.contentView = view; win.title = @"Apple ray tracing sample (software)"; [win makeKeyAndOrderFront:nil]; [NSApp activateIgnoringOtherApps:YES];
    Scene *scene = [Scene newInstancedCornellBoxSceneWithDevice:d useIntersectionFunctions:custom];
    Renderer *r = [[Renderer alloc] initWithDevice:d scene:scene];
    printf("scene and acceleration structures built\n");
    [r mtkView:view drawableSizeWillChange:CGSizeMake(W, H)]; view.delegate = r;
    id<MTLCommandQueue> q = [r valueForKey:@"_queue"];
    CFTimeInterval start = CACurrentMediaTime(), mark = start; int drawn = 0;
    for (int i = 0; show ? win.visible || win.miniaturized : i < FRAMES; i++) { @autoreleasepool {
        CFTimeInterval t = CACurrentMediaTime(); [view draw];
        NSEvent *ev; while ((ev = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES])) [NSApp sendEvent:ev];
        if (CACurrentMediaTime() - t > 5) { printf("STOP: frame %d took more than 5 s\n", i); _exit(1); }
        if (show && ++drawn && t - mark >= 1) { win.title = [NSString stringWithFormat:@"Ray tracing (software): %.1f ms/frame, frame %d", (t - mark) * 1000 / drawn, i]; mark = t; drawn = 0; }
    }}
    if (show) _exit(0);
    id<MTLCommandBuffer> last = [q commandBuffer]; [last commit]; [last waitUntilCompleted];
    printf("%d frames, %.1f ms per frame\n", FRAMES, (CACurrentMediaTime() - start) * 1000 / FRAMES);
    NSArray *targets = nil; Ivar iv = class_getInstanceVariable(Renderer.class, "_accumulationTargets");
    id<MTLTexture> __unsafe_unretained *tex = (id<MTLTexture> __unsafe_unretained *)(void *)((uint8_t *)(__bridge void *)r + ivar_getOffset(iv)); (void)targets;
    save(d, q, tex[0], argv[1]);
    _exit(0);
}}
