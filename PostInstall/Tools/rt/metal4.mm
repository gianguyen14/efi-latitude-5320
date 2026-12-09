// Metal 4 on the Tiger Lake driver, which has none: newMTL4CommandQueue returns nil, supportsFamily(Metal4) is NO.
// This keeps the Metal 4 objects in the process and runs them on Metal 3 underneath: a Metal 4 command buffer records what
// the application asks for, commit replays it into an ordinary command buffer of an ordinary queue.
// Here: queue, allocator, command buffer, compute and render encoders (also indirect and mesh draws), argument tables,
// compiler (libraries, compute / render / mesh pipelines, static, binary and added functions, visible and intersection
// function tables), residency sets, events, drawables, commit feedback, indirect threads (the sizes are read back, one extra
// command buffer), counter heaps (GPU timestamps, 19.2 MHz), acceleration structure build / refit / copy / compact
// (triangles, boxes, curves, motion, instances written by the GPU), tile pipelines without tile memory, colour attachment
// maps, texture view pools, empty MTL4Archive.
// Tile kernels: this device has no tile shaders, so imageblock tile kernels in source libraries are rewritten as compute
// kernels over the attachments (see tileToCompute).
// Tensors: kernel arguments and argument buffers (read, write, extents, slice) and MetalPerformancePrimitives matmul2d and
// convolution2d (tensorops.metal; device memory tensors, no cooperative tensors). No 4 bit types: no compiler here has them.
// Machine learning encoder: the .mtlpackage graph (mlgraph.h; some fifty operations, float32/16 and int32) runs on the GPU with our kernels
// (mlgpu.h; MPSGraph's matrix product is wrong on this GPU), in concurrent encoders of its own, cut into several command
// buffers when long. A graph with a loop too long for one thread, or WEXML_CPU=1, runs on the CPU: the work before it is then committed and waited for. Bindings are the graph's inputs then its outputs, in order
// (an assumption: there is no Metal 4 device here to compare with); the pipeline's reflection says which is which.
// Not possible or not done on this driver and compiler: sparse resources (answered NO), depth
// bounds test (ignored), explicit tile layouts and multisampled imageblocks; the compiler crashes building moving curves
// (also without Metal 4).
// What stands in for what:
//   argument table      buffer addresses are looked up among the buffers this process created (device and heap
//                       allocations are tracked), then bound with setBuffer; texture and sampler ids are made up here because
//                       this driver reports 0 for every gpuResourceID (the id is only good for argument tables, not
//                       for ids a program writes into its own buffers)
//   residency set       a list; its allocations are made resident with useResource/useHeap in every encoder
//   barriers            nothing: dispatches run in order in a serial encoder, which is stricter than Metal 4
//   signalDrawable      an empty command buffer is waited for, so the later [drawable present] comes after the work
// Built into the driver copy by bundle.sh; with -DWEXMETAL4TEST it hooks a single test process (../metal4/run.sh).
// Turned on by WEXRT_METAL4 in the environment (0 = off) or by the file WexRT.metal4 next to the copy's directory.
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#include <map>
#include "mlgpu.h"

#define LOG(...) do { if (getenv("WEXMETAL4_LOG")) fprintf(stderr, "wexmetal4: " __VA_ARGS__), fputc('\n', stderr); } while (0)
static void unsupported(const char *what) { fprintf(stderr, "wexmetal4: unsupported: %s\n", what); }

static IMP swap(Class c, SEL s, id block) {
    Method m = class_getInstanceMethod(c, s);
    if (!m) { LOG("%s has no %s", class_getName(c), sel_getName(s)); return NULL; }
    IMP old = method_getImplementation(m);
    class_replaceMethod(c, s, imp_implementationWithBlock(block), method_getTypeEncoding(m));
    return old;
}

// ---- what the process allocated, by address and by id ------------------------------------------------------------------
namespace {
struct Range { uint64_t end; __weak id<MTLBuffer> buffer; };
auto &buffers = *new std::map<uint64_t, Range>;      // never destroyed: exit would release weak references after the runtime is gone
auto &byId = *new std::map<uint64_t, __weak id>;
static const uint64_t GPU_HZ = 19200000;   // Tiger Lake timestamp clock (measured with sampleTimestamps:)
uint64_t nextId = 0x7e40000000000001ull;
NSLock *registryLock;
}
static void track(id<MTLBuffer> b) {
    if (!b) return;
    uint64_t start = b.gpuAddress, end = start + b.length;
    if (!start) return;
    @synchronized (registryLock) {
        for (auto i = buffers.lower_bound(start); i != buffers.end() && i->first < end; i = buffers.erase(i)) {}   // address reused
        auto before = buffers.upper_bound(start);
        if (before != buffers.begin() && std::prev(before)->second.end > start) buffers.erase(std::prev(before));
        buffers[start] = {end, b};
    }
}
static id<MTLBuffer> bufferAt(uint64_t address, NSUInteger *offset) {
    @synchronized (registryLock) {
        auto i = buffers.upper_bound(address);
        if (i == buffers.begin()) return nil;
        --i;
        id<MTLBuffer> b = i->second.buffer;
        if (!b || address >= i->second.end) return nil;
        *offset = address - i->first;
        return b;
    }
}
static id objectFor(uint64_t resource) { @synchronized (registryLock) { auto i = byId.find(resource); return i == byId.end() ? nil : i->second; } }

// ---- recording ------------------------------------------------------------------------------------------------------------
// A tile pipeline: the tile function, turned into a compute kernel over the attachments (this device has no tile shaders)
@interface WexM4TilePipeline : NSObject <MTLRenderPipelineState> { @public id<MTLComputePipelineState> pso; NSArray<NSNumber *> *colors; id<MTLDevice> dev; } @property (copy) NSString *label; @end
@implementation WexM4TilePipeline
@synthesize label;
- (id<MTLDevice>)device { return dev; }
@end
@class WexM4Run;
typedef void (^Op)(WexM4Run *);
@interface WexM4Run : NSObject {
@public
    id<MTLCommandBuffer> cb; id<MTLComputeCommandEncoder> ce; id<MTLBlitCommandEncoder> be; id<MTLRenderCommandEncoder> re; NSArray *sets; id lastPipeline; NSMutableArray *stamps, *resolves; MTLRenderPassDescriptor *pass; NSMutableArray *state; BOOL replaying;
    int breaksLeft; uint8_t at[8];   // the pass is cut into segments: how many cuts are still to come, which attachment each slot holds
    id<MTLCommandQueue> queue; id<MTLCounterSampleBuffer> sb; NSUInteger nsb;
}
@end
static id<MTLBuffer> tensorInfo(id tensor);
@implementation WexM4Run
- (id<MTLComputeCommandEncoder>)compute {
    if (ce) return ce;
    [self endBlit]; [self endRender];
    ce = [cb computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
    for (id<MTLResidencySet> s in sets) for (__strong id<MTLAllocation> a in s.allAllocations) {
        if (tensorInfo(a)) { [ce useResource:tensorInfo(a) usage:MTLResourceUsageRead]; a = [(id<MTLTensor>)a buffer]; }   // a tensor
        if ([a conformsToProtocol:@protocol(MTLHeap)]) [ce useHeap:(id<MTLHeap>)a];
        else if ([a conformsToProtocol:@protocol(MTLBuffer)] || [a conformsToProtocol:@protocol(MTLTexture)]) [ce useResource:(id<MTLResource>)a usage:MTLResourceUsageRead | MTLResourceUsageWrite];
    }
    return ce;
}
- (id<MTLBlitCommandEncoder>)blit {
    if (be) return be;
    [self endCompute]; [self endRender];
    return be = [cb blitCommandEncoder];
}
- (id<MTLRenderCommandEncoder>)renderWith:(MTLRenderPassDescriptor *)pd {
    [self end];
    re = [cb renderCommandEncoderWithDescriptor:pd]; lastPipeline = nil; if (!replaying) state = [NSMutableArray new];
    LOG("render pass: colour %p depth %p", pd.colorAttachments[0].texture, pd.depthAttachment.texture);
    MTLRenderStages st = MTLRenderStageVertex | MTLRenderStageFragment | MTLRenderStageObject | MTLRenderStageMesh;
    for (id<MTLResidencySet> s in sets) for (__strong id<MTLAllocation> a in s.allAllocations) {
        if (tensorInfo(a)) { [re useResource:tensorInfo(a) usage:MTLResourceUsageRead stages:st]; a = [(id<MTLTensor>)a buffer]; }
        if ([a conformsToProtocol:@protocol(MTLHeap)]) [re useHeap:(id<MTLHeap>)a stages:st];
        else if ([a conformsToProtocol:@protocol(MTLBuffer)] || [a conformsToProtocol:@protocol(MTLTexture)]) [re useResource:(id<MTLResource>)a usage:MTLResourceUsageRead | MTLResourceUsageWrite stages:st];
    }
    return re;
}
- (void)endRender { [re endEncoding]; re = nil; }
// one segment of the pass: all of it must be kept when another follows, and loaded when one came before
- (void)segment:(BOOL)first {
    MTLRenderPassDescriptor *d = [pass copy];
    for (int s = 0; s < 8; s++) {
        MTLRenderPassColorAttachmentDescriptor *a = [pass.colorAttachments[at[s]] copy];
        if (!first) a.loadAction = MTLLoadActionLoad;
        if (breaksLeft > 0 && a.texture) a.storeAction = MTLStoreActionStore;
        d.colorAttachments[s] = a;
    }
    MTLRenderPassDepthAttachmentDescriptor *z = [pass.depthAttachment copy]; MTLRenderPassStencilAttachmentDescriptor *st = [pass.stencilAttachment copy];
    if (!first) { z.loadAction = MTLLoadActionLoad; st.loadAction = MTLLoadActionLoad; }
    if (breaksLeft > 0) { if (z.texture) z.storeAction = MTLStoreActionStore; if (st.texture) st.storeAction = MTLStoreActionStore; }
    d.depthAttachment = z; d.stencilAttachment = st;
    [self renderWith:d];
}
- (void)beginPass:(MTLRenderPassDescriptor *)pd cuts:(int)n {
    pass = [pd copy]; breaksLeft = n; for (int s = 0; s < 8; s++) at[s] = s;
    [self segment:YES];
}
// the next segment, with what was set (viewport, scissor, states) since the pass began put back
- (void)resume {
    NSMutableArray *saved = state; breaksLeft--; replaying = YES;
    [self segment:NO]; state = saved;
    for (Op o in saved) o(self);
    replaying = NO;
}
// everything encoded so far is run and finished: the GPU's results can be read. The rest goes into a new command buffer of the queue.
- (void)sync {
    [self end];
    if (getenv("WEXMETAL4_DRYRUN")) return;
    id<MTLCommandBuffer> old = cb; [old commit]; [old waitUntilCompleted];
    cb = [queue commandBuffer]; cb.label = old.label; lastPipeline = nil;
}
// a GPU timestamp into the sample buffer, where the encoder that is open takes it (dispatch, draw and blit boundaries); NO if the
// device cannot sample here, then the time is worked out when the command buffer is done
- (BOOL)sample:(NSUInteger *)index {
    id<MTLDevice> dev = cb.device;
    if (!sb) {
        id<MTLCounterSet> set = nil; for (id<MTLCounterSet> c in dev.counterSets) if ([c.name isEqualToString:MTLCommonCounterSetTimestamp]) set = c;
        if (!set || ![dev supportsCounterSampling:MTLCounterSamplingPointAtDispatchBoundary] || ![dev supportsCounterSampling:MTLCounterSamplingPointAtBlitBoundary]) { nsb = NSUIntegerMax; return NO; }
        MTLCounterSampleBufferDescriptor *d = [MTLCounterSampleBufferDescriptor new]; d.counterSet = set; d.storageMode = MTLStorageModeShared; d.sampleCount = 256;
        NSError *e = nil; sb = [dev newCounterSampleBufferWithDescriptor:d error:&e];
        if (!sb) { LOG("no counter sample buffer: %s", e.localizedDescription.UTF8String ?: "?"); nsb = NSUIntegerMax; return NO; }
    }
    if (nsb == NSUIntegerMax || nsb >= 256) return NO;
    *index = nsb++;
    if (ce) [ce sampleCountersInBuffer:sb atSampleIndex:*index withBarrier:YES];
    else if (re) [re sampleCountersInBuffer:sb atSampleIndex:*index withBarrier:YES];
    else [[self blit] sampleCountersInBuffer:sb atSampleIndex:*index withBarrier:YES];
    return YES;
}
- (void)endCompute { [ce endEncoding]; ce = nil; }
- (void)endBlit { [be endEncoding]; be = nil; }
- (void)end { [self endCompute]; [self endBlit]; [self endRender]; }
@end

@interface WexM4Task : NSObject <MTL4CompilerTask> { @public id<MTL4Compiler> owner; } @end
@implementation WexM4Task
- (id<MTL4Compiler>)compiler { return owner; }
- (MTL4CompilerTaskStatus)status { return MTL4CompilerTaskStatusFinished; }
- (void)waitUntilCompleted {}
@end

@interface WexM4Feedback : NSObject <MTL4CommitFeedback> { @public NSError *e; CFTimeInterval t0, t1; } @end
@implementation WexM4Feedback
- (NSError *)error { return e; }
- (CFTimeInterval)GPUStartTime { return t0; }
- (CFTimeInterval)GPUEndTime { return t1; }
@end

@interface WexM4Residency : NSObject <MTLResidencySet> { id<MTLDevice> dev; NSMutableOrderedSet *all; } @property (copy) NSString *label; - (instancetype)initOn:(id<MTLDevice>)d; @end
@implementation WexM4Residency
@synthesize label;
- (instancetype)initOn:(id<MTLDevice>)d { if ((self = [super init])) { dev = d; all = [NSMutableOrderedSet new]; } return self; }
- (id<MTLDevice>)device { return dev; }
- (uint64_t)allocatedSize { NSUInteger n = 0; @synchronized (self) { for (id<MTLAllocation> a in all) n += a.allocatedSize; } return n; }
- (NSUInteger)allocationCount { @synchronized (self) { return all.count; } }
- (NSArray<id<MTLAllocation>> *)allAllocations { @synchronized (self) { return all.array.copy; } }
- (void)addAllocation:(id<MTLAllocation>)a { if (!a) return; @synchronized (self) { [all addObject:a]; } }
- (void)addAllocations:(const id<MTLAllocation> __unsafe_unretained [])a count:(NSUInteger)n { for (NSUInteger i = 0; i < n; i++) [self addAllocation:a[i]]; }
- (void)removeAllocation:(id<MTLAllocation>)a { @synchronized (self) { [all removeObject:a]; } }
- (void)removeAllocations:(const id<MTLAllocation> __unsafe_unretained [])a count:(NSUInteger)n { for (NSUInteger i = 0; i < n; i++) [self removeAllocation:a[i]]; }
- (void)removeAllAllocations { @synchronized (self) { [all removeAllObjects]; } }
- (BOOL)containsAllocation:(id<MTLAllocation>)a { @synchronized (self) { return [all containsObject:a]; } }
- (void)commit {}
- (void)requestResidency {}
- (void)endResidency {}
@end

// Counter heaps: timestamps are not taken by the GPU here. When the Metal 3 command buffer is done, each written timestamp gets
// a time between its GPU start and end, in recording order, and a resolve copies the heap into the buffer then (nanoseconds).
@interface WexM4Heap : NSObject <MTL4CounterHeap> { @public uint64_t *vals; NSUInteger n; MTL4CounterHeapType kind; } @property (copy) NSString *label; - (instancetype)initWith:(MTL4CounterHeapDescriptor *)d; @end
@implementation WexM4Heap
@synthesize label;
- (instancetype)initWith:(MTL4CounterHeapDescriptor *)d { if ((self = [super init])) { n = d.count; kind = d.type; vals = (uint64_t *)calloc(n ?: 1, sizeof(uint64_t)); } return self; }
- (void)dealloc { free(vals); }
- (NSUInteger)count { return n; }
- (MTL4CounterHeapType)type { return kind; }
- (NSData *)resolveCounterRange:(NSRange)r { if (NSMaxRange(r) > n) return nil; return [NSData dataWithBytes:vals + r.location length:r.length * sizeof(uint64_t)]; }
- (void)invalidateCounterRange:(NSRange)r { if (NSMaxRange(r) <= n) memset(vals + r.location, 0, r.length * sizeof(uint64_t)); }
@end

// An archive that has nothing in it: every lookup misses, and applications then compile, which is what they do for a miss.
@interface WexM4Archive : NSObject <MTL4Archive> { id<MTLDevice> dev; } @property (copy) NSString *label; - (instancetype)initOn:(id<MTLDevice>)d; @end
@implementation WexM4Archive
@synthesize label;
- (instancetype)initOn:(id<MTLDevice>)d { if ((self = [super init])) dev = d; return self; }
- (id<MTLComputePipelineState>)newComputePipelineStateWithDescriptor:(MTL4ComputePipelineDescriptor *)d error:(NSError **)e { LOG("archive miss (compute)"); return nil; }
- (id<MTLComputePipelineState>)newComputePipelineStateWithDescriptor:(MTL4ComputePipelineDescriptor *)d dynamicLinkingDescriptor:(MTL4PipelineStageDynamicLinkingDescriptor *)l error:(NSError **)e { LOG("archive miss (compute)"); return nil; }
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithDescriptor:(MTL4PipelineDescriptor *)d error:(NSError **)e { LOG("archive miss (render)"); return nil; }
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithDescriptor:(MTL4PipelineDescriptor *)d dynamicLinkingDescriptor:(MTL4RenderPipelineDynamicLinkingDescriptor *)l error:(NSError **)e { LOG("archive miss (render)"); return nil; }
- (id<MTL4BinaryFunction>)newBinaryFunctionWithDescriptor:(MTL4BinaryFunctionDescriptor *)d error:(NSError **)e { LOG("archive miss (binary function)"); return nil; }
@end
static void stampOp(WexM4Run *r, id heap, NSUInteger i) {
    if (!r->stamps) r->stamps = [NSMutableArray new];
    NSUInteger k = 0; [r->stamps addObject:[r sample:&k] ? @[heap, @(i), @(k)] : @[heap, @(i)]];
}
static void resolveOp(WexM4Run *r, WexM4Heap *h, NSRange range, id<MTLBuffer> b, NSUInteger off) {
    if (b && b.storageMode == MTLStorageModePrivate && NSMaxRange(range) <= h->n && off + range.length * 8 <= b.length) {
        // The CPU cannot write there. The GPU does it, in order: what the heap holds now, then over it the samples taken in
        // this command buffer, which only the GPU has yet.
        id<MTLDevice> dev = b.device; NSUInteger n = range.length * 8;
        id<MTLBuffer> now = [dev newBufferWithBytes:h->vals + range.location length:MAX(n, 8) options:MTLResourceStorageModeShared];
        if (n) [[r blit] copyFromBuffer:now sourceOffset:0 toBuffer:b destinationOffset:off size:n];
        for (NSArray *s in r->stamps) {
            NSUInteger i = [s[1] unsignedIntegerValue];
            if (s[0] != h || !NSLocationInRange(i, range) || s.count < 3) continue;
            id<MTLBuffer> one = [dev newBufferWithLength:sizeof(MTLCounterResultTimestamp) options:MTLResourceStorageModeShared];
            [[r blit] resolveCounters:r->sb inRange:NSMakeRange([s[2] unsignedIntegerValue], 1) destinationBuffer:one destinationOffset:0];
            [[r blit] copyFromBuffer:one sourceOffset:0 toBuffer:b destinationOffset:off + (i - range.location) * 8 size:8];
        }
        return;
    }
    if (!r->resolves) r->resolves = [NSMutableArray new];
    [r->resolves addObject:[^{
        if (!b || NSMaxRange(range) > h->n || off + range.length * 8 > b.length) { unsupported("counter heap resolve into this buffer"); return; }
        memcpy((char *)b.contents + off, h->vals + range.location, range.length * 8);
#if TARGET_OS_OSX
        if (b.storageMode == MTLStorageModeManaged) [b didModifyRange:NSMakeRange(off, range.length * 8)];
#endif
    } copy]];
}

@interface WexM4Allocator : NSObject <MTL4CommandAllocator> { id<MTLDevice> dev; NSString *name; } - (instancetype)initOn:(id<MTLDevice>)d label:(NSString *)l; @end
@implementation WexM4Allocator
- (instancetype)initOn:(id<MTLDevice>)d label:(NSString *)l { if ((self = [super init])) { dev = d; name = l; } return self; }
- (id<MTLDevice>)device { return dev; }
- (NSString *)label { return name; }
- (uint64_t)allocatedSize { return 0; }
- (void)reset {}
@end

// buffers, textures and samplers as they were when a dispatch was encoded
enum { MAXB = 31, MAXT = 128, MAXS = 16 };
struct Bindings { uint64_t buffer[MAXB]; uint32_t stride[MAXB]; uint64_t texture[MAXT]; uint64_t sampler[MAXS]; unsigned nb, nt, ns; };
@interface WexM4Table : NSObject <MTL4ArgumentTable> { id<MTLDevice> dev; NSString *name; @public Bindings b; } - (instancetype)initOn:(id<MTLDevice>)d descriptor:(MTL4ArgumentTableDescriptor *)desc; @end
@implementation WexM4Table
- (instancetype)initOn:(id<MTLDevice>)d descriptor:(MTL4ArgumentTableDescriptor *)desc {
    if ((self = [super init])) {
        dev = d; name = desc.label; memset(&b, 0, sizeof b);
        b.nb = (unsigned)MIN(desc.maxBufferBindCount, (NSUInteger)MAXB); b.nt = (unsigned)MIN(desc.maxTextureBindCount, (NSUInteger)MAXT);
        b.ns = (unsigned)MIN(desc.maxSamplerStateBindCount, (NSUInteger)MAXS);
        if (desc.maxBufferBindCount > MAXB || desc.maxTextureBindCount > MAXT || desc.maxSamplerStateBindCount > MAXS)
            LOG("argument table asks for %lu/%lu/%lu bindings, Metal 3 has %d/%d/%d", (unsigned long)desc.maxBufferBindCount, (unsigned long)desc.maxTextureBindCount, (unsigned long)desc.maxSamplerStateBindCount, MAXB, MAXT, MAXS);
    }
    return self;
}
- (id<MTLDevice>)device { return dev; }
- (NSString *)label { return name; }
- (void)setAddress:(MTLGPUAddress)a atIndex:(NSUInteger)i { if (i < b.nb) { b.buffer[i] = a; b.stride[i] = 0; } else unsupported("buffer index beyond the table"); }
- (void)setAddress:(MTLGPUAddress)a attributeStride:(NSUInteger)s atIndex:(NSUInteger)i { [self setAddress:a atIndex:i]; if (i < b.nb) b.stride[i] = (uint32_t)s; }
- (void)setResource:(MTLResourceID)r atBufferIndex:(NSUInteger)i { if (i < b.nb) b.buffer[i] = r._impl; }
- (void)setTexture:(MTLResourceID)r atIndex:(NSUInteger)i { if (i < b.nt) b.texture[i] = r._impl; else unsupported("texture index beyond the table"); }
- (void)setSamplerState:(MTLResourceID)r atIndex:(NSUInteger)i { if (i < b.ns) b.sampler[i] = r._impl; else unsupported("sampler index beyond the table"); }
@end

// the buffer behind a table slot: a buffer holding the address, or an object that was given an id
static id<MTLBuffer> slotBuffer(uint64_t a, NSUInteger *off, id *other) {
    id<MTLBuffer> b = bufferAt(a, off);
    if (b) return b;
    id o = objectFor(a); *off = 0;
    if ([o conformsToProtocol:@protocol(MTLBuffer)]) return o;
    *other = o; return nil;
}
static char tensorData;   // on the buffer that describes a tensor: the one with its data
static void apply(const Bindings &t, id<MTLComputeCommandEncoder> e) {
    for (unsigned i = 0; i < t.nb; i++) {
        if (!t.buffer[i]) continue;
        NSUInteger off = 0; id<MTLBuffer> b = bufferAt(t.buffer[i], &off);
        if (b) { [e setBuffer:b offset:off atIndex:i]; id<MTLBuffer> d = objc_getAssociatedObject(b, &tensorData); if (d) [e useResource:d usage:MTLResourceUsageRead | MTLResourceUsageWrite]; continue; }
        id o = objectFor(t.buffer[i]);
        if ([o conformsToProtocol:@protocol(MTLAccelerationStructure)]) [e setAccelerationStructure:o atBufferIndex:i];
        else if ([o conformsToProtocol:@protocol(MTLBuffer)]) [e setBuffer:o offset:0 atIndex:i];
        else fprintf(stderr, "wexmetal4: buffer slot %u: no buffer holds address 0x%llx (not created in this process, or already freed)\n", i, t.buffer[i]);
    }
    for (unsigned i = 0; i < t.nt; i++) if (t.texture[i]) {
        id<MTLTexture> x = objectFor(t.texture[i]);
        if (x) [e setTexture:x atIndex:i]; else fprintf(stderr, "wexmetal4: texture slot %u: unknown id 0x%llx\n", i, t.texture[i]);
    }
    for (unsigned i = 0; i < t.ns; i++) if (t.sampler[i]) {
        id<MTLSamplerState> x = objectFor(t.sampler[i]);
        if (x) [e setSamplerState:x atIndex:i]; else fprintf(stderr, "wexmetal4: sampler slot %u: unknown id 0x%llx\n", i, t.sampler[i]);
    }
}

// ---- acceleration structures: the Metal 4 descriptors become Metal 3 ones, built at replay ------------------------------------
static id<MTLBuffer> rbuf(MTL4BufferRange r, NSUInteger *off) { *off = 0; return r.bufferAddress ? bufferAt(r.bufferAddress, off) : nil; }
static void commonGeometry(MTLAccelerationStructureGeometryDescriptor *g, MTL4AccelerationStructureGeometryDescriptor *s) {
    g.intersectionFunctionTableOffset = s.intersectionFunctionTableOffset; g.opaque = s.opaque;
    g.allowDuplicateIntersectionFunctionInvocation = s.allowDuplicateIntersectionFunctionInvocation;
    if (s.label) g.label = s.label;
    NSUInteger off = 0; id<MTLBuffer> pb = rbuf(s.primitiveDataBuffer, &off);
    g.primitiveDataBuffer = pb; g.primitiveDataBufferOffset = off; g.primitiveDataStride = s.primitiveDataStride; g.primitiveDataElementSize = s.primitiveDataElementSize;
}
// the Metal 4 motion descriptors point at a table of ranges, one per keyframe
static NSArray<MTLMotionKeyframeData *> *keyframes(MTL4BufferRange table, NSUInteger n, BOOL fill) {   // a size query needs only the count
    NSUInteger off = 0; id<MTLBuffer> t = rbuf(table, &off);
    const MTL4BufferRange *r = t && t.storageMode != MTLStorageModePrivate ? (const MTL4BufferRange *)((const char *)t.contents + off) : NULL;
    if (!r && fill) unsupported("motion keyframe table the CPU cannot read");
    NSMutableArray *list = [NSMutableArray new];
    for (NSUInteger i = 0; i < n; i++) {
        MTLMotionKeyframeData *k = [MTLMotionKeyframeData data];
        if (r) { NSUInteger o = 0; k.buffer = rbuf(r[i], &o); k.offset = o; }
        [list addObject:k];
    }
    return list;
}
#define TRIANGLES(o, t) o.vertexFormat = t.vertexFormat; o.vertexStride = t.vertexStride; o.indexBuffer = rbuf(t.indexBuffer, &off); o.indexBufferOffset = off; \
    o.indexType = t.indexType; o.triangleCount = t.triangleCount; o.transformationMatrixBuffer = rbuf(t.transformationMatrixBuffer, &off); \
    o.transformationMatrixBufferOffset = off; o.transformationMatrixLayout = t.transformationMatrixLayout
#define CURVES(o, t) o.controlPointCount = t.controlPointCount; o.controlPointStride = t.controlPointStride; o.controlPointFormat = t.controlPointFormat; \
    o.radiusFormat = t.radiusFormat; o.radiusStride = t.radiusStride; o.indexBuffer = rbuf(t.indexBuffer, &off); o.indexBufferOffset = off; o.indexType = t.indexType; \
    o.segmentCount = t.segmentCount; o.segmentControlPointCount = t.segmentControlPointCount; o.curveType = t.curveType; o.curveBasis = t.curveBasis; o.curveEndCaps = t.curveEndCaps
// Instance descriptors and their count are read by the CPU: first everything before must have run, and private buffers
// are copied out. The descriptor is rewritten to point at the copies; an indirect count becomes the number it holds.
static MTL4AccelerationStructureDescriptor *fetched(WexM4Run *r, id<MTLDevice> dev, MTL4AccelerationStructureDescriptor *d, NSMutableArray *keep) {
    BOOL indirect = [d isKindOfClass:[MTL4IndirectInstanceAccelerationStructureDescriptor class]];
    BOOL moving = [d isKindOfClass:[MTL4PrimitiveAccelerationStructureDescriptor class]] && [(MTL4PrimitiveAccelerationStructureDescriptor *)d motionKeyframeCount] > 1;
    if (!moving && !indirect && ![d isKindOfClass:[MTL4InstanceAccelerationStructureDescriptor class]]) return d;
    [r sync];
    MTL4BufferRange (^readable)(MTL4BufferRange, NSUInteger) = ^MTL4BufferRange(MTL4BufferRange x, NSUInteger n) {
        NSUInteger off = 0; id<MTLBuffer> b = rbuf(x, &off);
        if (!b || b.storageMode != MTLStorageModePrivate) return x;
        n = MIN(n, b.length - off);
        id<MTLBuffer> copy = [dev newBufferWithLength:MAX(n, 4) options:MTLResourceStorageModeShared]; [keep addObject:copy];
        if (n) { [[r blit] copyFromBuffer:b sourceOffset:off toBuffer:copy destinationOffset:0 size:n]; [r sync]; }   // a copy of nothing faults
        return MTL4BufferRangeMake(copy.gpuAddress, copy.length);
    };
    if (moving) {   // the tables of keyframe ranges
        MTL4PrimitiveAccelerationStructureDescriptor *p = [(MTL4PrimitiveAccelerationStructureDescriptor *)d copy];
        NSUInteger table = p.motionKeyframeCount * sizeof(MTL4BufferRange); NSMutableArray *list = [NSMutableArray new];
        for (MTL4AccelerationStructureGeometryDescriptor *g in p.geometryDescriptors) {
            id c = [g copy];
            if ([c isKindOfClass:[MTL4AccelerationStructureMotionTriangleGeometryDescriptor class]]) { MTL4AccelerationStructureMotionTriangleGeometryDescriptor *x = c; x.vertexBuffers = readable(x.vertexBuffers, table); }
            if ([c isKindOfClass:[MTL4AccelerationStructureMotionBoundingBoxGeometryDescriptor class]]) { MTL4AccelerationStructureMotionBoundingBoxGeometryDescriptor *x = c; x.boundingBoxBuffers = readable(x.boundingBoxBuffers, table); }
            if ([c isKindOfClass:[MTL4AccelerationStructureMotionCurveGeometryDescriptor class]]) { MTL4AccelerationStructureMotionCurveGeometryDescriptor *x = c; x.controlPointBuffers = readable(x.controlPointBuffers, table); x.radiusBuffers = readable(x.radiusBuffers, table); }
            [list addObject:c];
        }
        p.geometryDescriptors = list;
        return p;
    }
    MTL4InstanceAccelerationStructureDescriptor *m;
    if (indirect) {
        MTL4IndirectInstanceAccelerationStructureDescriptor *s = (id)d;
        m = [MTL4InstanceAccelerationStructureDescriptor new]; m.usage = s.usage;
        m.instanceDescriptorBuffer = s.instanceDescriptorBuffer; m.instanceDescriptorStride = s.instanceDescriptorStride; m.instanceDescriptorType = s.instanceDescriptorType;
        m.motionTransformBuffer = s.motionTransformBuffer; m.motionTransformCount = s.maxMotionTransformCount; m.instanceTransformationMatrixLayout = s.instanceTransformationMatrixLayout;
        m.motionTransformType = s.motionTransformType; m.motionTransformStride = s.motionTransformStride;
        NSUInteger off = 0; id<MTLBuffer> c = rbuf(readable(s.instanceCountBuffer, 4), &off);
        m.instanceCount = c ? MIN(*(const uint32_t *)((const char *)c.contents + off), s.maxInstanceCount) : 0;
    } else m = [(MTL4InstanceAccelerationStructureDescriptor *)d copy];
    NSUInteger stride = m.instanceDescriptorStride ?: (m.instanceDescriptorType == MTLAccelerationStructureInstanceDescriptorTypeIndirectMotion
        ? sizeof(MTLIndirectAccelerationStructureMotionInstanceDescriptor) : sizeof(MTLIndirectAccelerationStructureInstanceDescriptor));
    m.instanceDescriptorBuffer = readable(m.instanceDescriptorBuffer, m.instanceCount * stride);
    return m;
}
// fill = also read the instance buffer (needs the contents): sizes are asked without it
static MTLAccelerationStructureDescriptor *convertAS(id<MTLDevice> dev, MTL4AccelerationStructureDescriptor *d, BOOL fill, id<MTLBuffer> *keep) {
    if ([d isKindOfClass:[MTL4PrimitiveAccelerationStructureDescriptor class]]) {
        MTL4PrimitiveAccelerationStructureDescriptor *s = (id)d;
        MTLPrimitiveAccelerationStructureDescriptor *m = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
        NSMutableArray *list = [NSMutableArray new];
        NSUInteger frames = MAX(s.motionKeyframeCount, 1);
        if (frames > 1) { m.motionKeyframeCount = frames; m.motionStartTime = s.motionStartTime; m.motionEndTime = s.motionEndTime; m.motionStartBorderMode = s.motionStartBorderMode; m.motionEndBorderMode = s.motionEndBorderMode; }
        for (MTL4AccelerationStructureGeometryDescriptor *g in s.geometryDescriptors) {
            NSUInteger off = 0;
            if ([g isKindOfClass:[MTL4AccelerationStructureTriangleGeometryDescriptor class]]) {
                MTL4AccelerationStructureTriangleGeometryDescriptor *t = (id)g; MTLAccelerationStructureTriangleGeometryDescriptor *o = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
                commonGeometry(o, g);
                o.vertexBuffer = rbuf(t.vertexBuffer, &off); o.vertexBufferOffset = off; o.vertexFormat = t.vertexFormat; o.vertexStride = t.vertexStride;
                o.indexBuffer = rbuf(t.indexBuffer, &off); o.indexBufferOffset = off; o.indexType = t.indexType; o.triangleCount = t.triangleCount;
                o.transformationMatrixBuffer = rbuf(t.transformationMatrixBuffer, &off); o.transformationMatrixBufferOffset = off; o.transformationMatrixLayout = t.transformationMatrixLayout;
                [list addObject:o];
            } else if ([g isKindOfClass:[MTL4AccelerationStructureBoundingBoxGeometryDescriptor class]]) {
                MTL4AccelerationStructureBoundingBoxGeometryDescriptor *t = (id)g; MTLAccelerationStructureBoundingBoxGeometryDescriptor *o = [MTLAccelerationStructureBoundingBoxGeometryDescriptor descriptor];
                commonGeometry(o, g);
                o.boundingBoxBuffer = rbuf(t.boundingBoxBuffer, &off); o.boundingBoxBufferOffset = off; o.boundingBoxStride = t.boundingBoxStride; o.boundingBoxCount = t.boundingBoxCount;
                [list addObject:o];
            } else if ([g isKindOfClass:[MTL4AccelerationStructureMotionTriangleGeometryDescriptor class]]) {
                MTL4AccelerationStructureMotionTriangleGeometryDescriptor *t = (id)g; MTLAccelerationStructureMotionTriangleGeometryDescriptor *o = [MTLAccelerationStructureMotionTriangleGeometryDescriptor descriptor];
                commonGeometry(o, g); o.vertexBuffers = keyframes(t.vertexBuffers, frames, fill); TRIANGLES(o, t);
                [list addObject:o];
            } else if ([g isKindOfClass:[MTL4AccelerationStructureMotionBoundingBoxGeometryDescriptor class]]) {
                MTL4AccelerationStructureMotionBoundingBoxGeometryDescriptor *t = (id)g; MTLAccelerationStructureMotionBoundingBoxGeometryDescriptor *o = [MTLAccelerationStructureMotionBoundingBoxGeometryDescriptor descriptor];
                commonGeometry(o, g); o.boundingBoxBuffers = keyframes(t.boundingBoxBuffers, frames, fill); o.boundingBoxStride = t.boundingBoxStride; o.boundingBoxCount = t.boundingBoxCount;
                [list addObject:o];
            } else if ([g isKindOfClass:[MTL4AccelerationStructureCurveGeometryDescriptor class]]) {
                MTL4AccelerationStructureCurveGeometryDescriptor *t = (id)g; MTLAccelerationStructureCurveGeometryDescriptor *o = [MTLAccelerationStructureCurveGeometryDescriptor descriptor];
                commonGeometry(o, g); CURVES(o, t);
                o.controlPointBuffer = rbuf(t.controlPointBuffer, &off); o.controlPointBufferOffset = off; o.radiusBuffer = rbuf(t.radiusBuffer, &off); o.radiusBufferOffset = off;
                [list addObject:o];
            } else if ([g isKindOfClass:[MTL4AccelerationStructureMotionCurveGeometryDescriptor class]]) {
                MTL4AccelerationStructureMotionCurveGeometryDescriptor *t = (id)g; MTLAccelerationStructureMotionCurveGeometryDescriptor *o = [MTLAccelerationStructureMotionCurveGeometryDescriptor descriptor];
                commonGeometry(o, g); CURVES(o, t);
                o.controlPointBuffers = keyframes(t.controlPointBuffers, frames, fill); o.radiusBuffers = keyframes(t.radiusBuffers, frames, fill);
                [list addObject:o];
            } else { unsupported("this kind of geometry"); return nil; }
        }
        m.geometryDescriptors = list; m.usage = d.usage;
        return m;
    }
    if ([d isKindOfClass:[MTL4InstanceAccelerationStructureDescriptor class]]) {
        MTL4InstanceAccelerationStructureDescriptor *s = (id)d;
        BOOL moving = s.instanceDescriptorType == MTLAccelerationStructureInstanceDescriptorTypeIndirectMotion;
        if (!moving && s.instanceDescriptorType != MTLAccelerationStructureInstanceDescriptorTypeIndirect) { unsupported("instance descriptor types other than indirect"); return nil; }
        MTLInstanceAccelerationStructureDescriptor *m = [MTLInstanceAccelerationStructureDescriptor descriptor];
        m.instanceCount = s.instanceCount; m.usage = d.usage; m.instanceTransformationMatrixLayout = s.instanceTransformationMatrixLayout;
        m.instanceDescriptorType = MTLAccelerationStructureInstanceDescriptorTypeUserID;
        m.instanceDescriptorStride = sizeof(MTLAccelerationStructureUserIDInstanceDescriptor);
        if (moving) {
            NSUInteger toff = 0; m.instanceDescriptorType = MTLAccelerationStructureInstanceDescriptorTypeMotion; m.instanceDescriptorStride = sizeof(MTLAccelerationStructureMotionInstanceDescriptor);
            m.motionTransformBuffer = rbuf(s.motionTransformBuffer, &toff); m.motionTransformBufferOffset = toff; m.motionTransformCount = s.motionTransformCount;
            m.motionTransformType = s.motionTransformType; if (s.motionTransformStride) m.motionTransformStride = s.motionTransformStride;
        }
        if (!fill) return m;
        NSUInteger off = 0; id<MTLBuffer> src = rbuf(s.instanceDescriptorBuffer, &off);
        if (!src || src.storageMode == MTLStorageModePrivate) { unsupported("instance buffer the CPU cannot read"); return nil; }
        NSUInteger stride = s.instanceDescriptorStride ?: (moving ? sizeof(MTLIndirectAccelerationStructureMotionInstanceDescriptor) : sizeof(MTLIndirectAccelerationStructureInstanceDescriptor));
        id<MTLBuffer> out = [dev newBufferWithLength:MAX(s.instanceCount, 1) * m.instanceDescriptorStride options:MTLResourceStorageModeShared];
        NSMutableArray *list = [NSMutableArray new];
        // the structure an id stands for becomes an index into the list
        uint32_t (^index)(NSUInteger, uint64_t) = ^uint32_t(NSUInteger i, uint64_t id_) {
            id as = objectFor(id_);
            if (!as) { fprintf(stderr, "wexmetal4: instance %lu: unknown acceleration structure id 0x%llx\n", (unsigned long)i, id_); return 0; }
            NSUInteger k = [list indexOfObjectIdenticalTo:as];
            if (k == NSNotFound) { [list addObject:as]; k = list.count - 1; }
            return (uint32_t)k;
        };
        for (NSUInteger i = 0; i < s.instanceCount; i++) {
            if (moving) {
                const MTLIndirectAccelerationStructureMotionInstanceDescriptor *in = (const MTLIndirectAccelerationStructureMotionInstanceDescriptor *)((const char *)src.contents + off + i * stride);
                MTLAccelerationStructureMotionInstanceDescriptor *o = (MTLAccelerationStructureMotionInstanceDescriptor *)out.contents + i;
                memset(o, 0, sizeof *o);
                o->options = in->options; o->mask = in->mask; o->intersectionFunctionTableOffset = in->intersectionFunctionTableOffset; o->userID = in->userID;
                o->motionTransformsStartIndex = in->motionTransformsStartIndex; o->motionTransformsCount = in->motionTransformsCount;
                o->motionStartBorderMode = in->motionStartBorderMode; o->motionEndBorderMode = in->motionEndBorderMode;
                o->motionStartTime = in->motionStartTime; o->motionEndTime = in->motionEndTime;
                o->accelerationStructureIndex = index(i, in->accelerationStructureID._impl);
                continue;
            }
            const MTLIndirectAccelerationStructureInstanceDescriptor *in = (const MTLIndirectAccelerationStructureInstanceDescriptor *)((const char *)src.contents + off + i * stride);
            MTLAccelerationStructureUserIDInstanceDescriptor *o = (MTLAccelerationStructureUserIDInstanceDescriptor *)out.contents + i;
            memset(o, 0, sizeof *o);
            o->transformationMatrix = in->transformationMatrix; o->options = in->options; o->mask = in->mask;
            o->intersectionFunctionTableOffset = in->intersectionFunctionTableOffset; o->userID = in->userID;
            o->accelerationStructureIndex = index(i, in->accelerationStructureID._impl);
        }
        m.instanceDescriptorBuffer = out; m.instancedAccelerationStructures = list;
        if (keep) *keep = out;
        return m;
    }
    if ([d isKindOfClass:[MTL4IndirectInstanceAccelerationStructureDescriptor class]]) {   // sizes: for as many as it may hold
        MTL4IndirectInstanceAccelerationStructureDescriptor *s = (id)d; MTL4InstanceAccelerationStructureDescriptor *m = [MTL4InstanceAccelerationStructureDescriptor new];
        m.usage = s.usage; m.instanceCount = s.maxInstanceCount; m.instanceDescriptorType = s.instanceDescriptorType; m.motionTransformBuffer = s.motionTransformBuffer;
        m.motionTransformCount = s.maxMotionTransformCount; m.motionTransformType = s.motionTransformType; m.motionTransformStride = s.motionTransformStride;
        return convertAS(dev, m, NO, keep);
    }
    unsupported("other acceleration structure descriptors"); return nil;
}

// ---- tile functions as compute kernels ---------------------------------------------------------------------------------------
// Handled: a kernel whose imageblock (implicit layout) struct has float or half members tied to colour attachments. The source of
// the library is rewritten: the kernel becomes a plain function that gets a pixel loaded from and stored to the attachments, and
// a new kernel of the same name runs it once per pixel. Tile memory the function shares between threads is not handled.
static NSArray<NSString *> *splitTop(NSString *s) {
    NSMutableArray *out = [NSMutableArray new]; int depth = 0; NSUInteger start = 0;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '<' || c == '(' || c == '[') depth++; else if (c == '>' || c == ')' || c == ']') depth--;
        else if (c == ',' && depth == 0) { [out addObject:[s substringWithRange:NSMakeRange(start, i - start)]]; start = i + 1; }
    }
    [out addObject:[s substringFromIndex:start]];
    return out;
}
static NSString *trim(NSString *s) { return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]; }
static NSString *tileToCompute(NSString *src, NSString *name, NSMutableArray<NSNumber *> *colors, NSString **err) {
    NSString *s = [src stringByReplacingOccurrencesOfString:@"threadgroup_imageblock" withString:@"thread"];
    NSRegularExpression *kr = [NSRegularExpression regularExpressionWithPattern:[NSString stringWithFormat:@"\\bkernel\\s+void\\s+%@\\s*\\(", name] options:0 error:nil];
    NSTextCheckingResult *m = [kr firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
    if (!m) { *err = @"the tile kernel is not in the library source"; return nil; }
    NSUInteger head = m.range.location, open = NSMaxRange(m.range) - 1, close = NSNotFound; int depth = 0;
    for (NSUInteger i = open; i < s.length; i++) { unichar c = [s characterAtIndex:i]; if (c == '(') depth++; else if (c == ')' && --depth == 0) { close = i; break; } }
    if (close == NSNotFound) { *err = @"unbalanced parameter list"; return nil; }
    NSArray<NSString *> *parts = splitTop([s substringWithRange:NSMakeRange(open + 1, close - open - 1)]);
    NSRegularExpression *ibr = [NSRegularExpression regularExpressionWithPattern:@"^\\s*imageblock\\s*<\\s*(\\w+)\\s*,\\s*imageblock_layout_implicit\\s*>\\s*(\\w+)\\s*(\\[\\[.*\\]\\])?\\s*$" options:NSRegularExpressionDotMatchesLineSeparators error:nil];
    NSString *structName = nil, *ibName = nil; NSMutableArray *plain = [NSMutableArray new], *kernelParams = [NSMutableArray new], *calls = [NSMutableArray new];
    NSRegularExpression *nr = [NSRegularExpression regularExpressionWithPattern:@"(\\w+)\\s*$" options:0 error:nil];
    for (NSString *part in parts) {
        NSTextCheckingResult *im = [ibr firstMatchInString:part options:0 range:NSMakeRange(0, part.length)];
        if (im) { structName = [part substringWithRange:[im rangeAtIndex:1]]; ibName = [part substringWithRange:[im rangeAtIndex:2]]; [calls addObject:@"wexm4_ib"]; [plain addObject:[NSString stringWithFormat:@"thread wexm4_ib_%@ &%@", structName, ibName]]; continue; }
        NSRange at = [part rangeOfString:@"[["]; NSString *decl = trim(at.location == NSNotFound ? part : [part substringToIndex:at.location]);
        NSTextCheckingResult *nm = [nr firstMatchInString:decl options:0 range:NSMakeRange(0, decl.length)];
        if (!nm) { *err = @"cannot read a parameter"; return nil; }
        [plain addObject:decl]; [kernelParams addObject:trim(part)]; [calls addObject:[decl substringWithRange:[nm rangeAtIndex:1]]];
    }
    if (!structName) { *err = @"the kernel has no imageblock<..., imageblock_layout_implicit> parameter (other tile layouts are not handled)"; return nil; }
    NSRegularExpression *sr = [NSRegularExpression regularExpressionWithPattern:[NSString stringWithFormat:@"struct\\s+%@\\s*\\{([^}]*)\\}", structName] options:0 error:nil];
    NSTextCheckingResult *sm = [sr firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
    if (!sm) { *err = @"the imageblock struct is not in the library source"; return nil; }
    NSString *body = [s substringWithRange:[sm rangeAtIndex:1]];
    NSRegularExpression *fr = [NSRegularExpression regularExpressionWithPattern:@"(\\w+)\\s+(\\w+)\\s*\\[\\[\\s*color\\(\\s*(\\d+)\\s*\\)[^\\]]*\\]\\]\\s*;" options:0 error:nil];
    NSMutableString *load = [NSMutableString new], *store = [NSMutableString new], *members = [NSMutableString new], *ctorP = [NSMutableString new], *ctorI = [NSMutableString new], *kparams = [NSMutableString new], *kargs = [NSMutableString new];
    for (NSTextCheckingResult *f in [fr matchesInString:body options:0 range:NSMakeRange(0, body.length)]) {
        NSString *type = [body substringWithRange:[f rangeAtIndex:1]], *field = [body substringWithRange:[f rangeAtIndex:2]]; int idx = [[body substringWithRange:[f rangeAtIndex:3]] intValue];
        NSString *el = ([type hasPrefix:@"float"] || [type hasPrefix:@"half"]) ? @"float" : ([type hasPrefix:@"uint"] || [type hasPrefix:@"ushort"] || [type hasPrefix:@"uchar"]) ? @"uint" : ([type hasPrefix:@"int"] || [type hasPrefix:@"short"] || [type hasPrefix:@"char"]) ? @"int" : nil;
        if (!el) { *err = [NSString stringWithFormat:@"imageblock member type %@ (not a float, half or integer type)", type]; return nil; }
        int n = [type hasSuffix:@"4"] ? 4 : [type hasSuffix:@"3"] ? 3 : [type hasSuffix:@"2"] ? 2 : 1;
        [colors addObject:@(idx)];
        [members appendFormat:@"  texture2d<%@, access::read_write> t%d;\n", el, idx];
        [ctorP appendFormat:@"%@texture2d<%@, access::read_write> a%d", ctorP.length ? @", " : @"", el, idx]; [ctorI appendFormat:@"%@t%d(a%d)", ctorI.length ? @", " : @"", idx, idx];
        [kparams appendFormat:@", texture2d<%@, access::read_write> wexm4_c%d [[texture(%d)]]", el, idx, 16 + idx]; [kargs appendFormat:@"%@wexm4_c%d", kargs.length ? @", " : @"", idx];
        NSString *comp = n == 1 ? @".x" : n == 2 ? @".xy" : n == 3 ? @".xyz" : @"";
        [load appendFormat:@"    cur.%@ = %@(t%d.read(at)%@);\n", field, type, idx, comp];
        NSString *w = n == 1 ? [NSString stringWithFormat:@"%1$@4(%1$@(cur.%2$@), 0, 0, 0)", el, field] : n == 2 ? [NSString stringWithFormat:@"%1$@4(%1$@2(cur.%2$@), 0, 0)", el, field] : n == 3 ? [NSString stringWithFormat:@"%1$@4(%1$@3(cur.%2$@), 1)", el, field] : [NSString stringWithFormat:@"%1$@4(cur.%2$@)", el, field];
        [store appendFormat:@"    t%d.write(%@, at);\n", idx, w];
    }
    if (!colors.count) { *err = @"the imageblock struct has no members tied to colour attachments"; return nil; }
    NSString *ib = [NSString stringWithFormat:
        @"struct wexm4_ib_%1$@ {\n%2$@  uint2 origin; uint2 at; bool loaded; %1$@ cur;\n"
        "  wexm4_ib_%1$@(%3$@, uint2 o) : %4$@, origin(o), at(o), loaded(false) {}\n"
        "  void fetch() thread {\n%5$@  }\n  void put() thread {\n%6$@  }\n"
        "  thread %1$@ *data(ushort2 c) thread { uint2 q = origin + uint2(c); if (loaded && any(q != at)) put(); if (!loaded || any(q != at)) { at = q; fetch(); loaded = true; } return &cur; }\n"
        "  void flush() thread { if (loaded) put(); loaded = false; }\n};\n",
        structName, members, ctorP, ctorI, load, store];
    // the kernel's other parameters, with the attributes they had; the attachments and the position of the group are added
    NSMutableString *kp = [NSMutableString new]; for (NSString *k in kernelParams) [kp appendFormat:@"%@%@", kp.length ? @", " : @"", k];
    NSMutableString *kernel = [NSMutableString stringWithFormat:@"\nkernel void %@(%@%@, uint2 wexm4_tg [[threadgroup_position_in_grid]], constant uint2 &wexm4_ts [[buffer(30)]]) {\n  wexm4_ib_%@ wexm4_ib(%@, wexm4_tg * wexm4_ts);\n  wexm4_user_%@(%@);\n  wexm4_ib.flush();\n}\n",
        name, kp, kparams, structName, kargs, name, [calls componentsJoinedByString:@", "]];
    if (!kp.length) [kernel replaceOccurrencesOfString:@"(, " withString:@"(" options:0 range:NSMakeRange(0, kernel.length)];
    NSMutableString *out = [NSMutableString stringWithString:[s substringToIndex:head]];
    [out appendString:ib]; [out appendFormat:@"void wexm4_user_%@(%@)", name, [plain componentsJoinedByString:@", "]];
    [out appendString:[s substringFromIndex:close + 1]]; [out appendString:kernel];
    return out;
}

// dispatchThreadsPerTile: end the render pass (the attachments are stored), run the kernel over them, start the pass again
// loading what is there, and put back what was set (viewport, scissor, states) since the pass began
static void runTile(WexM4Run *r, WexM4TilePipeline *tp, MTLSize threads, const Bindings *tb, NSDictionary<NSNumber *, NSNumber *> *memory) {
    MTLRenderPassDescriptor *pd = r->pass;
    if (!pd) return;
    [r endRender];
    id<MTLCommandBuffer> cb = r->cb; NSMutableArray<id<MTLTexture>> *work = [NSMutableArray new], *real = [NSMutableArray new];
    for (NSNumber *n in tp->colors) {
        id<MTLTexture> x = pd.colorAttachments[n.integerValue].texture;
        if (!x) { fprintf(stderr, "wexmetal4: tile function wants colour attachment %ld, the pass has none\n", (long)n.integerValue); work = nil; break; }
        if (x.sampleCount > 1) { unsupported("tile function over a multisampled attachment"); work = nil; break; }
        id<MTLTexture> w = x;
        if (!(x.usage & MTLTextureUsageShaderWrite) || !(x.usage & MTLTextureUsageShaderRead)) {
            MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:x.pixelFormat width:x.width height:x.height mipmapped:NO];
            d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite; d.storageMode = MTLStorageModePrivate; w = [tp->dev newTextureWithDescriptor:d];
            [[r blit] copyFromTexture:x toTexture:w];
        }
        [work addObject:w]; [real addObject:x];
    }
    if (!work) { [r resume]; return; }
    id<MTLComputeCommandEncoder> e = [r compute];
    [e setComputePipelineState:tp->pso];
    if (tb) apply(*tb, e);
    uint32_t size[2] = {(uint32_t)threads.width, (uint32_t)threads.height}; [e setBytes:size length:sizeof size atIndex:30];
    for (NSUInteger i = 0; i < work.count; i++) [e setTexture:work[i] atIndex:16 + tp->colors[i].integerValue];
    for (NSNumber *k in memory) [e setThreadgroupMemoryLength:memory[k].unsignedIntegerValue atIndex:k.unsignedIntegerValue];
    // the tiles cover the render target
    id<MTLTexture> any = real.firstObject ?: pd.depthAttachment.texture ?: pd.stencilAttachment.texture;
    for (int i = 0; !any && i < 8; i++) any = pd.colorAttachments[i].texture;
    [e dispatchThreads:MTLSizeMake(pd.renderTargetWidth ?: any.width, pd.renderTargetHeight ?: any.height, 1) threadsPerThreadgroup:threads];
    [r endCompute];
    for (NSUInteger i = 0; i < work.count; i++) if (work[i] != real[i]) [[r blit] copyFromTexture:work[i] toTexture:real[i]];
    [r endBlit];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> c) { (void)work; }];
    [r resume];
}

@class WexM4Buffer, WexM4Render;
static id makeRender(WexM4Buffer *buffer, MTL4RenderPassDescriptor *pass);   // defined with the render encoder
static id makeML(WexM4Buffer *buffer);                                        // defined after the tensors
static id mlPipeline(id<MTLDevice> dev, MTL4MachineLearningPipelineDescriptor *d, NSError **e);
@interface WexM4Encoder : NSObject <MTL4ComputeCommandEncoder> {
    WexM4Buffer *owner; BOOL ended;
    id<MTLComputePipelineState> pipeline; WexM4Table *table; NSUInteger memory[16];
}
@property (copy) NSString *label;
- (instancetype)initOn:(WexM4Buffer *)o;
@end

@interface WexM4Buffer : NSObject <MTL4CommandBuffer> {
    @public id<MTLDevice> dev; NSMutableArray<Op> *ops; NSMutableArray<id<MTLResidencySet>> *sets; BOOL open; NSString *name;
}
@property (copy) NSString *label;
- (void)record:(Op)op;
@end
@implementation WexM4Buffer
@synthesize label;
- (instancetype)initOn:(id<MTLDevice>)d { if ((self = [super init])) { dev = d; ops = [NSMutableArray new]; sets = [NSMutableArray new]; } return self; }
- (id<MTLDevice>)device { return dev; }
- (void)record:(Op)op { [ops addObject:[op copy]]; }
- (void)beginCommandBufferWithAllocator:(id<MTL4CommandAllocator>)a { [ops removeAllObjects]; [sets removeAllObjects]; open = YES; }
- (void)beginCommandBufferWithAllocator:(id<MTL4CommandAllocator>)a options:(MTL4CommandBufferOptions *)o { [self beginCommandBufferWithAllocator:a]; }
- (void)endCommandBuffer { open = NO; }
- (id<MTL4ComputeCommandEncoder>)computeCommandEncoder { LOG("computeCommandEncoder"); return [[WexM4Encoder alloc] initOn:self]; }
- (id<MTL4RenderCommandEncoder>)renderCommandEncoderWithDescriptor:(MTL4RenderPassDescriptor *)d { return makeRender(self, d); }
- (id<MTL4RenderCommandEncoder>)renderCommandEncoderWithDescriptor:(MTL4RenderPassDescriptor *)d options:(MTL4RenderEncoderOptions)o { return makeRender(self, d); }
- (id<MTL4MachineLearningCommandEncoder>)machineLearningCommandEncoder { LOG("machineLearningCommandEncoder"); return makeML(self); }
- (void)useResidencySet:(id<MTLResidencySet>)s { if (s && ![sets containsObject:s]) [sets addObject:s]; }
- (void)useResidencySets:(const id<MTLResidencySet> __unsafe_unretained [])s count:(NSUInteger)n { for (NSUInteger i = 0; i < n; i++) [self useResidencySet:s[i]]; }
- (void)pushDebugGroup:(NSString *)s { [self record:^(WexM4Run *r) { [r->cb pushDebugGroup:s]; }]; }
- (void)popDebugGroup { [self record:^(WexM4Run *r) { [r->cb popDebugGroup]; }]; }
- (void)writeTimestampIntoHeap:(id<MTL4CounterHeap>)h atIndex:(NSUInteger)i { [self record:^(WexM4Run *r) { stampOp(r, h, i); }]; }
- (void)resolveCounterHeap:(id<MTL4CounterHeap>)h withRange:(NSRange)range intoBuffer:(MTL4BufferRange)b waitFence:(id<MTLFence>)w updateFence:(id<MTLFence>)u {
    NSUInteger off = 0; id<MTLBuffer> buf = rbuf(b, &off);
    [self record:^(WexM4Run *r) { resolveOp(r, (WexM4Heap *)h, range, buf, off); }];
}
@end

@implementation WexM4Encoder
@synthesize label;
- (instancetype)initOn:(WexM4Buffer *)o { if ((self = [super init])) { owner = o; memset(memory, 0, sizeof memory); } return self; }
- (id<MTL4CommandBuffer>)commandBuffer { return owner; }
- (void)op:(Op)o { [owner record:o]; }
- (void)barrierAfterQueueStages:(MTLStages)a beforeStages:(MTLStages)b visibilityOptions:(MTL4VisibilityOptions)v {}
- (void)barrierAfterStages:(MTLStages)a beforeQueueStages:(MTLStages)b visibilityOptions:(MTL4VisibilityOptions)v {}
- (void)barrierAfterEncoderStages:(MTLStages)a beforeEncoderStages:(MTLStages)b visibilityOptions:(MTL4VisibilityOptions)v {}
- (void)updateFence:(id<MTLFence>)f afterEncoderStages:(MTLStages)s { [self op:^(WexM4Run *r) { [[r compute] updateFence:f]; }]; }
- (void)waitForFence:(id<MTLFence>)f beforeEncoderStages:(MTLStages)s { [self op:^(WexM4Run *r) { [[r compute] waitForFence:f]; }]; }
- (void)insertDebugSignpost:(NSString *)s { [self op:^(WexM4Run *r) { [[r compute] insertDebugSignpost:s]; }]; }
- (void)pushDebugGroup:(NSString *)s { [self op:^(WexM4Run *r) { [[r compute] pushDebugGroup:s]; }]; }
- (void)popDebugGroup { [self op:^(WexM4Run *r) { [[r compute] popDebugGroup]; }]; }
- (void)endEncoding { if (!ended) { ended = YES; [self op:^(WexM4Run *r) { [r end]; }]; } }

- (void)setComputePipelineState:(id<MTLComputePipelineState>)s { pipeline = s; }
- (void)setArgumentTable:(id<MTL4ArgumentTable>)t { table = (WexM4Table *)t; }
- (void)setThreadgroupMemoryLength:(NSUInteger)l atIndex:(NSUInteger)i { if (i < 16) memory[i] = l; }
- (MTLStages)stages { return MTLStageDispatch | MTLStageBlit | MTLStageAccelerationStructure; }
- (void)setImageblockWidth:(NSUInteger)w height:(NSUInteger)h { unsupported("imageblock"); }
// what a dispatch needs, as it is when the call is made
- (Op)prepare:(void (^)(id<MTLComputeCommandEncoder>))call {
    id<MTLComputePipelineState> p = pipeline; Bindings t; BOOL have = table != nil; if (have) t = table->b; struct Mem { NSUInteger v[16]; } m; memcpy(m.v, memory, sizeof m.v);
    if (!p) { unsupported("dispatch without a pipeline"); return nil; }
    return ^(WexM4Run *r) {
        id<MTLComputeCommandEncoder> e = [r compute];
        [e setComputePipelineState:p];
        for (int i = 0; i < 16; i++) if (m.v[i]) [e setThreadgroupMemoryLength:m.v[i] atIndex:i];
        if (have) apply(t, e);
        call(e);
    };
}
- (void)dispatchThreads:(MTLSize)g threadsPerThreadgroup:(MTLSize)t { Op o = [self prepare:^(id<MTLComputeCommandEncoder> e) { [e dispatchThreads:g threadsPerThreadgroup:t]; }]; if (o) [self op:o]; }
- (void)dispatchThreadgroups:(MTLSize)g threadsPerThreadgroup:(MTLSize)t { Op o = [self prepare:^(id<MTLComputeCommandEncoder> e) { [e dispatchThreadgroups:g threadsPerThreadgroup:t]; }]; if (o) [self op:o]; }
- (void)dispatchThreadgroupsWithIndirectBuffer:(MTLGPUAddress)a threadsPerThreadgroup:(MTLSize)t {
    NSUInteger off = 0; id<MTLBuffer> b = bufferAt(a, &off);
    if (!b) { unsupported("indirect dispatch from an address no buffer holds"); return; }
    Op o = [self prepare:^(id<MTLComputeCommandEncoder> e) { [e dispatchThreadgroupsWithIndirectBuffer:b indirectBufferOffset:off threadsPerThreadgroup:t]; }];
    if (o) [self op:o];
}
// The sizes may be written by the GPU and Metal 3 only has threadgroup counts there, so the work so far is finished, the sizes are
// read and the dispatch is made exact (one more command buffer; WEXM4_INDIRECT_FAST=1 reads them without waiting, which is
// only right if the CPU wrote them before the commit).
- (void)dispatchThreadsWithIndirectBuffer:(MTLGPUAddress)a {
    NSUInteger off = 0; id<MTLBuffer> b = bufferAt(a, &off);
    if (!b) { unsupported("indirect dispatch from an address no buffer holds"); return; }
    id<MTLDevice> dev = owner->dev; id<MTLComputePipelineState> p = pipeline;
    __block MTLSize grid = MTLSizeMake(1, 1, 1), group = MTLSizeMake(p.threadExecutionWidth, 1, 1);
    BOOL fast = getenv("WEXM4_INDIRECT_FAST") != NULL;
    [self op:^(WexM4Run *r) {
        const uint32_t *x = NULL; id<MTLBuffer> look = nil;
        if (b.storageMode != MTLStorageModePrivate) { if (!fast) [r sync]; x = (const uint32_t *)((const char *)b.contents + off); }
        else {
            look = [dev newBufferWithLength:32 options:MTLResourceStorageModeShared];
            [[r blit] copyFromBuffer:b sourceOffset:off toBuffer:look destinationOffset:0 size:24]; [r sync]; x = (const uint32_t *)look.contents;
        }
        if (getenv("WEXMETAL4_DRYRUN")) return;
        grid = MTLSizeMake(x[0], x[1], x[2]); group = MTLSizeMake(x[3] ?: 1, x[4] ?: 1, x[5] ?: 1);
    }];
    Op o = [self prepare:^(id<MTLComputeCommandEncoder> e) {
        if (!grid.width || !grid.height || !grid.depth) return;
        [e dispatchThreads:grid threadsPerThreadgroup:group];
    }];
    if (o) [self op:o];
}
- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)b withRange:(NSRange)range {
    Op o = [self prepare:^(id<MTLComputeCommandEncoder> e) { [e executeCommandsInBuffer:b withRange:range]; }]; if (o) [self op:o];
}
- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)b indirectBuffer:(MTLGPUAddress)a {
    NSUInteger off = 0; id<MTLBuffer> rb = bufferAt(a, &off);
    if (!rb) { unsupported("indirect command buffer range from an address no buffer holds"); return; }
    Op o = [self prepare:^(id<MTLComputeCommandEncoder> e) { [e executeCommandsInBuffer:b indirectBuffer:rb indirectBufferOffset:off]; }]; if (o) [self op:o];
}
// copies and fills, which Metal 4 puts in the compute encoder
- (void)copyFromTexture:(id<MTLTexture>)s toTexture:(id<MTLTexture>)d { [self op:^(WexM4Run *r) { [[r blit] copyFromTexture:s toTexture:d]; }]; }
- (void)copyFromTexture:(id<MTLTexture>)s sourceSlice:(NSUInteger)ss sourceLevel:(NSUInteger)sl toTexture:(id<MTLTexture>)d destinationSlice:(NSUInteger)ds destinationLevel:(NSUInteger)dl sliceCount:(NSUInteger)sc levelCount:(NSUInteger)lc {
    [self op:^(WexM4Run *r) { [[r blit] copyFromTexture:s sourceSlice:ss sourceLevel:sl toTexture:d destinationSlice:ds destinationLevel:dl sliceCount:sc levelCount:lc]; }];
}
- (void)copyFromTexture:(id<MTLTexture>)s sourceSlice:(NSUInteger)ss sourceLevel:(NSUInteger)sl sourceOrigin:(MTLOrigin)so sourceSize:(MTLSize)sz toTexture:(id<MTLTexture>)d destinationSlice:(NSUInteger)ds destinationLevel:(NSUInteger)dl destinationOrigin:(MTLOrigin)dorg {
    [self op:^(WexM4Run *r) { [[r blit] copyFromTexture:s sourceSlice:ss sourceLevel:sl sourceOrigin:so sourceSize:sz toTexture:d destinationSlice:ds destinationLevel:dl destinationOrigin:dorg]; }];
}
- (void)copyFromTexture:(id<MTLTexture>)s sourceSlice:(NSUInteger)ss sourceLevel:(NSUInteger)sl sourceOrigin:(MTLOrigin)so sourceSize:(MTLSize)sz toBuffer:(id<MTLBuffer>)d destinationOffset:(NSUInteger)doff destinationBytesPerRow:(NSUInteger)bpr destinationBytesPerImage:(NSUInteger)bpi {
    [self op:^(WexM4Run *r) { [[r blit] copyFromTexture:s sourceSlice:ss sourceLevel:sl sourceOrigin:so sourceSize:sz toBuffer:d destinationOffset:doff destinationBytesPerRow:bpr destinationBytesPerImage:bpi]; }];
}
- (void)copyFromTexture:(id<MTLTexture>)s sourceSlice:(NSUInteger)ss sourceLevel:(NSUInteger)sl sourceOrigin:(MTLOrigin)so sourceSize:(MTLSize)sz toBuffer:(id<MTLBuffer>)d destinationOffset:(NSUInteger)doff destinationBytesPerRow:(NSUInteger)bpr destinationBytesPerImage:(NSUInteger)bpi options:(MTLBlitOption)opt {
    [self op:^(WexM4Run *r) { [[r blit] copyFromTexture:s sourceSlice:ss sourceLevel:sl sourceOrigin:so sourceSize:sz toBuffer:d destinationOffset:doff destinationBytesPerRow:bpr destinationBytesPerImage:bpi options:opt]; }];
}
- (void)copyFromBuffer:(id<MTLBuffer>)s sourceOffset:(NSUInteger)so toBuffer:(id<MTLBuffer>)d destinationOffset:(NSUInteger)doff size:(NSUInteger)n {
    [self op:^(WexM4Run *r) { [[r blit] copyFromBuffer:s sourceOffset:so toBuffer:d destinationOffset:doff size:n]; }];
}
- (void)copyFromBuffer:(id<MTLBuffer>)s sourceOffset:(NSUInteger)so sourceBytesPerRow:(NSUInteger)bpr sourceBytesPerImage:(NSUInteger)bpi sourceSize:(MTLSize)sz toTexture:(id<MTLTexture>)d destinationSlice:(NSUInteger)ds destinationLevel:(NSUInteger)dl destinationOrigin:(MTLOrigin)dorg {
    [self op:^(WexM4Run *r) { [[r blit] copyFromBuffer:s sourceOffset:so sourceBytesPerRow:bpr sourceBytesPerImage:bpi sourceSize:sz toTexture:d destinationSlice:ds destinationLevel:dl destinationOrigin:dorg]; }];
}
- (void)copyFromBuffer:(id<MTLBuffer>)s sourceOffset:(NSUInteger)so sourceBytesPerRow:(NSUInteger)bpr sourceBytesPerImage:(NSUInteger)bpi sourceSize:(MTLSize)sz toTexture:(id<MTLTexture>)d destinationSlice:(NSUInteger)ds destinationLevel:(NSUInteger)dl destinationOrigin:(MTLOrigin)dorg options:(MTLBlitOption)opt {
    [self op:^(WexM4Run *r) { [[r blit] copyFromBuffer:s sourceOffset:so sourceBytesPerRow:bpr sourceBytesPerImage:bpi sourceSize:sz toTexture:d destinationSlice:ds destinationLevel:dl destinationOrigin:dorg options:opt]; }];
}
- (void)generateMipmapsForTexture:(id<MTLTexture>)t { [self op:^(WexM4Run *r) { [[r blit] generateMipmapsForTexture:t]; }]; }
- (void)fillBuffer:(id<MTLBuffer>)b range:(NSRange)range value:(uint8_t)v { [self op:^(WexM4Run *r) { [[r blit] fillBuffer:b range:range value:v]; }]; }
- (void)optimizeContentsForGPUAccess:(id<MTLTexture>)t { [self op:^(WexM4Run *r) { [[r blit] optimizeContentsForGPUAccess:t]; }]; }
- (void)optimizeContentsForGPUAccess:(id<MTLTexture>)t slice:(NSUInteger)s level:(NSUInteger)l { [self op:^(WexM4Run *r) { [[r blit] optimizeContentsForGPUAccess:t slice:s level:l]; }]; }
- (void)optimizeContentsForCPUAccess:(id<MTLTexture>)t { [self op:^(WexM4Run *r) { [[r blit] optimizeContentsForCPUAccess:t]; }]; }
- (void)optimizeContentsForCPUAccess:(id<MTLTexture>)t slice:(NSUInteger)s level:(NSUInteger)l { [self op:^(WexM4Run *r) { [[r blit] optimizeContentsForCPUAccess:t slice:s level:l]; }]; }
- (void)resetCommandsInBuffer:(id<MTLIndirectCommandBuffer>)b withRange:(NSRange)range { [self op:^(WexM4Run *r) { [[r blit] resetCommandsInBuffer:b withRange:range]; }]; }
- (void)copyIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)s sourceRange:(NSRange)sr destination:(id<MTLIndirectCommandBuffer>)d destinationIndex:(NSUInteger)di {
    [self op:^(WexM4Run *r) { [[r blit] copyIndirectCommandBuffer:s sourceRange:sr destination:d destinationIndex:di]; }];
}
- (void)optimizeIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)b withRange:(NSRange)range { [self op:^(WexM4Run *r) { [[r blit] optimizeIndirectCommandBuffer:b withRange:range]; }]; }
- (void)copyFromTensor:(id<MTLTensor>)s sourceOrigin:(MTLTensorExtents *)so sourceDimensions:(MTLTensorExtents *)sd toTensor:(id<MTLTensor>)d destinationOrigin:(MTLTensorExtents *)dorg destinationDimensions:(MTLTensorExtents *)dd { unsupported("tensors"); }
- (void)writeTimestampWithGranularity:(MTL4TimestampGranularity)g intoHeap:(id<MTL4CounterHeap>)h atIndex:(NSUInteger)i { [self op:^(WexM4Run *r) { stampOp(r, h, i); }]; }
// acceleration structures: the build, refit and copies have an encoder of their own in Metal 3, so the compute encoder is ended first
- (void)buildAccelerationStructure:(id<MTLAccelerationStructure>)a descriptor:(MTL4AccelerationStructureDescriptor *)d scratchBuffer:(MTL4BufferRange)s {
    NSUInteger soff = 0; id<MTLBuffer> sb = rbuf(s, &soff);
    if (!sb) { unsupported("acceleration structure build without a scratch buffer"); return; }
    id<MTLDevice> dev = owner->dev; MTL4AccelerationStructureDescriptor *copy = [d copy];
    [self op:^(WexM4Run *r) {
        NSMutableArray *copies = [NSMutableArray new]; id<MTLBuffer> keep = nil; MTLAccelerationStructureDescriptor *m = convertAS(dev, fetched(r, dev, copy, copies), YES, &keep);
        if (!m) return;
        [r end];
        id<MTLAccelerationStructureCommandEncoder> e = [r->cb accelerationStructureCommandEncoder];
        [e buildAccelerationStructure:a descriptor:m scratchBuffer:sb scratchBufferOffset:soff]; [e endEncoding];
        [r->cb addCompletedHandler:^(id<MTLCommandBuffer> c) { (void)keep; (void)m; (void)copies; }];
    }];
}
- (void)refitAccelerationStructure:(id<MTLAccelerationStructure>)src descriptor:(MTL4AccelerationStructureDescriptor *)d destination:(id<MTLAccelerationStructure>)dst scratchBuffer:(MTL4BufferRange)s options:(MTLAccelerationStructureRefitOptions)opt {
    NSUInteger soff = 0; id<MTLBuffer> sb = rbuf(s, &soff);
    id<MTLDevice> dev = owner->dev; MTL4AccelerationStructureDescriptor *copy = [d copy];
    [self op:^(WexM4Run *r) {
        NSMutableArray *copies = [NSMutableArray new]; id<MTLBuffer> keep = nil; MTLAccelerationStructureDescriptor *m = convertAS(dev, fetched(r, dev, copy, copies), YES, &keep);
        if (!m) return;
        [r end];
        id<MTLAccelerationStructureCommandEncoder> e = [r->cb accelerationStructureCommandEncoder];
        [e refitAccelerationStructure:src descriptor:m destination:dst ?: src scratchBuffer:sb scratchBufferOffset:soff options:opt]; [e endEncoding];
        [r->cb addCompletedHandler:^(id<MTLCommandBuffer> c) { (void)keep; (void)m; (void)copies; }];
    }];
}
- (void)refitAccelerationStructure:(id<MTLAccelerationStructure>)src descriptor:(MTL4AccelerationStructureDescriptor *)d destination:(id<MTLAccelerationStructure>)dst scratchBuffer:(MTL4BufferRange)s {
    [self refitAccelerationStructure:src descriptor:d destination:dst scratchBuffer:s options:MTLAccelerationStructureRefitOptionVertexData | MTLAccelerationStructureRefitOptionPerPrimitiveData];
}
- (void)copyAccelerationStructure:(id<MTLAccelerationStructure>)src toAccelerationStructure:(id<MTLAccelerationStructure>)dst {
    [self op:^(WexM4Run *r) { [r end]; id<MTLAccelerationStructureCommandEncoder> e = [r->cb accelerationStructureCommandEncoder]; [e copyAccelerationStructure:src toAccelerationStructure:dst]; [e endEncoding]; }];
}
- (void)copyAndCompactAccelerationStructure:(id<MTLAccelerationStructure>)src toAccelerationStructure:(id<MTLAccelerationStructure>)dst {
    [self op:^(WexM4Run *r) { [r end]; id<MTLAccelerationStructureCommandEncoder> e = [r->cb accelerationStructureCommandEncoder]; [e copyAndCompactAccelerationStructure:src toAccelerationStructure:dst]; [e endEncoding]; }];
}
- (void)writeCompactedAccelerationStructureSize:(id<MTLAccelerationStructure>)a toBuffer:(MTL4BufferRange)b {
    NSUInteger off = 0; id<MTLBuffer> buf = rbuf(b, &off);
    if (!buf) { unsupported("compacted size into an address no buffer holds"); return; }
    [self op:^(WexM4Run *r) { [r end]; id<MTLAccelerationStructureCommandEncoder> e = [r->cb accelerationStructureCommandEncoder]; [e writeCompactedAccelerationStructureSize:a toBuffer:buf offset:off]; [e endEncoding]; }];
}
@end

static id<MTLFunction> function(MTL4FunctionDescriptor *d, NSError **e) {
    if ([d isKindOfClass:[MTL4LibraryFunctionDescriptor class]]) {
        MTL4LibraryFunctionDescriptor *l = (id)d; id<MTLFunction> f = l.library ? [l.library newFunctionWithName:l.name] : nil;
        if (!f && e) *e = [NSError errorWithDomain:@"wexmetal4" code:1 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"no function %@", l.name]}];
        return f;
    }
    if ([d isKindOfClass:[MTL4SpecializedFunctionDescriptor class]]) {
        MTL4SpecializedFunctionDescriptor *s = (id)d;
        if (![s.functionDescriptor isKindOfClass:[MTL4LibraryFunctionDescriptor class]]) { if (e) *e = [NSError errorWithDomain:@"wexmetal4" code:2 userInfo:@{NSLocalizedDescriptionKey: @"nested function descriptor"}]; return nil; }
        MTL4LibraryFunctionDescriptor *l = (id)s.functionDescriptor;
        return s.constantValues ? [l.library newFunctionWithName:l.name constantValues:s.constantValues error:e] : [l.library newFunctionWithName:l.name];
    }
    if (e) *e = [NSError errorWithDomain:@"wexmetal4" code:3 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"unsupported function descriptor %@", [d class]]}];
    return nil;
}
// ---- binary functions and linked functions (compute) -------------------------------------------------------------------------
// There is no binary form here: a binary function is the function itself, given to the pipeline like a statically linked one,
// and the ray tracing shim builds it into the kernel (rtshim.m). Render stages have no function pointers: nothing is added there.
@interface WexM4Binary : NSObject <MTL4BinaryFunction> { @public id<MTLFunction> fn; NSString *name; id<MTLLibrary> from; } @end
@implementation WexM4Binary
- (NSString *)name { return name; }
- (MTLFunctionType)functionType { return fn.functionType; }
@end
static id<MTLLibrary> libraryOf(MTL4FunctionDescriptor *d) {
    if ([d isKindOfClass:[MTL4SpecializedFunctionDescriptor class]]) d = [(MTL4SpecializedFunctionDescriptor *)d functionDescriptor];
    return [d isKindOfClass:[MTL4LibraryFunctionDescriptor class]] ? [(MTL4LibraryFunctionDescriptor *)d library] : nil;
}
static char namedKey;   // pipeline -> name -> function, for the handles Metal 4 asks for by name
static void handles(id<MTLComputePipelineState> p, NSDictionary<NSString *, id<MTLFunction>> *named) {
    if (!p) return;
    NSMutableDictionary *all = [objc_getAssociatedObject(p, &namedKey) mutableCopy] ?: [NSMutableDictionary new];
    [all addEntriesFromDictionary:named]; objc_setAssociatedObject(p, &namedKey, all, OBJC_ASSOCIATION_RETAIN);
    static NSMutableSet *done; static dispatch_once_t once; dispatch_once(&once, ^{ done = [NSMutableSet new]; });
    Class c = object_getClass(p);
    @synchronized (done) {
        if ([done containsObject:c]) return;
        [done addObject:c];
        class_replaceMethod(c, NSSelectorFromString(@"functionHandleWithName:"), imp_implementationWithBlock(^id(id<MTLComputePipelineState> self, NSString *n) {
            id<MTLFunction> f = objc_getAssociatedObject(self, &namedKey)[n]; return f ? [self functionHandleWithFunction:f] : nil; }), "@@:@");
        class_replaceMethod(c, NSSelectorFromString(@"functionHandleWithBinaryFunction:"), imp_implementationWithBlock(^id(id<MTLComputePipelineState> self, WexM4Binary *b) {
            return [self functionHandleWithFunction:b->fn]; }), "@@:@");
        class_replaceMethod(c, NSSelectorFromString(@"newComputePipelineStateWithBinaryFunctions:error:"), imp_implementationWithBlock(^id __attribute__((ns_returns_retained))(id<MTLComputePipelineState> self, NSArray<WexM4Binary *> *more, NSError **e) {
            NSMutableArray *fns = [NSMutableArray new]; NSMutableDictionary *names = [objc_getAssociatedObject(self, &namedKey) mutableCopy] ?: [NSMutableDictionary new];
            for (WexM4Binary *b in more) { [fns addObject:b->fn]; names[b->name] = b->fn; }
            id<MTLComputePipelineState> q = [self newComputePipelineStateWithAdditionalBinaryFunctions:fns error:e];
            handles(q, names); return q; }), "@@:@^@");
    }
}
// ---- render ----------------------------------------------------------------------------------------------------------------
// A Metal 4 render pipeline does not say which depth and stencil formats it draws into; the pass does. Metal 3 wants them at
// creation, so the pipeline given out is a stand-in that builds the Metal 3 one on first use with a pass's formats
// (and one without depth up front, so mistakes in the descriptor show at creation as they should).
typedef id<MTLRenderPipelineState> (^PipelineBuilder)(MTLPixelFormat depth, MTLPixelFormat stencil, NSError **error);
@interface WexM4Pipeline : NSObject <MTLRenderPipelineState> {
    id<MTLRenderPipelineState> first; PipelineBuilder build; NSMutableDictionary<NSNumber *, id> *variants; BOOL inherited; uint8_t used;
    @public id<MTLLibrary> vlib, flib; NSMutableDictionary<NSString *, id<MTLFunction>> *vnamed, *fnamed; NSArray *vlinked, *flinked;
}
- (instancetype)initWith:(PipelineBuilder)b error:(NSError **)e;
- (void)outputs:(MTL4RenderPipelineColorAttachmentDescriptorArray *)c inherited:(BOOL)i;
- (BOOL)inherited;
- (uint8_t)used;
- (id<MTLRenderPipelineState>)forDepth:(MTLPixelFormat)d stencil:(MTLPixelFormat)s;
@end
@implementation WexM4Pipeline
- (instancetype)initWith:(PipelineBuilder)b error:(NSError **)e {
    if ((self = [super init])) {
        build = [b copy]; variants = [NSMutableDictionary new];
        first = build(MTLPixelFormatInvalid, MTLPixelFormatInvalid, e);
        if (!first) return nil;
        variants[@0] = first;
    }
    return self;
}
- (id<MTLRenderPipelineState>)forDepth:(MTLPixelFormat)d stencil:(MTLPixelFormat)s {
    NSNumber *key = @(((uint64_t)d << 32) | s);
    @synchronized (self) {
        id p = variants[key];
        if (!p) {
            NSError *e = nil; p = build(d, s, &e);
            if (!p) { fprintf(stderr, "wexmetal4: pipeline for depth %lu stencil %lu: %s\n", (unsigned long)d, (unsigned long)s, e.localizedDescription.UTF8String); return first; }
            variants[key] = p;
        }
        return p;
    }
}
- (void)outputs:(MTL4RenderPipelineColorAttachmentDescriptorArray *)c inherited:(BOOL)i {
    inherited = i; used = 0; for (int n = 0; n < 8; n++) if (c[n].pixelFormat != MTLPixelFormatInvalid) used |= 1 << n;
}
- (BOOL)inherited { return inherited; }
- (uint8_t)used { return used; }
// Functions of the stage's own library are in it from the start; those of other libraries are linked in when the pipeline
// is made (rtshim.m), so they must be named then: none can be added afterwards.
- (id<MTLFunctionHandle>)functionHandleWithName:(NSString *)n stage:(MTLRenderStages)st {
    id<MTLFunction> f = (st == MTLRenderStageVertex ? vnamed : st == MTLRenderStageFragment ? fnamed : nil)[n];
    return f ? [first functionHandleWithFunction:f stage:st] : nil;
}
- (id<MTLFunctionHandle>)functionHandleWithBinaryFunction:(id<MTL4BinaryFunction>)x stage:(MTLRenderStages)st {
    WexM4Binary *b = (WexM4Binary *)x; id<MTLLibrary> l = st == MTLRenderStageVertex ? vlib : st == MTLRenderStageFragment ? flib : nil;
    if (!l || (b->from != l && ![(st == MTLRenderStageVertex ? vlinked : flinked) containsObject:b->fn])) { unsupported("render stage function the pipeline was not made with"); return nil; }
    return [first functionHandleWithFunction:b->fn stage:st];
}
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithBinaryFunctions:(MTL4RenderPipelineBinaryFunctionsDescriptor *)more error:(NSError **)e {
    BOOL ok = !more.tileAdditionalBinaryFunctions.count && !more.objectAdditionalBinaryFunctions.count && !more.meshAdditionalBinaryFunctions.count;
    for (WexM4Binary *b in more.vertexAdditionalBinaryFunctions) ok = ok && b->from == vlib;
    for (WexM4Binary *b in more.fragmentAdditionalBinaryFunctions) ok = ok && b->from == flib;
    if (ok) return (id<MTLRenderPipelineState>)self;   // they are in the stage already
    if (e) *e = [NSError errorWithDomain:@"wexmetal4" code:12 userInfo:@{NSLocalizedDescriptionKey: @"only vertex and fragment functions of the stage's own library can be added afterwards"}];
    return nil;
}
- (id)forwardingTargetForSelector:(SEL)s { return first; }
- (BOOL)respondsToSelector:(SEL)s { return [super respondsToSelector:s] || [first respondsToSelector:s]; }
@end

static void colours(MTL4RenderPipelineColorAttachmentDescriptorArray *from, MTLRenderPipelineColorAttachmentDescriptorArray *to) {
    for (int i = 0; i < 8; i++) {
        MTL4RenderPipelineColorAttachmentDescriptor *s = from[i]; MTLRenderPipelineColorAttachmentDescriptor *d = to[i];
        d.pixelFormat = s.pixelFormat; d.blendingEnabled = s.blendingState == MTL4BlendStateEnabled;
        d.sourceRGBBlendFactor = s.sourceRGBBlendFactor; d.destinationRGBBlendFactor = s.destinationRGBBlendFactor; d.rgbBlendOperation = s.rgbBlendOperation;
        d.sourceAlphaBlendFactor = s.sourceAlphaBlendFactor; d.destinationAlphaBlendFactor = s.destinationAlphaBlendFactor; d.alphaBlendOperation = s.alphaBlendOperation;
        d.writeMask = s.writeMask;
    }
}
static id<MTLRenderPipelineState> renderPipeline(id<MTLDevice> dev, MTL4RenderPipelineDescriptor *s, NSArray *vlinked, NSArray *flinked, MTLPixelFormat depth, MTLPixelFormat stencil, NSError **e) {
    MTLRenderPipelineDescriptor *p = [MTLRenderPipelineDescriptor new];
    p.vertexFunction = function(s.vertexFunctionDescriptor, e); if (!p.vertexFunction) return nil;
    if (s.fragmentFunctionDescriptor && !(p.fragmentFunction = function(s.fragmentFunctionDescriptor, e))) return nil;
    if (vlinked.count) { MTLLinkedFunctions *l = [MTLLinkedFunctions new]; l.functions = vlinked; p.vertexLinkedFunctions = l; }
    if (flinked.count) { MTLLinkedFunctions *l = [MTLLinkedFunctions new]; l.functions = flinked; p.fragmentLinkedFunctions = l; }
    if (s.label) p.label = s.label;
    p.vertexDescriptor = s.vertexDescriptor; p.rasterSampleCount = s.rasterSampleCount ?: 1;
    p.alphaToCoverageEnabled = s.alphaToCoverageState == MTL4AlphaToCoverageStateEnabled; p.alphaToOneEnabled = s.alphaToOneState == MTL4AlphaToOneStateEnabled;
    p.rasterizationEnabled = s.rasterizationEnabled; p.inputPrimitiveTopology = s.inputPrimitiveTopology;
    if (s.maxVertexAmplificationCount > 1) p.maxVertexAmplificationCount = s.maxVertexAmplificationCount;
    p.supportIndirectCommandBuffers = s.supportIndirectCommandBuffers == MTL4IndirectCommandBufferSupportStateEnabled;
    p.depthAttachmentPixelFormat = depth; p.stencilAttachmentPixelFormat = stencil;
    colours(s.colorAttachments, p.colorAttachments);
    return [dev newRenderPipelineStateWithDescriptor:p options:MTLPipelineOptionNone reflection:nil error:e];
}
static id<MTLRenderPipelineState> meshPipeline(id<MTLDevice> dev, MTL4MeshRenderPipelineDescriptor *s, MTLPixelFormat depth, MTLPixelFormat stencil, NSError **e) {
    MTLMeshRenderPipelineDescriptor *p = [MTLMeshRenderPipelineDescriptor new];
    if (s.objectFunctionDescriptor && !(p.objectFunction = function(s.objectFunctionDescriptor, e))) return nil;
    p.meshFunction = function(s.meshFunctionDescriptor, e); if (!p.meshFunction) return nil;
    if (s.fragmentFunctionDescriptor && !(p.fragmentFunction = function(s.fragmentFunctionDescriptor, e))) return nil;
    if (s.label) p.label = s.label;
    if (s.maxTotalThreadsPerObjectThreadgroup) p.maxTotalThreadsPerObjectThreadgroup = s.maxTotalThreadsPerObjectThreadgroup;
    if (s.maxTotalThreadsPerMeshThreadgroup) p.maxTotalThreadsPerMeshThreadgroup = s.maxTotalThreadsPerMeshThreadgroup;
    p.requiredThreadsPerObjectThreadgroup = s.requiredThreadsPerObjectThreadgroup; p.requiredThreadsPerMeshThreadgroup = s.requiredThreadsPerMeshThreadgroup;
    p.objectThreadgroupSizeIsMultipleOfThreadExecutionWidth = s.objectThreadgroupSizeIsMultipleOfThreadExecutionWidth;
    p.meshThreadgroupSizeIsMultipleOfThreadExecutionWidth = s.meshThreadgroupSizeIsMultipleOfThreadExecutionWidth;
    p.payloadMemoryLength = s.payloadMemoryLength; if (s.maxTotalThreadgroupsPerMeshGrid) p.maxTotalThreadgroupsPerMeshGrid = s.maxTotalThreadgroupsPerMeshGrid;
    p.rasterSampleCount = s.rasterSampleCount ?: 1;
    p.alphaToCoverageEnabled = s.alphaToCoverageState == MTL4AlphaToCoverageStateEnabled; p.alphaToOneEnabled = s.alphaToOneState == MTL4AlphaToOneStateEnabled;
    p.rasterizationEnabled = s.rasterizationEnabled;
    if (s.maxVertexAmplificationCount > 1) p.maxVertexAmplificationCount = s.maxVertexAmplificationCount;
    p.depthAttachmentPixelFormat = depth; p.stencilAttachmentPixelFormat = stencil;
    colours(s.colorAttachments, p.colorAttachments);
    return [dev newRenderPipelineStateWithMeshDescriptor:p options:MTLPipelineOptionNone reflection:nil error:e];
}
static MTLRenderPassDescriptor *convertPass(MTL4RenderPassDescriptor *s) {
    MTLRenderPassDescriptor *d = [MTLRenderPassDescriptor new];
    for (int i = 0; i < 8; i++) if (s.colorAttachments[i].texture) [d.colorAttachments setObject:[s.colorAttachments[i] copy] atIndexedSubscript:i];
    if (s.depthAttachment.texture) d.depthAttachment = [s.depthAttachment copy];
    if (s.stencilAttachment.texture) d.stencilAttachment = [s.stencilAttachment copy];
    d.renderTargetArrayLength = s.renderTargetArrayLength; d.imageblockSampleLength = s.imageblockSampleLength; d.threadgroupMemoryLength = s.threadgroupMemoryLength;
    d.tileWidth = s.tileWidth; d.tileHeight = s.tileHeight; d.defaultRasterSampleCount = s.defaultRasterSampleCount;
    d.renderTargetWidth = s.renderTargetWidth; d.renderTargetHeight = s.renderTargetHeight; d.rasterizationRateMap = s.rasterizationRateMap;
    d.visibilityResultBuffer = s.visibilityResultBuffer;
    NSUInteger n = [s getSamplePositions:NULL count:0];
    if (n) { MTLSamplePosition pos[16]; if (n <= 16) { [s getSamplePositions:pos count:n]; [d setSamplePositions:pos count:n]; } }
    return d;
}
enum { VERTEX, FRAGMENT, TILE, OBJECT, MESH, STAGES };
static void applyStage(const Bindings &t, id<MTLRenderCommandEncoder> e, int stage) {
    for (unsigned i = 0; i < t.nb; i++) {
        if (!t.buffer[i]) continue;
        NSUInteger off = 0; id other = nil; id<MTLBuffer> b = slotBuffer(t.buffer[i], &off, &other);
        if (!b) { fprintf(stderr, "wexmetal4: buffer slot %u: no buffer holds address 0x%llx\n", i, t.buffer[i]); continue; }
        switch (stage) {
        case VERTEX: if (t.stride[i]) [e setVertexBuffer:b offset:off attributeStride:t.stride[i] atIndex:i]; else [e setVertexBuffer:b offset:off atIndex:i]; break;
        case FRAGMENT: [e setFragmentBuffer:b offset:off atIndex:i]; break;
        case TILE: [e setTileBuffer:b offset:off atIndex:i]; break;
        case OBJECT: [e setObjectBuffer:b offset:off atIndex:i]; break;
        case MESH: [e setMeshBuffer:b offset:off atIndex:i]; break;
        }
    }
    for (unsigned i = 0; i < t.nt; i++) if (t.texture[i]) {
        id<MTLTexture> x = objectFor(t.texture[i]);
        if (!x) { fprintf(stderr, "wexmetal4: texture slot %u: unknown id 0x%llx\n", i, t.texture[i]); continue; }
        switch (stage) {
        case VERTEX: [e setVertexTexture:x atIndex:i]; break;
        case FRAGMENT: [e setFragmentTexture:x atIndex:i]; break;
        case TILE: [e setTileTexture:x atIndex:i]; break;
        case OBJECT: [e setObjectTexture:x atIndex:i]; break;
        case MESH: [e setMeshTexture:x atIndex:i]; break;
        }
    }
    for (unsigned i = 0; i < t.ns; i++) if (t.sampler[i]) {
        id<MTLSamplerState> x = objectFor(t.sampler[i]);
        if (!x) { fprintf(stderr, "wexmetal4: sampler slot %u: unknown id 0x%llx\n", i, t.sampler[i]); continue; }
        switch (stage) {
        case VERTEX: [e setVertexSamplerState:x atIndex:i]; break;
        case FRAGMENT: [e setFragmentSamplerState:x atIndex:i]; break;
        case TILE: [e setTileSamplerState:x atIndex:i]; break;
        case OBJECT: [e setObjectSamplerState:x atIndex:i]; break;
        case MESH: [e setMeshSamplerState:x atIndex:i]; break;
        }
    }
}
struct StageTables { Bindings b[STAGES]; BOOL has[STAGES]; };


@interface WexM4Cuts : NSObject { @public int n; } @end
@implementation WexM4Cuts
@end
@interface WexM4Render : NSObject <MTL4RenderCommandEncoder> {
    WexM4Buffer *owner; BOOL ended; MTLPixelFormat depthFormat, stencilFormat; id pipeline; WexM4Table *tables[STAGES];
    uint8_t map[8], at[8]; WexM4Cuts *cuts; NSMutableDictionary<NSNumber *, NSNumber *> *tileMemory;
}
@property (copy) NSString *label;
- (instancetype)initOn:(WexM4Buffer *)o pass:(MTL4RenderPassDescriptor *)p;
@end
@implementation WexM4Render
@synthesize label;
- (instancetype)initOn:(WexM4Buffer *)o pass:(MTL4RenderPassDescriptor *)p {
    if ((self = [super init])) {
        owner = o;
        depthFormat = p.depthAttachment.texture.pixelFormat; stencilFormat = p.stencilAttachment.texture.pixelFormat;
        MTLRenderPassDescriptor *pd = convertPass(p);
        WexM4Cuts *c = cuts = [WexM4Cuts new]; for (int i = 0; i < 8; i++) map[i] = at[i] = i;
        [self op:^(WexM4Run *r) { [r beginPass:pd cuts:c->n]; }];
    }
    return self;
}
- (id<MTL4CommandBuffer>)commandBuffer { return owner; }
- (void)op:(Op)o { [owner record:o]; }
- (void)stateOp:(Op)o { Op c = [o copy]; [self op:^(WexM4Run *r) { c(r); if (!r->replaying) [r->state addObject:c]; }]; }
- (NSUInteger)tileWidth { return 0; }
- (NSUInteger)tileHeight { return 0; }
- (void)barrierAfterQueueStages:(MTLStages)a beforeStages:(MTLStages)b visibilityOptions:(MTL4VisibilityOptions)v {}
- (void)barrierAfterStages:(MTLStages)a beforeQueueStages:(MTLStages)b visibilityOptions:(MTL4VisibilityOptions)v {}
// a render encoder stays in order: the stages do not overlap here, so only what Metal 3 has to be told is passed on
- (void)barrierAfterEncoderStages:(MTLStages)a beforeEncoderStages:(MTLStages)b visibilityOptions:(MTL4VisibilityOptions)v {}
- (void)updateFence:(id<MTLFence>)f afterEncoderStages:(MTLStages)s { [self op:^(WexM4Run *r) { [r->re updateFence:f afterStages:MTLRenderStageFragment]; }]; }
- (void)waitForFence:(id<MTLFence>)f beforeEncoderStages:(MTLStages)s { [self op:^(WexM4Run *r) { [r->re waitForFence:f beforeStages:MTLRenderStageVertex]; }]; }
- (void)insertDebugSignpost:(NSString *)s { [self op:^(WexM4Run *r) { [r->re insertDebugSignpost:s]; }]; }
- (void)pushDebugGroup:(NSString *)s { [self op:^(WexM4Run *r) { [r->re pushDebugGroup:s]; }]; }
- (void)popDebugGroup { [self op:^(WexM4Run *r) { [r->re popDebugGroup]; }]; }
- (void)endEncoding { if (!ended) { ended = YES; [self op:^(WexM4Run *r) { [r endRender]; }]; } }

- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)s { pipeline = s; }
- (void)setArgumentTable:(id<MTL4ArgumentTable>)t atStages:(MTLRenderStages)st {
    for (int i = 0; i < STAGES; i++) if (st & (1u << i)) tables[i] = (WexM4Table *)t;
}
- (void)setColorAttachmentMap:(MTLLogicalToPhysicalColorAttachmentMap *)m {
    for (int i = 0; i < 8; i++) map[i] = m ? [m getPhysicalIndexForLogicalIndex:i] & 7 : i;
}
// Metal 3 here has no map: slot L of the pass is made to hold the attachment that output L goes to, cutting the pass when that changes
- (void)arrangeFor:(id)p {
    uint8_t want[8]; unsigned taken = 0, set = 0;
    if ([p isKindOfClass:[WexM4Pipeline class]] && [(WexM4Pipeline *)p inherited])
        for (int l = 0; l < 8; l++) if ([(WexM4Pipeline *)p used] & (1 << l)) { want[l] = map[l]; set |= 1 << l; taken |= 1 << map[l]; }
    for (int l = 0; l < 8; l++) if (!(set & (1 << l)) && !(taken & (1 << l))) { want[l] = l; set |= 1 << l; taken |= 1 << l; }
    for (int l = 0, f = 0; l < 8; l++) if (!(set & (1 << l))) { while (f < 7 && (taken & (1 << f))) f++; want[l] = f; taken |= 1 << f; }
    if (!memcmp(want, at, 8)) return;
    memcpy(at, want, 8); cuts->n++;
    NSData *d = [NSData dataWithBytes:want length:8];
    [self op:^(WexM4Run *r) { [r endRender]; memcpy(r->at, d.bytes, 8); [r resume]; }];
}
- (void)setViewport:(MTLViewport)v { [self stateOp:^(WexM4Run *r) { [r->re setViewport:v]; }]; }
- (void)setViewports:(const MTLViewport [])v count:(NSUInteger)n { NSData *d = [NSData dataWithBytes:v length:n * sizeof(MTLViewport)]; [self stateOp:^(WexM4Run *r) { [r->re setViewports:(const MTLViewport *)d.bytes count:n]; }]; }
- (void)setVertexAmplificationCount:(NSUInteger)n viewMappings:(const MTLVertexAmplificationViewMapping *)m {
    NSData *d = m ? [NSData dataWithBytes:m length:n * sizeof(MTLVertexAmplificationViewMapping)] : nil;
    [self stateOp:^(WexM4Run *r) { [r->re setVertexAmplificationCount:n viewMappings:(const MTLVertexAmplificationViewMapping *)d.bytes]; }];
}
- (void)setCullMode:(MTLCullMode)m { [self stateOp:^(WexM4Run *r) { [r->re setCullMode:m]; }]; }
- (void)setDepthClipMode:(MTLDepthClipMode)m { [self stateOp:^(WexM4Run *r) { [r->re setDepthClipMode:m]; }]; }
- (void)setDepthBias:(float)b slopeScale:(float)s clamp:(float)c { [self stateOp:^(WexM4Run *r) { [r->re setDepthBias:b slopeScale:s clamp:c]; }]; }
- (void)setDepthTestMinBound:(float)lo maxBound:(float)hi { unsupported("depth bounds test"); }
- (void)setScissorRect:(MTLScissorRect)v { [self stateOp:^(WexM4Run *r) { [r->re setScissorRect:v]; }]; }
- (void)setScissorRects:(const MTLScissorRect [])v count:(NSUInteger)n { NSData *d = [NSData dataWithBytes:v length:n * sizeof(MTLScissorRect)]; [self stateOp:^(WexM4Run *r) { [r->re setScissorRects:(const MTLScissorRect *)d.bytes count:n]; }]; }
- (void)setTriangleFillMode:(MTLTriangleFillMode)m { [self stateOp:^(WexM4Run *r) { [r->re setTriangleFillMode:m]; }]; }
- (void)setBlendColorRed:(float)red green:(float)g blue:(float)b alpha:(float)a { [self stateOp:^(WexM4Run *r) { [r->re setBlendColorRed:red green:g blue:b alpha:a]; }]; }
- (void)setDepthStencilState:(id<MTLDepthStencilState>)s { [self stateOp:^(WexM4Run *r) { [r->re setDepthStencilState:s]; }]; }
- (void)setStencilReferenceValue:(uint32_t)v { [self stateOp:^(WexM4Run *r) { [r->re setStencilReferenceValue:v]; }]; }
- (void)setStencilFrontReferenceValue:(uint32_t)f backReferenceValue:(uint32_t)b { [self stateOp:^(WexM4Run *r) { [r->re setStencilFrontReferenceValue:f backReferenceValue:b]; }]; }
- (void)setVisibilityResultMode:(MTLVisibilityResultMode)m offset:(NSUInteger)o { [self stateOp:^(WexM4Run *r) { [r->re setVisibilityResultMode:m offset:o]; }]; }
- (void)setColorStoreAction:(MTLStoreAction)a atIndex:(NSUInteger)i {
    [self op:^(WexM4Run *r) {
        BOOL open = r->pass.colorAttachments[i].storeAction == MTLStoreActionUnknown; r->pass.colorAttachments[i].storeAction = a;
        if (!r->breaksLeft && open) for (int s = 0; s < 8; s++) if (r->at[s] == i) [r->re setColorStoreAction:a atIndex:s];
    }];
}
- (void)setDepthStoreAction:(MTLStoreAction)a { [self op:^(WexM4Run *r) { BOOL open = r->pass.depthAttachment.storeAction == MTLStoreActionUnknown; r->pass.depthAttachment.storeAction = a; if (!r->breaksLeft && open) [r->re setDepthStoreAction:a]; }]; }
- (void)setStencilStoreAction:(MTLStoreAction)a { [self op:^(WexM4Run *r) { BOOL open = r->pass.stencilAttachment.storeAction == MTLStoreActionUnknown; r->pass.stencilAttachment.storeAction = a; if (!r->breaksLeft && open) [r->re setStencilStoreAction:a]; }]; }
- (void)setFrontFacingWinding:(MTLWinding)w { [self stateOp:^(WexM4Run *r) { [r->re setFrontFacingWinding:w]; }]; }
- (void)setObjectThreadgroupMemoryLength:(NSUInteger)l atIndex:(NSUInteger)i { [self stateOp:^(WexM4Run *r) { [r->re setObjectThreadgroupMemoryLength:l atIndex:i]; }]; }
- (void)setThreadgroupMemoryLength:(NSUInteger)l offset:(NSUInteger)o atIndex:(NSUInteger)i { if (!tileMemory) tileMemory = [NSMutableDictionary new]; tileMemory[@(i)] = @(l); }
- (void)writeTimestampWithGranularity:(MTL4TimestampGranularity)g afterStage:(MTLRenderStages)s intoHeap:(id<MTL4CounterHeap>)h atIndex:(NSUInteger)i { [self op:^(WexM4Run *r) { stampOp(r, h, i); }]; }

// what a draw needs, as it is when the call is made: the pipeline for this pass and every stage's table as it stands
- (Op)draw:(void (^)(id<MTLRenderCommandEncoder>))call {
    id p = pipeline; MTLPixelFormat df = depthFormat, sf = stencilFormat;
    if (!p) { unsupported("draw without a pipeline"); return nil; }
    if (![p isKindOfClass:[WexM4TilePipeline class]]) [self arrangeFor:p];
    StageTables t; memset(&t, 0, sizeof t);
    for (int i = 0; i < STAGES; i++) if (tables[i]) { t.b[i] = tables[i]->b; t.has[i] = YES; }
    return ^(WexM4Run *r) {
        id<MTLRenderCommandEncoder> e = r->re;
        if ([p isKindOfClass:[WexM4TilePipeline class]]) return;
        id<MTLRenderPipelineState> real = [p isKindOfClass:[WexM4Pipeline class]] ? [(WexM4Pipeline *)p forDepth:df stencil:sf] : p;
        if (r->lastPipeline != real) { [e setRenderPipelineState:real]; r->lastPipeline = real; }
        for (int i = 0; i < STAGES; i++) if (t.has[i] && i != TILE) applyStage(t.b[i], e, i);   // no tile stage here: runTile binds that table
        call(e);
    };
}
- (void)add:(void (^)(id<MTLRenderCommandEncoder>))call { Op o = [self draw:call]; if (o) [self op:o]; }
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)s vertexCount:(NSUInteger)n { [self add:^(id<MTLRenderCommandEncoder> e) { [e drawPrimitives:t vertexStart:s vertexCount:n]; }]; }
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)s vertexCount:(NSUInteger)n instanceCount:(NSUInteger)i { [self add:^(id<MTLRenderCommandEncoder> e) { [e drawPrimitives:t vertexStart:s vertexCount:n instanceCount:i]; }]; }
- (void)drawPrimitives:(MTLPrimitiveType)t vertexStart:(NSUInteger)s vertexCount:(NSUInteger)n instanceCount:(NSUInteger)i baseInstance:(NSUInteger)b { [self add:^(id<MTLRenderCommandEncoder> e) { [e drawPrimitives:t vertexStart:s vertexCount:n instanceCount:i baseInstance:b]; }]; }
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexCount:(NSUInteger)n indexType:(MTLIndexType)it indexBuffer:(MTLGPUAddress)a indexBufferLength:(NSUInteger)len { [self drawIndexedPrimitives:t indexCount:n indexType:it indexBuffer:a indexBufferLength:len instanceCount:1 baseVertex:0 baseInstance:0]; }
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexCount:(NSUInteger)n indexType:(MTLIndexType)it indexBuffer:(MTLGPUAddress)a indexBufferLength:(NSUInteger)len instanceCount:(NSUInteger)i { [self drawIndexedPrimitives:t indexCount:n indexType:it indexBuffer:a indexBufferLength:len instanceCount:i baseVertex:0 baseInstance:0]; }
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexCount:(NSUInteger)n indexType:(MTLIndexType)it indexBuffer:(MTLGPUAddress)a indexBufferLength:(NSUInteger)len instanceCount:(NSUInteger)i baseVertex:(NSInteger)bv baseInstance:(NSUInteger)bi {
    NSUInteger off = 0; id<MTLBuffer> b = bufferAt(a, &off);
    if (!b) { unsupported("indexed draw from an address no buffer holds"); return; }
    [self add:^(id<MTLRenderCommandEncoder> e) { [e drawIndexedPrimitives:t indexCount:n indexType:it indexBuffer:b indexBufferOffset:off instanceCount:i baseVertex:bv baseInstance:bi]; }];
}
- (void)drawPrimitives:(MTLPrimitiveType)t indirectBuffer:(MTLGPUAddress)a {
    NSUInteger off = 0; id<MTLBuffer> b = bufferAt(a, &off);
    if (!b) { unsupported("indirect draw from an address no buffer holds"); return; }
    [self add:^(id<MTLRenderCommandEncoder> e) { [e drawPrimitives:t indirectBuffer:b indirectBufferOffset:off]; }];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)t indexType:(MTLIndexType)it indexBuffer:(MTLGPUAddress)a indexBufferLength:(NSUInteger)len indirectBuffer:(MTLGPUAddress)ia {
    NSUInteger ioff = 0, aoff = 0; id<MTLBuffer> ib = bufferAt(a, &ioff), ab = bufferAt(ia, &aoff);
    if (!ib || !ab) { unsupported("indirect indexed draw from an address no buffer holds"); return; }
    [self add:^(id<MTLRenderCommandEncoder> e) { [e drawIndexedPrimitives:t indexType:it indexBuffer:ib indexBufferOffset:ioff indirectBuffer:ab indirectBufferOffset:aoff]; }];
}
- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)b withRange:(NSRange)range { [self add:^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:b withRange:range]; }]; }
- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)b indirectBuffer:(MTLGPUAddress)a {
    NSUInteger off = 0; id<MTLBuffer> rb = bufferAt(a, &off);
    if (!rb) { unsupported("indirect command buffer range from an address no buffer holds"); return; }
    [self add:^(id<MTLRenderCommandEncoder> e) { [e executeCommandsInBuffer:b indirectBuffer:rb indirectBufferOffset:off]; }];
}
- (void)drawMeshThreadgroups:(MTLSize)g threadsPerObjectThreadgroup:(MTLSize)o threadsPerMeshThreadgroup:(MTLSize)m { [self add:^(id<MTLRenderCommandEncoder> e) { [e drawMeshThreadgroups:g threadsPerObjectThreadgroup:o threadsPerMeshThreadgroup:m]; }]; }
- (void)drawMeshThreads:(MTLSize)g threadsPerObjectThreadgroup:(MTLSize)o threadsPerMeshThreadgroup:(MTLSize)m { [self add:^(id<MTLRenderCommandEncoder> e) { [e drawMeshThreads:g threadsPerObjectThreadgroup:o threadsPerMeshThreadgroup:m]; }]; }
- (void)drawMeshThreadgroupsWithIndirectBuffer:(MTLGPUAddress)a threadsPerObjectThreadgroup:(MTLSize)o threadsPerMeshThreadgroup:(MTLSize)m {
    NSUInteger off = 0; id<MTLBuffer> b = bufferAt(a, &off);
    if (!b) { unsupported("indirect mesh draw from an address no buffer holds"); return; }
    [self add:^(id<MTLRenderCommandEncoder> e) { [e drawMeshThreadgroupsWithIndirectBuffer:b indirectBufferOffset:off threadsPerObjectThreadgroup:o threadsPerMeshThreadgroup:m]; }];
}
- (void)dispatchThreadsPerTile:(MTLSize)t {
    id p = pipeline;
    if (![p isKindOfClass:[WexM4TilePipeline class]]) { [self add:^(id<MTLRenderCommandEncoder> e) { [e dispatchThreadsPerTile:t]; }]; return; }
    cuts->n++;
    Bindings tb; BOOL has = tables[TILE] != nil; if (has) tb = tables[TILE]->b;
    NSDictionary *memory = [tileMemory copy];
    [self op:^(WexM4Run *r) { runTile(r, p, t, has ? &tb : NULL, memory); }];
}
@end
static id makeRender(WexM4Buffer *buffer, MTL4RenderPassDescriptor *pass) { LOG("renderCommandEncoder"); return [[WexM4Render alloc] initOn:buffer pass:pass]; }

// ---- queue -----------------------------------------------------------------------------------------------------------------
static BOOL dryRun(void) { static int on = -1; if (on < 0) on = getenv("WEXMETAL4_DRYRUN") != NULL; return on; }
@interface WexM4Queue : NSObject <MTL4CommandQueue> { id<MTLDevice> dev; id<MTLCommandQueue> inner; NSMutableArray<id<MTLResidencySet>> *sets; NSString *name; dispatch_queue_t feedbackQueue; dispatch_group_t pending; }
- (instancetype)initOn:(id<MTLDevice>)d descriptor:(MTL4CommandQueueDescriptor *)desc; @end
@implementation WexM4Queue
- (instancetype)initOn:(id<MTLDevice>)d descriptor:(MTL4CommandQueueDescriptor *)desc {
    if ((self = [super init])) {
        dev = d; inner = [d newCommandQueue]; sets = [NSMutableArray new]; name = desc.label; feedbackQueue = desc.feedbackQueue; pending = dispatch_group_create();
        inner.label = name;
    }
    return self;
}
- (id<MTLDevice>)device { return dev; }
- (NSString *)label { return name; }
- (void)commit:(const id<MTL4CommandBuffer> __unsafe_unretained [])list count:(NSUInteger)n { [self run:list count:n options:nil]; }
- (void)commit:(const id<MTL4CommandBuffer> __unsafe_unretained [])list count:(NSUInteger)n options:(MTL4CommitOptions *)options { [self run:list count:n options:options]; }
- (void)run:(const id<MTL4CommandBuffer> __unsafe_unretained [])list count:(NSUInteger)n options:(MTL4CommitOptions *_Nullable)options {
    NSArray *handlers = options ? objc_getAssociatedObject(options, "wexhandlers") : nil;
    for (NSUInteger i = 0; i < n; i++) {
        WexM4Buffer *w = (WexM4Buffer *)list[i];
        id<MTLCommandBuffer> cb = [inner commandBuffer];
        cb.label = w.label;
        WexM4Run *run = [WexM4Run new];
        run->cb = cb; run->queue = inner; run->sets = [sets arrayByAddingObjectsFromArray:w->sets];
        for (Op op in w->ops) op(run);
        [run end]; cb = run->cb;
        LOG("commit: command buffer %lu of %lu, %lu recorded operations", (unsigned long)i + 1, (unsigned long)n, (unsigned long)w->ops.count);
        if (run->stamps.count || run->resolves.count) {
            NSArray *st = run->stamps, *rs = run->resolves; dispatch_group_t g = pending; BOOL held = !dryRun(); if (held) dispatch_group_enter(g);
            id<MTLCounterSampleBuffer> sbuf = run->sb; NSUInteger nsamples = run->nsb == NSUIntegerMax ? 0 : run->nsb;
            [cb addCompletedHandler:^(id<MTLCommandBuffer> d) {
                double t0 = d.GPUStartTime, t1 = d.GPUEndTime;
                if (t1 <= 0 || t1 < t0) { t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9; t0 = t1; }   // the driver gave no GPU times
                NSData *real = sbuf && nsamples ? [sbuf resolveCounterRange:NSMakeRange(0, nsamples)] : nil;
                const MTLCounterResultTimestamp *ticks = (const MTLCounterResultTimestamp *)real.bytes;
                NSUInteger k = st.count;
                for (NSUInteger j = 0; j < k; j++) {
                    WexM4Heap *h = st[j][0]; NSUInteger idx = [st[j][1] unsignedLongLongValue];
                    if (idx >= h->n) continue;
                    if (((NSArray *)st[j]).count > 2 && ticks && [st[j][2] unsignedLongLongValue] < real.length / sizeof *ticks && ticks[[st[j][2] unsignedLongLongValue]].timestamp != MTLCounterErrorValue) { h->vals[idx] = ticks[[st[j][2] unsignedLongLongValue]].timestamp; continue; }
                    h->vals[idx] = (uint64_t)((t0 + (t1 - t0) * (k > 1 ? (double)j / (k - 1) : 0)) * GPU_HZ);   // no GPU sample: between start and end
                }
                for (void (^b)(void) in rs) b();
                if (held) dispatch_group_leave(g);
            }];
        }
        BOOL last = i == n - 1;
        if (last && handlers.count) {
            dispatch_queue_t q = feedbackQueue ?: dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
            [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
                WexM4Feedback *f = [WexM4Feedback new]; f->e = done.error; f->t0 = done.GPUStartTime; f->t1 = done.GPUEndTime;
                for (MTL4CommitFeedbackHandler h in handlers) dispatch_async(q, ^{ h(f); });
            }];
        }
        if (getenv("WEXMETAL4_LOG")) [cb addCompletedHandler:^(id<MTLCommandBuffer> d) { if (d.error) fprintf(stderr, "wexmetal4: command buffer failed: %s\n", d.error.localizedDescription.UTF8String); }];
        if (!dryRun()) [cb commit];
    }
}
- (void)signalEvent:(id<MTLEvent>)e value:(uint64_t)v { dispatch_group_wait(pending, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)); id<MTLCommandBuffer> cb = [inner commandBuffer]; [cb encodeSignalEvent:e value:v]; if (!dryRun()) [cb commit]; }
- (void)waitForEvent:(id<MTLEvent>)e value:(uint64_t)v { id<MTLCommandBuffer> cb = [inner commandBuffer]; [cb encodeWaitForEvent:e value:v]; if (!dryRun()) [cb commit]; }
- (void)waitForDrawable:(id<MTLDrawable>)d {}
// the application presents the drawable itself afterwards; everything queued so far must be done by then
- (void)signalDrawable:(id<MTLDrawable>)d { id<MTLCommandBuffer> cb = [inner commandBuffer]; if (dryRun()) return; [cb commit]; [cb waitUntilCompleted]; }
- (void)addResidencySet:(id<MTLResidencySet>)s { if (!s) { LOG("addResidencySet: nil ignored (layer.residencySet is nil on this driver)"); return; } @synchronized (sets) { if (![sets containsObject:s]) [sets addObject:s]; } }
- (void)addResidencySets:(const id<MTLResidencySet> __unsafe_unretained [])s count:(NSUInteger)n { for (NSUInteger i = 0; i < n; i++) [self addResidencySet:s[i]]; }
- (void)removeResidencySet:(id<MTLResidencySet>)s { if (!s) return; @synchronized (sets) { [sets removeObject:s]; } }
- (void)removeResidencySets:(const id<MTLResidencySet> __unsafe_unretained [])s count:(NSUInteger)n { for (NSUInteger i = 0; i < n; i++) [self removeResidencySet:s[i]]; }
- (void)updateTextureMappings:(id<MTLTexture>)t heap:(id<MTLHeap>)h operations:(const MTL4UpdateSparseTextureMappingOperation [])o count:(NSUInteger)n { unsupported("sparse textures"); }
- (void)copyTextureMappingsFromTexture:(id<MTLTexture>)s toTexture:(id<MTLTexture>)d operations:(const MTL4CopySparseTextureMappingOperation [])o count:(NSUInteger)n { unsupported("sparse textures"); }
- (void)updateBufferMappings:(id<MTLBuffer>)b heap:(id<MTLHeap>)h operations:(const MTL4UpdateSparseBufferMappingOperation [])o count:(NSUInteger)n { unsupported("sparse buffers"); }
- (void)copyBufferMappingsFromBuffer:(id<MTLBuffer>)s toBuffer:(id<MTLBuffer>)d operations:(const MTL4CopySparseBufferMappingOperation [])o count:(NSUInteger)n { unsupported("sparse buffers"); }
@end

// ---- compiler --------------------------------------------------------------------------------------------------------------
@interface WexM4Compiler : NSObject <MTL4Compiler> { id<MTLDevice> dev; NSString *name; } - (instancetype)initOn:(id<MTLDevice>)d descriptor:(MTL4CompilerDescriptor *)desc; @end
@implementation WexM4Compiler
- (instancetype)initOn:(id<MTLDevice>)d descriptor:(MTL4CompilerDescriptor *)desc { if ((self = [super init])) { dev = d; name = desc.label; } return self; }
- (id<MTLDevice>)device { return dev; }
- (NSString *)label { return name; }
- (id<MTL4PipelineDataSetSerializer>)pipelineDataSetSerializer { return nil; }
- (id<MTLLibrary>)newLibraryWithDescriptor:(MTL4LibraryDescriptor *)d error:(NSError **)e {
    if (!d.source) { if (e) *e = [NSError errorWithDomain:@"wexmetal4" code:4 userInfo:@{NSLocalizedDescriptionKey: @"library descriptor without source"}]; return nil; }
    id<MTLLibrary> l = [dev newLibraryWithSource:d.source options:d.options error:e];
    NSMutableDictionary *tiles = nil;
    // this device's compiler has no imageblocks: tile kernels are made into compute kernels (see tileToCompute) and the rest compiles as it was
    if (!l && [d.source containsString:@"imageblock"]) {
        NSString *text = d.source; tiles = [NSMutableDictionary new];
        NSRegularExpression *kr = [NSRegularExpression regularExpressionWithPattern:@"\\bkernel\\s+void\\s+(\\w+)\\s*\\(" options:0 error:nil];
        for (NSTextCheckingResult *m in [kr matchesInString:d.source options:0 range:NSMakeRange(0, d.source.length)]) {
            NSString *kname = [d.source substringWithRange:[m rangeAtIndex:1]]; NSMutableArray *cols = [NSMutableArray new]; NSString *why = nil;
            NSString *out = tileToCompute(text, kname, cols, &why);
            if (out) { text = out; tiles[kname] = cols; } else if (![why hasPrefix:@"the kernel has no imageblock"]) LOG("tile kernel %s not translated: %s", kname.UTF8String, why.UTF8String);
        }
        if (tiles.count) { NSError *e2 = nil; l = [dev newLibraryWithSource:text options:d.options error:&e2]; if (l) { if (e) *e = nil; LOG("library with %lu tile kernel(s) made as compute kernels", (unsigned long)tiles.count); } else if (e) *e = e2; }
    }
    if (l) objc_setAssociatedObject(l, "wexsrc", @{@"src": d.source, @"tiles": tiles ?: @{}}, OBJC_ASSOCIATION_RETAIN);
    return l;
}
- (id<MTLDynamicLibrary>)newDynamicLibrary:(id<MTLLibrary>)l error:(NSError **)e { return [dev newDynamicLibrary:l error:e]; }
- (id<MTLDynamicLibrary>)newDynamicLibraryWithURL:(NSURL *)u error:(NSError **)e { return [dev newDynamicLibraryWithURL:u error:e]; }
- (id<MTLComputePipelineState>)newComputePipelineStateWithDescriptor:(MTL4ComputePipelineDescriptor *)d compilerTaskOptions:(MTL4CompilerTaskOptions *)o error:(NSError **)e {
    return [self newComputePipelineStateWithDescriptor:d dynamicLinkingDescriptor:nil compilerTaskOptions:o error:e];
}
- (id<MTLComputePipelineState>)newComputePipelineStateWithDescriptor:(MTL4ComputePipelineDescriptor *)d dynamicLinkingDescriptor:(MTL4PipelineStageDynamicLinkingDescriptor *)l compilerTaskOptions:(MTL4CompilerTaskOptions *)o error:(NSError **)e {
    id<MTLFunction> f = function(d.computeFunctionDescriptor, e);
    if (!f) return nil;
    MTLComputePipelineDescriptor *p = [MTLComputePipelineDescriptor new];
    p.computeFunction = f; if (d.label) p.label = d.label;
    p.threadGroupSizeIsMultipleOfThreadExecutionWidth = d.threadGroupSizeIsMultipleOfThreadExecutionWidth;
    if (d.maxTotalThreadsPerThreadgroup) p.maxTotalThreadsPerThreadgroup = d.maxTotalThreadsPerThreadgroup;
    NSMutableArray<id<MTLFunction>> *linked = [NSMutableArray new]; NSMutableDictionary<NSString *, id<MTLFunction>> *named = [NSMutableDictionary new];
    for (MTL4FunctionDescriptor *x in d.staticLinkingDescriptor.functionDescriptors) {
        id<MTLFunction> g = function(x, e); if (!g) return nil;
        [linked addObject:g]; named[g.name] = g;
    }
    for (MTL4FunctionDescriptor *x in d.staticLinkingDescriptor.privateFunctionDescriptors) { id<MTLFunction> g = function(x, e); if (!g) return nil; [linked addObject:g]; }
    for (WexM4Binary *b in l.binaryLinkedFunctions) { [linked addObject:b->fn]; named[b->name] = b->fn; }
    if (linked.count || d.supportBinaryLinking) {
        MTLLinkedFunctions *all = [MTLLinkedFunctions new]; all.functions = linked; p.linkedFunctions = all;
        p.supportAddingBinaryFunctions = d.supportBinaryLinking;
        if (l.maxCallStackDepth) p.maxCallStackDepth = l.maxCallStackDepth;
    }
    id<MTLComputePipelineState> made = [dev newComputePipelineStateWithDescriptor:p options:MTLPipelineOptionNone reflection:nil error:e];
    if (linked.count || d.supportBinaryLinking) handles(made, named);
    return made;
}
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithDescriptor:(MTL4PipelineDescriptor *)d compilerTaskOptions:(MTL4CompilerTaskOptions *)o error:(NSError **)e {
    return [self newRenderPipelineStateWithDescriptor:d dynamicLinkingDescriptor:nil compilerTaskOptions:o error:e];
}
- (id<MTLRenderPipelineState>)newRenderPipelineStateWithDescriptor:(MTL4PipelineDescriptor *)d dynamicLinkingDescriptor:(MTL4RenderPipelineDynamicLinkingDescriptor *)dl compilerTaskOptions:(MTL4CompilerTaskOptions *)o error:(NSError **)e {
    id<MTLDevice> device = dev; PipelineBuilder b;
    NSMutableDictionary *vnamed = [NSMutableDictionary new], *fnamed = [NSMutableDictionary new]; NSMutableArray *vlinked = [NSMutableArray new], *flinked = [NSMutableArray new];
    if ([d isKindOfClass:[MTL4RenderPipelineDescriptor class]]) {
        MTL4RenderPipelineDescriptor *rd = (id)d;
        for (MTL4FunctionDescriptor *x in rd.vertexStaticLinkingDescriptor.functionDescriptors) { id<MTLFunction> g = function(x, e); if (!g) return nil; vnamed[g.name] = g; if (libraryOf(x) != libraryOf(rd.vertexFunctionDescriptor)) [vlinked addObject:g]; }
        for (MTL4FunctionDescriptor *x in rd.fragmentStaticLinkingDescriptor.functionDescriptors) { id<MTLFunction> g = function(x, e); if (!g) return nil; fnamed[g.name] = g; if (libraryOf(x) != libraryOf(rd.fragmentFunctionDescriptor)) [flinked addObject:g]; }
        for (WexM4Binary *x in dl.vertexLinkingDescriptor.binaryLinkedFunctions) if (x->from != libraryOf(rd.vertexFunctionDescriptor)) [vlinked addObject:x->fn];
        for (WexM4Binary *x in dl.fragmentLinkingDescriptor.binaryLinkedFunctions) if (x->from != libraryOf(rd.fragmentFunctionDescriptor)) [flinked addObject:x->fn];
    }
    if ([d isKindOfClass:[MTL4RenderPipelineDescriptor class]]) { MTL4RenderPipelineDescriptor *c = [(MTL4RenderPipelineDescriptor *)d copy]; b = ^id<MTLRenderPipelineState>(MTLPixelFormat dp, MTLPixelFormat st, NSError **er) { return renderPipeline(device, c, vlinked, flinked, dp, st, er); }; }
    else if ([d isKindOfClass:[MTL4MeshRenderPipelineDescriptor class]]) { MTL4MeshRenderPipelineDescriptor *c = [(MTL4MeshRenderPipelineDescriptor *)d copy]; b = ^id<MTLRenderPipelineState>(MTLPixelFormat dp, MTLPixelFormat st, NSError **er) { return meshPipeline(device, c, dp, st, er); }; }
    else if ([d isKindOfClass:[MTL4TileRenderPipelineDescriptor class]]) {
        MTL4TileRenderPipelineDescriptor *t = (id)d;
        if (![t.tileFunctionDescriptor isKindOfClass:[MTL4LibraryFunctionDescriptor class]]) { if (e) *e = [NSError errorWithDomain:@"wexmetal4" code:8 userInfo:@{NSLocalizedDescriptionKey: @"tile function: only plain library functions are handled"}]; return nil; }
        MTL4LibraryFunctionDescriptor *lf = (id)t.tileFunctionDescriptor; NSDictionary *info = lf.library ? objc_getAssociatedObject(lf.library, "wexsrc") : nil;
        NSArray *colors = info[@"tiles"][lf.name];
        if (!colors) {
            // Not rewritten: fine when nothing in it is tile memory (it reads and writes buffers and textures only). A library
            // not made from source here cannot be rewritten, and one that mentions imageblocks is left alone.
            SEL s = NSSelectorFromString(@"libraryDataContents");
            NSData *data = !info && [(id)lf.library respondsToSelector:s] ? ((NSData *(*)(id, SEL))[(id)lf.library methodForSelector:s])(lf.library, s) : nil;
            // no data: compiled from source by this device, whose compiler refuses imageblocks
            if (data && memmem(data.bytes, data.length, "imageblock", 10)) { if (e) *e = [NSError errorWithDomain:@"wexmetal4" code:9 userInfo:@{NSLocalizedDescriptionKey: @"tile function: uses an imageblock and the library was not made from source by this compiler"}]; return nil; }
            colors = @[];
        }
        id<MTLFunction> cf = [lf.library newFunctionWithName:lf.name];
        id<MTLComputePipelineState> cp = cf ? [dev newComputePipelineStateWithFunction:cf error:e] : nil;
        if (!cp) { LOG("tile pipeline FAILED: compute build"); return nil; }
        WexM4TilePipeline *made = [WexM4TilePipeline new]; made->pso = cp; made->colors = colors; made->dev = dev; made.label = t.label;
        LOG("tile pipeline built as a compute kernel over %lu attachment(s)", (unsigned long)colors.count); return made;
    }
    else { unsupported("this kind of render pipeline"); if (e) *e = [NSError errorWithDomain:@"wexmetal4" code:5 userInfo:@{NSLocalizedDescriptionKey: @"this kind of render pipeline is not emulated"}]; return nil; }
    WexM4Pipeline *made = [[WexM4Pipeline alloc] initWith:b error:e];
    MTL4RenderPipelineDescriptor *pr = (id)d;   // the mesh descriptor has the same two properties
    [made outputs:pr.colorAttachments inherited:pr.colorAttachmentMappingState == MTL4LogicalToPhysicalColorAttachmentMappingStateInherited];
    if (made && [d isKindOfClass:[MTL4RenderPipelineDescriptor class]]) {
        made->vlib = libraryOf(pr.vertexFunctionDescriptor); made->flib = libraryOf(pr.fragmentFunctionDescriptor);
        made->vnamed = vnamed; made->fnamed = fnamed; made->vlinked = vlinked; made->flinked = flinked;
    } LOG("render pipeline %s%s", made ? "built" : "FAILED: ", made ? "" : (e && *e ? [*e localizedDescription].UTF8String : "?")); return made;
}
- (id<MTLRenderPipelineState>)newRenderPipelineStateBySpecializationWithDescriptor:(MTL4PipelineDescriptor *)d pipeline:(id<MTLRenderPipelineState>)p error:(NSError **)e { return [self newRenderPipelineStateWithDescriptor:d compilerTaskOptions:(MTL4CompilerTaskOptions *)NULL error:e]; }
- (id<MTL4BinaryFunction>)newBinaryFunctionWithDescriptor:(MTL4BinaryFunctionDescriptor *)d compilerTaskOptions:(MTL4CompilerTaskOptions *)o error:(NSError **)e {
    id<MTLFunction> f = function(d.functionDescriptor, e); if (!f) return nil;
    WexM4Binary *b = [WexM4Binary new]; b->fn = f; b->name = [d.name copy] ?: f.name; b->from = libraryOf(d.functionDescriptor); return b;
}
- (id<MTL4MachineLearningPipelineState>)newMachineLearningPipelineStateWithDescriptor:(MTL4MachineLearningPipelineDescriptor *)d error:(NSError **)e { return mlPipeline(dev, d, e); }
// the asynchronous forms: done before they return
- (id<MTL4CompilerTask>)finished { WexM4Task *t = [WexM4Task new]; t->owner = self; return t; }
- (id<MTL4CompilerTask>)newLibraryWithDescriptor:(MTL4LibraryDescriptor *)d completionHandler:(MTLNewLibraryCompletionHandler)h { NSError *e = nil; id l = [self newLibraryWithDescriptor:d error:&e]; h(l, e); return [self finished]; }
- (id<MTL4CompilerTask>)newDynamicLibrary:(id<MTLLibrary>)l completionHandler:(MTLNewDynamicLibraryCompletionHandler)h { NSError *e = nil; id r = [self newDynamicLibrary:l error:&e]; h(r, e); return [self finished]; }
- (id<MTL4CompilerTask>)newDynamicLibraryWithURL:(NSURL *)u completionHandler:(MTLNewDynamicLibraryCompletionHandler)h { NSError *e = nil; id r = [self newDynamicLibraryWithURL:u error:&e]; h(r, e); return [self finished]; }
- (id<MTL4CompilerTask>)newComputePipelineStateWithDescriptor:(MTL4ComputePipelineDescriptor *)d compilerTaskOptions:(MTL4CompilerTaskOptions *)o completionHandler:(MTLNewComputePipelineStateCompletionHandler)h { NSError *e = nil; id p = [self newComputePipelineStateWithDescriptor:d compilerTaskOptions:o error:&e]; h(p, e); return [self finished]; }
- (id<MTL4CompilerTask>)newComputePipelineStateWithDescriptor:(MTL4ComputePipelineDescriptor *)d dynamicLinkingDescriptor:(MTL4PipelineStageDynamicLinkingDescriptor *)l compilerTaskOptions:(MTL4CompilerTaskOptions *)o completionHandler:(MTLNewComputePipelineStateCompletionHandler)h { NSError *e = nil; id p = [self newComputePipelineStateWithDescriptor:d dynamicLinkingDescriptor:l compilerTaskOptions:o error:&e]; h(p, e); return [self finished]; }
- (id<MTL4CompilerTask>)newRenderPipelineStateWithDescriptor:(MTL4PipelineDescriptor *)d compilerTaskOptions:(MTL4CompilerTaskOptions *)o completionHandler:(MTLNewRenderPipelineStateCompletionHandler)h { NSError *e = nil; id p = [self newRenderPipelineStateWithDescriptor:d compilerTaskOptions:o error:&e]; h(p, e); return [self finished]; }
- (id<MTL4CompilerTask>)newRenderPipelineStateWithDescriptor:(MTL4PipelineDescriptor *)d dynamicLinkingDescriptor:(MTL4RenderPipelineDynamicLinkingDescriptor *)l compilerTaskOptions:(MTL4CompilerTaskOptions *)o completionHandler:(MTLNewRenderPipelineStateCompletionHandler)h { return [self newRenderPipelineStateWithDescriptor:d compilerTaskOptions:o completionHandler:h]; }
- (id<MTL4CompilerTask>)newRenderPipelineStateBySpecializationWithDescriptor:(MTL4PipelineDescriptor *)d pipeline:(id<MTLRenderPipelineState>)p completionHandler:(MTLNewRenderPipelineStateCompletionHandler)h { return [self newRenderPipelineStateWithDescriptor:d compilerTaskOptions:nil completionHandler:h]; }
- (id<MTL4CompilerTask>)newBinaryFunctionWithDescriptor:(MTL4BinaryFunctionDescriptor *)d compilerTaskOptions:(MTL4CompilerTaskOptions *)o completionHandler:(MTL4NewBinaryFunctionCompletionHandler)h { NSError *e = nil; id f = [self newBinaryFunctionWithDescriptor:d compilerTaskOptions:o error:&e]; h(f, e); return [self finished]; }
- (id<MTL4CompilerTask>)newMachineLearningPipelineStateWithDescriptor:(MTL4MachineLearningPipelineDescriptor *)d completionHandler:(MTL4NewMachineLearningPipelineStateCompletionHandler)h { NSError *e = nil; id f = [self newMachineLearningPipelineStateWithDescriptor:d error:&e]; h(f, e); return [self finished]; }
@end

// The methods replaced below are "new..." ones: their callers take ownership of the result (+1), a block returns +0.
static id owned(id o);
// ---- tensors: the driver makes none. One is a buffer for the data and a small one that says where and how big, which is
// what a kernel really gets (wexlink.mm, emulateTensors). Its id is that second buffer's address.
@interface WexTensor : NSObject { @public id<MTLDevice> dev; id<MTLBuffer> data, info; NSUInteger offset; MTLTensorExtents *dims, *strides; MTLTensorDataType type; MTLTensorUsage usage; }
@property (copy) NSString *label; @end
static NSUInteger tensorElement(MTLTensorDataType t) {
    switch ((MTLDataType)t) {
        case MTLDataTypeFloat: case MTLDataTypeInt: case MTLDataTypeUInt: return 4;
        case MTLDataTypeHalf: case MTLDataTypeBFloat: case MTLDataTypeShort: case MTLDataTypeUShort: return 2;
        case MTLDataTypeChar: case MTLDataTypeUChar: return 1;
        default: return 0;   // 4 bit types
    }
}
@implementation WexTensor
- (id<MTLDevice>)device { return dev; }
- (MTLResourceID)gpuResourceID { MTLResourceID r; uint64_t a = info.gpuAddress; memcpy(&r, &a, 8); return r; }
- (id<MTLBuffer>)buffer { return data; }
- (NSUInteger)bufferOffset { return offset; }
- (MTLTensorExtents *)dimensions { return dims; }
- (MTLTensorExtents *)strides { return strides; }
- (MTLTensorDataType)dataType { return type; }
- (MTLTensorUsage)usage { return usage; }
- (MTLStorageMode)storageMode { return data.storageMode; }
- (MTLCPUCacheMode)cpuCacheMode { return data.cpuCacheMode; }
- (MTLHazardTrackingMode)hazardTrackingMode { return data.hazardTrackingMode; }
- (MTLResourceOptions)resourceOptions { return data.resourceOptions; }
- (NSUInteger)allocatedSize { return data.allocatedSize; }
// element by element: a slice of the tensor on one side, packed by the caller's strides on the other
- (void)copy:(char *)bytes strides:(MTLTensorExtents *)bs origin:(MTLTensorExtents *)o extents:(MTLTensorExtents *)n in:(BOOL)in {
    NSUInteger e = tensorElement(type), rank = dims.rank;
    if (data.storageMode == MTLStorageModePrivate) { unsupported("tensor bytes of private storage"); return; }
    NSUInteger total = 1;
    for (NSUInteger d = 0; d < rank; d++) { NSInteger v = [n extentAtDimensionIndex:d], at = [o extentAtDimensionIndex:d]; if (at < 0 || v < 0 || at + v > [dims extentAtDimensionIndex:d]) { unsupported("tensor slice out of range"); return; } total *= v; }
    for (NSUInteger i = 0; i < total; i++) {
        NSUInteger left = i, mine = 0, theirs = 0;
        for (NSUInteger d = 0; d < rank; d++) { NSUInteger v = [n extentAtDimensionIndex:d], k = left % v; left /= v; mine += (k + [o extentAtDimensionIndex:d]) * [strides extentAtDimensionIndex:d]; theirs += k * [bs extentAtDimensionIndex:d]; }
        char *a = (char *)data.contents + offset + mine * e, *b = bytes + theirs * e;
        if (in) memcpy(a, b, e); else memcpy(b, a, e);
    }
}
- (void)replaceSliceOrigin:(MTLTensorExtents *)o sliceDimensions:(MTLTensorExtents *)n withBytes:(const void *)b strides:(MTLTensorExtents *)s { [self copy:(char *)b strides:s origin:o extents:n in:YES]; }
- (void)getBytes:(void *)b strides:(MTLTensorExtents *)s fromSliceOrigin:(MTLTensorExtents *)o sliceDimensions:(MTLTensorExtents *)n { [self copy:(char *)b strides:s origin:o extents:n in:NO]; }
@end
static id<MTLBuffer> tensorInfo(id tensor) { return [tensor isKindOfClass:WexTensor.class] ? ((WexTensor *)tensor)->info : nil; }
// the strides (given, or packed with dimension 0 fastest) and the bytes they span; 0 when there is no such tensor
static NSUInteger tensorLayout(MTLTensorDescriptor *d, MTLTensorExtents *__strong *out) {
    NSUInteger rank = d.dimensions.rank, e = tensorElement(d.dataType), packed = 1, last = 0; NSInteger s[16];
    if (!e || !rank || rank > 16) return 0;
    for (NSUInteger i = 0; i < rank; i++) {
        NSInteger n = [d.dimensions extentAtDimensionIndex:i]; if (n <= 0) return 0;
        s[i] = d.strides ? [d.strides extentAtDimensionIndex:i] : (NSInteger)packed; packed *= n; last += (n - 1) * s[i];
    }
    if (out) *out = [[MTLTensorExtents alloc] initWithRank:rank values:s];
    return (last + 1) * e;
}
static id newTensor(id<MTLDevice> dev, MTLTensorDescriptor *d, id<MTLBuffer> b, NSUInteger offset, NSError **error) {
    MTLTensorExtents *s = nil; NSUInteger n = tensorLayout(d, &s);
    if (n && !b) b = [dev newBufferWithLength:n options:d.storageMode << MTLResourceStorageModeShift];
    if (!n || !b || offset + n > b.length) {
        if (error) *error = [NSError errorWithDomain:@"MTLTensorDomain" code:1 userInfo:@{NSLocalizedDescriptionKey: @"tensor type, size or buffer not supported on this device"}];
        return nil;
    }
    WexTensor *t = [WexTensor new]; t->dev = dev; t->data = b; t->offset = offset; t->type = d.dataType; t->usage = d.usage;
    NSInteger v[16]; for (NSUInteger i = 0; i < s.rank; i++) v[i] = [d.dimensions extentAtDimensionIndex:i];
    t->dims = [[MTLTensorExtents alloc] initWithRank:s.rank values:v]; t->strides = s;
    uint64_t table[33] = {b.gpuAddress + offset};
    for (NSUInteger i = 0; i < s.rank; i++) { table[1 + i] = [s extentAtDimensionIndex:i] * tensorElement(d.dataType); table[17 + i] = v[i]; }
    t->info = [dev newBufferWithBytes:table length:sizeof table options:MTLResourceStorageModeShared];
    objc_setAssociatedObject(t->info, &tensorData, b, OBJC_ASSOCIATION_RETAIN);
    @synchronized (registryLock) { byId[t->info.gpuAddress] = t; }   // the machine learning encoder finds the tensor by its id
    return t;
}

// ---- machine learning: the graph of a .mtlpackage, on the CPU --------------------------------------------------------------
@interface WexMLLibrary : NSObject { @public NSURL *url; id<MTLDevice> dev; } @property (copy) NSString *label; @end
@implementation WexMLLibrary
- (id<MTLDevice>)device { return dev; }
- (NSArray<NSString *> *)functionNames { return @[@"main"]; }
@end
@interface WexMLBinding : NSObject <MTLTensorBinding> { @public NSString *name; NSUInteger index; BOOL output; MTLTensorDataType type; MTLTensorExtents *dims; } @end
@implementation WexMLBinding
- (NSString *)name { return name; }
- (MTLBindingType)type { return MTLBindingTypeTensor; }
- (MTLBindingAccess)access { return output ? MTLBindingAccessReadWrite : MTLBindingAccessReadOnly; }
- (NSUInteger)index { return index; }
- (BOOL)isUsed { return YES; }
- (BOOL)isArgument { return YES; }
- (MTLTensorDataType)tensorDataType { return type; }
- (MTLDataType)indexType { return MTLDataTypeInt; }
- (MTLTensorExtents *)dimensions { return dims; }
@end
@interface WexMLReflection : NSObject { @public NSArray *bindings; } @end
@implementation WexMLReflection
- (NSArray *)bindings { return bindings; }
@end
@interface WexMLPipeline : NSObject { @public id<MTLDevice> dev; Graph graph; id<MTLLibrary> kernels; NSMutableDictionary *weights; WexMLReflection *reflection; } @property (copy) NSString *label; @end
@implementation WexMLPipeline
- (id<MTLDevice>)device { return dev; }
- (id)reflection { return reflection; }
- (NSUInteger)intermediatesHeapSize { return 4096; }   // nothing is kept in it; a heap of no size cannot be made
- (NSUInteger)allocatedSize { return 0; }
@end
static id mlPipeline(id<MTLDevice> dev, MTL4MachineLearningPipelineDescriptor *d, NSError **e) {
    MTL4LibraryFunctionDescriptor *f = (MTL4LibraryFunctionDescriptor *)d.machineLearningFunctionDescriptor;
    WexMLLibrary *l = [f isKindOfClass:MTL4LibraryFunctionDescriptor.class] && [(id)f.library isKindOfClass:WexMLLibrary.class] ? (WexMLLibrary *)f.library : nil;
    Graph graph;
    NSString *why = l ? graphParse(l->url, graph) : @"not a machine learning package this can read";
    // run it once on zeros: an operation that is not written yet is reported now, not at the first dispatch
    if (!why) {
        NSMutableDictionary *zeros = [NSMutableDictionary new];
        for (auto &in : graph.inputs) {
            const Node &n = graph.nodes[in.second];
            zeros[@(in.first.c_str())] = [NSMutableData dataWithLength:wexml::count(n.t.shape) * (n.half ? 2 : 4)];
        }
        NSString *failed = nil; if (!graphRun(graph, zeros, &failed)) why = failed ?: @"the graph did not run";
    }
    if (why) {
        unsupported(why.UTF8String);
        if (e) *e = [NSError errorWithDomain:@"wexmetal4" code:7 userInfo:@{NSLocalizedDescriptionKey: why}];
        return nil;
    }
    WexMLPipeline *p = [WexMLPipeline new]; p->dev = dev; p->graph = graph; p->weights = [NSMutableDictionary new]; p.label = d.label;
    if (!getenv("WEXML_CPU") && graphFitsGPU(graph)) {
        NSError *bad = nil; p->kernels = graphKernels(dev, &bad);
        if (!p->kernels) LOG("machine learning kernels did not build: %s", bad.localizedDescription.UTF8String);
    }
    LOG("machine learning pipeline: %lu steps, on the %s", (unsigned long)graph.nodes.size(), p->kernels ? "GPU" : "CPU");
    NSMutableArray *bindings = [NSMutableArray new];
    auto bind = ^(const std::pair<std::string, int> &io, BOOL output) {
        const Node &n = p->graph.nodes[io.second];
        WexMLBinding *b = [WexMLBinding new]; b->name = @(io.first.c_str()); b->index = bindings.count; b->output = output;
        b->type = n.half ? MTLTensorDataTypeFloat16 : n.integer ? MTLTensorDataTypeInt32 : MTLTensorDataTypeFloat32;
        NSInteger v[16]; NSUInteger rank = MIN(n.t.shape.size(), (size_t)16);
        for (NSUInteger i = 0; i < rank; i++) v[i] = n.t.shape[rank - 1 - i];   // Metal counts the innermost dimension first
        b->dims = [[MTLTensorExtents alloc] initWithRank:rank values:v];
        [bindings addObject:b];
    };
    for (auto &in : graph.inputs) bind(in, NO);
    for (auto &out : graph.outputs) bind(out, YES);
    p->reflection = [WexMLReflection new]; p->reflection->bindings = bindings;
    return p;
}
// the tensor in each slot of the pipeline, or nil with the reason printed
static NSArray<WexTensor *> *mlTensors(WexMLPipeline *p, const Bindings &t) {
    NSMutableArray<WexTensor *> *tensors = [NSMutableArray new];
    for (WexMLBinding *b in p->reflection->bindings) {
        id o = b->index < t.nb ? objectFor(t.buffer[b->index]) : nil;
        WexTensor *x = [o isKindOfClass:WexTensor.class] ? o : nil;
        BOOL fits = x && x->type == b->type && x->dims.rank == b->dims.rank && !(x->offset % tensorElement(x->type));
        for (NSUInteger i = 0; fits && i < b->dims.rank; i++) fits = [x->dims extentAtDimensionIndex:i] == [b->dims extentAtDimensionIndex:i];
        if (!fits) { fprintf(stderr, "wexmetal4: unsupported: machine learning slot %lu (%s) has no tensor of the right shape and type\n", (unsigned long)b->index, b->name.UTF8String); return nil; }
        [tensors addObject:x];
    }
    return tensors;
}
static void encodeML(WexM4Run *r, WexMLPipeline *p, NSArray<WexTensor *> *tensors) {
    std::map<std::string, GraphTensor> io;
    for (WexMLBinding *b in p->reflection->bindings) {
        WexTensor *x = tensors[b->index];
        GraphTensor g; g.buffer = x->data; g.offset = x->offset;
        for (NSUInteger i = x->strides.rank; i-- > 0;) g.strides.push_back([x->strides extentAtDimensionIndex:i]);
        io[b->name.UTF8String] = g;
    }
    [r end];
    id<MTLComputeCommandEncoder> e = [r->cb computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];   // see mlgpu.h
    // a long graph is cut into several command buffers of the queue (one that runs too long resets the GPU)
    __block id<MTLComputeCommandEncoder> last = e;
    NSString *why = graphEncode(p->graph, p->kernels, e, io, p->weights, ^(id<MTLComputeCommandEncoder> old) {
        [old endEncoding];
        id<MTLCommandBuffer> full = r->cb;
        if (!getenv("WEXMETAL4_DRYRUN")) [full commit];
        r->cb = [r->queue commandBuffer]; r->cb.label = full.label;
        return last = [r->cb computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
    }, getenv("WEXML_BUDGET") ? atof(getenv("WEXML_BUDGET")) : 1e8);
    [last endEncoding]; r->lastPipeline = nil;
    if (why) unsupported(why.UTF8String);
}
static void runMLShared(WexMLPipeline *p, NSArray<WexTensor *> *tensors) {
    NSMutableDictionary *inputs = [NSMutableDictionary new];
    NSArray<WexMLBinding *> *bindings = p->reflection->bindings;
    NSInteger zero[16] = {0}, packed[16];
    for (WexMLBinding *b in bindings) {
        WexTensor *x = tensors[b->index];
        NSUInteger n = 1; for (NSUInteger i = 0; i < x->dims.rank; i++) { packed[i] = n; n *= [x->dims extentAtDimensionIndex:i]; }
        if (b->output) continue;
        NSMutableData *d = [NSMutableData dataWithLength:n * tensorElement(x->type)];
        [x getBytes:d.mutableBytes strides:[[MTLTensorExtents alloc] initWithRank:x->dims.rank values:packed]
            fromSliceOrigin:[[MTLTensorExtents alloc] initWithRank:x->dims.rank values:zero] sliceDimensions:x->dims];
        inputs[b->name] = d;
    }
    NSString *why = nil;
    NSDictionary<NSString *, NSData *> *results = graphRun(p->graph, inputs, &why);
    if (!results) { unsupported(why.UTF8String); return; }
    for (WexMLBinding *b in bindings) {
        if (!b->output) continue;
        WexTensor *x = tensors[b->index];
        NSUInteger n = 1; for (NSUInteger i = 0; i < x->dims.rank; i++) { packed[i] = n; n *= [x->dims extentAtDimensionIndex:i]; }
        NSData *d = results[b->name];
        if (d.length != n * tensorElement(x->type)) { unsupported("machine learning result of another size"); return; }
        [x replaceSliceOrigin:[[MTLTensorExtents alloc] initWithRank:x->dims.rank values:zero] sliceDimensions:x->dims withBytes:d.bytes
                      strides:[[MTLTensorExtents alloc] initWithRank:x->dims.rank values:packed]];
    }
}
// The CPU cannot read a private tensor: each private buffer is copied to shared memory (once, however many tensors it holds),
// the graph runs on those, and the buffers the outputs live in are copied back.
static void runML(WexM4Run *r, WexMLPipeline *p, NSArray<WexTensor *> *tensors) {
    std::map<void *, id<MTLBuffer>> staged;   // private buffer -> its shared copy
    std::vector<std::pair<WexTensor *, id<MTLBuffer>>> swapped;   // tensor, its private buffer
    for (WexTensor *x in tensors)
        if (x->data.storageMode == MTLStorageModePrivate) {
            void *key = (__bridge void *)x->data;
            if (!staged.count(key)) staged[key] = [p->dev newBufferWithLength:x->data.length options:MTLResourceStorageModeShared];
            swapped.push_back({x, x->data});
        }
    if (!swapped.empty()) {
        id<MTLCommandBuffer> cb = [r->queue commandBuffer];
        id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
        for (auto &kv : staged) [bl copyFromBuffer:(__bridge id<MTLBuffer>)kv.first sourceOffset:0 toBuffer:kv.second destinationOffset:0 size:kv.second.length];
        [bl endEncoding]; [cb commit]; [cb waitUntilCompleted];
        for (auto &t : swapped) t.first->data = staged[(__bridge void *)t.second];
    }
    runMLShared(p, tensors);
    if (swapped.empty()) return;
    for (auto &t : swapped) t.first->data = t.second;
    NSMutableSet *back = [NSMutableSet set];
    id<MTLCommandBuffer> cb = [r->queue commandBuffer];
    id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
    for (WexMLBinding *b in p->reflection->bindings) {
        WexTensor *x = tensors[b->index];
        void *key = (__bridge void *)x->data;
        if (!b->output || !staged.count(key) || [back containsObject:@((uintptr_t)key)]) continue;
        [back addObject:@((uintptr_t)key)];
        [bl copyFromBuffer:staged[key] sourceOffset:0 toBuffer:x->data destinationOffset:0 size:staged[key].length];
    }
    [bl endEncoding]; [cb commit]; [cb waitUntilCompleted];
}
@interface WexM4ML : NSObject { @public WexM4Buffer *owner; WexMLPipeline *pipeline; WexM4Table *table; } @property (copy) NSString *label; @end
@implementation WexM4ML
- (id<MTL4CommandBuffer>)commandBuffer { return owner; }
- (void)setPipelineState:(id)s { pipeline = s; }
- (void)setArgumentTable:(id<MTL4ArgumentTable>)t { table = (WexM4Table *)t; }
- (void)dispatchNetworkWithIntermediatesHeap:(id<MTLHeap>)heap {
    WexMLPipeline *p = pipeline; if (!p || !table) { unsupported("network without a pipeline or argument table"); return; }
    NSArray<WexTensor *> *tensors = mlTensors(p, table->b); if (!tensors) return;
    if (p->kernels) [owner record:^(WexM4Run *r) { encodeML(r, p, tensors); }];
    else [owner record:^(WexM4Run *r) { [r sync]; if (!getenv("WEXMETAL4_DRYRUN")) runML(r, p, tensors); }];
}
- (void)barrierAfterQueueStages:(MTLStages)a beforeStages:(MTLStages)b visibilityOptions:(MTL4VisibilityOptions)v {}
- (void)barrierAfterStages:(MTLStages)a beforeQueueStages:(MTLStages)b visibilityOptions:(MTL4VisibilityOptions)v {}
- (void)barrierAfterEncoderStages:(MTLStages)a beforeEncoderStages:(MTLStages)b visibilityOptions:(MTL4VisibilityOptions)v {}
- (void)updateFence:(id<MTLFence>)f afterEncoderStages:(MTLStages)s {}
- (void)waitForFence:(id<MTLFence>)f beforeEncoderStages:(MTLStages)s {}
- (void)insertDebugSignpost:(NSString *)s {}
- (void)pushDebugGroup:(NSString *)s {}
- (void)popDebugGroup {}
- (void)endEncoding {}
@end
static id makeML(WexM4Buffer *buffer) { WexM4ML *m = [WexM4ML new]; m->owner = buffer; return m; }
static id owned(id o) { if (o) CFRetain((__bridge CFTypeRef)o); return o; }
// ---- hooks -----------------------------------------------------------------------------------------------------------------
static void trackBuffers(Class c, BOOL heap) {
    if (!c) return;
    SEL a = @selector(newBufferWithLength:options:);
    __block IMP oa = swap(c, a, ^id(id self, NSUInteger n, MTLResourceOptions o) { LOG("newBuffer %lu bytes", (unsigned long)n); id b = ((id (*)(id, SEL, NSUInteger, MTLResourceOptions))oa)(self, a, n, o); track(b); return b; });
    if (heap) {
        SEL p = @selector(newBufferWithLength:options:offset:);
        __block IMP op = swap(c, p, ^id(id self, NSUInteger n, MTLResourceOptions o, NSUInteger off) { id b = ((id (*)(id, SEL, NSUInteger, MTLResourceOptions, NSUInteger))op)(self, p, n, o, off); track(b); return b; });
        return;
    }
    SEL b = @selector(newBufferWithBytes:length:options:);
    __block IMP ob = swap(c, b, ^id(id self, const void *bytes, NSUInteger n, MTLResourceOptions o) { id r = ((id (*)(id, SEL, const void *, NSUInteger, MTLResourceOptions))ob)(self, b, bytes, n, o); track(r); return r; });
    SEL nc = @selector(newBufferWithBytesNoCopy:length:options:deallocator:);
    __block IMP onc = swap(c, nc, ^id(id self, void *bytes, NSUInteger n, MTLResourceOptions o, void (^d)(void *, NSUInteger)) { id r = ((id (*)(id, SEL, void *, NSUInteger, MTLResourceOptions, id))onc)(self, nc, bytes, n, o, d); track(r); return r; });
}
// A texture or sampler has no id on this driver until an argument encoder has written it: do that once, then the driver's own
// id is the one a shader reads out of a buffer.
static MTLResourceID realId(id obj, MTLResourceID now) {
    if (now._impl) return now;
    BOOL tex = [obj conformsToProtocol:@protocol(MTLTexture)], smp = [obj conformsToProtocol:@protocol(MTLSamplerState)];
    if (!tex && !smp) return now;
    static id<MTLArgumentEncoder> enc; static id<MTLBuffer> scratch; static dispatch_once_t once; static NSLock *lock;
    dispatch_once(&once, ^{
        lock = [NSLock new];
        id<MTLDevice> d = [obj device];
        NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\nstruct A { texture2d<float> t [[id(0)]]; sampler s [[id(1)]]; };\nkernel void wexm4_ids(constant A &a [[buffer(0)]], device float4 *o [[buffer(1)]]) { o[0] = a.t.sample(a.s, float2(0.5)); }\n";
        NSError *e = nil; id<MTLLibrary> l = [d newLibraryWithSource:src options:nil error:&e];
        id<MTLFunction> f = [l newFunctionWithName:@"wexm4_ids"];
        enc = [f newArgumentEncoderWithBufferIndex:0];
        scratch = [d newBufferWithLength:256 options:MTLResourceStorageModeShared];
        if (!enc) fprintf(stderr, "wexmetal4: no argument encoder for resource ids: %s\n", e.localizedDescription.UTF8String ?: "?");
    });
    if (!enc) return now;
    [lock lock];
    memset(scratch.contents, 0, 256); [enc setArgumentBuffer:scratch offset:0];
    if (tex) [enc setTexture:obj atIndex:0]; else [enc setSamplerState:obj atIndex:1];
    uint64_t v = ((uint64_t *)scratch.contents)[tex ? 0 : 1];
    [lock unlock];
    return (MTLResourceID){v};
}
// ids for textures, samplers and the like: the driver gives 0
static void giveIds(const char *name) {
    Class c = objc_getClass(name);
    if (!c) return;
    SEL s = @selector(gpuResourceID);
    __block IMP o = swap(c, s, ^MTLResourceID(id self) {
        MTLResourceID r = ((MTLResourceID (*)(id, SEL))o)(self, s);
        if (!r._impl) r = realId(self, ((MTLResourceID (*)(id, SEL))o)(self, s));   // the driver hands the id out once the object has been encoded into an argument buffer
        static char key;
        NSNumber *mine = objc_getAssociatedObject(self, &key);
        if (r._impl) { @synchronized (registryLock) { byId[r._impl] = self; } return r; }
        if (!mine) { @synchronized (registryLock) { mine = @(nextId); nextId += 0x100; byId[mine.unsignedLongLongValue] = self; } objc_setAssociatedObject(self, &key, mine, OBJC_ASSOCIATION_RETAIN); }
        return (MTLResourceID){mine.unsignedLongLongValue};
    });
}
// A texture view pool: ids in a row, as programs count from the first one. Like other made-up ids they work through
// argument tables, not written into a program's own buffers.
@interface WexM4ViewPool : NSObject <MTLTextureViewPool> { @public id<MTLDevice> dev; uint64_t base; NSUInteger n; NSMutableArray *views; NSString *name; } @end
@implementation WexM4ViewPool
- (MTLResourceID)baseResourceID { return (MTLResourceID){base}; }
- (NSUInteger)resourceViewCount { return n; }
- (id<MTLDevice>)device { return dev; }
- (NSString *)label { return name; }
- (MTLResourceID)put:(id<MTLTexture>)t at:(NSUInteger)i {
    if (i >= n || !t) { unsupported("texture view outside the pool, or no view"); return (MTLResourceID){0}; }
    views[i] = t; @synchronized (registryLock) { byId[base + i] = t; } return (MTLResourceID){base + i};
}
- (MTLResourceID)setTextureView:(id<MTLTexture>)t atIndex:(NSUInteger)i { return [self put:t at:i]; }
- (MTLResourceID)setTextureView:(id<MTLTexture>)t descriptor:(MTLTextureViewDescriptor *)d atIndex:(NSUInteger)i { return [self put:[t newTextureViewWithDescriptor:d] at:i]; }
- (MTLResourceID)setTextureViewFromBuffer:(id<MTLBuffer>)b descriptor:(MTLTextureDescriptor *)d offset:(NSUInteger)o bytesPerRow:(NSUInteger)row atIndex:(NSUInteger)i {
    return [self put:[b newTextureWithDescriptor:d offset:o bytesPerRow:row] at:i];
}
- (MTLResourceID)copyResourceViewsFromPool:(id<MTLResourceViewPool>)from sourceRange:(NSRange)r destinationIndex:(NSUInteger)at {
    WexM4ViewPool *f = (WexM4ViewPool *)from;
    for (NSUInteger k = 0; k < r.length && r.location + k < f->n; k++) if (f->views[r.location + k] != NSNull.null) [self put:f->views[r.location + k] at:at + k];
    return (MTLResourceID){base + at};
}
@end
// Questions and calls of the current API that this driver has no method for: Metal's own stand-ins throw. Added always.
static void missingMethods(Class c) {
    auto add = ^(Class k, const char *sel, id block, const char *types) { if (k) class_replaceMethod(k, sel_registerName(sel), imp_implementationWithBlock(block), types); };
    add(c, "supportsPlacementSparse", ^BOOL(id self) { return NO; }, "c@:");
    add(c, "sparseTileSizeWithTextureType:pixelFormat:sampleCount:sparsePageSize:", ^MTLSize(id<MTLDevice> self, MTLTextureType t, MTLPixelFormat f, NSUInteger n, NSInteger page) {
        return [self sparseTileSizeWithTextureType:t pixelFormat:f sampleCount:n]; }, "{?=QQQ}@:QQQq");
    add(objc_getClass("MTLIGAccelBuffer"), "sparseBufferTier", ^NSInteger(id self) { return 0; }, "q@:");
    Class texture = objc_getClass("MTLIGAccelTexture");
    add(texture, "sparseTextureTier", ^NSInteger(id self) { return 0; }, "q@:");
    add(texture, "newTextureViewWithDescriptor:", ^id __attribute__((ns_returns_retained))(id<MTLTexture> self, MTLTextureViewDescriptor *d) {
        return [self newTextureViewWithPixelFormat:d.pixelFormat textureType:d.textureType levels:d.levelRange slices:d.sliceRange swizzle:d.swizzle]; }, "@@:@");
}
static BOOL metal4Wanted(void) {
    const char *env = getenv("WEXRT_METAL4");
    if (env) return strcmp(env, "0") != 0;
#ifdef WEXDRIVER
    Dl_info self;
    if (!dladdr((const void *)metal4Wanted, &self) || !self.dli_fname) return NO;
    NSString *dir = @(self.dli_fname);
    for (int i = 0; i < 5; i++) dir = dir.stringByDeletingLastPathComponent;
    return access([dir stringByAppendingPathComponent:@"WexRT.metal4"].fileSystemRepresentation, F_OK) == 0;
#else
    return NO;
#endif
}
extern "C" void wexMetal4Install(Class c);
extern "C" void wexMetal4Install(Class c) {
    missingMethods(c);
    if (!metal4Wanted()) return;
    registryLock = [NSLock new];
    trackBuffers(c, NO);
    trackBuffers(objc_getClass("MTLIGAccelHeap"), YES);
    giveIds("MTLIGAccelTexture"); giveIds("MTLIGSampler");
    SEL url = @selector(newLibraryWithURL:error:);
    __block IMP ourl = swap(c, url, ^id(id self, NSURL *u, NSError **e) {
        if (![u.pathExtension isEqualToString:@"mtlpackage"]) return ((id (*)(id, SEL, NSURL *, NSError **))ourl)(self, url, u, e);
        WexMLLibrary *l = [WexMLLibrary new]; l->url = u; l->dev = self; return owned(l);
    });
    swap(c, @selector(newTensorWithDescriptor:error:), ^id(id self, MTLTensorDescriptor *d, NSError **e) { return owned(newTensor(self, d, nil, 0, e)); });
    swap(c, @selector(tensorSizeAndAlignWithDescriptor:), ^MTLSizeAndAlign(id self, MTLTensorDescriptor *d) { return (MTLSizeAndAlign){tensorLayout(d, NULL), 16}; });
    swap(objc_getClass("MTLIGAccelBuffer"), @selector(newTensorWithDescriptor:offset:error:), ^id(id<MTLBuffer> self, MTLTensorDescriptor *d, NSUInteger o, NSError **e) { return owned(newTensor(self.device, d, self, o, e)); });
    for (NSString *n in @[@"MTLIGAccelAccelerationStructure", @"MTLIGAccelIndirectCommandBuffer", @"MTLIGAccelVisibleFunctionTable", @"MTLIGAccelIntersectionFunctionTable"]) giveIds(n.UTF8String);
    SEL family = @selector(supportsFamily:);
    __block IMP ofamily = swap(c, family, ^BOOL(id self, NSInteger f) { if (f == 5002) LOG("supportsFamily(Metal4) asked"); return f == 5002 || ((BOOL (*)(id, SEL, NSInteger))ofamily)(self, family, f); });
    swap(c, @selector(newMTL4CommandQueue), ^id(id self) { LOG("newMTL4CommandQueue");  return owned([[WexM4Queue alloc] initOn:self descriptor:[MTL4CommandQueueDescriptor new]]); });
    swap(c, @selector(newMTL4CommandQueueWithDescriptor:error:), ^id(id self, MTL4CommandQueueDescriptor *d, NSError **e) { LOG("newMTL4CommandQueueWithDescriptor");  return owned([[WexM4Queue alloc] initOn:self descriptor:d]); });
    swap(c, @selector(newCommandAllocator), ^id(id self) { LOG("newCommandAllocator");  return owned([[WexM4Allocator alloc] initOn:self label:nil]); });
    swap(c, @selector(newCommandAllocatorWithDescriptor:error:), ^id(id self, MTL4CommandAllocatorDescriptor *d, NSError **e) { LOG("newCommandAllocatorWithDescriptor");  return owned([[WexM4Allocator alloc] initOn:self label:d.label]); });
    swap(c, @selector(newCommandBuffer), ^id(id self) { LOG("newCommandBuffer");  return owned([[WexM4Buffer alloc] initOn:self]); });
    swap(c, @selector(newArgumentTableWithDescriptor:error:), ^id(id self, MTL4ArgumentTableDescriptor *d, NSError **e) { LOG("newArgumentTable");  return owned([[WexM4Table alloc] initOn:self descriptor:d]); });
    swap(c, @selector(newCompilerWithDescriptor:error:), ^id(id self, MTL4CompilerDescriptor *d, NSError **e) { LOG("newCompiler");  return owned([[WexM4Compiler alloc] initOn:self descriptor:d]); });
    swap(c, @selector(newResidencySetWithDescriptor:error:), ^id(id self, MTLResidencySetDescriptor *d, NSError **e) { LOG("newResidencySet");  WexM4Residency *r = [[WexM4Residency alloc] initOn:self]; r.label = d.label; return owned(r); });
    // acceleration structures come from the ray tracing emulation, in a class of its own: give that one ids as well
    {
        static NSMutableSet *seen; static dispatch_once_t once; dispatch_once(&once, ^{ seen = [NSMutableSet new]; });
        void (^note)(id) = ^(id r) { if (!r) return; @synchronized (seen) { NSString *n = NSStringFromClass(object_getClass(r)); if (![seen containsObject:n]) { [seen addObject:n]; giveIds(n.UTF8String); LOG("ids for %s", n.UTF8String); } } };
        SEL a1 = @selector(newAccelerationStructureWithSize:);
        if (class_getInstanceMethod(c, a1)) { __block IMP o1 = swap(c, a1, ^id(id self, NSUInteger n) { id r = ((id (*)(id, SEL, NSUInteger))o1)(self, a1, n); note(r); return r; }); }
        SEL a2 = @selector(newAccelerationStructureWithDescriptor:);
        if (class_getInstanceMethod(c, a2)) { __block IMP o2 = swap(c, a2, ^id(id self, id d) { id r = ((id (*)(id, SEL, id))o2)(self, a2, d); note(r); return r; }); }
    }
    class_replaceMethod(c, @selector(queryTimestampFrequency), imp_implementationWithBlock(^uint64_t(id self) { return GPU_HZ; }), "Q@:");
    class_replaceMethod(c, @selector(sizeOfCounterHeapEntry:), imp_implementationWithBlock(^NSUInteger(id self, MTL4CounterHeapType t) { return sizeof(MTL4TimestampHeapEntry); }), "Q@:q");
    class_replaceMethod(c, @selector(newTextureViewPoolWithDescriptor:error:), imp_implementationWithBlock(^id __attribute__((ns_returns_retained))(id<MTLDevice> self, MTLResourceViewPoolDescriptor *d, NSError **e) {
        WexM4ViewPool *p = [WexM4ViewPool new]; p->dev = self; p->n = d.resourceViewCount; p->name = d.label; p->views = [NSMutableArray new];
        for (NSUInteger i = 0; i < p->n; i++) [p->views addObject:NSNull.null];
        @synchronized (registryLock) { p->base = nextId; nextId += (p->n + 0x100) & ~0xffull; }
        return p; }), "@@:@^@");
    // a handle from the device is a handle by name, as the ray tracing shim's tables keep them
    id (^handle)(id, id<MTLFunction>) = ^id(id self, id<MTLFunction> f) {
        id h = [NSClassFromString(@"WexHandle") new]; if (!h || !f) return nil;
        [h setValue:f.name forKey:@"name"]; [h setValue:@(f.functionType) forKey:@"functionType"]; [h setValue:self forKey:@"device"]; return h; };
    class_replaceMethod(c, NSSelectorFromString(@"functionHandleWithFunction:"), imp_implementationWithBlock(handle), "@@:@");
    class_replaceMethod(c, NSSelectorFromString(@"functionHandleWithBinaryFunction:"), imp_implementationWithBlock(^id(id self, WexM4Binary *b) { return handle(self, b->fn); }), "@@:@");
    swap(c, @selector(newCounterHeapWithDescriptor:error:), ^id(id self, MTL4CounterHeapDescriptor *d, NSError **e) { LOG("newCounterHeap"); return owned([[WexM4Heap alloc] initWith:d]); });
    swap(c, @selector(newArchiveWithURL:error:), ^id(id self, NSURL *u, NSError **e) {
        NSData *head = [NSData dataWithContentsOfURL:u options:NSDataReadingMappedIfSafe error:e];
        // what metal-tt writes starts like a fat file (cbfebabe, cafebabe). It holds binaries for Apple and Intel GPU families it
        // could build for; for this device there is none, so every lookup misses, as it does on an Intel Mac, and the app compiles
        if (head.length < 8 || (memcmp(head.bytes, "\xcb\xfe\xba\xbe", 4) && memcmp(head.bytes, "\xca\xfe\xba\xbe", 4))) { if (e && !*e) *e = [NSError errorWithDomain:@"wexmetal4" code:11 userInfo:@{NSLocalizedDescriptionKey: @"not a Metal 4 archive"}]; return nil; }
        LOG("newArchive (nothing in it for this GPU)"); return owned([[WexM4Archive alloc] initOn:self]);
    });
    {
        SEL sz = @selector(accelerationStructureSizesWithDescriptor:);
        __block IMP osz = swap(c, sz, ^MTLAccelerationStructureSizes(id self, MTLAccelerationStructureDescriptor *d) {
            if ([d isKindOfClass:[MTL4AccelerationStructureDescriptor class]]) {
                MTLAccelerationStructureDescriptor *m = convertAS(self, (MTL4AccelerationStructureDescriptor *)d, NO, NULL);
                if (m) d = m;
            }
            return ((MTLAccelerationStructureSizes (*)(id, SEL, id))osz)(self, sz, d);
        });
    }
    // handlers given to a commit are kept here; the queue calls them
    Class options = objc_getClass("MTL4CommitOptions");
    SEL add = @selector(addFeedbackHandler:);
    swap(options, add, ^void(id self, MTL4CommitFeedbackHandler h) {
        NSMutableArray *list = objc_getAssociatedObject(self, "wexhandlers");
        if (!list) objc_setAssociatedObject(self, "wexhandlers", list = [NSMutableArray new], OBJC_ASSOCIATION_RETAIN);
        [list addObject:[h copy]];
    });
    LOG("Metal 4 added to %s", class_getName(c));
}
#ifdef WEXMETAL4TEST
__attribute__((constructor)) static void start(void) { @autoreleasepool { id<MTLDevice> d = MTLCreateSystemDefaultDevice(); if (d) { setenv("WEXRT_METAL4", "1", 0); wexMetal4Install(object_getClass(d)); } } }
#endif
