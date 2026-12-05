#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal; using namespace raytracing;
kernel void k(primitive_acceleration_structure a [[buffer(0)]], device float *o [[buffer(1)]]) { intersector<triangle_data> i; ray r; r.origin=float3(0); r.direction=float3(0,0,1); r.min_distance=0; r.max_distance=10; o[0]=i.intersect(r,a).distance; }
