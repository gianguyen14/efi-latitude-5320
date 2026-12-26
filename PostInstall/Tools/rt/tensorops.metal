// The tensor operations of MetalPerformancePrimitives. Apple's GPUs have them in their compiler; here they are plain
// loops, compiled when the driver copy is built and linked into kernels that call them (wexlink.mm, tensorCalls).
// A tensor argument is the C++ tensor object: {handle}, or for a slice {int offsets[rank]; handle}; the handle is the table
// metal4.mm writes: the data's address, 16 byte strides, 16 extents. Threads that cooperate on one operation share its
// elements: rank-in-scope is (simdgroup % simdgroups-per-scope) * width + lane. The kernel passes those three: the compiler
// rejects asking for them from in here.
#include <metal_stdlib>
using namespace metal;

struct View {
    device ulong *t; int off[4];
    long extent(int d) const { return long(t[17 + d]) - off[d]; }
};
static View view(thread const void *p, int kind, int rank) {
    View v; v.t = *(device ulong * thread const *)((thread const char *)p + (kind ? (rank > 2 ? 16 : 8) : 0));
    for (int d = 0; d < 4; d++) v.off[d] = kind && d < rank ? ((thread const int *)p)[d] : 0;
    return v;
}
template <typename T> static device T *at(thread const View &v, long x, long y) {
    return reinterpret_cast<device T *>(v.t[0] + (x + v.off[0]) * v.t[1] + (y + v.off[1]) * v.t[2]);
}
template <typename T> static device T *at(thread const View &v, long x, long y, long z, long w) {
    return reinterpret_cast<device T *>(v.t[0] + (x + v.off[0]) * v.t[1] + (y + v.off[1]) * v.t[2] + (z + v.off[2]) * v.t[3] + (w + v.off[3]) * v.t[4]);
}
// a size the descriptor asks for (negative: whatever there is), no larger than what the tensor holds
static long least(int want, long have) { return want < 0 ? have : min(long(want), have); }

struct Share { uint of, mine; };
struct Who { uint simdgroup, lane, width; };
static Share share(int threads, Who who) {
    Share s = {1, 0};
    if (threads > 1) {
        uint per = max(1u, uint(threads) / who.width);
        s.of = per * who.width; s.mine = (who.simdgroup % per) * who.width + who.lane;
    }
    return s;
}
static void together(int threads) { if (threads > 1) simdgroup_barrier(mem_flags::mem_device | mem_flags::mem_threadgroup); }

// descriptor: m, n, k, transpose left and right (bytes 12, 13), mode (1: add to what is there)
template <typename A, typename B, typename C>
static void matmul(thread const int *d, thread const void *pa, int ak, thread const void *pb, int bk, thread const void *pc, int ck, int threads, Who who) {
    typedef conditional_t<is_integral_v<C>, int, float> Sum;
    View a = view(pa, ak, 2), b = view(pb, bk, 2), c = view(pc, ck, 2);
    bool tl = ((thread const char *)d)[12], tr = ((thread const char *)d)[13], add = d[4] == 1;
    long M = min(least(d[0], c.extent(1)), a.extent(tl ? 0 : 1)), N = min(least(d[1], c.extent(0)), b.extent(tr ? 1 : 0));
    long K = least(d[2], a.extent(tl ? 1 : 0));
    Share s = share(threads, who);
    for (long m = 0; m < M; m++) for (long n = 0; n < N; n++) {
        if (uint(m * N + n) % s.of != s.mine) continue;
        device C *out = at<C>(c, n, m);
        Sum sum = add ? Sum(*out) : Sum(0);
        for (long k = 0; k < K; k++) sum += Sum(*at<A>(a, tl ? m : k, tl ? k : m)) * Sum(*at<B>(b, tr ? k : n, tr ? n : k));
        *out = C(sum);
    }
    together(threads);
}

// activations {C, W, H, N}, weights {O, C / groups, kernel W, kernel H}, destination {O, W, H, N}. Descriptor: destination
// size [0..3], source size [4..7], kernel [8, 9], strides [12, 13], dilations [14, 15], groups [16], mode [18]. offset: where
// the first output looks in the activations; outside them reads zero.
template <typename A, typename B, typename C>
static void convolution(thread const int *d, thread const void *pa, int ak, thread const void *pw, int wk, thread const void *pc, int ck, int threads, thread const int2 *offset, Who who) {
    typedef conditional_t<is_integral_v<C>, int, float> Sum;
    View a = view(pa, ak, 4), w = view(pw, wk, 4), c = view(pc, ck, 4);
    long O = least(d[0], c.extent(0)), W = least(d[1], c.extent(1)), H = least(d[2], c.extent(2)), N = min(least(d[3], c.extent(3)), a.extent(3));
    long aw = least(d[5], a.extent(1)), ah = least(d[6], a.extent(2));
    int kw = d[8], kh = d[9], sx = d[12], sy = d[13], dx = d[14], dy = d[15], groups = max(d[16], 1);
    long I = w.extent(1), each = max(long(d[0] < 0 ? c.extent(0) : d[0]) / groups, 1L);
    int2 o = *offset; bool add = d[18] == 1;
    Share s = share(threads, who);
    for (long n = 0; n < N; n++) for (long y = 0; y < H; y++) for (long x = 0; x < W; x++) for (long out = 0; out < O; out++) {
        if (uint(((n * H + y) * W + x) * O + out) % s.of != s.mine) continue;
        long first = (out / each) * I;
        device C *to = at<C>(c, out, x, y, n);
        Sum sum = add ? Sum(*to) : Sum(0);
        for (int j = 0; j < kh; j++) {
            long ay = y * sy + j * dy + o.y;
            if (ay < 0 || ay >= ah) continue;
            for (int i = 0; i < kw; i++) {
                long ax = x * sx + i * dx + o.x;
                if (ax < 0 || ax >= aw) continue;
                for (long ci = 0; ci < I; ci++) sum += Sum(*at<A>(a, first + ci, ax, ay, n)) * Sum(*at<B>(w, out, ci, i, j));
            }
        }
        *to = C(sum);
    }
    together(threads);
}

extern "C" void wex_convolution2d_f16_f16_f16(thread const int *d, thread const void *a, int ak, thread const void *w, int wk, thread const void *c, int ck, int t, thread const int2 *o, uint sg, uint lane, uint width) { convolution<half, half, half>(d, a, ak, w, wk, c, ck, t, o, {sg, lane, width}); }
extern "C" void wex_convolution2d_f16_f16_f32(thread const int *d, thread const void *a, int ak, thread const void *w, int wk, thread const void *c, int ck, int t, thread const int2 *o, uint sg, uint lane, uint width) { convolution<half, half, float>(d, a, ak, w, wk, c, ck, t, o, {sg, lane, width}); }
extern "C" void wex_convolution2d_f32_f32_f32(thread const int *d, thread const void *a, int ak, thread const void *w, int wk, thread const void *c, int ck, int t, thread const int2 *o, uint sg, uint lane, uint width) { convolution<float, float, float>(d, a, ak, w, wk, c, ck, t, o, {sg, lane, width}); }
extern "C" void wex_convolution2d_i8_i8_f16(thread const int *d, thread const void *a, int ak, thread const void *w, int wk, thread const void *c, int ck, int t, thread const int2 *o, uint sg, uint lane, uint width) { convolution<char, char, half>(d, a, ak, w, wk, c, ck, t, o, {sg, lane, width}); }
extern "C" void wex_convolution2d_i8_i8_f32(thread const int *d, thread const void *a, int ak, thread const void *w, int wk, thread const void *c, int ck, int t, thread const int2 *o, uint sg, uint lane, uint width) { convolution<char, char, float>(d, a, ak, w, wk, c, ck, t, o, {sg, lane, width}); }
extern "C" void wex_convolution2d_i8_i8_i32(thread const int *d, thread const void *a, int ak, thread const void *w, int wk, thread const void *c, int ck, int t, thread const int2 *o, uint sg, uint lane, uint width) { convolution<char, char, int>(d, a, ak, w, wk, c, ck, t, o, {sg, lane, width}); }
extern "C" void wex_matmul2d_f16_f16_f16(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<half, half, half>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_f16_f16_f32(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<half, half, float>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_f16_f32_f32(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<half, float, float>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_f16_i8_f16(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<half, char, half>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_f16_i8_f32(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<half, char, float>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_f32_f16_f32(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<float, half, float>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_f32_f32_f32(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<float, float, float>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_f32_i8_f32(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<float, char, float>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_i8_f16_f16(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<char, half, half>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_i8_f16_f32(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<char, half, float>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_i8_f32_f32(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<char, float, float>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
extern "C" void wex_matmul2d_i8_i8_i32(thread const int *d, thread const void *a, int ak, thread const void *b, int bk, thread const void *c, int ck, int t, uint sg, uint lane, uint width) { matmul<char, char, int>(d, a, ak, b, bk, c, ck, t, {sg, lane, width}); }
