#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal; using namespace raytracing;
struct Ray { float4 o, d; };
struct Hit { float t; int prim, inst, pad; };
// custom geometry (spheres in bounding boxes) intersected inside an intersection_query: no function table needed
kernel void k(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], const device float4 *spheres [[buffer(3)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersection_query<> q(r, a);
    float best = 100.0;
    while (q.next()) {
        if (q.get_candidate_intersection_type() != intersection_type::bounding_box) continue;
        float4 s = spheres[q.get_candidate_primitive_id()];
        float3 oc = r.origin - s.xyz;
        float A = dot(r.direction, r.direction), B = dot(oc, r.direction), C = dot(oc, oc) - s.w * s.w, D = B * B - A * C;
        if (D < 0) continue;
        float t = (-B - sqrt(D)) / A;
        if (t > 0 && t < best) { best = t; q.commit_bounding_box_intersection(t); }
    }
    bool none = q.get_committed_intersection_type() == intersection_type::none;
    out[i] = Hit{none ? -1.0f : q.get_committed_distance(), none ? -1 : int(q.get_committed_primitive_id()), none ? -1 : 0, 0};
}
