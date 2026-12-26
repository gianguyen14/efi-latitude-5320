#include <metal_stdlib>
using namespace metal;
// visible function tables stored in an argument buffer, one alone and an array of two, beside ordinary members
using Op = uint(uint);
[[visible]] uint triple(uint x) { return x * 3; }
[[visible]] uint plus7(uint x) { return x + 7; }
[[visible]] uint flip(uint x) { return x ^ 0xffff; }
struct Args {
    visible_function_table<Op> first;
    device const uint *in;
    array<visible_function_table<Op>, 2> more;
    uint bias;
};
kernel void k(device uint *out [[buffer(0)]], constant Args &a [[buffer(1)]], uint i [[thread_position_in_grid]]) {
    uint x = a.in[i];
    out[i] = a.first[i % 3](x) + 1000u * a.more[(i / 3) & 1][(i / 6) % 3](x) + a.bias;
}
