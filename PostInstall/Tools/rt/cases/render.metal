#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal; using namespace raytracing;
struct Ray { float4 o, d; };
struct Hit { float t; int prim, inst, pad; };
// ray tracing from a fragment shader: one pixel of a 128x128 target per ray
vertex float4 vs(uint v [[vertex_id]]) { return float4(v == 1 ? 3.0 : -1.0, v == 2 ? 3.0 : -1.0, 0, 1); }
fragment float4 k(float4 at [[position]], primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]]) {
    uint i = uint(at.y) * 128 + uint(at.x);
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<triangle_data> x;
    auto h = x.intersect(r, a);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : 0, 0};
    return float4(0);
}
