#include <metal_stdlib>
using namespace metal;
// calls through visible function tables: two signatures, a table index that varies per thread, a device pointer
// argument and one passed back through a thread reference
struct Params { float k; };
[[visible]] float addK(float x, const device Params *p) { return x + p->k; }
[[visible]] float mulK(float x, const device Params *p) { return x * p->k; }
[[visible]] float negK(float x, const device Params *p) { return p->k - x; }
[[visible]] void swizzle(thread float4 &v) { v = v.wzyx; }
[[visible]] void twice(thread float4 &v) { v *= 2.0f; }
using Op = float(float, const device Params *);
using Edit = void(thread float4 &);
kernel void vis(const device float *in [[buffer(0)]], device float *out [[buffer(1)]], const device Params *p [[buffer(2)]],
                visible_function_table<Op> ops [[buffer(3)]], visible_function_table<Edit> edits [[buffer(4)]], uint i [[thread_position_in_grid]]) {
    float4 v = float4(ops[i % 3](in[i], p), 1, 2, 3);
    edits[(i / 3) % 2](v);
    out[i] = v.x + 10 * v.y + 100 * v.z + 1000 * v.w;
}
