#import <Metal/Metal.h>
#import <objc/runtime.h>
// The Xe compiler adapter rejects a compute descriptor that sets maxTotalThreadsPerThreadgroup, which Apple's
// BVH builder does. Retry without it: the builder passes its threadgroup size at dispatch anyway.
static __attribute__((unused)) void allowBuilderPipelines(id<MTLDevice> d) {
    SEL s = @selector(newComputePipelineStateWithDescriptor:options:reflection:error:);
    Method m = class_getInstanceMethod(object_getClass(d), s);
    typedef id (*F)(id, SEL, id, NSUInteger, id *, NSError **);
    F orig = (F)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^id(id self, MTLComputePipelineDescriptor *p, NSUInteger opt, id *r, NSError **e) {
        id out = orig(self, s, p, opt, r, e);
        if (out || !p.maxTotalThreadsPerThreadgroup) return out;
        NSUInteger want = p.maxTotalThreadsPerThreadgroup;
        MTLComputePipelineDescriptor *q = [p copy]; q.maxTotalThreadsPerThreadgroup = 0;
        if (e) *e = nil;
        id<MTLComputePipelineState> st = orig(self, s, q, opt, r, e);
        if (getenv("RTVERBOSE")) printf("builder pipeline %s: retried without the limit %lu -> %s (max %lu)\n", p.computeFunction.name.UTF8String,
               (unsigned long)want, st ? "ok" : "FAILED", (unsigned long)st.maxTotalThreadsPerThreadgroup);
        return st && st.maxTotalThreadsPerThreadgroup >= want ? st : nil;
    }));
}
