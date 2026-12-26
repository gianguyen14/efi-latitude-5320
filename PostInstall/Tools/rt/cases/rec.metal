#include <metal_stdlib>
using namespace metal;
// recursion: on itself (one branch and two), and two functions calling each other, reached through a table
[[visible]] uint fact(uint n);
[[visible]] uint fact(uint n) { return n < 2 ? 1 : n * fact(n - 1) + 1; }
[[visible]] uint fib(uint n);
[[visible]] uint fib(uint n) { return n < 2 ? n : fib(n - 1) * 3 + fib(n - 2); }
[[visible]] uint ping(uint n);
[[visible]] uint pong(uint n);
[[visible]] uint ping(uint n) { return n == 0 ? 5 : pong(n - 1) * 3 + 1; }
[[visible]] uint pong(uint n) { return n == 0 ? 9 : ping(n - 1) * 5 + 2; }
using Op = uint(uint);
kernel void k(device uint *out [[buffer(0)]], const device uint *in [[buffer(1)]], visible_function_table<Op> ops [[buffer(2)]], uint i [[thread_position_in_grid]]) {
    out[i] = ops[i % 3](in[i]);
}
