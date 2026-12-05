#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal; using namespace raytracing;
// one ray per thread of a 16x16 grid, straight along +z
kernel void k(primitive_acceleration_structure a [[buffer(0)]], device float *o [[buffer(1)]], uint2 p [[thread_position_in_grid]]) {
    intersector<triangle_data> i; ray r;
    r.origin = float3(-1.0 + 2.0 * (p.x + 0.5) / 16.0, -1.0 + 2.0 * (p.y + 0.5) / 16.0, 0.0);
    r.direction = float3(0, 0, 1); r.min_distance = 0; r.max_distance = 10;
    auto h = i.intersect(r, a);
    o[p.y * 16 + p.x] = h.type == intersection_type::none ? -1.0 : h.distance;
}
