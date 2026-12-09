// Metal 4 compute through the Metal 3 emulation: each case builds Metal 4 objects, runs them and compares with the CPU.
// Run with run.sh; without "run" the work is only encoded (nothing is committed to the GPU).
#import <Metal/Metal.h>
#import <CoreML/CoreML.h>
#import <QuartzCore/CAMetalLayer.h>
#include <stdlib.h>
#include <string.h>

static NSString *const SRC = @
"#include <metal_stdlib>\nusing namespace metal;\n"
"kernel void add(device const float *a [[buffer(0)]], device const float *b [[buffer(1)]], device float *c [[buffer(2)]], uint i [[thread_position_in_grid]]) { c[i] = a[i] + b[i]; }\n"
"kernel void inc(device float *c [[buffer(0)]], uint i [[thread_position_in_grid]]) { c[i] += 1.0; }\n"
"kernel void paint(texture2d<float, access::write> t [[texture(0)]], uint2 p [[thread_position_in_grid]]) { t.write(float4(float(p.x) / 64.0, float(p.y) / 64.0, 0.5, 1.0), p); }\n"
"kernel void sample(texture2d<float, access::sample> t [[texture(0)]], sampler s [[sampler(0)]], device float4 *out [[buffer(0)]], uint2 p [[thread_position_in_grid]]) { out[p.y * 64 + p.x] = t.sample(s, (float2(p) + 0.5) / 64.0); }\n"
"kernel void chase(device const ulong *ptr [[buffer(0)]], device float *out [[buffer(1)]], uint i [[thread_position_in_grid]]) { device const float *p = (device const float *)ptr[0]; out[i] = p[i] * 2.0; }\n"
"struct Args { texture2d<float> t; sampler s; };\n"
"kernel void viaid(constant Args &a [[buffer(0)]], device float4 *o [[buffer(1)]], uint i [[thread_position_in_grid]]) { o[i] = a.t.sample(a.s, float2(0.5, 0.5)); }\n"
"kernel void setargs(device uint *a [[buffer(0)]]) { a[0] = 1000; a[1] = 1; a[2] = 1; a[3] = 64; a[4] = 1; a[5] = 1; }\n"
"kernel void each(device float *c [[buffer(0)]], uint i [[thread_position_in_grid]]) { c[i] = float(i); }\n"
"struct VOut { float4 p [[position]]; float4 c; };\n"
"vertex VOut vfull(uint v [[vertex_id]], device const float4 *colour [[buffer(0)]]) { VOut o; o.p = float4(v == 1 ? 3 : -1, v == 2 ? 3 : -1, 0.5, 1); o.c = colour[0]; return o; }\n"
"vertex VOut vz(uint v [[vertex_id]], device const float4 *colour [[buffer(0)]], device const float *z [[buffer(1)]]) { VOut o; o.p = float4(v == 1 ? 3 : -1, v == 2 ? 3 : -1, z[0], 1); o.c = colour[0]; return o; }\n"
"vertex VOut vquad(uint v [[vertex_id]], device const float4 *colour [[buffer(0)]], device const float2 *pos [[buffer(1)]]) { VOut o; o.p = float4(pos[v], 0.5, 1); o.c = colour[0]; return o; }\n"
"fragment float4 fflat(VOut v [[stage_in]]) { return v.c; }\n";

static id<MTLDevice> dev; static id<MTL4Compiler> compiler; static id<MTLLibrary> lib; static id<MTL4CommandQueue> queue;
static id<MTL4CommandAllocator> alloc; static BOOL run; static id<MTLSharedEvent> done; static uint64_t doneValue;
static id<MTLComputePipelineState> pso(NSString *name) {
    MTL4ComputePipelineDescriptor *d = [MTL4ComputePipelineDescriptor new];
    MTL4LibraryFunctionDescriptor *f = [MTL4LibraryFunctionDescriptor new]; f.name = name; f.library = lib;
    d.computeFunctionDescriptor = f;
    NSError *e = nil; id<MTLComputePipelineState> p = [compiler newComputePipelineStateWithDescriptor:d compilerTaskOptions:nil error:&e];
    if (!p) { printf("pipeline %s: %s\n", name.UTF8String, e.localizedDescription.UTF8String); exit(2); }
    return p;
}
static id<MTL4ArgumentTable> table(void) {
    MTL4ArgumentTableDescriptor *d = [MTL4ArgumentTableDescriptor new]; d.maxBufferBindCount = 8; d.maxTextureBindCount = 4; d.maxSamplerStateBindCount = 2;
    NSError *e = nil; id<MTL4ArgumentTable> t = [dev newArgumentTableWithDescriptor:d error:&e];
    if (!t) { printf("argument table: %s\n", e.localizedDescription.UTF8String); exit(2); }
    return t;
}
static id<MTLBuffer> buf(NSUInteger n) { return [dev newBufferWithLength:n options:MTLResourceStorageModeShared]; }
static id<MTL4CommandBuffer> begin(void) { id<MTL4CommandBuffer> c = [dev newCommandBuffer]; [c beginCommandBufferWithAllocator:alloc]; return c; }
// commit the buffers, then wait for the queue to signal; NO when the GPU did not answer in time
static BOOL finish(NSArray<id<MTL4CommandBuffer>> *list, MTL4CommitOptions *o) {
    id<MTL4CommandBuffer> a[8]; for (NSUInteger i = 0; i < list.count; i++) { a[i] = list[i]; [a[i] endCommandBuffer]; }
    if (o) [queue commit:a count:list.count options:o]; else [queue commit:a count:list.count];
    [queue signalEvent:done value:++doneValue];
    if (!run) return YES;
    return [done waitUntilSignaledValue:doneValue timeoutMS:30000];
}
#define GPU_RATE 19200000u
typedef int (^Case)(void);   // returns the number of wrong values, -1 when not run
#define CHECK(cond) do { if (!(cond)) bad++; } while (0)

static int addCase(void) {
    const int N = 1 << 16; id<MTLBuffer> a = buf(N * 4), b = buf(N * 4), c = buf(N * 4); float *pa = a.contents, *pb = b.contents, *pc = c.contents;
    for (int i = 0; i < N; i++) { pa[i] = i; pb[i] = 3 * i; pc[i] = -1; }
    id<MTL4ArgumentTable> t = table(); [t setAddress:a.gpuAddress atIndex:0]; [t setAddress:b.gpuAddress atIndex:1]; [t setAddress:c.gpuAddress atIndex:2];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:pso(@"add")]; [e setArgumentTable:t]; [e dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; for (int i = 0; i < N; i++) CHECK(pc[i] == 4.0f * i); return bad;
}
static int copyFill(void) {   // fill, copy and a dispatch in one encoder, in order
    const int N = 1024; id<MTLBuffer> a = buf(N * 4), b = buf(N * 4); float *pa = a.contents, *pb = b.contents;
    memset(pa, 0xff, N * 4); memset(pb, 0xff, N * 4);
    id<MTL4ArgumentTable> t = table(); [t setAddress:b.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e fillBuffer:a range:NSMakeRange(0, N * 4) value:0];
    [e copyFromBuffer:a sourceOffset:0 toBuffer:b destinationOffset:0 size:N * 4];
    [e setComputePipelineState:pso(@"inc")]; [e setArgumentTable:t]; [e dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; for (int i = 0; i < N; i++) CHECK(pb[i] == 1.0f); return bad;
}
static int textureCase(void) {   // a texture reached through the argument table, then copied out
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:64 height:64 mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite; td.storageMode = MTLStorageModePrivate;
    id<MTLTexture> tex = [dev newTextureWithDescriptor:td]; id<MTLBuffer> out = buf(64 * 64 * 16); float *p = out.contents; memset(p, 0, 64 * 64 * 16);
    id<MTL4ArgumentTable> t = table(); [t setTexture:tex.gpuResourceID atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:pso(@"paint")]; [e setArgumentTable:t]; [e dispatchThreads:MTLSizeMake(64, 64, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
    [e copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(64, 64, 1) toBuffer:out destinationOffset:0 destinationBytesPerRow:64 * 16 destinationBytesPerImage:64 * 64 * 16];
    [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0;
    for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) { float *q = p + (y * 64 + x) * 4; CHECK(q[0] == x / 64.0f && q[1] == y / 64.0f && q[2] == 0.5f && q[3] == 1.0f); }
    return bad;
}
static int samplerCase(void) {   // texture and sampler ids together
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:64 height:64 mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead; id<MTLTexture> tex = [dev newTextureWithDescriptor:td];
    float px[64 * 64 * 4]; for (int i = 0; i < 64 * 64; i++) { px[4 * i] = i; px[4 * i + 1] = 1; px[4 * i + 2] = 2; px[4 * i + 3] = 3; }
    [tex replaceRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0 withBytes:px bytesPerRow:64 * 16];
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new]; sd.supportArgumentBuffers = YES; id<MTLSamplerState> s = [dev newSamplerStateWithDescriptor:sd];
    id<MTLBuffer> out = buf(64 * 64 * 16); float *p = out.contents; memset(p, 0, 64 * 64 * 16);
    id<MTL4ArgumentTable> t = table(); [t setTexture:tex.gpuResourceID atIndex:0]; [t setSamplerState:s.gpuResourceID atIndex:0]; [t setAddress:out.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:pso(@"sample")]; [e setArgumentTable:t]; [e dispatchThreads:MTLSizeMake(64, 64, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; for (int i = 0; i < 64 * 64; i++) CHECK(p[4 * i] == i && p[4 * i + 3] == 3); return bad;
}
static int ordered(void) {   // two buffers in one commit, the second reads what the first wrote, with a queue-level event between
    const int N = 4096; id<MTLBuffer> c = buf(N * 4); float *p = c.contents; memset(p, 0, N * 4);
    id<MTL4ArgumentTable> t = table(); [t setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> one = begin(), two = begin();
    id<MTL4ComputeCommandEncoder> e = [one computeCommandEncoder]; [e setComputePipelineState:pso(@"each")]; [e setArgumentTable:t]; [e dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [e endEncoding];
    e = [two computeCommandEncoder]; [e setComputePipelineState:pso(@"inc")]; [e setArgumentTable:t]; [e dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [e endEncoding];
    id<MTLSharedEvent> mid = [dev newSharedEvent];
    [one endCommandBuffer]; id<MTL4CommandBuffer> a[1] = {one}; [queue commit:a count:1]; [queue signalEvent:mid value:1];
    [queue waitForEvent:mid value:1]; [two endCommandBuffer]; a[0] = two; [queue commit:a count:1]; [queue signalEvent:done value:++doneValue];
    if (!run) return -1; if (![done waitUntilSignaledValue:doneValue timeoutMS:30000]) return -2;
    int bad = 0; for (int i = 0; i < N; i++) CHECK(p[i] == i + 1.0f); return bad;
}
static int indirect(void) {   // threadgroup counts read from a buffer by address
    const int N = 256; id<MTLBuffer> c = buf(N * 4), args = buf(16); float *p = c.contents; memset(p, 0, N * 4);
    uint32_t *g = args.contents; g[0] = 4; g[1] = 1; g[2] = 1;
    id<MTL4ArgumentTable> t = table(); [t setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:pso(@"each")]; [e setArgumentTable:t]; [e dispatchThreadgroupsWithIndirectBuffer:args.gpuAddress threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; for (int i = 0; i < N; i++) CHECK(p[i] == i); return bad;
}
static int residency(void) {   // a pointer the shader reads from memory, only made resident by a residency set
    const int N = 512; id<MTLBuffer> data = buf(N * 4), ptr = buf(8), out = buf(N * 4); float *d = data.contents, *o = out.contents; for (int i = 0; i < N; i++) { d[i] = i; o[i] = 0; }
    *(uint64_t *)ptr.contents = data.gpuAddress;
    NSError *e = nil; id<MTLResidencySet> rs = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&e];
    if (!rs) { printf("residency set: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
    [rs addAllocation:data]; [rs commit]; [queue addResidencySet:rs];
    id<MTL4ArgumentTable> t = table(); [t setAddress:ptr.gpuAddress atIndex:0]; [t setAddress:out.gpuAddress atIndex:1];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> en = [cb computeCommandEncoder];
    [en setComputePipelineState:pso(@"chase")]; [en setArgumentTable:t]; [en dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [en endEncoding];
    BOOL ok = finish(@[cb], nil); [queue removeResidencySet:rs];
    if (!ok) return -2;
    if (!run) return -1; int bad = 0; for (int i = 0; i < N; i++) CHECK(o[i] == 2.0f * i); return bad;
}
static int feedback(void) {
    id<MTLBuffer> c = buf(64 * 4); id<MTL4ArgumentTable> t = table(); [t setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:pso(@"each")]; [e setArgumentTable:t]; [e dispatchThreads:MTLSizeMake(64, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [e endEncoding];
    __block int calls = 0; __block BOOL noError = NO; dispatch_semaphore_t s = dispatch_semaphore_create(0);
    MTL4CommitOptions *o = [MTL4CommitOptions new];
    [o addFeedbackHandler:^(id<MTL4CommitFeedback> f) { calls++; noError = f.error == nil && f.GPUEndTime >= f.GPUStartTime; dispatch_semaphore_signal(s); }];
    if (!finish(@[cb], o)) return -2;
    if (!run) return -1; if (dispatch_semaphore_wait(s, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) return 1;
    return calls == 1 && noError ? 0 : 1;
}

static id<MTLTexture> target(MTLPixelFormat f, MTLTextureUsage u) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:64 height:64 mipmapped:NO];
    d.usage = u; d.storageMode = f == MTLPixelFormatDepth32Float ? MTLStorageModePrivate : MTLStorageModeShared; return [dev newTextureWithDescriptor:d];
}
static id<MTLRenderPipelineState> rpsoIn(NSString *v, MTLPixelFormat format, id<MTLLibrary> library, NSString *fragment) {
    MTL4RenderPipelineDescriptor *d = [MTL4RenderPipelineDescriptor new];
    MTL4LibraryFunctionDescriptor *vf = [MTL4LibraryFunctionDescriptor new], *ff = [MTL4LibraryFunctionDescriptor new];
    vf.name = v; vf.library = library; ff.name = fragment; ff.library = library; d.vertexFunctionDescriptor = vf; d.fragmentFunctionDescriptor = ff;
    d.colorAttachments[0].pixelFormat = format;
    NSError *e = nil; id<MTLRenderPipelineState> p = [compiler newRenderPipelineStateWithDescriptor:d compilerTaskOptions:nil error:&e];
    if (!p) { printf("render pipeline %s: %s\n", v.UTF8String, e.localizedDescription.UTF8String); exit(2); }
    return p;
}
static id<MTLRenderPipelineState> rpso(NSString *v) { return rpsoIn(v, MTLPixelFormatRGBA8Unorm, lib, @"fflat"); }
static MTL4RenderPassDescriptor *pass(id<MTLTexture> c, id<MTLTexture> depth) {
    MTL4RenderPassDescriptor *p = [MTL4RenderPassDescriptor new];
    p.colorAttachments[0].texture = c; p.colorAttachments[0].loadAction = MTLLoadActionClear; p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
    if (depth) { p.depthAttachment.texture = depth; p.depthAttachment.loadAction = MTLLoadActionClear; p.depthAttachment.clearDepth = 1; p.depthAttachment.storeAction = MTLStoreActionDontCare; }
    return p;
}
static id<MTLBuffer> vec4(float r, float g, float b) { id<MTLBuffer> x = buf(16); float *p = x.contents; p[0] = r; p[1] = g; p[2] = b; p[3] = 1; return x; }
static int pixels(id<MTLTexture> t, int (^want)(int x, int y, const uint8_t *p)) {
    uint8_t px[64 * 64 * 4]; [t getBytes:px bytesPerRow:256 fromRegion:MTLRegionMake2D(0, 0, 64, 64) mipmapLevel:0];
    int bad = 0; for (int y = 0; y < 64; y++) for (int x = 0; x < 64; x++) bad += !want(x, y, px + (y * 64 + x) * 4); return bad;
}
static int drawFull(void) {
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget); id<MTLBuffer> c = vec4(1, 0, 0);
    id<MTL4ArgumentTable> tab = table(); [tab setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(t, nil)];
    [e setRenderPipelineState:rpso(@"vfull")]; [e setArgumentTable:tab atStages:MTLRenderStageVertex | MTLRenderStageFragment];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; return pixels(t, ^int(int x, int y, const uint8_t *p) { return p[0] == 255 && p[1] == 0 && p[2] == 0; });
}
static int tableChanges(void) {   // the table is read when each draw is encoded: A everywhere, then B on the right half
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget); id<MTLBuffer> a = vec4(1, 0, 0), b = vec4(0, 1, 0);
    id<MTL4ArgumentTable> tab = table(); [tab setAddress:a.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(t, nil)];
    [e setRenderPipelineState:rpso(@"vfull")]; [e setArgumentTable:tab atStages:MTLRenderStageVertex | MTLRenderStageFragment];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [tab setAddress:b.gpuAddress atIndex:0]; [e setScissorRect:(MTLScissorRect){32, 0, 32, 64}];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; return pixels(t, ^int(int x, int y, const uint8_t *p) { return x < 32 ? (p[0] == 255 && p[1] == 0) : (p[0] == 0 && p[1] == 255); });
}
static int depthCase(void) {   // the pipeline never names a depth format; the pass has one
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget), z = target(MTLPixelFormatDepth32Float, MTLTextureUsageRenderTarget);
    id<MTLBuffer> red = vec4(1, 0, 0), green = vec4(0, 1, 0), near = buf(4), far = buf(4); *(float *)near.contents = 0.2f; *(float *)far.contents = 0.8f;
    id<MTL4ArgumentTable> tab = table();
    MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new]; dd.depthCompareFunction = MTLCompareFunctionLess; dd.depthWriteEnabled = YES;
    id<MTLDepthStencilState> ds = [dev newDepthStencilStateWithDescriptor:dd];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(t, z)];
    [e setRenderPipelineState:rpso(@"vz")]; [e setDepthStencilState:ds]; [e setArgumentTable:tab atStages:MTLRenderStageVertex | MTLRenderStageFragment];
    [tab setAddress:red.gpuAddress atIndex:0]; [tab setAddress:near.gpuAddress atIndex:1]; [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [tab setAddress:green.gpuAddress atIndex:0]; [tab setAddress:far.gpuAddress atIndex:1]; [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; return pixels(t, ^int(int x, int y, const uint8_t *p) { return p[0] == 255 && p[1] == 0; });
}
static int indexed(void) {   // a quad from four vertices and an index buffer, both reached by address
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget); id<MTLBuffer> c = vec4(0, 0, 1), pos = buf(32), idx = buf(12);
    float *pp = pos.contents; float q[8] = {-1, -1, 1, -1, -1, 1, 1, 1}; memcpy(pp, q, 32); uint16_t *ip = idx.contents; uint16_t ii[6] = {0, 1, 2, 2, 1, 3}; memcpy(ip, ii, 12);
    id<MTL4ArgumentTable> tab = table(); [tab setAddress:c.gpuAddress atIndex:0]; [tab setAddress:pos.gpuAddress atIndex:1];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(t, nil)];
    [e setRenderPipelineState:rpso(@"vquad")]; [e setArgumentTable:tab atStages:MTLRenderStageVertex | MTLRenderStageFragment];
    [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:idx.gpuAddress indexBufferLength:12]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; return pixels(t, ^int(int x, int y, const uint8_t *p) { return p[0] == 0 && p[2] == 255; });
}
static int indirectDraw(void) {
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget); id<MTLBuffer> c = vec4(1, 1, 0), args = buf(16);
    uint32_t *a = args.contents; a[0] = 3; a[1] = 1; a[2] = 0; a[3] = 0;
    id<MTL4ArgumentTable> tab = table(); [tab setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(t, nil)];
    [e setRenderPipelineState:rpso(@"vfull")]; [e setArgumentTable:tab atStages:MTLRenderStageVertex | MTLRenderStageFragment];
    [e drawPrimitives:MTLPrimitiveTypeTriangle indirectBuffer:args.gpuAddress]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; return pixels(t, ^int(int x, int y, const uint8_t *p) { return p[0] == 255 && p[1] == 255 && p[2] == 0; });
}
static int renderThenCompute(void) {   // one command buffer: a render pass, then a compute encoder that reads what it drew
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead); id<MTLBuffer> c = vec4(0, 1, 0);
    id<MTL4ArgumentTable> tab = table(); [tab setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(t, nil)];
    [e setRenderPipelineState:rpso(@"vfull")]; [e setArgumentTable:tab atStages:MTLRenderStageVertex | MTLRenderStageFragment];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [e endEncoding];
    id<MTLBuffer> out = buf(256); memset(out.contents, 0, 256); id<MTL4ComputeCommandEncoder> ce = [cb computeCommandEncoder];
    [ce copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(64, 1, 1) toBuffer:out destinationOffset:0 destinationBytesPerRow:256 destinationBytesPerImage:256]; [ce endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; uint8_t *p = out.contents; for (int x = 0; x < 64; x++) bad += !(p[4 * x] == 0 && p[4 * x + 1] == 255); return bad;
}

// a mesh shader draw through a Metal 4 mesh pipeline (needs the mesh emulation: the driver copy, not just this test's hook)
static NSString *const MESH = @
"#include <metal_stdlib>\nusing namespace metal;\n"
"struct MV { float4 p [[position]]; float4 c; };\n"
"using M = metal::mesh<MV, void, 3, 1, topology::triangle>;\n"
"[[mesh]] void mfull(M out, device const float4 *colour [[buffer(0)]], uint t [[thread_index_in_threadgroup]]) {\n"
"    if (t != 0) return;\n"
"    out.set_primitive_count(1); float2 p[3] = {float2(-1, -1), float2(3, -1), float2(-1, 3)};\n"
"    for (uint i = 0; i < 3; i++) { MV v; v.p = float4(p[i], 0.5, 1); v.c = colour[0]; out.set_vertex(i, v); out.set_index(i, i); }\n"
"}\n"
"fragment float4 mflat(MV v [[stage_in]]) { return v.c; }\n";
static int meshCase(void) {
    if (!getenv("WEXM4_MESH")) return -3;      // only where the mesh emulation is in the process (BUNDLES=, SYSTEM=1)
    MTL4LibraryDescriptor *ld = [MTL4LibraryDescriptor new]; ld.source = MESH; NSError *e = nil; id<MTLLibrary> ml = [compiler newLibraryWithDescriptor:ld error:&e];
    if (!ml) { printf("mesh library: %s\n", e.localizedDescription.UTF8String); return -3; }
    MTL4MeshRenderPipelineDescriptor *d = [MTL4MeshRenderPipelineDescriptor new];
    MTL4LibraryFunctionDescriptor *mf = [MTL4LibraryFunctionDescriptor new], *ff = [MTL4LibraryFunctionDescriptor new];
    mf.name = @"mfull"; mf.library = ml; ff.name = @"mflat"; ff.library = ml; d.meshFunctionDescriptor = mf; d.fragmentFunctionDescriptor = ff;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm; d.maxTotalThreadsPerMeshThreadgroup = 32;
    id<MTLRenderPipelineState> ps = [compiler newRenderPipelineStateWithDescriptor:d compilerTaskOptions:nil error:&e];
    if (!ps) { printf("mesh pipeline: %s\n", e.localizedDescription.UTF8String); return -3; }
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget); id<MTLBuffer> c = vec4(1, 0, 1);
    id<MTL4ArgumentTable> tab = table(); [tab setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:pass(t, nil)];
    [en setRenderPipelineState:ps]; [en setArgumentTable:tab atStages:MTLRenderStageMesh | MTLRenderStageFragment];
    [en drawMeshThreadgroups:MTLSizeMake(1, 1, 1) threadsPerObjectThreadgroup:MTLSizeMake(1, 1, 1) threadsPerMeshThreadgroup:MTLSizeMake(32, 1, 1)]; [en endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; return pixels(t, ^int(int x, int y, const uint8_t *p) { return p[0] == 255 && p[1] == 0 && p[2] == 255; });
}
// what an app does to show a frame: a layer, its drawable, waitForDrawable, work, signalDrawable, present
static int layerCase(void) {
    CAMetalLayer *layer = [CAMetalLayer layer]; layer.device = dev; layer.pixelFormat = MTLPixelFormatBGRA8Unorm; layer.framebufferOnly = NO; layer.drawableSize = CGSizeMake(64, 64);
    id<MTLResidencySet> lrs = layer.residencySet; printf("layer residency set: %s\n", lrs ? "yes" : "none"); [queue addResidencySet:lrs];      // nil on this driver, and apps (Apple's sample) pass it as it is
    id<MTLBuffer> c = vec4(0, 1, 1), out = buf(64 * 64 * 4); memset(out.contents, 0, 64 * 64 * 4);
    id<MTL4ArgumentTable> tab = table(); [tab setAddress:c.gpuAddress atIndex:0];
    int bad = 0;
    for (int frame = 0; frame < 5; frame++) {
        id<CAMetalDrawable> dr = [layer nextDrawable];
        if (!dr) { printf("no drawable\n"); return -2; }
        [queue waitForDrawable:dr];
        id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(dr.texture, nil)];
        [e setRenderPipelineState:rpsoIn(@"vfull", MTLPixelFormatBGRA8Unorm, lib, @"fflat")]; [e setArgumentTable:tab atStages:MTLRenderStageVertex | MTLRenderStageFragment];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [e endEncoding];
        id<MTL4ComputeCommandEncoder> ce = [cb computeCommandEncoder];
        [ce copyFromTexture:dr.texture sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(64, 64, 1) toBuffer:out destinationOffset:0 destinationBytesPerRow:256 destinationBytesPerImage:64 * 256]; [ce endEncoding];
        if (!finish(@[cb], nil)) return -2;
        [queue signalDrawable:dr]; [dr present];
        if (!run) continue;
        const uint8_t *p = out.contents; for (int i = 0; i < 64 * 64; i++) bad += !(p[4 * i] == 255 && p[4 * i + 1] == 255 && p[4 * i + 2] == 0);   // BGRA: cyan is B 255, G 255, R 0
    }
    return run ? bad : -1;
}


static int threadsCase(void) {   // dispatchThreads with the sizes in a buffer (the group counts are worked out on the GPU)
    const int N = 1024; id<MTLBuffer> c = buf(N * 4), args = buf(32); float *p = c.contents; for (int i = 0; i < N; i++) p[i] = -1;
    uint32_t *g = args.contents; g[0] = 1000; g[1] = 1; g[2] = 1; g[3] = 64; g[4] = 1; g[5] = 1;
    id<MTL4ArgumentTable> t = table(); [t setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:pso(@"each")]; [e setArgumentTable:t]; [e dispatchThreadsWithIndirectBuffer:args.gpuAddress]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; for (int i = 0; i < 1000; i++) CHECK(p[i] == i); for (int i = 1000; i < N; i++) CHECK(p[i] == -1); return bad;
}
static int threadsGpu(void) {   // the sizes are written by a kernel in the same command buffer: they are read after it ran
    const int N = 1024; id<MTLBuffer> c = buf(N * 4), args = buf(32); float *p = c.contents; for (int i = 0; i < N; i++) p[i] = -1;
    uint32_t *g = args.contents; for (int i = 0; i < 6; i++) g[i] = 1;
    id<MTL4ArgumentTable> ta = table(), t = table(); [ta setAddress:args.gpuAddress atIndex:0]; [t setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e setComputePipelineState:pso(@"setargs")]; [e setArgumentTable:ta]; [e dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
    [e setComputePipelineState:pso(@"each")]; [e setArgumentTable:t]; [e dispatchThreadsWithIndirectBuffer:args.gpuAddress]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; for (int i = 0; i < 1000; i++) CHECK(p[i] == i); for (int i = 1000; i < N; i++) CHECK(p[i] == -1); return bad;
}
static int counters(void) {   // two timestamps around a dispatch, resolved into a buffer
    MTL4CounterHeapDescriptor *hd = [MTL4CounterHeapDescriptor new]; hd.type = MTL4CounterHeapTypeTimestamp; hd.count = 4;
    NSError *err = nil; id<MTL4CounterHeap> heap = [dev newCounterHeapWithDescriptor:hd error:&err];
    if (!heap) { printf("counter heap: %s\n", err.localizedDescription.UTF8String ?: "nil"); return -2; }
    id<MTLBuffer> c = buf(4096 * 4), out = buf(64); memset(out.contents, 0, 64);
    id<MTL4ArgumentTable> t = table(); [t setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e writeTimestampWithGranularity:MTL4TimestampGranularityRelaxed intoHeap:heap atIndex:0];
    [e setComputePipelineState:pso(@"each")]; [e setArgumentTable:t]; [e dispatchThreads:MTLSizeMake(4096, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [e writeTimestampWithGranularity:MTL4TimestampGranularityRelaxed intoHeap:heap atIndex:1];
    [e endEncoding];
    [cb resolveCounterHeap:heap withRange:NSMakeRange(0, 2) intoBuffer:MTL4BufferRangeMake(out.gpuAddress, 64) waitFence:nil updateFence:nil];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; uint64_t *v = out.contents; CHECK(v[0] != 0); CHECK(v[1] >= v[0]); if (bad) printf("counters: %llu %llu\n", v[0], v[1]);
    if (getenv("WEXM4_SHOW")) printf("counters: %llu %llu (delta %llu)\n", v[0], v[1], v[1] - v[0]); NSData *d = [heap resolveCounterRange:NSMakeRange(0, 2)]; CHECK(d.length == 16 && !memcmp(d.bytes, v, 16));
    return bad;
}
static int meshResidency(void) {   // the mesh case again with a residency set on the queue: the object and mesh stages take it
    id<MTLBuffer> x = buf(256); NSError *e = nil; id<MTLResidencySet> rs = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&e];
    if (!rs) return -2;
    [rs addAllocation:x]; [rs commit]; [queue addResidencySet:rs];
    int r = meshCase(); [queue removeResidencySet:rs]; return r;
}
static int tileWith(MTLTextureUsage usage) {   // a tile function between two draws of one pass: it swaps red and green; a scissor set before it still holds after
    NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\nstruct Px { half4 c [[color(0)]]; };\n"
        "kernel void tilek(imageblock<Px, imageblock_layout_implicit> blk, ushort2 tid [[thread_position_in_threadgroup]]) { threadgroup_imageblock Px *p = blk.data(tid); p->c = half4(p->c.g, p->c.r, p->c.b, p->c.a); }\n";
    MTL4LibraryDescriptor *ld = [MTL4LibraryDescriptor new]; ld.source = src; NSError *e = nil; id<MTLLibrary> l = [compiler newLibraryWithDescriptor:ld error:&e];
    if (!l) { printf("tile library: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -3; }
    MTL4TileRenderPipelineDescriptor *d = [MTL4TileRenderPipelineDescriptor new];
    MTL4LibraryFunctionDescriptor *f = [MTL4LibraryFunctionDescriptor new]; f.library = l; f.name = @"tilek"; d.tileFunctionDescriptor = f;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm; d.threadgroupSizeMatchesTileSize = YES;
    id<MTLRenderPipelineState> tile = [compiler newRenderPipelineStateWithDescriptor:d compilerTaskOptions:nil error:&e];
    if (!tile) { printf("tile pipeline: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -3; }
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, usage);
    id<MTLBuffer> c1 = vec4(1, 0.5, 0.25), c2 = vec4(0, 1, 0);
    id<MTL4ArgumentTable> t1 = table(), t2 = table(); [t1 setAddress:c1.gpuAddress atIndex:0]; [t2 setAddress:c2.gpuAddress atIndex:0];
    id<MTLRenderPipelineState> draw = rpso(@"vfull");
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:pass(t, nil)];
    [en setRenderPipelineState:draw]; [en setArgumentTable:t1 atStages:MTLRenderStageVertex | MTLRenderStageFragment];
    [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [en setScissorRect:(MTLScissorRect){0, 0, 32, 32}];
    [en setRenderPipelineState:tile]; [en dispatchThreadsPerTile:MTLSizeMake(16, 16, 1)];
    [en setRenderPipelineState:draw]; [en setArgumentTable:t2 atStages:MTLRenderStageVertex | MTLRenderStageFragment];
    [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [en endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1;
    return pixels(t, ^int(int x, int y, const uint8_t *p) {
        if (x < 32 && y < 32) return p[0] == 0 && p[1] == 255 && p[2] == 0;
        return abs(p[0] - 128) <= 1 && p[1] == 255 && abs(p[2] - 64) <= 1;
    });
}
static int tileCase(void) { return tileWith(MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite); }
static int tileShadow(void) { return tileWith(MTLTextureUsageRenderTarget); }   // the attachment cannot be written by a shader: a copy is worked on
static int tileInt(void) {   // integer members: a counter in the attachment goes up by five
    NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\nstruct Px { uint4 c [[color(0)]]; };\n"
        "kernel void tilei(imageblock<Px, imageblock_layout_implicit> blk, ushort2 tid [[thread_position_in_threadgroup]]) { threadgroup_imageblock Px *p = blk.data(tid); p->c.x += 5; }\n";
    MTL4LibraryDescriptor *ld = [MTL4LibraryDescriptor new]; ld.source = src; NSError *e = nil; id<MTLLibrary> l = [compiler newLibraryWithDescriptor:ld error:&e];
    if (!l) { printf("tile library: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -3; }
    MTL4TileRenderPipelineDescriptor *d = [MTL4TileRenderPipelineDescriptor new];
    MTL4LibraryFunctionDescriptor *f = [MTL4LibraryFunctionDescriptor new]; f.library = l; f.name = @"tilei"; d.tileFunctionDescriptor = f;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Uint; d.threadgroupSizeMatchesTileSize = YES;
    id<MTLRenderPipelineState> tile = [compiler newRenderPipelineStateWithDescriptor:d compilerTaskOptions:nil error:&e];
    if (!tile) { printf("tile pipeline: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -3; }
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Uint, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite);
    MTL4RenderPassDescriptor *p = pass(t, nil); p.colorAttachments[0].clearColor = MTLClearColorMake(3, 0, 0, 0);
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:p];
    [en setRenderPipelineState:tile]; [en dispatchThreadsPerTile:MTLSizeMake(16, 16, 1)]; [en endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1;
    return pixels(t, ^int(int x, int y, const uint8_t *q) { return q[0] == 8 && q[1] == 0; });
}
static int archiveCase(void) {
    int bad = 0; NSError *e = nil;
    CHECK([dev newArchiveWithURL:[NSURL fileURLWithPath:@"/nonexistent/none.mtlpsa"] error:&e] == nil);
    CHECK([dev newArchiveWithURL:[NSURL fileURLWithPath:@"/etc/hosts"] error:&e] == nil);   // not an archive
    NSString *made = [NSTemporaryDirectory() stringByAppendingPathComponent:@"wexm4.archive"]; unsigned char hdr[16] = {0xcb, 0xfe, 0xba, 0xbe, 0, 0, 0, 0x20, 1, 0, 0, 0x13, 0, 0, 0, 0};
    [[NSData dataWithBytes:hdr length:16] writeToFile:made atomically:YES];
    id<MTL4Archive> a = [dev newArchiveWithURL:[NSURL fileURLWithPath:made] error:&e];
    CHECK(a != nil); MTL4ComputePipelineDescriptor *d = [MTL4ComputePipelineDescriptor new];
    CHECK([a newComputePipelineStateWithDescriptor:d error:&e] == nil);
    return run ? bad : -1;
}
static NSString *const TRACE = @"#include <metal_stdlib>\n#include <metal_raytracing>\nusing namespace metal; using namespace raytracing;\n"
"struct Ray { float4 o, d; };\nstruct Hit { float t; int prim, inst, user; };\n"
"kernel void trace(instance_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {\n"
"    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);\n    intersector<triangle_data, instancing> x;\n    auto h = x.intersect(r, a);\n    bool none = h.type == intersection_type::none;\n"
"    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : int(h.instance_id), 0};\n}\n";
static int accelWith(BOOL gpu, int count) {   // a triangle structure and an instance structure (two instances) built through Metal 4, then rays against it
    if (!getenv("WEXM4_MESH")) return -3;
    float tri[9] = {0, 0, 0, 1, 0, 0, 0, 1, 0}; id<MTLBuffer> vb = [dev newBufferWithBytes:tri length:sizeof tri options:MTLResourceStorageModeShared];
    MTL4AccelerationStructureTriangleGeometryDescriptor *g = [MTL4AccelerationStructureTriangleGeometryDescriptor new];
    g.vertexBuffer = MTL4BufferRangeMake(vb.gpuAddress, sizeof tri); g.vertexFormat = MTLAttributeFormatFloat3; g.vertexStride = 12; g.triangleCount = 1;
    MTL4PrimitiveAccelerationStructureDescriptor *pd = [MTL4PrimitiveAccelerationStructureDescriptor new]; pd.geometryDescriptors = @[g];
    MTLAccelerationStructureSizes z = [dev accelerationStructureSizesWithDescriptor:pd];
    if (!z.accelerationStructureSize) { printf("accel: no size\n"); return -2; }
    id<MTLAccelerationStructure> blas = [dev newAccelerationStructureWithSize:z.accelerationStructureSize];
    id<MTLBuffer> scratch = buf(MAX(z.buildScratchBufferSize, 4096)), csize = buf(16); *(uint32_t *)csize.contents = 0;
    MTLIndirectAccelerationStructureInstanceDescriptor inst[2]; memset(inst, 0, sizeof inst);
    for (int k = 0; k < 2; k++) {
        inst[k].transformationMatrix.columns[0] = (MTLPackedFloat3){{1, 0, 0}}; inst[k].transformationMatrix.columns[1] = (MTLPackedFloat3){{0, 1, 0}}; inst[k].transformationMatrix.columns[2] = (MTLPackedFloat3){{0, 0, 1}};
        inst[k].transformationMatrix.columns[3] = (MTLPackedFloat3){{k * 2.0f, 0, 0}}; inst[k].mask = 0xff; inst[k].userID = 7 + k; inst[k].accelerationStructureID = blas.gpuResourceID;
    }
    id<MTLBuffer> ib = [dev newBufferWithBytes:inst length:sizeof inst options:MTLResourceStorageModeShared];
    MTL4InstanceAccelerationStructureDescriptor *td = [MTL4InstanceAccelerationStructureDescriptor new];
    td.instanceDescriptorBuffer = MTL4BufferRangeMake(ib.gpuAddress, sizeof inst); td.instanceCount = 2; td.instanceDescriptorType = MTLAccelerationStructureInstanceDescriptorTypeIndirect;
    // gpu: the instances and their count are put into private buffers by the same encoder that builds from them
    uint32_t two = count; id<MTLBuffer> csrc = [dev newBufferWithBytes:&two length:4 options:MTLResourceStorageModeShared];
    id<MTLBuffer> pib = [dev newBufferWithLength:4 * sizeof inst[0] options:MTLResourceStorageModePrivate], pc = [dev newBufferWithLength:4 options:MTLResourceStorageModePrivate];
    MTL4AccelerationStructureDescriptor *top = td;
    if (gpu) {
        MTL4IndirectInstanceAccelerationStructureDescriptor *ind = [MTL4IndirectInstanceAccelerationStructureDescriptor new];
        ind.instanceDescriptorBuffer = MTL4BufferRangeMake(pib.gpuAddress, pib.length); ind.instanceDescriptorType = MTLAccelerationStructureInstanceDescriptorTypeIndirect;
        ind.maxInstanceCount = 4; ind.instanceCountBuffer = MTL4BufferRangeMake(pc.gpuAddress, 4); top = ind;
    }
    MTLAccelerationStructureSizes tz = [dev accelerationStructureSizesWithDescriptor:top];
    id<MTLAccelerationStructure> tlas = [dev newAccelerationStructureWithSize:tz.accelerationStructureSize];
    id<MTLBuffer> scratch2 = buf(MAX(tz.buildScratchBufferSize, 4096));
    const int NX = 24, NY = 12, N = NX * NY; id<MTLBuffer> rays = buf(N * 32), hits = buf(N * 16); float *rp = rays.contents; memset(hits.contents, 0, N * 16);
    for (int j = 0; j < NY; j++) for (int i = 0; i < NX; i++) { float *r = rp + (j * NX + i) * 8; r[0] = -0.25f + 3.5f * (i + 0.5f) / NX; r[1] = -0.25f + 1.5f * (j + 0.5f) / NY; r[2] = -1; r[3] = 0; r[4] = 0; r[5] = 0; r[6] = 1; r[7] = 0; }
    NSError *err = nil; id<MTLLibrary> tl = [dev newLibraryWithSource:TRACE options:nil error:&err];
    id<MTLComputePipelineState> tp = tl ? [dev newComputePipelineStateWithFunction:[tl newFunctionWithName:@"trace"] error:&err] : nil;
    if (!tp) { printf("accel: trace kernel: %s\n", err.localizedDescription.UTF8String ?: "nil"); return -2; }
    id<MTL4ArgumentTable> t = table(); [t setResource:tlas.gpuResourceID atBufferIndex:0]; [t setAddress:rays.gpuAddress atIndex:1]; [t setAddress:hits.gpuAddress atIndex:2];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    [e buildAccelerationStructure:blas descriptor:pd scratchBuffer:MTL4BufferRangeMake(scratch.gpuAddress, scratch.length)];
    if (gpu) { [e copyFromBuffer:ib sourceOffset:0 toBuffer:pib destinationOffset:0 size:sizeof inst]; [e copyFromBuffer:csrc sourceOffset:0 toBuffer:pc destinationOffset:0 size:4]; }
    [e buildAccelerationStructure:tlas descriptor:top scratchBuffer:MTL4BufferRangeMake(scratch2.gpuAddress, scratch2.length)];
    [e writeCompactedAccelerationStructureSize:blas toBuffer:MTL4BufferRangeMake(csize.gpuAddress, 16)];
    [e setComputePipelineState:tp]; [e setArgumentTable:t]; [e dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; CHECK(*(uint32_t *)csize.contents > 0);
    struct H { float t; int prim, inst, user; } *h = hits.contents; int seen = 0;
    for (int j = 0; j < NY; j++) for (int i = 0; i < NX; i++) {
        float x = rp[(j * NX + i) * 8], y = rp[(j * NX + i) * 8 + 1]; int want = -1; BOOL edge = NO;
        for (int k = 0; k < (gpu ? count : 2); k++) { float lx = x - 2 * k; if (lx >= 0 && y >= 0 && lx + y <= 1) want = k; if (fabsf(lx) < .01f || fabsf(y) < .01f || fabsf(lx + y - 1) < .01f) edge = YES; }
        if (edge) continue; seen++;
        struct H r = h[j * NX + i]; if (r.inst != want || (want >= 0 && fabsf(r.t - 1) > 1e-3f)) bad++;
    }
    if (bad) printf("accel: %d of %d rays differ\n", bad, seen);
    return bad;
}

static int idsInBuffer(void) {   // a texture and a sampler reached through ids the CPU wrote into a buffer, with no argument table for them
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA32Float width:4 height:4 mipmapped:NO]; td.storageMode = MTLStorageModeShared;
    id<MTLTexture> tex = [dev newTextureWithDescriptor:td]; float px[4 * 4 * 4]; for (int i = 0; i < 16; i++) { px[i * 4] = 0.25f; px[i * 4 + 1] = 0.5f; px[i * 4 + 2] = 0.75f; px[i * 4 + 3] = 1.0f; }
    [tex replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:px bytesPerRow:64];
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new]; sd.supportArgumentBuffers = YES; id<MTLSamplerState> smp = [dev newSamplerStateWithDescriptor:sd];
    id<MTLBuffer> args = buf(16), out = buf(64); memset(out.contents, 0, 64);
    ((MTLResourceID *)args.contents)[0] = tex.gpuResourceID; ((MTLResourceID *)args.contents)[1] = smp.gpuResourceID;
    NSError *e = nil; id<MTLResidencySet> rs = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&e];
    if (!rs) return -2;
    [rs addAllocation:tex]; [rs commit]; [queue addResidencySet:rs];
    id<MTL4ArgumentTable> t = table(); [t setAddress:args.gpuAddress atIndex:0]; [t setAddress:out.gpuAddress atIndex:1];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> en = [cb computeCommandEncoder];
    [en setComputePipelineState:pso(@"viaid")]; [en setArgumentTable:t]; [en dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)]; [en endEncoding];
    BOOL ok = finish(@[cb], nil); [queue removeResidencySet:rs];
    if (!ok) return -2;
    if (!run) return -1; float *o = out.contents; int bad = 0; CHECK(o[0] == 0.25f && o[1] == 0.5f && o[2] == 0.75f && o[3] == 1.0f); if (bad) printf("ids: got %g %g %g %g; ids %llx %llx\n", o[0], o[1], o[2], o[3], ((uint64_t *)args.contents)[0], ((uint64_t *)args.contents)[1]); return bad;
}
static int sparseAsk(void) {   // the driver has no method for this question: it has to be answered, not thrown
    @try { return [[(id)dev valueForKey:@"supportsPlacementSparse"] boolValue] ? 1 : 0; } @catch (NSException *x) { printf("sparse: %s\n", x.reason.UTF8String); return 1; }
}
static int tileDepth(void) {   // depth nobody asked to keep must still be there after the tile function cut the pass
    NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\nstruct Px { half4 c [[color(0)]]; };\n"
        "kernel void tilek(imageblock<Px, imageblock_layout_implicit> blk, ushort2 tid [[thread_position_in_threadgroup]]) { threadgroup_imageblock Px *p = blk.data(tid); p->c = half4(p->c.g, p->c.r, p->c.b, p->c.a); }\n";
    MTL4LibraryDescriptor *ld = [MTL4LibraryDescriptor new]; ld.source = src; NSError *e = nil; id<MTLLibrary> l = [compiler newLibraryWithDescriptor:ld error:&e];
    if (!l) return -3;
    MTL4TileRenderPipelineDescriptor *d = [MTL4TileRenderPipelineDescriptor new];
    MTL4LibraryFunctionDescriptor *f = [MTL4LibraryFunctionDescriptor new]; f.library = l; f.name = @"tilek"; d.tileFunctionDescriptor = f;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm; d.threadgroupSizeMatchesTileSize = YES;
    id<MTLRenderPipelineState> tile = [compiler newRenderPipelineStateWithDescriptor:d compilerTaskOptions:nil error:&e];
    if (!tile) return -3;
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite), z = target(MTLPixelFormatDepth32Float, MTLTextureUsageRenderTarget);
    id<MTLBuffer> red = vec4(1, 0, 0), blue = vec4(0, 0, 1), near = buf(4), far = buf(4); *(float *)near.contents = 0.2f; *(float *)far.contents = 0.8f;
    MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new]; dd.depthCompareFunction = MTLCompareFunctionLess; dd.depthWriteEnabled = YES;
    id<MTLDepthStencilState> ds = [dev newDepthStencilStateWithDescriptor:dd]; id<MTL4ArgumentTable> tab = table(); id<MTLRenderPipelineState> draw = rpso(@"vz");
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:pass(t, z)];
    [en setRenderPipelineState:draw]; [en setDepthStencilState:ds]; [en setArgumentTable:tab atStages:MTLRenderStageVertex | MTLRenderStageFragment];
    [tab setAddress:red.gpuAddress atIndex:0]; [tab setAddress:near.gpuAddress atIndex:1]; [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [en setRenderPipelineState:tile]; [en dispatchThreadsPerTile:MTLSizeMake(16, 16, 1)];
    [en setRenderPipelineState:draw]; [tab setAddress:blue.gpuAddress atIndex:0]; [tab setAddress:far.gpuAddress atIndex:1]; [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [en endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; return pixels(t, ^int(int x, int y, const uint8_t *p) { return p[0] == 0 && p[1] == 255 && p[2] == 0; });
}
// outputs 0 and 1 swapped by the encoder's map for the left half, straight again for the right half; depth is kept across the cuts
static int colourMap(void) {
    NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\nstruct V { float4 p [[position]]; };\nstruct O { float4 a [[color(0)]]; float4 b [[color(1)]]; };\n"
        "vertex V vm(uint v [[vertex_id]], device const float *z [[buffer(0)]]) { V o; o.p = float4(v == 1 ? 3 : -1, v == 2 ? 3 : -1, z[0], 1); return o; }\n"
        "fragment O fm(device const float4 *c [[buffer(1)]]) { O o; o.a = c[0]; o.b = c[1]; return o; }\n";
    NSError *e = nil; MTL4LibraryDescriptor *ld = [MTL4LibraryDescriptor new]; ld.source = src; id<MTLLibrary> l = [compiler newLibraryWithDescriptor:ld error:&e];
    MTL4RenderPipelineDescriptor *d = [MTL4RenderPipelineDescriptor new];
    MTL4LibraryFunctionDescriptor *vf = [MTL4LibraryFunctionDescriptor new], *ff = [MTL4LibraryFunctionDescriptor new];
    vf.name = @"vm"; vf.library = l; ff.name = @"fm"; ff.library = l; d.vertexFunctionDescriptor = vf; d.fragmentFunctionDescriptor = ff;
    d.colorAttachments[0].pixelFormat = d.colorAttachments[1].pixelFormat = MTLPixelFormatRGBA8Unorm;
    d.colorAttachmentMappingState = MTL4LogicalToPhysicalColorAttachmentMappingStateInherited;
    id<MTLRenderPipelineState> p = [compiler newRenderPipelineStateWithDescriptor:d compilerTaskOptions:nil error:&e];
    if (!p) { printf("colormap: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
    id<MTLTexture> a = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget), b = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget), z = target(MTLPixelFormatDepth32Float, MTLTextureUsageRenderTarget);
    id<MTLBuffer> colours = buf(32), near = buf(4), far = buf(4); float *c = colours.contents; memset(c, 0, 32); c[0] = 1; c[3] = 1; c[5] = 1; c[7] = 1; *(float *)near.contents = 0.2f; *(float *)far.contents = 0.8f;
    MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new]; dd.depthCompareFunction = MTLCompareFunctionLess; dd.depthWriteEnabled = YES;
    id<MTLDepthStencilState> ds = [dev newDepthStencilStateWithDescriptor:dd];
    MTL4RenderPassDescriptor *pd = pass(a, z); pd.supportColorAttachmentMapping = YES;
    pd.colorAttachments[1].texture = b; pd.colorAttachments[1].loadAction = MTLLoadActionClear; pd.colorAttachments[1].storeAction = MTLStoreActionUnknown;
    id<MTL4ArgumentTable> tab = table(); [tab setAddress:near.gpuAddress atIndex:0]; [tab setAddress:colours.gpuAddress atIndex:1];
    MTLLogicalToPhysicalColorAttachmentMap *swap = [MTLLogicalToPhysicalColorAttachmentMap new]; [swap setPhysicalIndex:1 forLogicalIndex:0]; [swap setPhysicalIndex:0 forLogicalIndex:1];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:pd];
    [en setRenderPipelineState:p]; [en setDepthStencilState:ds]; [en setArgumentTable:tab atStages:MTLRenderStageVertex | MTLRenderStageFragment];
    [en setColorAttachmentMap:swap]; [en setScissorRect:(MTLScissorRect){0, 0, 32, 64}]; [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [en setColorAttachmentMap:nil]; [en setScissorRect:(MTLScissorRect){32, 0, 32, 64}]; [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    // farther, everywhere, swapped: the depth of the first two draws must still hide it
    [en setColorAttachmentMap:swap]; [en setScissorRect:(MTLScissorRect){0, 0, 64, 64}]; [tab setAddress:far.gpuAddress atIndex:0]; [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [en setColorStoreAction:MTLStoreActionStore atIndex:1]; [en endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1;
    return pixels(a, ^int(int x, int y, const uint8_t *q) { return x < 32 ? (q[0] == 0 && q[1] == 255) : (q[0] == 255 && q[1] == 0); })
         + pixels(b, ^int(int x, int y, const uint8_t *q) { return x < 32 ? (q[0] == 255 && q[1] == 0) : (q[0] == 0 && q[1] == 255); });
}
// ---- curves and motion, built through Metal 4 and traced -------------------------------------------------------------------
static NSString *const MOVING = @"#include <metal_stdlib>\n#include <metal_raytracing>\nusing namespace metal; using namespace raytracing;\n"
"struct Ray { float4 o, d; };\n"
"kernel void tmotion(acceleration_structure<primitive_motion> a [[buffer(0)]], const device Ray *r [[buffer(1)]], device float *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {\n"
"    intersector<triangle_data, primitive_motion> x; auto h = x.intersect(ray(r[i].o.xyz, r[i].d.xyz, 0.0, 100.0), a, r[i].o.w); out[i] = h.type == intersection_type::none ? -1.0f : h.distance; }\n"
"kernel void tinst(acceleration_structure<instancing, instance_motion> a [[buffer(0)]], const device Ray *r [[buffer(1)]], device float *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {\n"
"    intersector<triangle_data, instancing, instance_motion> x; auto h = x.intersect(ray(r[i].o.xyz, r[i].d.xyz, 0.0, 100.0), a, r[i].o.w); out[i] = h.type == intersection_type::none ? -1.0f : h.distance; }\n"
"kernel void tcurve(primitive_acceleration_structure a [[buffer(0)]], const device Ray *r [[buffer(1)]], device float *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {\n"
"    intersector<curve_data> x; x.assume_geometry_type(geometry_type::curve); auto h = x.intersect(ray(r[i].o.xyz, r[i].d.xyz, 0.0, 100.0), a); out[i] = h.type == intersection_type::none ? -1.0f : h.distance; }\n"
"[[intersection(triangle, triangle_data, primitive_motion)]] bool movingtri(float2 bc [[barycentric_coord]], float time [[time]]) { return time < 0.75 && bc.x >= 0; }\n"
"kernel void tmtri(acceleration_structure<primitive_motion> a [[buffer(0)]], const device Ray *r [[buffer(1)]], device float *out [[buffer(2)]], intersection_function_table<triangle_data, primitive_motion> f [[buffer(3)]], uint i [[thread_position_in_grid]]) {\n"
"    intersector<triangle_data, primitive_motion> x; auto h = x.intersect(ray(r[i].o.xyz, r[i].d.xyz, 0.0, 100.0), a, r[i].o.w, f); out[i] = h.type == intersection_type::none ? -1.0f : h.distance; }\n"
"struct Hit { bool accept [[accept_intersection]]; float distance [[distance]]; };\n"
"[[intersection(bounding_box, primitive_motion)]] Hit movingbox(float3 o [[origin]], float3 d [[direction]], float time [[time]]) {\n"
"    float t = -o.z / d.z; float3 p = o + d * t; float x = p.x - 2 * time; return {x >= 0 && x <= 1 && p.y >= 0 && p.y <= 1, t}; }\n"
"kernel void tmbox(acceleration_structure<primitive_motion> a [[buffer(0)]], const device Ray *r [[buffer(1)]], device float *out [[buffer(2)]], intersection_function_table<primitive_motion> f [[buffer(3)]], uint i [[thread_position_in_grid]]) {\n"
"    intersector<primitive_motion> x; x.assume_geometry_type(geometry_type::bounding_box); auto h = x.intersect(ray(r[i].o.xyz, r[i].d.xyz, 0.0, 100.0), a, r[i].o.w, f); out[i] = h.type == intersection_type::none ? -1.0f : h.distance; }\n";
static MTL4BufferRange range(id<MTLBuffer> b) { return MTL4BufferRangeMake(b.gpuAddress, b.length); }
static id<MTLBuffer> bytes(const void *p, NSUInteger n) { return [dev newBufferWithBytes:p length:n options:MTLResourceStorageModeShared]; }
static id<MTLAccelerationStructure> made(MTL4AccelerationStructureDescriptor *d, id<MTL4ComputeCommandEncoder> e, NSMutableArray *keep) {
    MTLAccelerationStructureSizes z = [dev accelerationStructureSizesWithDescriptor:d];
    if (!z.accelerationStructureSize) { printf("no acceleration structure size\n"); exit(2); }
    id<MTLAccelerationStructure> a = [dev newAccelerationStructureWithSize:z.accelerationStructureSize]; id<MTLBuffer> s = buf(MAX(z.buildScratchBufferSize, 4096)); [keep addObject:s];
    [e buildAccelerationStructure:a descriptor:d scratchBuffer:range(s)]; return a;
}
// kind 3: kind 0 with the keyframe table in private memory; 4: a moving box with an intersection function. kind 0: a triangle whose vertices move 2 to the right; 1: a still triangle in an instance that moves; 2: a straight round curve
static int traced(int kind) {
    if (!getenv("WEXM4_MESH")) return -3;
    float tri[18] = {0, 0, 0, 1, 0, 0, 0, 1, 0, 2, 0, 0, 3, 0, 0, 2, 1, 0};
    id<MTLBuffer> k0 = bytes(tri, 36), k1 = bytes(tri + 9, 36); NSMutableArray *keep = [NSMutableArray new];
    MTL4PrimitiveAccelerationStructureDescriptor *pd = [MTL4PrimitiveAccelerationStructureDescriptor new];
    id<MTLBuffer> staged = nil, target_ = nil;
    if (kind == 0 || kind == 3 || kind == 5) {
        MTL4BufferRange frames[2] = {range(k0), range(k1)}; id<MTLBuffer> table_ = bytes(frames, sizeof frames); [keep addObject:table_];
        if (kind == 3) { staged = table_; table_ = [dev newBufferWithLength:sizeof frames options:MTLResourceStorageModePrivate]; [keep addObject:table_]; target_ = table_; }
        MTL4AccelerationStructureMotionTriangleGeometryDescriptor *g = [MTL4AccelerationStructureMotionTriangleGeometryDescriptor new];
        g.vertexBuffers = range(table_); g.vertexFormat = MTLAttributeFormatFloat3; g.vertexStride = 12; g.triangleCount = 1; g.opaque = kind != 5;
        pd.geometryDescriptors = @[g]; pd.motionKeyframeCount = 2; pd.motionStartTime = 0; pd.motionEndTime = 1;
    } else if (kind == 1) {
        MTL4AccelerationStructureTriangleGeometryDescriptor *g = [MTL4AccelerationStructureTriangleGeometryDescriptor new];
        g.vertexBuffer = range(k0); g.vertexFormat = MTLAttributeFormatFloat3; g.vertexStride = 12; g.triangleCount = 1; pd.geometryDescriptors = @[g];
    } else if (kind == 4) {   // a flat box that moves 2 to the right
        float b0[6] = {0, 0, -0.01f, 1, 1, 0.01f}, b1[6] = {2, 0, -0.01f, 3, 1, 0.01f};
        id<MTLBuffer> c0 = bytes(b0, sizeof b0), c1 = bytes(b1, sizeof b1); MTL4BufferRange bf[2] = {range(c0), range(c1)}; id<MTLBuffer> bt = bytes(bf, sizeof bf); [keep addObjectsFromArray:@[c0, c1, bt]];
        MTL4AccelerationStructureMotionBoundingBoxGeometryDescriptor *g = [MTL4AccelerationStructureMotionBoundingBoxGeometryDescriptor new];
        g.boundingBoxBuffers = range(bt); g.boundingBoxStride = 24; g.boundingBoxCount = 1;
        pd.geometryDescriptors = @[g]; pd.motionKeyframeCount = 2; pd.motionStartTime = 0; pd.motionEndTime = 1;
    } else {
        float cp[6] = {0, 0.5f, 0, 1, 0.5f, 0}, radius[2] = {0.2f, 0.2f}; uint32_t first = 0;
        id<MTLBuffer> c = bytes(cp, sizeof cp), r = bytes(radius, sizeof radius), ix = bytes(&first, 4); [keep addObjectsFromArray:@[c, r, ix]];
        MTL4AccelerationStructureCurveGeometryDescriptor *g = [MTL4AccelerationStructureCurveGeometryDescriptor new];
        g.controlPointBuffer = range(c); g.controlPointCount = 2; g.controlPointStride = 12; g.controlPointFormat = MTLAttributeFormatFloat3;
        g.radiusBuffer = range(r); g.radiusStride = 4; g.radiusFormat = MTLAttributeFormatFloat; g.indexBuffer = range(ix); g.indexType = MTLIndexTypeUInt32;
        g.segmentCount = 1; g.segmentControlPointCount = 2; g.curveType = MTLCurveTypeRound; g.curveBasis = MTLCurveBasisLinear; g.curveEndCaps = MTLCurveEndCapsSphere;
        pd.geometryDescriptors = @[g];
    }
    const int NX = 32, NY = 8, N = NX * NY * 3; id<MTLBuffer> rays = buf(N * 32), out = buf(N * 4); float *rp = rays.contents; memset(out.contents, 0, N * 4);
    for (int i = 0; i < N; i++) { float *r = rp + i * 8; memset(r, 0, 32); r[0] = -0.2f + 3.4f * (i % NX + 0.5f) / NX; r[1] = -0.2f + 1.4f * (i / NX % NY + 0.5f) / NY; r[2] = -1; r[3] = kind == 2 ? 0 : 0.5f * (i / (NX * NY)); r[6] = 1; }
    NSError *err = nil; id<MTLLibrary> tl = [dev newLibraryWithSource:MOVING options:nil error:&err];
    NSString *kernel = kind == 0 || kind == 3 ? @"tmotion" : kind == 1 ? @"tinst" : kind == 4 ? @"tmbox" : kind == 5 ? @"tmtri" : @"tcurve";
    id<MTLComputePipelineState> tp = nil; id<MTLIntersectionFunctionTable> ft = nil;
    if (tl && (kind == 4 || kind == 5)) {
        id<MTLFunction> box = [tl newFunctionWithName:kind == 4 ? @"movingbox" : @"movingtri"]; MTLComputePipelineDescriptor *cd = [MTLComputePipelineDescriptor new];
        MTLLinkedFunctions *lf = [MTLLinkedFunctions linkedFunctions]; lf.functions = @[box]; cd.computeFunction = [tl newFunctionWithName:kernel]; cd.linkedFunctions = lf;
        tp = [dev newComputePipelineStateWithDescriptor:cd options:0 reflection:nil error:&err];
        MTLIntersectionFunctionTableDescriptor *td = [MTLIntersectionFunctionTableDescriptor new]; td.functionCount = 1;
        ft = [tp newIntersectionFunctionTableWithDescriptor:td]; [ft setFunction:[tp functionHandleWithFunction:box] atIndex:0]; if (ft) [keep addObject:ft];
    } else if (tl) tp = [dev newComputePipelineStateWithFunction:[tl newFunctionWithName:kernel] error:&err];
    if (!tp) { printf("%s: %s\n", kernel.UTF8String, err.localizedDescription.UTF8String ?: "nil"); return -2; }
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> e = [cb computeCommandEncoder];
    if (staged) [e copyFromBuffer:staged sourceOffset:0 toBuffer:target_ destinationOffset:0 size:staged.length];
    id<MTLAccelerationStructure> top = made(pd, e, keep);
    if (kind == 1) {
        float moves[24] = {1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 2, 0, 0}; id<MTLBuffer> mt = bytes(moves, sizeof moves);
        MTLIndirectAccelerationStructureMotionInstanceDescriptor in; memset(&in, 0, sizeof in); in.mask = 0xff; in.accelerationStructureID = top.gpuResourceID; in.motionTransformsCount = 2; in.motionEndTime = 1;
        id<MTLBuffer> ib = bytes(&in, sizeof in); [keep addObjectsFromArray:@[mt, ib, top]];
        MTL4InstanceAccelerationStructureDescriptor *td = [MTL4InstanceAccelerationStructureDescriptor new];
        td.instanceDescriptorBuffer = range(ib); td.instanceCount = 1; td.instanceDescriptorType = MTLAccelerationStructureInstanceDescriptorTypeIndirectMotion;
        td.motionTransformBuffer = range(mt); td.motionTransformCount = 2;
        top = made(td, e, keep);
    }
    id<MTL4ArgumentTable> t = table(); [t setResource:top.gpuResourceID atBufferIndex:0]; [t setAddress:rays.gpuAddress atIndex:1]; [t setAddress:out.gpuAddress atIndex:2];
    if (ft) [t setResource:ft.gpuResourceID atBufferIndex:3];
    [e setComputePipelineState:tp]; [e setArgumentTable:t]; [e dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [e endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1;
    int bad = 0, hits = 0; const float *got = out.contents;
    for (int i = 0; i < N; i++) {
        float *r = rp + i * 8, x = r[0], y = r[1], want = -1;
        if (kind == 4) {
            float lx = x - 2 * r[3];
            if (fabsf(lx) < .01f || fabsf(lx - 1) < .01f || fabsf(y) < .01f || fabsf(y - 1) < .01f) continue;
            if (lx >= 0 && lx <= 1 && y >= 0 && y <= 1) want = 1;
        } else if (kind == 0 || kind == 1 || kind == 3 || kind == 5) {
            float lx = x - 2 * r[3];
            if (fabsf(lx) < .01f || fabsf(y) < .01f || fabsf(lx + y - 1) < .01f) continue;
            if (lx >= 0 && y >= 0 && lx + y <= 1 && (kind != 5 || r[3] < 0.75f)) want = 1;
        } else {
            float lx = x, near = fminf(fmaxf(lx, 0), 1), off = hypotf(lx - near, y - 0.5f);
            if (fabsf(off - 0.2f) < .01f) continue;
            if (off < 0.2f) want = 1 - sqrtf(0.04f - off * off);
        }
        hits += want >= 0; if (want < 0 ? got[i] >= 0 : fabsf(got[i] - want) > 2e-3f) bad++;
    }
    return hits ? bad : -2;
}
static int motionTri(void) { return traced(0); }
static int motionInst(void) { return traced(1); }
static int curveCase(void) { return traced(2); }
static int motionPrivate(void) { return traced(3); }
static int motionBox(void) { return traced(4); }
static int motionTriFn(void) { return traced(5); }

// ---- functions called through a table: linked statically, as binary functions, and added to a finished pipeline --------------
#define CALLEES "[[visible]] float twice(float x) { return 2 * x; }\n[[visible]] float plus100(float x) { return x + 100; }\n"
#define CALLER "kernel void call(visible_function_table<float(float)> t [[buffer(0)]], device float *o [[buffer(1)]], uint i [[thread_position_in_grid]]) { o[i] = t[i & 1](float(i)); }\n"
// how 0: statically linked from another library, 1: binary functions, 2: the second one added afterwards, 3: all in one library
static int called(int how) {
    if (!getenv("WEXM4_MESH")) return -3;
    NSString *pre = @"#include <metal_stdlib>\nusing namespace metal;\n";
    NSError *e = nil; MTL4LibraryDescriptor *ld = [MTL4LibraryDescriptor new];
    ld.source = [pre stringByAppendingString:how == 3 ? @CALLEES CALLER : @CALLER]; id<MTLLibrary> kl = [compiler newLibraryWithDescriptor:ld error:&e];
    ld.source = [pre stringByAppendingString:@CALLEES]; id<MTLLibrary> fl = how == 3 ? kl : [compiler newLibraryWithDescriptor:ld error:&e];
    if (!kl || !fl) { printf("linked: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
    NSMutableArray<MTL4LibraryFunctionDescriptor *> *fd = [NSMutableArray new];
    for (NSString *n in @[@"twice", @"plus100"]) { MTL4LibraryFunctionDescriptor *f = [MTL4LibraryFunctionDescriptor new]; f.name = n; f.library = fl; [fd addObject:f]; }
    NSMutableArray<id<MTL4BinaryFunction>> *bin = [NSMutableArray new];
    for (int k = 0; k < 2 && (how == 1 || how == 2); k++) {
        MTL4BinaryFunctionDescriptor *b = [MTL4BinaryFunctionDescriptor new]; b.name = fd[k].name; b.functionDescriptor = fd[k];
        id<MTL4BinaryFunction> x = [compiler newBinaryFunctionWithDescriptor:b compilerTaskOptions:nil error:&e];
        if (!x) { printf("binary function: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
        [bin addObject:x];
    }
    MTL4ComputePipelineDescriptor *d = [MTL4ComputePipelineDescriptor new];
    MTL4LibraryFunctionDescriptor *k = [MTL4LibraryFunctionDescriptor new]; k.name = @"call"; k.library = kl; d.computeFunctionDescriptor = k;
    MTL4PipelineStageDynamicLinkingDescriptor *dyn = nil;
    if (how == 0 || how == 3 || how == 4) { MTL4StaticLinkingDescriptor *sl = [MTL4StaticLinkingDescriptor new]; sl.functionDescriptors = fd; d.staticLinkingDescriptor = sl; }
    else { dyn = [MTL4PipelineStageDynamicLinkingDescriptor new]; dyn.binaryLinkedFunctions = how == 2 ? @[bin[0]] : bin; d.supportBinaryLinking = how == 2; }
    id<MTLComputePipelineState> p = [compiler newComputePipelineStateWithDescriptor:d dynamicLinkingDescriptor:dyn compilerTaskOptions:nil error:&e];
    if (p && how == 2) p = [p newComputePipelineStateWithBinaryFunctions:@[bin[1]] error:&e];
    if (!p) { printf("linked pipeline: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
    MTLVisibleFunctionTableDescriptor *td = [MTLVisibleFunctionTableDescriptor new]; td.functionCount = 2;
    id<MTLVisibleFunctionTable> vt = [p newVisibleFunctionTableWithDescriptor:td];
    for (int i = 0; i < 2; i++) {
        id<MTLFunctionHandle> h = how == 1 || how == 2 ? [p functionHandleWithBinaryFunction:bin[i]] : how == 4 ? [(id)dev functionHandleWithFunction:[fl newFunctionWithName:fd[i].name]] : [p functionHandleWithName:fd[i].name];
        if (!h) { printf("linked: no handle %d\n", i); return -2; }
        [vt setFunction:h atIndex:i];
    }
    const int N = 1024; id<MTLBuffer> out = buf(N * 4); memset(out.contents, 0, N * 4);
    id<MTL4ArgumentTable> t = table(); [t setResource:vt.gpuResourceID atBufferIndex:0]; [t setAddress:out.gpuAddress atIndex:1];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> en = [cb computeCommandEncoder];
    [en setComputePipelineState:p]; [en setArgumentTable:t]; [en dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(64, 1, 1)]; [en endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; const float *o = out.contents; for (int i = 0; i < N; i++) CHECK(o[i] == (i & 1 ? i + 100.0f : 2.0f * i)); return bad;
}
static int linkedStatic(void) { return called(0); }
static int linkedBinary(void) { return called(1); }
static int linkedAdded(void) { return called(2); }
static int linkedOwn(void) { return called(3); }
static int linkedDevice(void) { return called(4); }

// a tile kernel with no imageblock: it counts the threads of its tile in threadgroup memory, from a library made by the device
// (as a .metallib is: nothing to rewrite), between two draws of a pass
static int tilePlain(void) {
    NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\n"
        "kernel void count(threadgroup uint *m [[threadgroup(0)]], device uint *o [[buffer(0)]], uint i [[thread_index_in_threadgroup]], uint2 g [[threadgroup_position_in_grid]]) {\n"
        "    m[i] = 1; threadgroup_barrier(mem_flags::mem_threadgroup); if (i) return; const uint n = 256; uint s = 0; for (uint k = 0; k < n; k++) s += m[k]; o[g.y * 4 + g.x] = s; }\n";
    NSError *e = nil; id<MTLLibrary> l = [dev newLibraryWithSource:src options:nil error:&e];
    MTL4TileRenderPipelineDescriptor *d = [MTL4TileRenderPipelineDescriptor new];
    MTL4LibraryFunctionDescriptor *f = [MTL4LibraryFunctionDescriptor new]; f.library = l; f.name = @"count"; d.tileFunctionDescriptor = f;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm; d.threadgroupSizeMatchesTileSize = YES;
    id<MTLRenderPipelineState> tile = [compiler newRenderPipelineStateWithDescriptor:d compilerTaskOptions:nil error:&e];
    if (!tile) { printf("tileplain: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget);
    id<MTLBuffer> red = vec4(1, 0, 0), green = vec4(0, 1, 0), out = buf(16 * 4); memset(out.contents, 0, 16 * 4);
    id<MTL4ArgumentTable> tab = table(), tt = table(); [tab setAddress:red.gpuAddress atIndex:0]; [tt setAddress:out.gpuAddress atIndex:0];
    id<MTLRenderPipelineState> draw = rpso(@"vfull");
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:pass(t, nil)];
    [en setRenderPipelineState:draw]; [en setArgumentTable:tab atStages:MTLRenderStageVertex | MTLRenderStageFragment]; [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [en setRenderPipelineState:tile]; [en setArgumentTable:tt atStages:MTLRenderStageTile]; [en setThreadgroupMemoryLength:1024 offset:0 atIndex:0]; [en dispatchThreadsPerTile:MTLSizeMake(16, 16, 1)];
    [en setRenderPipelineState:draw]; [tab setAddress:green.gpuAddress atIndex:0]; [en setScissorRect:(MTLScissorRect){0, 0, 32, 64}]; [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [en endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; int bad = 0; const uint32_t *o = out.contents; for (int i = 0; i < 16; i++) CHECK(o[i] == 256);
    return bad + pixels(t, ^int(int x, int y, const uint8_t *p) { return x < 32 ? (p[0] == 0 && p[1] == 255) : (p[0] == 255 && p[1] == 0); });
}

// a fragment function table: two functions of the fragment shader's library, one given statically, one as a binary function
static int renderTableWith(BOOL other) {
    if (!getenv("WEXM4_MESH")) return -3;
    NSString *callees = @"[[visible]] float4 red() { return float4(1, 0, 0, 1); }\n[[visible]] float4 green() { return float4(0, 1, 0, 1); }\n";
    NSString *src = [NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\nstruct V { float4 p [[position]]; };\n%@"
        "vertex V vt(uint v [[vertex_id]]) { V o; o.p = float4(v == 1 ? 3 : -1, v == 2 ? 3 : -1, 0.5, 1); return o; }\n"
        "fragment float4 ft(V v [[stage_in]], visible_function_table<float4()> t [[buffer(0)]]) { return t[v.p.x < 32 ? 0 : 1](); }\n", other ? @"" : callees];
    NSError *e = nil; MTL4LibraryDescriptor *ld = [MTL4LibraryDescriptor new]; ld.source = src; id<MTLLibrary> l = [compiler newLibraryWithDescriptor:ld error:&e];
    ld.source = [@"#include <metal_stdlib>\nusing namespace metal;\n" stringByAppendingString:callees]; id<MTLLibrary> l2 = other ? [compiler newLibraryWithDescriptor:ld error:&e] : l;
    MTL4LibraryFunctionDescriptor *(^fn)(NSString *) = ^(NSString *n) { MTL4LibraryFunctionDescriptor *f = [MTL4LibraryFunctionDescriptor new]; f.name = n; f.library = n.length > 2 ? l2 : l; return f; };
    MTL4RenderPipelineDescriptor *d = [MTL4RenderPipelineDescriptor new];
    d.vertexFunctionDescriptor = fn(@"vt"); d.fragmentFunctionDescriptor = fn(@"ft"); d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    MTL4StaticLinkingDescriptor *sl = [MTL4StaticLinkingDescriptor new]; sl.functionDescriptors = @[fn(@"red")]; d.fragmentStaticLinkingDescriptor = sl;
    MTL4BinaryFunctionDescriptor *bd = [MTL4BinaryFunctionDescriptor new]; bd.name = @"green"; bd.functionDescriptor = fn(@"green");
    id<MTL4BinaryFunction> green = [compiler newBinaryFunctionWithDescriptor:bd compilerTaskOptions:nil error:&e];
    MTL4RenderPipelineDynamicLinkingDescriptor *dl = [MTL4RenderPipelineDynamicLinkingDescriptor new]; if (green) dl.fragmentLinkingDescriptor.binaryLinkedFunctions = @[green];
    id<MTLRenderPipelineState> p = [compiler newRenderPipelineStateWithDescriptor:d dynamicLinkingDescriptor:dl compilerTaskOptions:nil error:&e];
    if (!p || !green) { printf("rtable: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
    MTLVisibleFunctionTableDescriptor *td = [MTLVisibleFunctionTableDescriptor new]; td.functionCount = 2;
    id<MTLVisibleFunctionTable> vt = [p newVisibleFunctionTableWithDescriptor:td stage:MTLRenderStageFragment];
    id<MTLFunctionHandle> h0 = [p functionHandleWithName:@"red" stage:MTLRenderStageFragment], h1 = [p functionHandleWithBinaryFunction:green stage:MTLRenderStageFragment];
    if (!vt || !h0 || !h1) { printf("rtable: table %p handles %p %p\n", vt, h0, h1); return -2; }
    [vt setFunction:h0 atIndex:0]; [vt setFunction:h1 atIndex:1];
    id<MTLTexture> t = target(MTLPixelFormatRGBA8Unorm, MTLTextureUsageRenderTarget);
    id<MTL4ArgumentTable> tab = table(); [tab setResource:vt.gpuResourceID atBufferIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4RenderCommandEncoder> en = [cb renderCommandEncoderWithDescriptor:pass(t, nil)];
    [en setRenderPipelineState:p]; [en setArgumentTable:tab atStages:MTLRenderStageFragment]; [en drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3]; [en endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; return pixels(t, ^int(int x, int y, const uint8_t *q) { return x < 32 ? (q[0] == 255 && q[1] == 0) : (q[0] == 0 && q[1] == 255); });
}

static int accel(void) { return accelWith(NO, 2); }
static int accelGpu(void) { return accelWith(YES, 2); }
static int accelNone(void) { return accelWith(YES, 0); }

static int renderTable(void) { return renderTableWith(NO); }
static int renderTableOther(void) { return renderTableWith(YES); }

// the calls this driver had no method for, a view pool bound through an argument table, and the timestamp rate against the
// time the command buffer reports for itself
static int newCalls(void) {
    int bad = 0;
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsagePixelFormatView;
    id<MTLTexture> t = [dev newTextureWithDescriptor:td]; id<MTLBuffer> b = buf(64);
    @try {
        MTLTextureViewDescriptor *vd = [MTLTextureViewDescriptor new]; vd.pixelFormat = MTLPixelFormatRGBA8Unorm; vd.textureType = MTLTextureType2D; vd.levelRange = NSMakeRange(0, 1); vd.sliceRange = NSMakeRange(0, 1);
        id<MTLTexture> v = [t newTextureViewWithDescriptor:vd]; CHECK(v && v.width == 64);
        CHECK((int)t.sparseTextureTier == 0); CHECK((int)b.sparseBufferTier == 0);
        CHECK([dev sparseTileSizeWithTextureType:MTLTextureType2D pixelFormat:MTLPixelFormatRGBA8Unorm sampleCount:1 sparsePageSize:MTLSparsePageSize16].width > 0);
        CHECK([dev sizeOfCounterHeapEntry:MTL4CounterHeapTypeTimestamp] == 8); CHECK([dev queryTimestampFrequency] > 0);
        MTLResourceViewPoolDescriptor *pd = [MTLResourceViewPoolDescriptor new]; pd.resourceViewCount = 4;
        NSError *e = nil; id<MTLTextureViewPool> pool = [dev newTextureViewPoolWithDescriptor:pd error:&e]; CHECK(pool != nil);
        MTLResourceID r = [pool setTextureView:t descriptor:vd atIndex:2]; CHECK(r._impl == pool.baseResourceID._impl + 2);
        id<MTL4ArgumentTable> tab = table(); [tab setTexture:(MTLResourceID){pool.baseResourceID._impl + 2} atIndex:0];
        id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> en = [cb computeCommandEncoder];
        [en setComputePipelineState:pso(@"paint")]; [en setArgumentTable:tab]; [en dispatchThreads:MTLSizeMake(64, 64, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)]; [en endEncoding];
        if (!finish(@[cb], nil)) return -2;
        if (run) bad += pixels(t, ^int(int x, int y, const uint8_t *p) { return abs(p[0] - x * 4) <= 1 && abs(p[1] - y * 4) <= 1; });
    } @catch (NSException *x) { printf("newcalls: %s\n", x.reason.UTF8String); return 1; }
    return run || bad ? bad : -1;
}
static int clockRate(void) {
    const int N = 1 << 22; id<MTLBuffer> c = buf(N * 4), res = buf(16); memset(res.contents, 0, 16);
    MTL4CounterHeapDescriptor *hd = [MTL4CounterHeapDescriptor new]; hd.type = MTL4CounterHeapTypeTimestamp; hd.count = 2;
    NSError *e = nil; id<MTL4CounterHeap> h = [dev newCounterHeapWithDescriptor:hd error:&e];
    id<MTL4ArgumentTable> t = table(); [t setAddress:c.gpuAddress atIndex:0];
    __block double took = 0; dispatch_semaphore_t told = dispatch_semaphore_create(0);
    MTL4CommitOptions *o = [MTL4CommitOptions new]; [o addFeedbackHandler:^(id<MTL4CommitFeedback> f) { took = f.GPUEndTime - f.GPUStartTime; dispatch_semaphore_signal(told); }];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> en = [cb computeCommandEncoder];
    [en setComputePipelineState:pso(@"each")]; [en setArgumentTable:t]; [en writeTimestampWithGranularity:MTL4TimestampGranularityPrecise intoHeap:h atIndex:0];
    for (int i = 0; i < 20; i++) [en dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [en writeTimestampWithGranularity:MTL4TimestampGranularityPrecise intoHeap:h atIndex:1]; [en endEncoding];
    if (!finish(@[cb], o)) return -2;
    if (!run) return -1;
    dispatch_semaphore_wait(told, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    const uint64_t *v = (const uint64_t *)[h resolveCounterRange:NSMakeRange(0, 2)].bytes;
    double mine = (double)(v[1] - v[0]) / [dev queryTimestampFrequency];
    printf("clock: timestamps %.3f ms, command buffer %.3f ms\n", mine * 1e3, took * 1e3);
    return mine > 0.5 * took && mine < 1.1 * took ? 0 : 1;
}

static int resolvePrivate(void) {   // two timestamps resolved into private memory and copied out by the same command buffer
    const int N = 1 << 20; id<MTLBuffer> c = buf(N * 4), out = buf(16); memset(out.contents, 0, 16);
    id<MTLBuffer> priv = [dev newBufferWithLength:16 options:MTLResourceStorageModePrivate];
    MTL4CounterHeapDescriptor *hd = [MTL4CounterHeapDescriptor new]; hd.type = MTL4CounterHeapTypeTimestamp; hd.count = 2;
    NSError *e = nil; id<MTL4CounterHeap> h = [dev newCounterHeapWithDescriptor:hd error:&e];
    id<MTL4ArgumentTable> t = table(); [t setAddress:c.gpuAddress atIndex:0];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> en = [cb computeCommandEncoder];
    [en setComputePipelineState:pso(@"each")]; [en setArgumentTable:t]; [en writeTimestampWithGranularity:MTL4TimestampGranularityPrecise intoHeap:h atIndex:0];
    [en dispatchThreads:MTLSizeMake(N, 1, 1) threadsPerThreadgroup:MTLSizeMake(256, 1, 1)];
    [en writeTimestampWithGranularity:MTL4TimestampGranularityPrecise intoHeap:h atIndex:1]; [en endEncoding];
    [cb resolveCounterHeap:h withRange:NSMakeRange(0, 2) intoBuffer:MTL4BufferRangeMake(priv.gpuAddress, 16) waitFence:nil updateFence:nil];
    en = [cb computeCommandEncoder]; [en copyFromBuffer:priv sourceOffset:0 toBuffer:out destinationOffset:0 size:16]; [en endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1; const uint64_t *v = out.contents; return v[0] && v[1] > v[0] && v[1] - v[0] < GPU_RATE ? 0 : 1;
}

// tensors: c[x, y, z] = 2 * a[x, y, z] + extents, a made by the device and filled by the CPU, c over a buffer with its own strides
static int tensors(int boxed) {   // boxed: the two tensors are members of an argument buffer
    if (!getenv("WEXM4_MESH")) return -3;
    NSString *src = @"#include <metal_stdlib>\n#include <metal_tensor>\nusing namespace metal;\n"
        "kernel void tens(tensor<device float, dextents<int, 3>> a [[buffer(0)]], tensor<device half, dextents<int, 3>> c [[buffer(1)]], uint3 p [[thread_position_in_grid]]) {\n"
        "    c[int(p.x), int(p.y), int(p.z)] = half(2 * a[int(p.x), int(p.y), int(p.z)] + c.get_extent(0) + 100 * a.get_extent(2)); }\n"
        "struct Two { tensor<device float, dextents<int, 3>> a; tensor<device half, dextents<int, 3>> c; };\n"
        "kernel void boxed(const device Two &two [[buffer(0)]], uint3 p [[thread_position_in_grid]]) {\n"
        "    two.c[int(p.x), int(p.y), int(p.z)] = half(2 * two.a[int(p.x), int(p.y), int(p.z)] + two.c.get_extent(0) + 100 * two.a.get_extent(2)); }\n";
    NSError *e = nil; id<MTLLibrary> l = [dev newLibraryWithSource:src options:nil error:&e];
    id<MTLComputePipelineState> p = l ? [dev newComputePipelineStateWithFunction:[l newFunctionWithName:boxed ? @"boxed" : @"tens"] error:&e] : nil;
    if (!p) { printf("tensor: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
    enum { X = 7, Y = 5, Z = 3, ROW = 8, PLANE = 48 };
    NSInteger dim[3] = {X, Y, Z}, stride[3] = {1, ROW, PLANE}, packed[3] = {1, X, X * Y}, zero[3] = {0, 0, 0};
    MTLTensorDescriptor *d = [MTLTensorDescriptor new]; d.dimensions = [[MTLTensorExtents alloc] initWithRank:3 values:dim];
    d.dataType = MTLTensorDataTypeFloat32; d.usage = MTLTensorUsageCompute; d.storageMode = MTLStorageModeShared;
    id<MTLTensor> a = [dev newTensorWithDescriptor:d error:&e];
    id<MTLBuffer> out = buf(PLANE * Z * 2 + 32); memset(out.contents, 0, out.length);
    d.dataType = MTLTensorDataTypeFloat16; d.strides = [[MTLTensorExtents alloc] initWithRank:3 values:stride];
    id<MTLTensor> c = [out newTensorWithDescriptor:d offset:32 error:&e];
    if (!a || !c) { printf("tensor: none made: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
    float in[X * Y * Z]; for (int i = 0; i < X * Y * Z; i++) in[i] = i;
    MTLTensorExtents *all = d.dimensions, *o = [[MTLTensorExtents alloc] initWithRank:3 values:zero], *s = [[MTLTensorExtents alloc] initWithRank:3 values:packed];
    [a replaceSliceOrigin:o sliceDimensions:all withBytes:in strides:s];
    id<MTL4ArgumentTable> t = table(); [t setResource:a.gpuResourceID atBufferIndex:0]; [t setResource:c.gpuResourceID atBufferIndex:1];
    if (boxed) {
        MTLResourceID two[2] = {a.gpuResourceID, c.gpuResourceID}; id<MTLBuffer> ab = bytes(two, sizeof two); [t setAddress:ab.gpuAddress atIndex:0];
        id<MTLResidencySet> rs = [dev newResidencySetWithDescriptor:[MTLResidencySetDescriptor new] error:&e];
        [rs addAllocation:a]; [rs addAllocation:c]; [rs addAllocation:ab]; [rs commit]; [queue addResidencySet:rs];
    }
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> x = [cb computeCommandEncoder];
    [x setComputePipelineState:p]; [x setArgumentTable:t]; [x dispatchThreads:MTLSizeMake(X, Y, Z) threadsPerThreadgroup:MTLSizeMake(X, 1, 1)]; [x endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1;
    __fp16 got[X * Y * Z]; [c getBytes:got strides:s fromSliceOrigin:o sliceDimensions:all];
    int bad = 0; for (int i = 0; i < X * Y * Z; i++) bad += got[i] != (__fp16)(2 * i + X + 100 * Z);
    return bad;
}
static int tensorCase(void) { return tensors(0); }
static int tensorBoxed(void) { return tensors(1); }

// MetalPerformancePrimitives matmul2d. 0: one thread, float; 1: the same, accumulating, A transposed, half inputs; 2: a
// simdgroup over slices; and in every one a tensor.slice() read in the kernel
static id<MTLTensor> matrix(int cols, int rows, MTLTensorDataType type, id<MTLBuffer> __strong *data) {
    NSInteger dim[2] = {cols, rows}; MTLTensorDescriptor *d = [MTLTensorDescriptor new]; d.dimensions = [[MTLTensorExtents alloc] initWithRank:2 values:dim];
    d.dataType = type; d.usage = MTLTensorUsageCompute; *data = buf(cols * rows * 4); memset((*data).contents, 0, cols * rows * 4);
    NSError *e = nil; id<MTLTensor> t = [*data newTensorWithDescriptor:d offset:0 error:&e]; if (!t) printf("matrix: %s\n", e.localizedDescription.UTF8String); return t;
}
static int matmulCase(int how) {
    if (!getenv("WEXM4_MESH")) return -3;
    NSString *src = [NSString stringWithFormat:@"#include <metal_stdlib>\n#include <metal_tensor>\n#include <MetalPerformancePrimitives/MetalPerformancePrimitives.h>\n"
        "using namespace metal; using namespace mpp::tensor_ops;\n"
        "kernel void mul(tensor<device %s, dextents<int, 2>> a [[buffer(0)]], tensor<device %s, dextents<int, 2>> b [[buffer(1)]], tensor<device float, dextents<int, 2>> c [[buffer(2)]]) {\n"
        "    constexpr auto d = matmul2d_descriptor(16, 16, 16, %s, false, false, matmul2d_descriptor::mode::%s);\n"
        "    matmul2d<d, %s> op; %s }\n",
        how == 1 ? "half" : "float", how == 1 ? "half" : "float", how == 1 ? "true" : "false", how == 1 || how == 3 ? "multiply_accumulate" : "multiply", how == 2 ? "execution_simdgroup" : how == 3 ? "execution_simdgroups<2>" : "execution_thread",
        how == 2 ? "auto x = a.slice(0, 2); auto y = b.slice(1, 0); auto z = c.slice(1, 2); op.run(x, y, z);" : "op.run(a, b, c);"];
    NSError *e = nil; id<MTLLibrary> l = [dev newLibraryWithSource:src options:nil error:&e];
    id<MTLComputePipelineState> p = l ? [dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"mul"] error:&e] : nil;
    if (!p) { printf("matmul: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
    enum { M = 7, N = 9, K = 16 };
    id<MTLBuffer> ab, bb, cb_;
    MTLTensorDataType in = how == 1 ? MTLTensorDataTypeFloat16 : MTLTensorDataTypeFloat32;
    id<MTLTensor> a = how == 1 ? matrix(M, K, in, &ab) : matrix(K, M, in, &ab), b = matrix(N, K, in, &bb), c = matrix(N, M, MTLTensorDataTypeFloat32, &cb_);
    float av[M * K], bv[N * K];
    for (int i = 0; i < M * K; i++) { av[i] = (i * 7) % 5 - 2; if (how == 1) ((__fp16 *)ab.contents)[i] = av[i]; else ((float *)ab.contents)[i] = av[i]; }
    for (int i = 0; i < N * K; i++) { bv[i] = (i * 3) % 7 - 3; if (how == 1) ((__fp16 *)bb.contents)[i] = bv[i]; else ((float *)bb.contents)[i] = bv[i]; }
    if (how == 1 || how == 3) for (int i = 0; i < M * N; i++) ((float *)cb_.contents)[i] = 100;
    NSUInteger together = how == 2 ? p.threadExecutionWidth : how == 3 ? 2 * p.threadExecutionWidth : 1;
    id<MTL4ArgumentTable> t = table(); [t setResource:a.gpuResourceID atBufferIndex:0]; [t setResource:b.gpuResourceID atBufferIndex:1]; [t setResource:c.gpuResourceID atBufferIndex:2];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> x = [cb computeCommandEncoder];
    [x setComputePipelineState:p]; [x setArgumentTable:t]; [x dispatchThreads:MTLSizeMake(together, 1, 1) threadsPerThreadgroup:MTLSizeMake(together, 1, 1)]; [x endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1;
    int bad = 0;
    for (int m = 0; m < M; m++) for (int n = 0; n < N; n++) {
        float want = how == 1 || how == 3 ? 100 : 0, got = ((float *)cb_.contents)[m * N + n];
        if (how == 2) {   // the slices start at row 2 of a and c and at column 1 of b and c: row m, column n of c is a[m] . b[n]
            if (m >= 2 && n >= 1) for (int k = 0; k < K; k++) want += av[m * K + k] * bv[k * N + n];
        } else for (int k = 0; k < K; k++) want += (how == 1 ? av[k * M + m] : av[m * K + k]) * bv[k * N + n];
        bad += fabsf(got - want) > 1e-3f;
    }
    return bad;
}
static int matmulPlain(void) { return matmulCase(0); }
static int matmulAdd(void) { return matmulCase(1); }
static int matmulSlice(void) { return matmulCase(2); }
static int matmulTogether(void) { return matmulCase(3); }

// convolution2d: 3 channels 7 x 5, 2 of a batch, 4 filters of 3 x 3, stride 2, one pixel of padding; 0: one thread, 1: a simdgroup
static id<MTLTensor> block(NSInteger a, NSInteger b, NSInteger c, NSInteger d, id<MTLBuffer> __strong *data) {
    NSInteger dim[4] = {a, b, c, d}; MTLTensorDescriptor *t = [MTLTensorDescriptor new]; t.dimensions = [[MTLTensorExtents alloc] initWithRank:4 values:dim];
    t.dataType = MTLTensorDataTypeFloat32; t.usage = MTLTensorUsageCompute; *data = buf(a * b * c * d * 4); memset((*data).contents, 0, a * b * c * d * 4);
    return [*data newTensorWithDescriptor:t offset:0 error:nil];
}
static int convCase(int how) {
    if (!getenv("WEXM4_MESH")) return -3;
    enum { CI = 3, W = 7, H = 5, B = 2, O = 4, OW = 4, OH = 3 };
    NSString *src = [NSString stringWithFormat:@"#include <metal_stdlib>\n#include <metal_tensor>\n#include <MetalPerformancePrimitives/MetalPerformancePrimitives.h>\n"
        "using namespace metal; using namespace mpp::tensor_ops;\n"
        "kernel void conv(tensor<device float, dextents<int, 4>> a [[buffer(0)]], tensor<device float, dextents<int, 4>> w [[buffer(1)]], tensor<device float, dextents<int, 4>> c [[buffer(2)]]) {\n"
        "    constexpr auto d = convolution2d_descriptor(int4(%d, %d, %d, %d), int4(%d, %d, %d, %d), int2(3, 3), convolution2d_activation_layout::nhwc, convolution2d_weights_layout::hwio, int2(2, 2));\n"
        "    convolution2d<d, %s> op; op.set_offsets(int2(-1, -1)); op.run(a, w, c); }\n", O, OW, OH, B, CI, W, H, B, how ? "execution_simdgroup" : "execution_thread"];
    NSError *e = nil; id<MTLLibrary> l = [dev newLibraryWithSource:src options:nil error:&e];
    id<MTLComputePipelineState> p = l ? [dev newComputePipelineStateWithFunction:[l newFunctionWithName:@"conv"] error:&e] : nil;
    if (!p) { printf("conv: %s\n", e.localizedDescription.UTF8String ?: "nil"); return -2; }
    id<MTLBuffer> ab, wb, cb_; id<MTLTensor> a = block(CI, W, H, B, &ab), w = block(O, CI, 3, 3, &wb), c = block(O, OW, OH, B, &cb_);
    float *av = ab.contents, *wv = wb.contents; for (int i = 0; i < CI * W * H * B; i++) av[i] = (i * 7) % 9 - 4; for (int i = 0; i < O * CI * 9; i++) wv[i] = (i * 5) % 7 - 3;
    id<MTL4ArgumentTable> t = table(); [t setResource:a.gpuResourceID atBufferIndex:0]; [t setResource:w.gpuResourceID atBufferIndex:1]; [t setResource:c.gpuResourceID atBufferIndex:2];
    id<MTL4CommandBuffer> cb = begin(); id<MTL4ComputeCommandEncoder> x = [cb computeCommandEncoder];
    NSUInteger together = how ? p.threadExecutionWidth : 1;
    [x setComputePipelineState:p]; [x setArgumentTable:t]; [x dispatchThreads:MTLSizeMake(together, 1, 1) threadsPerThreadgroup:MTLSizeMake(together, 1, 1)]; [x endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1;
    int bad = 0; const float *got = cb_.contents;
    for (int n = 0; n < B; n++) for (int y = 0; y < OH; y++) for (int xx = 0; xx < OW; xx++) for (int o = 0; o < O; o++) {
        float want = 0;
        for (int j = 0; j < 3; j++) for (int i = 0; i < 3; i++) { int ay = 2 * y + j - 1, ax = 2 * xx + i - 1; if (ax < 0 || ax >= W || ay < 0 || ay >= H) continue;
            for (int k = 0; k < CI; k++) want += av[k + CI * (ax + W * (ay + H * n))] * wv[o + O * (k + CI * (i + 3 * j))]; }
        bad += fabsf(got[o + O * (xx + OW * (y + OH * n))] - want) > 1e-3f;
    }
    return bad;
}
static int convAlone(void) { return convCase(0); }
static int convTogether(void) { return convCase(1); }

// The machine learning encoder between two GPU copies, against Core ML on the CPU (models of mlcpu/mkmodel.py), with packed
// tensors, tensors with gaps and an offset, and (only where the graph runs on the GPU) private ones.
static int mlRun(NSString *dir, NSString *name, int layout) {
    NSError *e = nil;
    id<MTLLibrary> l = [dev newLibraryWithURL:[NSURL fileURLWithPath:[NSString stringWithFormat:@"%@/%@.mtlpackage", dir, name]] error:&e];
    MTL4LibraryFunctionDescriptor *f = [MTL4LibraryFunctionDescriptor new]; f.library = l; f.name = @"main";
    MTL4MachineLearningPipelineDescriptor *pd = [MTL4MachineLearningPipelineDescriptor new]; pd.machineLearningFunctionDescriptor = f;
    id<MTL4MachineLearningPipelineState> p = [compiler newMachineLearningPipelineStateWithDescriptor:pd error:&e];
    if (!p) { printf("ml %s: %s\n", name.UTF8String, e.localizedDescription.UTF8String ?: "nil"); return -2; }
    NSURL *built = [MLModel compileModelAtURL:[NSURL fileURLWithPath:[NSString stringWithFormat:@"%@/%@.mlpackage", dir, name]] error:&e];
    MLModelConfiguration *config = [MLModelConfiguration new]; config.computeUnits = MLComputeUnitsCPUOnly;
    MLModel *model = [MLModel modelWithContentsOfURL:built configuration:config error:&e];

    id<MTLTensor> t[2]; id<MTLBuffer> data[2], staging[2]; NSUInteger count[2], gap[2][8], extent[2][8], rank[2], element[2], skip = layout == 1 ? 16 : 0;
    BOOL half[2], whole[2], real = [name hasPrefix:@"real"];
    for (id<MTLBinding> any in p.reflection.bindings) {
        id<MTLTensorBinding> b = (id<MTLTensorBinding>)any; int i = (int)b.index;
        half[i] = b.tensorDataType == MTLTensorDataTypeFloat16; whole[i] = b.tensorDataType == MTLTensorDataTypeInt32; element[i] = half[i] ? 2 : 4; rank[i] = b.dimensions.rank;
        NSInteger v[8], s[8]; count[i] = 1; NSUInteger span = 1;
        for (NSUInteger d = 0; d < rank[i]; d++) {
            v[d] = extent[i][d] = [b.dimensions extentAtDimensionIndex:d]; count[i] *= v[d];
            s[d] = gap[i][d] = d == 0 ? 1 : span; span = s[d] * v[d] + (layout == 1 ? 3 : 0);
        }
        NSUInteger bytesNeeded = (skip + span * element[i] + 255) & ~255ul;
        staging[i] = buf(bytesNeeded); memset(staging[i].contents, 0, bytesNeeded);
        data[i] = layout == 2 ? [dev newBufferWithLength:bytesNeeded options:MTLResourceStorageModePrivate] : buf(bytesNeeded);
        MTLTensorDescriptor *d = [MTLTensorDescriptor new];
        d.dimensions = [[MTLTensorExtents alloc] initWithRank:rank[i] values:v]; d.strides = [[MTLTensorExtents alloc] initWithRank:rank[i] values:s];
        d.dataType = b.tensorDataType; d.usage = MTLTensorUsageMachineLearning; d.storageMode = layout == 2 ? MTLStorageModePrivate : MTLStorageModeShared;
        t[i] = [data[i] newTensorWithDescriptor:d offset:skip error:&e];
        if (!t[i]) { printf("ml %s tensor: %s\n", name.UTF8String, e.localizedDescription.UTF8String ?: "nil"); return -2; }
    }
    NSUInteger *gaps = &gap[0][0], *extents = &extent[0][0], *ranks = rank, *elements = element;
    NSUInteger (^place)(int, NSUInteger) = ^NSUInteger(int i, NSUInteger k) {   // element k of tensor i in its buffer
        NSUInteger at = 0; for (NSUInteger d = 0; d < ranks[i]; d++) { at += (k % extents[8 * i + d]) * gaps[8 * i + d]; k /= extents[8 * i + d]; } return skip / elements[i] + at; };
    NSString *inName = model.modelDescription.inputDescriptionsByName.allKeys.firstObject;
    MLMultiArray *x = [[MLMultiArray alloc] initWithShape:model.modelDescription.inputDescriptionsByName[inName].multiArrayConstraint.shape
        dataType:half[0] ? MLMultiArrayDataTypeFloat16 : whole[0] ? MLMultiArrayDataTypeInt32 : MLMultiArrayDataTypeFloat32 error:&e];
    for (NSUInteger k = 0; k < count[0]; k++) {
        float v = (k % 13) * 0.25f - 1.5f;
        if (whole[0]) v = k % 7;
        if (real) v = k + 2 >= count[0] ? (k + 2 == count[0] ? 7 : 1234) : v * 0.002f;
        x[k] = @(v);
        if (whole[0]) ((int32_t *)staging[0].contents)[place(0, k)] = (int32_t)v;
        else if (half[0]) ((__fp16 *)staging[0].contents)[place(0, k)] = v; else ((float *)staging[0].contents)[place(0, k)] = v;
    }
    id<MTL4ArgumentTable> table0 = table();
    for (id<MTLBinding> b in p.reflection.bindings) [table0 setResource:t[b.index].gpuResourceID atBufferIndex:b.index];
    MTLHeapDescriptor *hd = [MTLHeapDescriptor new]; hd.type = MTLHeapTypePlacement; hd.size = p.intermediatesHeapSize; hd.storageMode = MTLStorageModePrivate;
    id<MTL4CommandBuffer> cb = begin();
    id<MTL4ComputeCommandEncoder> c = [cb computeCommandEncoder];
    [c copyFromBuffer:staging[0] sourceOffset:0 toBuffer:data[0] destinationOffset:0 size:data[0].length]; [c endEncoding];
    id<MTL4MachineLearningCommandEncoder> m = [cb machineLearningCommandEncoder];
    [m setPipelineState:p]; [m setArgumentTable:table0]; [m dispatchNetworkWithIntermediatesHeap:[dev newHeapWithDescriptor:hd]]; [m endEncoding];
    c = [cb computeCommandEncoder];
    [c copyFromBuffer:data[1] sourceOffset:0 toBuffer:staging[1] destinationOffset:0 size:data[1].length]; [c endEncoding];
    if (!finish(@[cb], nil)) return -2;
    if (!run) return -1;
    id<MLFeatureProvider> result = [model predictionFromFeatures:[[MLDictionaryFeatureProvider alloc] initWithDictionary:@{inName: x} error:&e] error:&e];
    if (real) {   // probabilities by label against a row in the graph's own order: both sorted
        NSArray *want = nil;
        for (NSString *key in result.featureNames) { NSDictionary *d = [result featureValueForName:key].dictionaryValue; if (d.count) want = [d.allValues sortedArrayUsingSelector:@selector(compare:)]; }
        if (!want) {   // not a classifier: plain numbers
            MLMultiArray *a = [result featureValueForName:result.featureNames.anyObject].multiArrayValue;
            NSMutableArray *all = [NSMutableArray array]; for (NSInteger k = 0; k < a.count; k++) [all addObject:a[k]];
            want = [all sortedArrayUsingSelector:@selector(compare:)];
        }
        if (!want || want.count != count[1]) return -2;
        NSMutableArray *got = [NSMutableArray array];
        for (NSUInteger k = 0; k < count[1]; k++) [got addObject:@(((float *)staging[1].contents)[place(1, k)])];
        [got sortUsingSelector:@selector(compare:)];
        int wrong = 0; for (NSUInteger k = 0; k < count[1]; k++) wrong += !(fabsf([got[k] floatValue] - [want[k] floatValue]) <= 1e-4f);
        if (wrong) printf("ml %s layout %d: %d wrong of %lu, got %s want %s\n", name.UTF8String, layout, wrong, (unsigned long)count[1], [got componentsJoinedByString:@" "].UTF8String, [want componentsJoinedByString:@" "].UTF8String);
        return wrong;
    }
    MLMultiArray *y = [[result featureValueForName:model.modelDescription.outputDescriptionsByName.allKeys.firstObject] multiArrayValue];
    if (!y || (NSUInteger)y.count != count[1]) return -2;
    int bad = 0;
    for (NSUInteger k = 0; k < count[1]; k++) {
        NSMutableArray *index = [NSMutableArray array]; NSUInteger rest = k;
        for (NSInteger d = (NSInteger)y.shape.count - 1; d >= 0; d--) { [index insertObject:@(rest % y.shape[d].unsignedLongValue) atIndex:0]; rest /= y.shape[d].unsignedLongValue; }
        float want = [y objectForKeyedSubscript:index].floatValue;
        float got = whole[1] ? (float)((int32_t *)staging[1].contents)[place(1, k)] : half[1] ? ((__fp16 *)staging[1].contents)[place(1, k)] : ((float *)staging[1].contents)[place(1, k)];
        bad += !(fabsf(got - want) <= (half[1] ? 1e-2f : 1e-4f) * fmaxf(1, fabsf(want)));
    }
    if (bad) printf("ml %s layout %d: %d wrong of %lu\n", name.UTF8String, layout, bad, (unsigned long)count[1]);
    return bad;
}
static int mlCase(void) {
    const char *dir = getenv("WEXML_DIR"); if (!dir) return -3;
    int bad = 0, layouts = getenv("WEXML_CPU") ? 2 : 3;
    NSMutableArray *names = [@[@"mlp", @"half", @"mix", @"conv", @"math", @"math2", @"act", @"cmp", @"reduce", @"pool", @"edge", @"edgehalf", @"shapes", @"deconv", @"tokens", @"quant", @"quanth"] mutableCopy];
    if (getenv("WEXML_EXTRA")) [names addObjectsFromArray:[@(getenv("WEXML_EXTRA")) componentsSeparatedByString:@" "]];   // models coremltools made
    for (NSString *name in names) {
        if (!name.length) continue;
        for (int layout = 0; layout < layouts; layout++) {
            int r = mlRun(@(dir), name, layout);
            if (r == -2) return -2;
            if (r > 0) bad += r;
        }
    }
    int others = 0;
    for (NSString *name in @[@"real1", @"real2", @"real3"]) {
        if (![NSFileManager.defaultManager fileExistsAtPath:[NSString stringWithFormat:@"%s/%@.mtlpackage", dir, name]]) continue;
        for (int layout = 0; layout < layouts; layout++) {
            int r = mlRun(@(dir), name, layout);
            if (r == -2) return -2;
            if (r > 0) bad += r;
        }
        others++;
    }
    if (getenv("WEXMETAL4_LOG")) printf("ml: %d models of others included\n", others);
    // a graph with an operation that is not written is refused when the pipeline is made, not silently run
    NSError *e = nil;
    MTL4LibraryFunctionDescriptor *f = [MTL4LibraryFunctionDescriptor new]; f.name = @"main";
    f.library = [dev newLibraryWithURL:[NSURL fileURLWithPath:[@(dir) stringByAppendingString:@"/unknown.mtlpackage"]] error:&e];
    MTL4MachineLearningPipelineDescriptor *pd = [MTL4MachineLearningPipelineDescriptor new]; pd.machineLearningFunctionDescriptor = f;
    if ([compiler newMachineLearningPipelineStateWithDescriptor:pd error:&e] || ![e.localizedDescription containsString:@"unsupported op"]) {
        printf("ml unknown: not refused (%s)\n", e.localizedDescription.UTF8String ?: "no error"); bad++;
    }
    return run ? bad : -1;
}

int main(int argc, char **argv) { @autoreleasepool {
    run = argc > 1 && !strcmp(argv[1], "run"); const char *only = run && argc > 2 ? argv[2] : (argc > 1 && strcmp(argv[1], "run") ? argv[1] : NULL);
    dev = MTLCreateSystemDefaultDevice();
    if (![dev supportsFamily:(MTLGPUFamily)5002]) { printf("STOP: the device does not report Metal 4 (nothing inserted, or WEXRT_METAL4=0)\n"); return 2; }
    queue = [dev newMTL4CommandQueue]; alloc = [dev newCommandAllocator]; done = [dev newSharedEvent];
    compiler = [dev newCompilerWithDescriptor:[MTL4CompilerDescriptor new] error:NULL];
    if (!queue || !alloc || !compiler) { printf("STOP: queue %p allocator %p compiler %p\n", queue, alloc, compiler); return 2; }
    MTL4LibraryDescriptor *ld = [MTL4LibraryDescriptor new]; ld.source = SRC; NSError *e = nil; lib = [compiler newLibraryWithDescriptor:ld error:&e];
    if (!lib) { printf("library: %s\n", e.localizedDescription.UTF8String); return 2; }
    struct { const char *name; int (*fn)(void); } cases[] = {{"add", addCase}, {"copyfill", copyFill}, {"texture", textureCase}, {"sampler", samplerCase}, {"ordered", ordered},
        {"indirect", indirect}, {"residency", residency}, {"feedback", feedback},
        {"draw", drawFull}, {"tables", tableChanges}, {"depth", depthCase}, {"indexed", indexed}, {"idraw", indirectDraw}, {"mixed", renderThenCompute}, {"layer", layerCase}, {"mesh", meshCase},
        {"threads", threadsCase}, {"threadsgpu", threadsGpu}, {"counters", counters}, {"meshres", meshResidency}, {"tile", tileCase}, {"tileshadow", tileShadow}, {"tileint", tileInt}, {"archive", archiveCase}, {"accel", accel}, {"ids", idsInBuffer},
        {"sparseask", sparseAsk}, {"tiledepth", tileDepth}, {"colormap", colourMap}, {"motion", motionTri}, {"motioninst", motionInst}, {"curve", curveCase},
        {"linked", linkedStatic}, {"binary", linkedBinary}, {"addbinary", linkedAdded}, {"samelib", linkedOwn},
        {"tileplain", tilePlain}, {"rtable", renderTable},
        {"rtableother", renderTableOther}, {"accelgpu", accelGpu}, {"accelnone", accelNone},
        {"newcalls", newCalls}, {"clock", clockRate},
        {"linkeddev", linkedDevice}, {"motionpriv", motionPrivate}, {"conv", convAlone}, {"convshared", convTogether}, {"matmulshared", matmulTogether}, {"matmul", matmulPlain}, {"matmuladd", matmulAdd}, {"matmulslice", matmulSlice}, {"tensor", tensorCase}, {"tensorbox", tensorBoxed}, {"motionbox", motionBox}, {"motiontrifn", motionTriFn}, {"resolvepriv", resolvePrivate}, {"ml", mlCase}};
    int failed = 0;
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        if (only && strcmp(only, cases[i].name)) continue;
        int bad = cases[i].fn();
        if (bad == -1) printf("%-9s encoded and replayed, not executed\n", cases[i].name);
        else if (bad == -3) printf("%-9s skipped: not available here (mesh/RT emulation needs BUNDLES= or SYSTEM=1; a tile pipeline needs a device with tile shaders)\n", cases[i].name);
        else if (bad == -2) { printf("%-9s the GPU did not answer in 30 s (or setup failed)\n", cases[i].name); failed++; }
        else { printf("%-9s wrong %d\n", cases[i].name, bad); failed += bad != 0; }
        fflush(stdout);
    }
    return failed ? 1 : 0;
}}
