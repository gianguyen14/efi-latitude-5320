// The graph of mlgraph.h on the GPU, with our own kernels: MPSGraph's matrix product is wrong on this GPU.
// Same operations as the CPU runner, which stays the reference. Everything in between is float32.
// Everything goes into the caller's encoder, so nothing is waited for here. That encoder MUST be MTLDispatchTypeConcurrent:
// in a serial one this driver was seen to start a step before the one it reads from had written (a barrier did not help).
#import <Metal/Metal.h>
#include "mlgraph.h"

static NSString *const wexmlKernels = @R"(
#include <metal_stdlib>
using namespace metal;
// The value rounded to what a half holds, ties to even, with integer operations: this compiler drops float(half(x))
// altogether, and the conversion on store cuts the extra bits off, where the reference rounds to the nearest.
static float nearest_half(float x) {
    if (!(fabs(x) < 65520.0f)) return x;                       // becomes inf or stays nan
    if (fabs(x) < 6.103515625e-05f) return rint(x * 16777216.0f) * 5.9604644775390625e-08f;  // steps of 2^-24
    uint u = as_type<uint>(x);
    return as_type<float>((u + 0x0fffu + ((u >> 13) & 1u)) & ~0x1fffu);
}
// MSL has no erf. Numerical Recipes' erfc, relative error under 1.2e-7
static float erff(float x) {
    float z = fabs(x), t = 1 / (1 + 0.5f * z);
    float r = t * exp(-z * z - 1.26551223f + t * (1.00002368f + t * (0.37409196f + t * (0.09678418f + t * (-0.18628806f +
              t * (0.27886807f + t * (-1.13520398f + t * (1.48851587f + t * (-0.82215223f + t * 0.17087277f)))))))));
    return x >= 0 ? 1 - r : r - 1;
}
// one operand: shape-indexed through strides, so this also copies, broadcasts, permutes and loads/stores tensors
struct Element { uint n[6], a[6], b[6], o[6]; uint op, ha, ho, oa, oo; uint ns, sc[4], sk[4]; float sv[4]; };  // ha, ho: 0 float, 1 half, 2 int; then ns more operations, each with an operand: the scalar sv, or buffer 3 + sk
static float wexml_apply(uint op, float x, float y) {
    switch (op) {
        case 1: x = max(x, 0.0f); break;
        case 2: x = 1 / (1 + exp(-x)); break;
        case 3: x = tanh(x); break;
        case 4: x = fabs(x); break;
        case 5: x = sqrt(x); break;
        case 6: x = log(x); break;
        case 7: x = exp(x); break;
        case 8: x = x * x; break;
        case 9: x = 0.5f * x * (1 + erff(x * 0.70710678f)); break;
        case 10: x = x / (1 + exp(-x)); break;
        case 30: x = sin(x); break;
        case 31: x = cos(x); break;
        case 32: x = tan(x); break;
        case 33: x = asin(x); break;
        case 34: x = acos(x); break;
        case 35: x = atan(x); break;
        case 36: x = sinh(x); break;
        case 37: x = cosh(x); break;
        case 38: x = asinh(x); break;
        case 39: x = atanh(x); break;
        case 40: x = ceil(x); break;
        case 41: x = floor(x); break;
        case 42: x = sign(x); break;
        case 43: x = rsqrt(x); break;
        case 44: x = 1 / x; break;
        case 45: x = erff(x); break;
        case 46: x = exp2(x); break;
        case 47: x = min(max(x, 0.0f), 6.0f); break;
        case 48: x = x > 20 ? x : log(1 + exp(x)); break;
        case 49: x = x / (1 + fabs(x)); break;
        case 50: x = rint(x); break;
        case 51: x = x == 0 ? 1 : 0; break;
        case 52: break;   // identity
        case 60: x = x > 0 ? x : y * (exp(x) - 1); break;
        case 61: x = x >= y ? 1 : 0; break;
        case 62: x = x > y ? 1 : 0; break;
        case 63: x = x < y ? 1 : 0; break;
        case 64: x = x <= y ? 1 : 0; break;
        case 65: x = x == y ? 1 : 0; break;
        case 66: x = x != y ? 1 : 0; break;
        case 67: x = (x != 0 && y != 0) ? 1 : 0; break;
        case 68: x = (x != 0 || y != 0) ? 1 : 0; break;
        case 69: x = pow(x, y); break;
        case 70: x = fmod(x, y); break;
        case 11: x += y; break;
        case 12: x -= y; break;
        case 13: x *= y; break;
        case 14: x /= y; break;
        case 15: x = max(x, y); break;
        case 16: x = min(x, y); break;
        case 17: x = x > 0 ? x : x * y; break;
        case 18: x = floor(x / y); break;
        case 19: x = trunc(x); break;
        case 20: x = nearest_half(x); break;
    }
    return x;
}
kernel void wexml_element(constant Element &p [[buffer(0)]], const device float *a [[buffer(1)]], const device float *b [[buffer(2)]],
                          device float *o [[buffer(3)]], const device float *s1 [[buffer(4)]], const device float *s2 [[buffer(5)]], const device float *s3 [[buffer(6)]],
                          constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint rest = g, ia = p.oa, ib = 0, io = p.oo;
    for (int d = 5; d >= 0; d--) { uint c = rest % p.n[d]; rest /= p.n[d]; ia += c * p.a[d]; ib += c * p.b[d]; io += c * p.o[d]; }
    float x = p.ha == 1 ? float(((const device half *)a)[ia]) : p.ha == 2 ? float(((const device int *)a)[ia]) : a[ia];
    float y = (p.op > 10 && p.op < 19) || p.op >= 60 ? b[ib] : 0;
    x = wexml_apply(p.op, x, y);
    for (uint t = 0; t < p.ns; t++) {   // the operations fused onto this one
        uint c = p.sc[t];
        float z = 0;
        if ((c > 10 && c < 19) || c >= 60) z = p.sk[t] == 0 ? p.sv[t] : p.sk[t] == 1 ? s1[g] : p.sk[t] == 2 ? s2[g] : s3[g];
        x = wexml_apply(c, x, z);
    }
    if (p.ho == 1) ((device half *)o)[io] = half(nearest_half(x)); else if (p.ho == 2) ((device int *)o)[io] = int(x); else o[io] = x;
}
struct Matmul { uint cols, inner, rows, ta, tb, oa, ob, oo; };
kernel void wexml_matmul(constant Matmul &p [[buffer(0)]], const device float *a [[buffer(1)]], const device float *b [[buffer(2)]],
                         device float *o [[buffer(3)]], constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint r = g / p.cols, c = g % p.cols;
    float sum = 0;
    for (uint k = 0; k < p.inner; k++)
        sum += a[p.oa + (p.ta ? k * p.rows + r : r * p.inner + k)] * b[p.ob + (p.tb ? c * p.inner + k : k * p.cols + c)];
    o[p.oo + g] = sum;
}
// the same product, each thread computing a block of 4 rows by 4 columns: the 16 results share 8 loads instead of 32
kernel void wexml_matmul4(constant Matmul &p [[buffer(0)]], const device float *a [[buffer(1)]], const device float *b [[buffer(2)]],
                          device float *o [[buffer(3)]], constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint blocks = (p.cols + 3) / 4;
    uint r0 = (g / blocks) * 4, c0 = (g % blocks) * 4;
    uint nr = min(4u, p.rows - r0), nc = min(4u, p.cols - c0);
    float sum[4][4] = {{0, 0, 0, 0}, {0, 0, 0, 0}, {0, 0, 0, 0}, {0, 0, 0, 0}};
    for (uint k = 0; k < p.inner; k++) {
        float x[4], y[4];
        for (uint i = 0; i < 4; i++) x[i] = i < nr ? a[p.oa + (p.ta ? k * p.rows + r0 + i : (r0 + i) * p.inner + k)] : 0;
        if (!p.tb && nc == 4 && ((p.ob + k * p.cols + c0) & 3) == 0) {   // four columns in a row of memory: one load
            float4 v = *(const device float4 *)(b + p.ob + k * p.cols + c0);
            y[0] = v.x; y[1] = v.y; y[2] = v.z; y[3] = v.w;
        } else {
            for (uint j = 0; j < 4; j++) y[j] = j < nc ? b[p.ob + (p.tb ? (c0 + j) * p.inner + k : k * p.cols + c0 + j)] : 0;
        }
        for (uint i = 0; i < 4; i++)
            for (uint j = 0; j < 4; j++) sum[i][j] += x[i] * y[j];
    }
    for (uint i = 0; i < nr; i++)
        for (uint j = 0; j < nc; j++) o[p.oo + (r0 + i) * p.cols + c0 + j] = sum[i][j];
}
// few rows (a vector times a matrix): there are too few results for a thread each to fill the GPU, so 8 threads share a block of 4
// columns, each summing every 8th value of the inner dimension into its own part; wexml_gemvsum adds the 8 parts. (Neither SIMD
// shuffles nor threadgroup memory give right results on this driver, so the parts go through a buffer.)
kernel void wexml_gemv(constant Matmul &p [[buffer(0)]], const device float *a [[buffer(1)]], const device float *b [[buffer(2)]],
                       device float *o [[buffer(3)]], constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint lane = g % 8, c0 = (g / 8) * 4;
    if (c0 >= p.cols) return;
    uint nr = min(4u, p.rows), nc = min(4u, p.cols - c0);
    float sum[4][4] = {{0, 0, 0, 0}, {0, 0, 0, 0}, {0, 0, 0, 0}, {0, 0, 0, 0}};
    for (uint k = lane; k < p.inner; k += 8) {
        float y[4];
        for (uint j = 0; j < 4; j++) y[j] = j < nc ? b[p.ob + (p.tb ? (c0 + j) * p.inner + k : k * p.cols + c0 + j)] : 0;
        for (uint i = 0; i < 4; i++) {
            float x = i < nr ? a[p.oa + (p.ta ? k * p.rows + i : i * p.inner + k)] : 0;
            for (uint j = 0; j < 4; j++) sum[i][j] += x * y[j];
        }
    }
    uint n = p.rows * p.cols;
    for (uint i = 0; i < nr; i++)
        for (uint j = 0; j < nc; j++) o[p.oo * 8 + lane * n + i * p.cols + c0 + j] = sum[i][j];
}
struct GemvSum { uint n, oo; };
kernel void wexml_gemvsum(constant GemvSum &p [[buffer(0)]], const device float *parts [[buffer(1)]], device float *o [[buffer(3)]],
                          constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    float v = 0;
    for (uint lane = 0; lane < 8; lane++) v += parts[p.oo * 8 + lane * p.n + g];
    o[p.oo + g] = v;
}
struct Softmax { uint len, stride; };
kernel void wexml_softmax(constant Softmax &p [[buffer(0)]], const device float *a [[buffer(1)]], device float *o [[buffer(3)]],
                          constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint start = (g / p.stride) * p.stride * p.len + g % p.stride;
    float top = -INFINITY, sum = 0;
    for (uint k = 0; k < p.len; k++) top = max(top, a[start + k * p.stride]);
    for (uint k = 0; k < p.len; k++) sum += exp(a[start + k * p.stride] - top);
    for (uint k = 0; k < p.len; k++) o[start + k * p.stride] = exp(a[start + k * p.stride] - top) / sum;
}
struct Conv { uint H, W, kh, kw, ci, co, cin, oh, ow, perGroup, sh, sw, dh, dw, top, left; };
kernel void wexml_conv(constant Conv &p [[buffer(0)]], const device float *x [[buffer(1)]], const device float *w [[buffer(2)]],
                       device float *o [[buffer(3)]], constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint q = g % p.ow, r = (g / p.ow) % p.oh, c = (g / (p.ow * p.oh)) % p.co, b = g / (p.ow * p.oh * p.co);
    float sum = 0;
    for (uint k = 0; k < p.ci; k++) {
        const device float *plane = x + (b * p.cin + (c / p.perGroup) * p.ci + k) * p.H * p.W;
        for (uint u = 0; u < p.kh; u++)
            for (uint t = 0; t < p.kw; t++) {
                int y = int(r * p.sh + u * p.dh) - int(p.top), z = int(q * p.sw + t * p.dw) - int(p.left);
                if (y >= 0 && y < int(p.H) && z >= 0 && z < int(p.W)) sum += plane[y * p.W + z] * w[((u * p.kw + t) * p.ci + k) * p.co + c];
            }
    }
    o[g] = sum;
}
// the same convolution, each thread making 4 output channels of 4 neighbouring pixels of a row: 16 results share the loads (the weights
// are laid out so that 4 channels are 4 floats in a row). Used when a group holds a multiple of 4 output channels.
kernel void wexml_conv4(constant Conv &p [[buffer(0)]], const device float *x [[buffer(1)]], const device float *w [[buffer(2)]],
                        device float *o [[buffer(3)]], constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint spans = (p.ow + 3) / 4, blocks = p.co / 4;
    uint c = (g % blocks) * 4, q0 = ((g / blocks) % spans) * 4, r = (g / (blocks * spans)) % p.oh, b = g / (blocks * spans * p.oh);   // neighbours differ in the channel block: same input, weights in a row
    uint nq = min(4u, p.ow - q0);
    float4 sum[4] = {0, 0, 0, 0};
    uint group = c / p.perGroup;
    for (uint k = 0; k < p.ci; k++) {
        const device float *plane = x + (b * p.cin + group * p.ci + k) * p.H * p.W;
        for (uint u = 0; u < p.kh; u++) {
            int y = int(r * p.sh + u * p.dh) - int(p.top);
            if (y < 0 || y >= int(p.H)) continue;
            const device float *row = plane + y * p.W;
            for (uint t = 0; t < p.kw; t++) {
                float4 wv = *(const device float4 *)(w + ((u * p.kw + t) * p.ci + k) * p.co + c);
                for (uint j = 0; j < 4; j++) {
                    int z = int((q0 + j) * p.sw + t * p.dw) - int(p.left);
                    if (j < nq && z >= 0 && z < int(p.W)) sum[j] += row[z] * wv;
                }
            }
        }
    }
    uint plane = p.oh * p.ow, at = (b * p.co + c) * plane + r * p.ow + q0;
    for (uint j = 0; j < nq; j++) {
        o[at + j] = sum[j].x; o[at + plane + j] = sum[j].y; o[at + 2 * plane + j] = sum[j].z; o[at + 3 * plane + j] = sum[j].w;
    }
}
// reductions: kept dimensions pick the result element, the others are walked. mode 0 sum, 1 mean, 2 max, 3 mean of (x - m)^2, 4 min, 5 argmax, 6 argmin, 7 product, 8 log of the sum of exp
struct Reduce { uint kn[6], ks[6], rn[6], rs[6]; uint count, mode; };
kernel void wexml_reduce(constant Reduce &p [[buffer(0)]], const device float *a [[buffer(1)]], const device float *m [[buffer(2)]],
                         device float *o [[buffer(3)]], constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint rest = g, base2 = 0;
    for (int d = 5; d >= 0; d--) { base2 += (rest % p.kn[d]) * p.ks[d]; rest /= p.kn[d]; }
    bool high = p.mode == 2 || p.mode == 5, low = p.mode == 4 || p.mode == 6;
    float sum = high ? -INFINITY : low ? INFINITY : p.mode == 7 ? 1 : 0;
    uint best = 0;
    float peak = 0;
    if (p.mode == 8) {
        peak = -INFINITY;
        for (uint k = 0; k < p.count; k++) {
            uint left = k, at = base2;
            for (int d = 5; d >= 0; d--) { at += (left % p.rn[d]) * p.rs[d]; left /= p.rn[d]; }
            peak = max(peak, a[at]);
        }
    }
    for (uint k = 0; k < p.count; k++) {
        uint left = k, at = base2;
        for (int d = 5; d >= 0; d--) { at += (left % p.rn[d]) * p.rs[d]; left /= p.rn[d]; }
        float x = a[at];
        if (p.mode == 3) x = (x - m[g]) * (x - m[g]);
        if (high ? x > sum : low && x < sum) best = k;
        sum = high ? max(sum, x) : low ? min(sum, x) : p.mode == 7 ? sum * x : p.mode == 8 ? sum + exp(x - peak) : sum + x;
    }
    if (p.mode == 8) { o[g] = log(sum) + peak; return; }
    o[g] = p.mode == 7 ? sum : p.mode >= 5 ? float(best) : p.mode == 1 || p.mode == 3 ? sum / float(p.count) : sum;
}

// tile: result element c reads the operand at c % extent in every dimension
struct Tile { uint n[6], s[6], a[6]; };
kernel void wexml_tile(constant Tile &p [[buffer(0)]], const device float *x [[buffer(1)]], device float *o [[buffer(3)]],
                       constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base, rest = g, at = 0;
    for (int d = 5; d >= 0; d--) { uint c = rest % p.n[d]; rest /= p.n[d]; at += (c % p.s[d]) * p.a[d]; }
    o[g] = x[at];
}
// cumulative sum along one axis of outer x len x inner elements
struct Cumsum { uint len, inner, exclusive, reverse; };
kernel void wexml_cumsum(constant Cumsum &p [[buffer(0)]], const device float *x [[buffer(1)]], device float *o [[buffer(3)]],
                         constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base, c = g % p.inner, k = (g / p.inner) % p.len, r = g / (p.inner * p.len);
    uint from = p.reverse ? k : 0, to = p.reverse ? p.len - 1 : k;
    if (p.exclusive) { if (p.reverse) from++; else to = k == 0 ? 0 : k - 1; }
    float sum = 0;
    if (!p.exclusive || (p.reverse ? k + 1 < p.len : k > 0))
        for (uint j = from; j <= to; j++) sum += x[(r * p.len + j) * p.inner + c];
    o[g] = sum;
}
// pad with reflect (0), symmetric (1) or clampToEdge (2): the source element of every result element
struct PadMode { uint n[6], s[6], before[6], stride[6], mode; };
kernel void wexml_padmode(constant PadMode &p [[buffer(0)]], const device float *x [[buffer(1)]], device float *o [[buffer(3)]],
                          constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base, rest = g, at = 0;
    for (int d = 5; d >= 0; d--) {
        int len = int(p.s[d]), c = int(rest % p.n[d]) - int(p.before[d]);
        rest /= p.n[d];
        if (p.mode == 2) c = min(max(c, 0), len - 1);
        else for (int again = 0; again < 8 && (c < 0 || c >= len); again++)
            c = c < 0 ? (p.mode == 0 ? -c : -c - 1) : (p.mode == 0 ? 2 * (len - 1) - c : 2 * len - 1 - c);
        at += uint(max(c, 0)) * p.stride[d];
    }
    o[g] = x[at];
}
// gather_nd: rows of coordinates (k each, the first k dimensions of x), each picking `inner` elements
struct GatherND { uint k, inner, shape[6], stride[6]; };
kernel void wexml_gathernd(constant GatherND &p [[buffer(0)]], const device float *x [[buffer(1)]], const device float *index [[buffer(2)]],
                           device float *o [[buffer(3)]], constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base, row = g / p.inner, j = g % p.inner, at = j;
    bool ok = true;
    for (uint d = 0; d < p.k; d++) {
        int c = int(index[row * p.k + d]);
        if (c < 0) c += int(p.shape[d]);
        ok = ok && c >= 0 && c < int(p.shape[d]);
        at += uint(max(c, 0)) * p.stride[d];
    }
    o[g] = ok ? x[at] : 0;
}
// sort and top_k along an axis: each operand element finds its rank (ties by position) and, when it is kept, goes there
struct Sort { uint len, inner, keep, descending, indices; };
kernel void wexml_sort(constant Sort &p [[buffer(0)]], const device float *x [[buffer(1)]], device float *o [[buffer(3)]],
                       constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base, c = g % p.inner, k = (g / p.inner) % p.len, r = g / (p.inner * p.len);
    const device float *lane = x + r * p.len * p.inner + c;
    float v = lane[k * p.inner];
    uint rank = 0;
    for (uint j = 0; j < p.len; j++) {
        float w = lane[j * p.inner];
        bool before = p.descending ? w > v : w < v;
        rank += (before || (w == v && j < k)) ? 1 : 0;
    }
    if (rank < p.keep) o[(r * p.keep + rank) * p.inner + c] = p.indices ? float(k) : v;
}
struct Norm { uint n[6], s[5][6]; float eps; };
// three operands through strides: select (a: condition) and sigmoid_hard (a: x, b: alpha, c: beta)
struct Tern { uint n[6], a[6], b[6], c[6], o[6]; uint op; };
kernel void wexml_ternary(constant Tern &p [[buffer(0)]], const device float *a [[buffer(1)]], const device float *b [[buffer(2)]],
                          device float *o [[buffer(3)]], const device float *c [[buffer(4)]], constant uint &base [[buffer(7)]],
                          uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint rest = g, ia = 0, ib = 0, ic = 0, io = 0;
    for (int d = 5; d >= 0; d--) { uint k = rest % p.n[d]; rest /= p.n[d]; ia += k * p.a[d]; ib += k * p.b[d]; ic += k * p.c[d]; io += k * p.o[d]; }
    o[io] = p.op == 1 ? (a[ia] != 0 ? b[ib] : c[ic]) : min(max(b[ib] * a[ia] + c[ic], 0.0f), 1.0f);
}
kernel void wexml_norm(constant Norm &p [[buffer(0)]], const device float *x [[buffer(1)]], const device float *mean [[buffer(2)]],
                       device float *o [[buffer(3)]], const device float *var [[buffer(4)]], const device float *gamma [[buffer(5)]],
                       const device float *beta [[buffer(6)]], constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint rest = g, at[5] = {0, 0, 0, 0, 0};
    for (int d = 5; d >= 0; d--) { uint c = rest % p.n[d]; rest /= p.n[d]; for (int k = 0; k < 5; k++) at[k] += c * p.s[k][d]; }
    o[g] = (x[at[0]] - mean[at[1]]) / sqrt(var[at[2]] + p.eps) * gamma[at[3]] + beta[at[4]];
}
struct Gather { uint len, inner, picks; };
kernel void wexml_gather(constant Gather &p [[buffer(0)]], const device float *x [[buffer(1)]], const device float *index [[buffer(2)]],
                         device float *o [[buffer(3)]], constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint j = g % p.inner, k = (g / p.inner) % p.picks, r = g / (p.inner * p.picks);
    int at = int(index[k]);
    if (at < 0) at += int(p.len);
    o[g] = at >= 0 && at < int(p.len) ? x[(r * p.len + uint(at)) * p.inner + j] : 0;
}
struct Pooling { uint H, W, oh, ow, kh, kw, sh, sw, dh, dw, top, left, max, zeros; };
kernel void wexml_pool(constant Pooling &p [[buffer(0)]], const device float *x [[buffer(1)]], device float *o [[buffer(3)]],
                       constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base;
    uint q = g % p.ow, r = (g / p.ow) % p.oh, c = g / (p.ow * p.oh), seen = 0;
    float sum = p.max ? -INFINITY : 0;
    for (uint u = 0; u < p.kh; u++)
        for (uint v = 0; v < p.kw; v++) {
            int y = int(r * p.sh + u * p.dh) - int(p.top), z = int(q * p.sw + v * p.dw) - int(p.left);
            if (y < 0 || y >= int(p.H) || z < 0 || z >= int(p.W)) continue;
            float f = x[(c * p.H + uint(y)) * p.W + uint(z)];
            sum = p.max ? max(sum, f) : sum + f;
            seen++;
        }
    o[g] = p.max ? sum : sum / float(p.zeros ? p.kh * p.kw : max(seen, 1u));
}
struct Resize { uint H, W, oh, ow, nearest, corners; };
static float source(constant Resize &p, uint d, uint from, uint to) {
    if (p.nearest) return float(d * from / to);
    if (p.corners) return to > 1 ? float(d) * float(from - 1) / float(to - 1) : 0;
    return clamp((float(d) + 0.5f) * float(from) / float(to) - 0.5f, 0.0f, float(from - 1));
}
kernel void wexml_resize(constant Resize &p [[buffer(0)]], const device float *x [[buffer(1)]], device float *o [[buffer(3)]],
                         constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base, q = g % p.ow, r = (g / p.ow) % p.oh, c = g / (p.ow * p.oh);
    float y = source(p, r, p.H, p.oh), z = source(p, q, p.W, p.ow);
    uint y0 = uint(y), z0 = uint(z), y1 = min(y0 + 1, p.H - 1), z1 = min(z0 + 1, p.W - 1);
    const device float *s = x + c * p.H * p.W;
    float a = mix(s[y0 * p.W + z0], s[y0 * p.W + z1], z - float(z0)), b = mix(s[y1 * p.W + z0], s[y1 * p.W + z1], z - float(z0));
    o[g] = mix(a, b, y - float(y0));
}
struct Deconv { uint H, W, kh, kw, co, ci, oh, ow, sh, sw, dh, dw, top, left; };
kernel void wexml_deconv(constant Deconv &p [[buffer(0)]], const device float *x [[buffer(1)]], const device float *w [[buffer(2)]],
                         device float *o [[buffer(3)]], constant uint &base [[buffer(7)]], uint id [[thread_position_in_grid]]) {
    uint g = id + base, z = g % p.ow, y = (g / p.ow) % p.oh, c = (g / (p.ow * p.oh)) % p.co, b = g / (p.ow * p.oh * p.co);
    float sum = 0;
    for (uint u = 0; u < p.kh; u++)
        for (uint v = 0; v < p.kw; v++) {
            int r = int(y + p.top) - int(u * p.dh), q = int(z + p.left) - int(v * p.dw);
            if (r < 0 || q < 0 || r % int(p.sh) || q % int(p.sw) || r / int(p.sh) >= int(p.H) || q / int(p.sw) >= int(p.W)) continue;
            for (uint k = 0; k < p.ci; k++)
                sum += x[((b * p.ci + k) * p.H + uint(r) / p.sh) * p.W + uint(q) / p.sw] * w[((u * p.kw + v) * p.co + c) * p.ci + k];
        }
    o[g] = sum;
}
)";

// without fast math: the reductions start from infinity
static id<MTLLibrary> graphKernels(id<MTLDevice> dev, NSError **e) {
    MTLCompileOptions *o = [MTLCompileOptions new];
    o.mathMode = MTLMathModeSafe;
    return [dev newLibraryWithSource:wexmlKernels options:o error:e];
}

// a tensor of the caller: strides in elements, in the graph's (outermost first) order
struct GraphTensor {
    id<MTLBuffer> buffer;
    unsigned long offset = 0;    // bytes
    std::vector<long> strides;
};

namespace wexml {
struct Element { uint32_t n[6], a[6], b[6], o[6]; uint32_t op, ha, ho, oa, oo; uint32_t ns, sc[4], sk[4]; float sv[4]; };
struct Tern { uint32_t n[6], a[6], b[6], c[6], o[6]; uint32_t op; };
struct Reduce { uint32_t kn[6], ks[6], rn[6], rs[6]; uint32_t count, mode; };
struct Norm { uint32_t n[6], s[5][6]; float eps; };
struct Tile { uint32_t n[6], s[6], a[6]; };
struct PadMode { uint32_t n[6], s[6], before[6], stride[6], mode; };
struct GatherND { uint32_t k, inner, shape[6], stride[6]; };
// the kept and the walked dimensions of an operand, for a reduction over the dimensions marked in gone
static Reduce reduction(const std::vector<long> &shape, const std::vector<bool> &gone, uint32_t mode) {
    Reduce p = {};
    std::vector<long> strides(shape.size(), 1);
    for (long d = (long)shape.size() - 2; d >= 0; d--) strides[d] = strides[d + 1] * shape[d + 1];
    p.count = 1;
    p.mode = mode;
    for (int d = 0; d < 6; d++) {
        long e = (long)shape.size() - 6 + d;
        p.kn[d] = p.rn[d] = 1;
        if (e < 0) continue;
        if (gone[e]) p.rn[d] = shape[e], p.rs[d] = strides[e], p.count *= shape[e];
        else p.kn[d] = shape[e], p.ks[d] = strides[e];
    }
    return p;
}

static std::vector<long> packedStrides(const std::vector<long> &shape) {
    std::vector<long> s(shape.size(), 1);
    for (long d = (long)shape.size() - 2; d >= 0; d--) s[d] = s[d + 1] * shape[d + 1];
    return s;
}
// strides of an operand over the dimensions of the result (right aligned, 0 where it is repeated)
static void spread(uint32_t out[6], const std::vector<long> &shape, const std::vector<long> &strides) {
    for (int d = 0; d < 6; d++) {
        long e = (long)shape.size() - 6 + d;
        out[d] = e < 0 || shape[e] == 1 ? 0 : strides[e];
    }
}
static Element element(const std::vector<long> &shape, uint32_t op) {
    Element p = {};
    for (int d = 0; d < 6; d++) {
        long e = (long)shape.size() - 6 + d;
        p.n[d] = e < 0 ? 1 : shape[e];
    }
    spread(p.o, shape, packedStrides(shape));
    p.op = op;
    return p;
}
}  // namespace wexml

// inner loop steps of one thread of this node; negative: not for the GPU
static double graphSteps(const Graph &g, const Node &node) {
    using namespace wexml;
    if ([node.op isEqual:@"matmul"] && node.in.size() == 2) {
        const std::vector<long> &a = g.nodes[node.in[0]].t.shape;
        return a.size() < 2 ? -1 : a[a.size() - ([node.attrs containsString:@"transpose_lhs = true"] ? 2 : 1)];
    }
    // operations only the CPU runner has
    for (NSString *cpu in @[@"band_part", @"gather_along_axis", @"scatter", @"scatter_nd", @"stencil", @"lstm", @"gru", @"singlegate_rnn", @"conv_3d"])
        if ([node.op isEqual:cpu]) return -1;
    if (([node.op isEqual:@"conv_2d"] || [node.op isEqual:@"conv_2d_data_gradient"]) && node.in.size() >= 2) {
        const std::vector<long> &w = g.nodes[node.in[1]].t.shape;
        return w.size() != 4 ? -1 : (double)w[0] * w[1] * w[[node.op isEqual:@"conv_2d"] ? 2 : 3];
    }
    if ([node.op hasPrefix:@"pooling_"]) {
        wexml::Pool p;
        return wexml::poolOf(node.attrs, p) ? (double)p.kh * p.kw : -1;
    }
    if ([node.op isEqual:@"softmax"] && node.in.size() == 2) {
        long axis = (long)g.nodes[node.in[1]].t.v[0];
        return 3.0 * node.t.shape[axis < 0 ? axis + (long)node.t.shape.size() : axis];
    }
    if ([node.op isEqual:@"cumulative_sum"] || [node.op isEqual:@"sort"] || [node.op isEqual:@"top_k"]) {
        long axis = (long)g.nodes[node.in[1]].t.v[0], rank = g.nodes[node.in[0]].t.shape.size();
        return g.nodes[node.in[0]].t.shape[axis < 0 ? axis + rank : axis];
    }
    if (([node.op hasPrefix:@"reduction_"] || [node.op isEqual:@"instance_norm"]) && node.in.size() == 2) {
        std::vector<bool> gone;
        const std::vector<long> &a = g.nodes[node.in[0]].t.shape;
        if (!axesOf(g.nodes[node.in[1]].t, a.size(), gone)) return -1;
        double steps = 1;
        for (size_t d = 0; d < a.size(); d++)
            if (gone[d]) steps *= a[d];
        return steps;
    }
    return 1;
}

// Whether the GPU runner takes this graph: the work is cut into command buffers, but one thread's loop cannot be cut,
// and a long command buffer resets the GPU.
static bool graphFitsGPU(const Graph &g) {
    double work = 0;
    for (const Node &node : g.nodes) {
        double steps = graphSteps(g, node), n = wexml::count(node.t.shape);
        // the shapes of these live in constants, which are copied as floats
        if (node.t.shape.size() > 6 || n > 1 << 26 || steps < 0 || steps > 32768) return false;
        work += n * steps;
    }
    return work < 5e10;
}

// Encodes the graph. The graph must have run on the CPU runner before (that refuses what neither can do).
// After about `budget` inner loop steps, next() must end the encoder it is given, commit its command buffer and return a
// concurrent encoder of a new one. keep: filled with the weights once, kept for the next dispatch. nil on success.
static NSString *graphEncode(const Graph &g, id<MTLLibrary> kernels, id<MTLComputeCommandEncoder> e,
                             const std::map<std::string, GraphTensor> &io, NSMutableDictionary *keep,
                             id<MTLComputeCommandEncoder> (^next)(id<MTLComputeCommandEncoder>), double budget = 1e8) {
    using namespace wexml;
    id<MTLDevice> dev = kernels.device;
    NSMutableDictionary *pipelines = [NSMutableDictionary dictionary];
    id<MTLComputePipelineState> current = nil;
    std::vector<id<MTLBuffer>> bound(7);
    std::vector<unsigned char> params;
    double spent = 0, cost = 1;  // cost: steps of one thread of the node being encoded
    auto use = [&](NSString *name) -> bool {
        id<MTLComputePipelineState> p = pipelines[name];
        if (!p) p = pipelines[name] = [dev newComputePipelineStateWithFunction:[kernels newFunctionWithName:name] error:nil];
        current = p;
        return p != nil;
    };
    auto buffer = [&](id<MTLBuffer> b, int index) { bound[index] = b; };
    auto bytes = [&](const void *p, size_t n) { params.assign((const unsigned char *)p, (const unsigned char *)p + n); };
    NSString *curOp = @"(input/output)";   // for WEXML_DISPATCHLOG
    static bool dispatchLog = getenv("WEXML_DISPATCHLOG") != nullptr;
    auto run = [&](long threads) {
        if (dispatchLog) fprintf(stderr, "dispatch %s %ld\n", curOp.UTF8String, threads);
        long slice = std::max((long)(budget / cost), 64L) / 64 * 64;   // a multiple of 64: kernels that share work between neighbouring threads need the groups kept whole
        for (long done = 0; done < threads; done += slice) {
            if (spent >= budget) { e = next(e); spent = 0; }
            long now = std::min(slice, threads - done);
            uint32_t base = done;
            [e setComputePipelineState:current];
            for (int k = 1; k < 7; k++)
                if (bound[k]) [e setBuffer:bound[k] offset:0 atIndex:k];
            [e setBytes:params.data() length:params.size() atIndex:0];
            [e setBytes:&base length:4 atIndex:7];
            [e dispatchThreads:MTLSizeMake(now, 1, 1) threadsPerThreadgroup:MTLSizeMake(MIN((NSUInteger)32, current.maxTotalThreadsPerThreadgroup), 1, 1)];
            [e memoryBarrierWithScope:MTLBarrierScopeBuffers];  // the next step reads what this one wrote
            spent += (double)now * cost;
        }
    };
    auto make = [&](long n) { return [dev newBufferWithLength:MAX(n, 1L) * 4 options:MTLResourceStorageModePrivate]; };
    std::vector<id<MTLBuffer>> value(g.nodes.size());

    for (auto &in : g.inputs) {  // tensor -> packed float32
        const Node &node = g.nodes[in.second];
        auto t = io.find(in.first);
        if (t == io.end() || node.t.shape.size() > 6 || !use(@"wexml_element")) return @"missing input";
        Element p = element(node.t.shape, 0);
        spread(p.a, node.t.shape, t->second.strides);
        p.ha = node.half ? 1 : node.integer ? 2 : 0;
        p.oa = t->second.offset / (node.half ? 2 : 4);
        value[in.second] = make(count(node.t.shape));
        bytes(&p, sizeof p);
        buffer(t->second.buffer, 1);
        buffer(t->second.buffer, 2);  // never the buffer being written: the driver would take it as read only
        buffer(value[in.second], 3);
        run(count(node.t.shape));
    }

    // a float16 result holds only what a half holds: rounded before anything reads it
    auto roundHalf = [&](size_t j) -> bool {
        const Node &node = g.nodes[j];
        if (!node.half || [@[@"argument", @"constant", @"reshape", @"cast"] containsObject:node.op]) return true;
        long n = count(node.t.shape);
        id<MTLBuffer> exact = value[j], rounded = make(n);
        Element p = element(node.t.shape, 20);
        spread(p.a, node.t.shape, packedStrides(node.t.shape));
        if (!use(@"wexml_element")) return false;
        cost = 1;
        bytes(&p, sizeof p);
        buffer(exact, 1);
        buffer(exact, 2);
        buffer(rounded, 3);
        run(n);
        value[j] = rounded;
        return true;
    };

    // element-wise operations that follow one another are made by one kernel: each step of the graph costs a dispatch and a wait for
    // the one before (about 30 us here), which is most of the time of a small graph
    std::vector<int> uses(g.nodes.size(), 0);
    for (const Node &nd : g.nodes) for (int k : nd.in) uses[k]++;
    for (auto &out : g.outputs) uses[out.second] += 1000;
    std::vector<bool> fused(g.nodes.size(), false);
    struct Fuse { uint32_t ns = 0, sc[4] = {0, 0, 0, 0}, sk[4] = {0, 0, 0, 0}; float sv[4] = {0, 0, 0, 0}; id<MTLBuffer> buf[3] = {nil, nil, nil}; } fuse;
    auto elementCode = [&](NSString *op) -> int {   // the kernel's number of an element-wise operation, 0 if it is not one
        NSUInteger one = [unaryOps() indexOfObject:op], two = [binaryOps() indexOfObject:op];
        if (one != NSNotFound) return one < 10 ? (int)one + 1 : (int)one + 20;
        if (two != NSNotFound) return two < 8 ? (int)two + 11 : (int)two + 52;
        return 0;
    };
    for (size_t i = 0; i < g.nodes.size(); i++) {
        if (fused[i]) continue;
        if (i && !roundHalf(i - 1)) return @"no pipeline";
        const Node &node = g.nodes[i];
        NSString *op = node.op;
        long n = count(node.t.shape);
        curOp = op;
        if ([op isEqual:@"argument"]) continue;
        if ([op isEqual:@"constant"]) {
            value[i] = keep[@(i)];
            if (!value[i])
                value[i] = keep[@(i)] = [dev newBufferWithBytes:node.t.v.data() length:MAX(node.t.v.size(), (size_t)1) * 4 options:MTLResourceStorageModeShared];
            continue;
        }
        cost = std::max(graphSteps(g, node), 1.0);
        if ([op isEqual:@"reshape"]) { value[i] = value[node.in[0]]; continue; }
        value[i] = make(n);
        const Node &a = g.nodes[node.in[0]];
        id<MTLBuffer> x = value[node.in[0]], y = node.in.size() > 1 ? value[node.in[1]] : x;
        buffer(x, 1);
        buffer(y, 2);
        buffer(value[i], 3);
        if ([op isEqual:@"slice"] || [op isEqual:@"strided_slice"] || [op isEqual:@"broadcast_to"]) {
            std::vector<const Tensor *> args;
            for (int k : node.in) args.push_back(&g.nodes[k].t);
            View v;
            if (!viewOf(op, node.attrs, a.t.shape, args, node.t.shape, v) || v.shape.size() > 6) return @"slice";
            Element p = element(v.shape, 0);
            spread(p.a, v.shape, v.stride);
            p.oa = v.offset;
            if (!use(@"wexml_element")) return @"no pipeline";
            bytes(&p, sizeof p);
            run(n);
            continue;
        }
        if ([op isEqual:@"cast"] && !node.integer && !node.half) { value[i] = x; continue; }   // to float32: every value is held as one already
        if ([op isEqual:@"cast"]) {
            Element p = element(node.t.shape, node.integer ? 19 : 20);
            spread(p.a, a.t.shape, packedStrides(a.t.shape));
            if (!use(@"wexml_element")) return @"no pipeline";
            bytes(&p, sizeof p);
            run(n);
            continue;
        }
        if (([op isEqual:@"select"] || [op isEqual:@"sigmoid_hard"]) && node.in.size() == 3) {
            Tern p = {};
            Element dims = element(node.t.shape, 0);
            std::copy_n(dims.n, 6, p.n);
            std::copy_n(dims.o, 6, p.o);
            spread(p.a, a.t.shape, packedStrides(a.t.shape));
            spread(p.b, g.nodes[node.in[1]].t.shape, packedStrides(g.nodes[node.in[1]].t.shape));
            spread(p.c, g.nodes[node.in[2]].t.shape, packedStrides(g.nodes[node.in[2]].t.shape));
            p.op = [op isEqual:@"select"] ? 1 : 2;
            if (!use(@"wexml_ternary")) return @"no pipeline";
            bytes(&p, sizeof p);
            buffer(x, 1);
            buffer(y, 2);
            buffer(value[i], 3);
            buffer(value[node.in[2]], 4);
            run(n);
            continue;
        }
        if ([op isEqual:@"pad"] && [node.attrs containsString:@"<constant>"]) {  // fill with the value, then copy x to its place
            Element fill = element(node.t.shape, 0);
            if (!use(@"wexml_element")) return @"no pipeline";
            bytes(&fill, sizeof fill);
            buffer(value[node.in[2]], 1);
            run(n);
            Element p = element(a.t.shape, 0);
            std::vector<long> to = packedStrides(node.t.shape);
            spread(p.a, a.t.shape, packedStrides(a.t.shape));
            spread(p.o, a.t.shape, to);
            const std::vector<float> &pad = g.nodes[node.in[1]].t.v;
            for (size_t d = 0; d < to.size(); d++) p.oo += (long)pad[2 * d] * to[d];
            bytes(&p, sizeof p);
            buffer(x, 1);
            run(wexml::count(a.t.shape));
            continue;
        }
        if ([op isEqual:@"resize"]) {
            uint32_t p[6] = {(uint32_t)a.t.shape[2], (uint32_t)a.t.shape[3], (uint32_t)node.t.shape[2], (uint32_t)node.t.shape[3],
                             (uint32_t)[node.attrs containsString:@"<nearest>"], (uint32_t)[node.attrs containsString:@"align_corners"]};
            if (!use(@"wexml_resize")) return @"no pipeline";
            bytes(p, sizeof p);
            run(n);
            continue;
        }
        if ([op isEqual:@"conv_2d_data_gradient"]) {
            const std::vector<long> &xs = a.t.shape, &w = g.nodes[node.in[1]].t.shape;
            std::vector<float> stride = attr(node.attrs, @"strides", 4), dil = attr(node.attrs, @"dilation_rates", 4),
                pad = attr(node.attrs, @"explicit_padding", 8);
            bool valid = [node.attrs containsString:@"<TF_VALID>"];
            uint32_t p[14] = {(uint32_t)xs[2], (uint32_t)xs[3], (uint32_t)w[0], (uint32_t)w[1], (uint32_t)w[2], (uint32_t)w[3],
                              (uint32_t)node.t.shape[2], (uint32_t)node.t.shape[3], (uint32_t)stride[2], (uint32_t)stride[3],
                              (uint32_t)dil[2], (uint32_t)dil[3], (uint32_t)(valid ? 0 : pad[4]), (uint32_t)(valid ? 0 : pad[6])};
            if (!use(@"wexml_deconv")) return @"no pipeline";
            bytes(p, sizeof p);
            run(n);
            continue;
        }
        NSUInteger one = [unaryOps() indexOfObject:op], two = [binaryOps() indexOfObject:op];
        bool permute = [op isEqual:@"permute"], bias = [op isEqual:@"bias_add"];
        // element-wise: x of shape xs, y of shape ys into the buffer o of the node's shape
        auto elementwise = [&](uint32_t code, id<MTLBuffer> xv, const std::vector<long> &xs, id<MTLBuffer> yv, const std::vector<long> &ys) {
            Element p = element(node.t.shape, code);
            spread(p.a, xs, packedStrides(xs));
            spread(p.b, ys, packedStrides(ys));
            p.ns = fuse.ns;
            for (uint32_t t = 0; t < fuse.ns; t++) { p.sc[t] = fuse.sc[t]; p.sk[t] = fuse.sk[t]; p.sv[t] = fuse.sv[t]; }
            if (!use(@"wexml_element")) return false;
            bytes(&p, sizeof p);
            buffer(xv, 1);
            buffer(yv, 2);
            buffer(value[i], 3);
            for (int t = 0; t < 3; t++) if (fuse.buf[t]) buffer(fuse.buf[t], 4 + t);
            run(n);
            return true;
        };
        fuse = Fuse();
        if ((one != NSNotFound || two != NSNotFound) && !node.half && !node.integer && !a.half && !a.integer) {
            size_t cur = i;
            int tensors = 0;
            while (fuse.ns < 4) {
                size_t j = cur + 1;
                while (j < g.nodes.size() && [g.nodes[j].op isEqual:@"constant"]) j++;
                if (j >= g.nodes.size() || uses[cur] != 1) break;
                const Node &next = g.nodes[j];
                int code = elementCode(next.op);
                if (!code || next.half || next.integer || next.t.shape != node.t.shape || next.in.empty()) break;
                bool binary = next.in.size() == 2, commutes = [@[@"add", @"multiply", @"maximum", @"minimum"] containsObject:next.op];
                if (next.in.size() > 2 || (!binary && [binaryOps() indexOfObject:next.op] != NSNotFound)) break;
                int other = -1;
                if (binary) {
                    if (next.in[0] == (int)cur) other = next.in[1];
                    else if (next.in[1] == (int)cur && commutes) other = next.in[0];
                    else break;
                } else if (next.in[0] != (int)cur) break;
                float scalar = 0;
                uint32_t kind = 0;
                if (other >= 0) {
                    const Node &o = g.nodes[other];
                    if ([o.op isEqual:@"constant"] && count(o.t.shape) == 1) scalar = o.t.v[0];
                    else if (o.t.shape == node.t.shape && (size_t)other < i && !o.half && !o.integer && tensors < 3 && value[other]) { kind = 1 + tensors; fuse.buf[tensors++] = value[other]; }
                    else break;
                }
                fuse.sc[fuse.ns] = code; fuse.sk[fuse.ns] = kind; fuse.sv[fuse.ns] = scalar; fuse.ns++;
                fused[j] = true;
                value[j] = nil;   // set once the chain's buffer exists
                cur = j;
            }
            if (fuse.ns) {
                size_t last = cur;
                for (size_t j = i + 1; j <= last; j++) if (fused[j]) value[j] = value[i];
            }
        }
        if (one != NSNotFound) {
            if (!elementwise(one < 10 ? (uint32_t)one + 1 : (uint32_t)one + 20, x, a.t.shape, x, a.t.shape)) return @"no pipeline";
        } else if (two != NSNotFound) {
            if (!elementwise(two < 8 ? (uint32_t)two + 11 : (uint32_t)two + 52, x, a.t.shape, y, g.nodes[node.in[1]].t.shape)) return @"no pipeline";
        } else if ([op isEqual:@"clamp"]) {  // max with the low bound, then min with the high one
            id<MTLBuffer> result = value[i];
            value[i] = make(n);
            if (!elementwise(15, x, a.t.shape, y, g.nodes[node.in[1]].t.shape)) return @"no pipeline";
            id<MTLBuffer> low = value[i];
            value[i] = result;
            if (!elementwise(16, low, node.t.shape, value[node.in[2]], g.nodes[node.in[2]].t.shape)) return @"no pipeline";
        } else if (permute || bias) {
            Element p = element(node.t.shape, bias ? 11 : 0);
            std::vector<long> shape = a.t.shape, strides = packedStrides(a.t.shape);
            if (permute) {  // the result's dimension d is the operand's dimension perm[d]
                const std::vector<float> &perm = g.nodes[node.in[1]].t.v;
                std::vector<long> from = strides;
                for (size_t d = 0; d < perm.size(); d++) { shape[d] = a.t.shape[(long)perm[d]]; strides[d] = from[(long)perm[d]]; }
            }
            spread(p.a, shape, strides);
            if (bias) p.b[3] = 1;  // one bias per channel (NCHW)
            if (!use(@"wexml_element")) return @"no pipeline";
            bytes(&p, sizeof p);
            run(n);
        } else if ([op hasPrefix:@"reduction_"]) {
            std::vector<bool> gone;
            axesOf(g.nodes[node.in[1]].t, a.t.shape.size(), gone);
            NSUInteger mode = [@[@"reduction_sum", @"reduction_mean", @"reduction_max", @"", @"reduction_min", @"reduction_argmax", @"reduction_argmin", @"reduction_prod", @"reduction_logsumexp"] indexOfObject:op];
            if (mode == NSNotFound) return [@"no kernel for mps." stringByAppendingString:op];
            Reduce p = reduction(a.t.shape, gone, (uint32_t)mode);
            if (!use(@"wexml_reduce")) return @"no pipeline";
            bytes(&p, sizeof p);
            buffer(x, 2);
            run(n);
        } else if ([op isEqual:@"normalization"] || [op isEqual:@"instance_norm"]) {
            id<MTLBuffer> v[5];
            std::vector<long> s[5];
            if (node.in.size() == 5) {
                for (int k = 0; k < 5; k++) v[k] = value[node.in[k]], s[k] = g.nodes[node.in[k]].t.shape;
            } else {  // instance norm: mean and variance of each group first, then the same kernel with gamma 1, beta 0
                std::vector<bool> gone;
                axesOf(g.nodes[node.in[1]].t, a.t.shape.size(), gone);
                std::vector<long> kept = a.t.shape;
                for (size_t d = 0; d < kept.size(); d++)
                    if (gone[d]) kept[d] = 1;
                id<MTLBuffer> mean = make(count(kept)), var = make(count(kept));
                float one_ = 1, zero_ = 0;
                if (!use(@"wexml_reduce")) return @"no pipeline";
                Reduce p = reduction(a.t.shape, gone, 1);
                bytes(&p, sizeof p);
                buffer(x, 2);
                buffer(mean, 3);
                run(count(kept));
                p.mode = 3;
                bytes(&p, sizeof p);
                buffer(mean, 2);
                buffer(var, 3);
                run(count(kept));
                buffer(value[i], 3);
                v[0] = x, v[1] = mean, v[2] = var;
                v[3] = [dev newBufferWithBytes:&one_ length:4 options:MTLResourceStorageModeShared];
                v[4] = [dev newBufferWithBytes:&zero_ length:4 options:MTLResourceStorageModeShared];
                s[0] = a.t.shape, s[1] = s[2] = kept, s[3] = s[4] = {1};
            }
            Norm p = {};
            Element dims = element(node.t.shape, 0);
            std::copy_n(dims.n, 6, p.n);
            for (int k = 0; k < 5; k++) spread(p.s[k], s[k], packedStrides(s[k]));
            p.eps = epsilonOf(node.attrs);
            if (!use(@"wexml_norm")) return @"no pipeline";
            bytes(&p, sizeof p);
            buffer(v[0], 1);
            buffer(v[1], 2);
            for (int k = 2; k < 5; k++) buffer(v[k], k + 2);
            run(n);
        } else if ([op isEqual:@"concat"]) {  // copy each value to its place along the axis
            long axis = (long)g.nodes[node.in.back()].t.v[0], at = 0;
            if (axis < 0) axis += node.t.shape.size();
            std::vector<long> to = packedStrides(node.t.shape);
            if (!use(@"wexml_element")) return @"no pipeline";
            for (size_t k = 0; k + 1 < node.in.size(); k++) {
                const std::vector<long> &s = g.nodes[node.in[k]].t.shape;
                Element p = element(s, 0);
                spread(p.a, s, packedStrides(s));
                spread(p.o, s, to);
                p.oo = at * to[axis];
                at += s[axis];
                bytes(&p, sizeof p);
                buffer(value[node.in[k]], 1);
                buffer(value[node.in[k]], 2);
                run(count(s));
            }
        } else if ([op isEqual:@"reverse"]) {   // a view with negative strides (the arithmetic wraps, so the sums come out right)
            const std::vector<long> &s = a.t.shape;
            std::vector<long> stride = packedStrides(s);
            long at = 0;
            for (float f : g.nodes[node.in[1]].t.v) {
                long d = (long)f < 0 ? (long)f + (long)s.size() : (long)f;
                at += (s[d] - 1) * stride[d];
                stride[d] = -stride[d];
            }
            Element p = element(s, 0);
            spread(p.a, s, stride);
            p.oa = (uint32_t)at;
            if (!use(@"wexml_element")) return @"no pipeline";
            bytes(&p, sizeof p);
            run(n);
        } else if ([op isEqual:@"tile"]) {
            Element dims = element(node.t.shape, 0);
            Tile p = {};
            std::copy_n(dims.n, 6, p.n);
            std::vector<long> as = packedStrides(a.t.shape);
            for (int d = 0; d < 6; d++) {
                long e = (long)a.t.shape.size() - 6 + d;
                p.s[d] = e < 0 ? 1 : a.t.shape[e];
                p.a[d] = e < 0 ? 0 : as[e];
            }
            if (!use(@"wexml_tile")) return @"no pipeline";
            bytes(&p, sizeof p);
            run(n);
        } else if ([op isEqual:@"cumulative_sum"] || [op isEqual:@"sort"] || [op isEqual:@"top_k"]) {
            long rank = a.t.shape.size(), axis = (long)g.nodes[node.in[1]].t.v[0];
            if (axis < 0) axis += rank;
            long len = a.t.shape[axis], inner = 1;
            for (long d = axis + 1; d < rank; d++) inner *= a.t.shape[d];
            if ([op isEqual:@"cumulative_sum"]) {
                uint32_t p[4] = {(uint32_t)len, (uint32_t)inner, (uint32_t)[node.attrs containsString:@"exclusive"], (uint32_t)[node.attrs containsString:@"reverse"]};
                if (!use(@"wexml_cumsum")) return @"no pipeline";
                bytes(p, sizeof p);
                run(n);
            } else {
                bool topk = [op isEqual:@"top_k"];
                uint32_t p[5] = {(uint32_t)len, (uint32_t)inner, (uint32_t)(topk ? (long)g.nodes[node.in[2]].t.v[0] : len),
                                 (uint32_t)(topk || [node.attrs containsString:@"descending"]), (uint32_t)[node.attrs containsString:@"WEXRESULT=1"]};
                if (!use(@"wexml_sort")) return @"no pipeline";
                bytes(p, sizeof p);
                run(count(a.t.shape));
            }
        } else if ([op isEqual:@"pad"]) {   // reflect, symmetric or clampToEdge
            int mode = [node.attrs containsString:@"<reflect>"] ? 0 : [node.attrs containsString:@"<symmetric>"] ? 1 : 2;
            PadMode p = {};
            Element dims = element(node.t.shape, 0);
            std::copy_n(dims.n, 6, p.n);
            std::vector<long> as = packedStrides(a.t.shape);
            const std::vector<float> &pad = g.nodes[node.in[1]].t.v;
            for (int d = 0; d < 6; d++) {
                long e = (long)a.t.shape.size() - 6 + d;
                p.s[d] = e < 0 ? 1 : a.t.shape[e];
                p.stride[d] = e < 0 ? 0 : as[e];
                p.before[d] = e < 0 ? 0 : (long)pad[2 * e];
            }
            p.mode = mode;
            if (!use(@"wexml_padmode")) return @"no pipeline";
            bytes(&p, sizeof p);
            run(n);
        } else if ([op isEqual:@"gather_nd"]) {
            const std::vector<long> &is = g.nodes[node.in[1]].t.shape, &xs = a.t.shape;
            GatherND p = {};
            p.k = is.back();
            p.inner = 1;
            for (long d = p.k; d < (long)xs.size(); d++) p.inner *= xs[d];
            std::vector<long> st = packedStrides(xs);
            for (uint32_t d = 0; d < p.k && d < 6; d++) { p.shape[d] = xs[d]; p.stride[d] = st[d]; }
            if (p.k > 6 || !use(@"wexml_gathernd")) return @"no pipeline";
            bytes(&p, sizeof p);
            run(n);
        } else if ([op isEqual:@"gather"]) {
            long axis = (long)g.nodes[node.in[2]].t.v[0];
            if (axis < 0) axis += a.t.shape.size();
            uint32_t p[3] = {(uint32_t)a.t.shape[axis], 1, (uint32_t)count(g.nodes[node.in[1]].t.shape)};
            for (long d = axis + 1; d < (long)a.t.shape.size(); d++) p[1] *= a.t.shape[d];
            if (!use(@"wexml_gather")) return @"no pipeline";
            bytes(p, sizeof p);
            run(n);
        } else if ([op hasPrefix:@"pooling_"]) {
            Pool w;
            poolOf(node.attrs, w);
            uint32_t p[14] = {(uint32_t)a.t.shape[2], (uint32_t)a.t.shape[3], (uint32_t)node.t.shape[2], (uint32_t)node.t.shape[3],
                              (uint32_t)w.kh, (uint32_t)w.kw, (uint32_t)w.sh, (uint32_t)w.sw, (uint32_t)w.dh, (uint32_t)w.dw,
                              (uint32_t)w.top, (uint32_t)w.left, (uint32_t)[op isEqual:@"pooling_max"], w.zeros};
            if (!use(@"wexml_pool")) return @"no pipeline";
            bytes(p, sizeof p);
            run(n);
        } else if ([op isEqual:@"softmax"]) {
            long rank = node.t.shape.size(), axis = (long)g.nodes[node.in[1]].t.v[0];
            if (axis < 0) axis += rank;
            uint32_t p[2] = {(uint32_t)node.t.shape[axis], (uint32_t)packedStrides(node.t.shape)[axis]};
            if (!use(@"wexml_softmax")) return @"no pipeline";
            bytes(p, sizeof p);
            run(n / p[0]);
        } else if ([op isEqual:@"matmul"]) {
            const std::vector<long> &as = a.t.shape, &bs = g.nodes[node.in[1]].t.shape, &s = node.t.shape;
            bool ta = [node.attrs containsString:@"transpose_lhs = true"], tb = [node.attrs containsString:@"transpose_rhs = true"];
            long rows = s[s.size() - 2], cols = s[s.size() - 1], inner = as[as.size() - (ta ? 2 : 1)];
            std::vector<long> batch(s.begin(), s.end() - 2), abatch(as.begin(), as.end() - 2), bbatch(bs.begin(), bs.end() - 2);
            bool vector = rows <= 4 && inner >= 128;   // see wexml_gemv
            if (!use(vector ? @"wexml_gemv" : @"wexml_matmul4")) return @"no pipeline";
            cost *= vector ? 1 : 8;   // a thread now makes 16 results (a vector: 16 results from every 8th of the inner dimension)
            id<MTLBuffer> parts = vector ? make(8 * count(s)) : nil;   // the 8 partial sums of every result
            for (long m = 0; m < count(batch); m++) {
                uint32_t p[8] = {(uint32_t)cols, (uint32_t)inner, (uint32_t)rows, ta, tb,
                                 (uint32_t)(broadcast(m, batch, abatch) * as[as.size() - 2] * as[as.size() - 1]),
                                 (uint32_t)(broadcast(m, batch, bbatch) * bs[bs.size() - 2] * bs[bs.size() - 1]),
                                 (uint32_t)(m * rows * cols)};
                bytes(p, sizeof p);
                if (vector) {
                    buffer(parts, 3);
                    run(8 * ((cols + 3) / 4));
                    uint32_t q[2] = {(uint32_t)(rows * cols), (uint32_t)(m * rows * cols)};
                    if (!use(@"wexml_gemvsum")) return @"no pipeline";
                    bytes(q, sizeof q);
                    buffer(parts, 1);
                    buffer(value[i], 3);
                    run(rows * cols);
                    if (m + 1 < count(batch) && !use(@"wexml_gemv")) return @"no pipeline";
                    buffer(x, 1);
                    buffer(y, 2);
                    continue;
                }
                run(((rows + 3) / 4) * ((cols + 3) / 4));
            }
        } else if ([op isEqual:@"conv_2d"]) {
            const std::vector<long> &xs = a.t.shape, &w = g.nodes[node.in[1]].t.shape;
            std::vector<float> stride = attr(node.attrs, @"strides", 4), dil = attr(node.attrs, @"dilation_rates", 4),
                pad = attr(node.attrs, @"explicit_padding", 8), groups = attr(node.attrs, @"groups", 1);
            bool valid = [node.attrs containsString:@"<TF_VALID>"];
            uint32_t p[16] = {(uint32_t)xs[2], (uint32_t)xs[3], (uint32_t)w[0], (uint32_t)w[1], (uint32_t)w[2], (uint32_t)w[3],
                              (uint32_t)xs[1], (uint32_t)node.t.shape[2], (uint32_t)node.t.shape[3], (uint32_t)(w[3] / (long)groups[0]),
                              (uint32_t)stride[2], (uint32_t)stride[3], (uint32_t)dil[2], (uint32_t)dil[3],
                              (uint32_t)(valid ? 0 : pad[4]), (uint32_t)(valid ? 0 : pad[6])};
            bool four = p[9] % 4 == 0 && w[3] % 4 == 0;   // groups of whole 4-channel blocks (the weights' float4 loads are then aligned)
            if (!use(four ? @"wexml_conv4" : @"wexml_conv")) return @"no pipeline";
            bytes(p, sizeof p);
            if (four) cost *= 4;   // a thread makes 16 results
            run(four ? (long)xs[0] * (node.t.shape[1] / 4) * node.t.shape[2] * ((node.t.shape[3] + 3) / 4) : n);
        } else {
            return [@"no kernel for mps." stringByAppendingString:op];
        }
    }

    if (!roundHalf(g.nodes.size() - 1)) return @"no pipeline";
    for (auto &out : g.outputs) {  // packed float32 -> tensor
        const Node &node = g.nodes[out.second];
        auto t = io.find(out.first);
        if (t == io.end() || !use(@"wexml_element")) return @"missing output";
        Element p = element(node.t.shape, 0);
        spread(p.a, node.t.shape, packedStrides(node.t.shape));
        spread(p.o, node.t.shape, t->second.strides);
        p.ho = node.half ? 1 : node.integer ? 2 : 0;
        p.oo = t->second.offset / (node.half ? 2 : 4);
        bytes(&p, sizeof p);
        buffer(value[out.second], 1);
        buffer(value[out.second], 2);
        buffer(t->second.buffer, 3);
        run(count(node.t.shape));
    }
    return nil;
}
