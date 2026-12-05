#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal; using namespace raytracing;
struct Ray { float4 o, d; };
struct Hit { float t; int prim, inst, pad; };
kernel void many(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<triangle_data> x;
    auto h = x.intersect(r, a);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : 0, 0};
}
kernel void query(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersection_params p;
    intersection_query<triangle_data> q(r, a, p);
    while (q.next()) if (q.get_candidate_intersection_type() == intersection_type::triangle) q.commit_triangle_intersection();
    bool none = q.get_committed_intersection_type() == intersection_type::none;
    out[i] = Hit{none ? -1.0f : q.get_committed_distance(), none ? -1 : int(q.get_committed_primitive_id()), none ? -1 : 0, 0};
}
kernel void inst(instance_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<triangle_data, instancing> x;
    auto h = x.intersect(r, a);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : int(h.instance_id), 0};
}
kernel void plain(device float *o [[buffer(0)]], uint i [[thread_position_in_grid]]) { o[i] = i; }
kernel void box(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], const device float4 *spheres [[buffer(3)]], uint i [[thread_position_in_grid]]) {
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
// ray tracing from a fragment shader: one pixel of a 128x128 target per ray
vertex float4 vs(uint v [[vertex_id]]) { return float4(v == 1 ? 3.0 : -1.0, v == 2 ? 3.0 : -1.0, 0, 1); }
fragment float4 render(float4 at [[position]], primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]]) {
    uint i = uint(at.y) * 128 + uint(at.x);
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<triangle_data> x;
    auto h = x.intersect(r, a);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : 0, 0};
    return float4(0);
}
// primitive motion: two vertex keyframes, each ray carries its own time in o.w
kernel void motion(acceleration_structure<primitive_motion> a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<triangle_data, primitive_motion> x;
    auto h = x.intersect(r, a, rays[i].o.w);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : 0, 0};
}
// round linear curve segments with sphere end caps (capsules)
kernel void curve(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<curve_data> x;
    x.assume_geometry_type(geometry_type::curve);
    auto h = x.intersect(r, a);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : 0, 0};
}
// per-primitive data: the hit returns a pointer to the triangle's own record
kernel void primdata(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<triangle_data> x;
    auto h = x.intersect(r, a);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : 0, none ? 0 : *(const device int *)h.primitive_data};
}
// per-primitive data over several geometries; the geometry index goes into inst
kernel void primgeo(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<triangle_data> x;
    auto h = x.intersect(r, a);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : int(h.geometry_id), none ? 0 : *(const device int *)h.primitive_data};
}
// custom intersection functions through a function table
struct BoxAnswer { bool accept [[accept_intersection]]; float distance [[distance]]; };
static BoxAnswer sphere(float4 s, float3 o, float3 d, float tmin, float tmax) {
    float3 oc = o - s.xyz; float A = dot(d, d), B = dot(oc, d), C = dot(oc, oc) - s.w * s.w, D = B * B - A * C;
    if (D < 0) return {false, 0};
    float t = (-B - sqrt(D)) / A;
    return {t > tmin && t < tmax, t};
}
[[intersection(bounding_box)]] BoxAnswer sphereAll(float3 o [[origin]], float3 d [[direction]], float tmin [[min_distance]], float tmax [[max_distance]],
        uint prim [[primitive_id]], const device float4 *spheres [[buffer(0)]]) { return sphere(spheres[prim], o, d, tmin, tmax); }
[[intersection(bounding_box)]] BoxAnswer sphereEven(float3 o [[origin]], float3 d [[direction]], float tmin [[min_distance]], float tmax [[max_distance]],
        uint prim [[primitive_id]], const device float4 *spheres [[buffer(1)]]) { if (prim & 1) return {false, 0}; return sphere(spheres[prim], o, d, tmin, tmax); }
kernel void ift(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], intersection_function_table<> table [[buffer(3)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<> x;
    auto h = x.intersect(r, a, table);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : int(h.geometry_id), 0};
}
// the same table from a fragment shader, one pixel per ray
fragment float4 rift(float4 at [[position]], primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], intersection_function_table<> table [[buffer(3)]]) {
    uint i = uint(at.y) * 128 + uint(at.x);
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<> x;
    auto h = x.intersect(r, a, table);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : int(h.geometry_id), 0};
    return float4(0);
}
[[intersection(triangle, triangle_data)]] bool cutout(uint prim [[primitive_id]], float2 bary [[barycentric_coord]], float t [[distance]]) {
    return prim % 3 != 0 && bary.x <= 0.4 && t <= 2.5;
}
kernel void alpha(primitive_acceleration_structure a [[buffer(0)]], const device Ray *rays [[buffer(1)]], device Hit *out [[buffer(2)]], intersection_function_table<triangle_data> table [[buffer(3)]], uint i [[thread_position_in_grid]]) {
    ray r(rays[i].o.xyz, rays[i].d.xyz, 0.0, 100.0);
    intersector<triangle_data> x;
    auto h = x.intersect(r, a, table);
    bool none = h.type == intersection_type::none;
    out[i] = Hit{none ? -1.0f : h.distance, none ? -1 : int(h.primitive_id), none ? -1 : 0, 0};
}
