#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal; using namespace raytracing;
struct Ray { float4 o, d; };
struct Hit { float t; int prim, inst, pad; };
kernel void k(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersection_params p;
    intersection_query<triangle_data> q(r, a, p);
    while (q.next()) if (q.get_candidate_intersection_type() == intersection_type::triangle) q.commit_triangle_intersection();
    bool none = q.get_committed_intersection_type() == intersection_type::none;
    out[i] = Hit{none ? -1.0f : q.get_committed_distance(), none ? -1 : int(q.get_committed_primitive_id()), none ? -1 : 0, 0};
}
