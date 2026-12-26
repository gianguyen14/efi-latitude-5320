#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal; using namespace raytracing;
struct Ray { float4 o, d; };
struct Hit { float t; int prim, inst, pad; };
// round linear curve segments with sphere end caps (capsules)
kernel void k(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<curve_data> x;
    x.assume_geometry_type(geometry_type::curve);
    auto h = x.intersect(r, a);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : 0, 0};
}
