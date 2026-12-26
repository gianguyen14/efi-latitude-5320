#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal; using namespace raytracing;
struct Ray { float4 o, d; };
struct Hit { float t; int prim, inst, pad; };
// primitive motion: two vertex keyframes, each ray carries its own time in o.w
kernel void k(acceleration_structure<primitive_motion> a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<triangle_data, primitive_motion> x;
    auto h = x.intersect(r, a, rays[i].o.w);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : 0, 0};
}
