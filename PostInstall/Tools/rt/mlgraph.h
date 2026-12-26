// Run the graph inside a .mtlpackage on the CPU. MPSGraph only loads the file and prints it
// (debugDescription, MLIR text); weights come from resources.bin. Nothing here touches the GPU.
// float32 and float16 (computed in float). Ops: constant, matmul, conv_2d (NCHW, HWIO), bias_add, max and average pooling,
// unaryOps/binaryOps below, clamp, softmax, reductions (mean, sum, max), normalization, instance_norm, concat, gather,
// permute, reshape, slices, broadcast_to, constant pad, resize (nearest, bilinear), transposed convolution, argmax/min,
// cast; int32 inputs and results. Others are refused by name.
// ponytail: plain loops, one thread. Accelerate when a real model is too slow.
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <algorithm>
#include <cmath>
#include <map>
#include <string>
#include <vector>

namespace wexml {

struct Tensor {
    std::vector<long> shape;
    std::vector<float> v;
};

static long count(const std::vector<long> &shape) {
    long n = 1;
    for (long d : shape) n *= d;
    return n;
}

static NSArray<NSString *> *match(NSString *pattern, NSString *text) {
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    NSTextCheckingResult *m = [re firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!m) return nil;
    NSMutableArray *groups = [NSMutableArray array];
    for (NSUInteger i = 0; i < m.numberOfRanges; i++)
        [groups addObject:[m rangeAtIndex:i].location == NSNotFound ? @"" : [text substringWithRange:[m rangeAtIndex:i]]];
    return groups;
}

// MLIR prefix varint: the trailing zeros of the first byte give the number of bytes
static unsigned long varint(const unsigned char *b, size_t length, size_t &at) {
    if (at >= length || !b[at]) { at = length; return 0; }
    int bytes = __builtin_ctz(b[at]) + 1;
    unsigned long v = 0;
    for (int k = 0; k < bytes && at < length; k++) v |= (unsigned long)b[at++] << (8 * k);
    return v >> bytes;
}

// "2x3xf32" -> shape {2,3}, type "f32"
static NSString *type(NSString *text, std::vector<long> &shape) {
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@"x"];
    shape.clear();
    for (NSUInteger i = 0; i + 1 < parts.count; i++) shape.push_back(parts[i].longLongValue);
    return parts.lastObject;
}

static void load(const void *bytes, long n, bool half, std::vector<float> &out) {
    out.resize(n);
    for (long i = 0; i < n; i++) out[i] = half ? (float)((const _Float16 *)bytes)[i] : ((const float *)bytes)[i];
}

// numbers of "dense<...>" (nested list, one splat value, or a hex blob) or of "N : ui64"
static bool numbers(NSString *text, long n, NSString *t, std::vector<float> &out) {
    NSArray *hex = match(@"^\"0x([0-9A-Fa-f]*)\"$", text);
    if (hex) {
        NSString *h = hex[1];
        std::vector<unsigned char> raw(h.length / 2);
        for (size_t i = 0; i < raw.size(); i++)
            raw[i] = strtoul([h substringWithRange:NSMakeRange(2 * i, 2)].UTF8String, nullptr, 16);
        bool half = [t isEqual:@"f16"];
        if ((long)raw.size() != n * (half ? 2 : 4) || !(half || [t isEqual:@"f32"])) return false;
        load(raw.data(), n, half, out);
        return true;
    }
    out.clear();
    NSCharacterSet *skip = [NSCharacterSet characterSetWithCharactersInString:@"[], "];
    for (NSString *token in [text componentsSeparatedByCharactersInSet:skip]) {
        if (!token.length) continue;
        if ([token hasPrefix:@"0x"]) return false;  // inf/nan written as bits
        out.push_back(strtof(token.UTF8String, nullptr));
    }
    if (out.size() == 1 && n > 1) out.resize(n, out[0]);
    return (long)out.size() == n;
}

static std::vector<float> attr(NSString *attrs, NSString *name, long n) {
    std::vector<float> out;
    NSArray *m = match([name stringByAppendingString:@" = (?:dense<([^>]*)>|(\\d+) : )"], attrs);
    if (!m || !numbers([m[1] length] ? m[1] : m[2], n, @"", out)) out.clear();
    return out;
}

// like broadcast, but a dimension of b that is smaller than the result's (not 1) holds one value per block of
// out/b elements: the scales of block-wise quantized weights
static long blocks(long i, const std::vector<long> &out, const std::vector<long> &b) {
    long at = 0, stride = 1;
    for (int d = (int)out.size() - 1, e = (int)b.size() - 1; e >= 0; d--, e--) {
        long c = i % out[d]; i /= out[d];
        long step = b[e] == 1 ? 0 : c / (out[d] / b[e]);
        at += step * stride; stride *= b[e];
    }
    return at;
}
// index into b of the element at flat index i of the broadcast result
static long broadcast(long i, const std::vector<long> &out, const std::vector<long> &b) {
    long at = 0, scale = 1;
    for (long d = out.size() - 1, e = b.size() - 1; d >= 0 && e >= 0; d--, e--) {
        if (b[e] != 1) at += (i % out[d]) * scale;
        i /= out[d];
        scale *= b[e];
    }
    return at;
}

// one result element per element of the kept dimensions: which result element input element i belongs to
static long reducedIndex(long i, const std::vector<long> &shape, const std::vector<bool> &gone) {
    long at = 0, scale = 1;
    for (long d = (long)shape.size() - 1; d >= 0; d--) {
        if (!gone[d]) at += (i % shape[d]) * scale, scale *= shape[d];
        i /= shape[d];
    }
    return at;
}

static bool axesOf(const Tensor &axes, size_t rank, std::vector<bool> &gone) {
    gone.assign(rank, false);
    for (float f : axes.v) {
        long a = (long)f < 0 ? (long)f + (long)rank : (long)f;
        if (a < 0 || a >= (long)rank) return false;
        gone[a] = true;
    }
    return true;
}

static float epsilonOf(NSString *attrs) {
    NSArray *m = match(@"epsilon = ([-+0-9.eE]+) : f", attrs);
    return m ? [m[1] floatValue] : NAN;
}

// NCHW pooling window of the node, from its attributes
struct Pool { long kh, kw, sh, sw, dh, dw, top, left; bool zeros; };
static bool poolOf(NSString *attrs, Pool &p) {
    std::vector<float> k = attr(attrs, @"window_sizes", 4), s = attr(attrs, @"strides", 4), d = attr(attrs, @"dilation_rates", 4),
        pad = attr(attrs, @"explicit_padding", 8);
    bool valid = [attrs containsString:@"<TF_VALID>"];
    if (k.empty() || s.empty() || d.empty() || k[0] != 1 || k[1] != 1 || !(valid || ([attrs containsString:@"<EXPLICIT>"] && !pad.empty())))
        return false;
    p = {(long)k[2], (long)k[3], (long)s[2], (long)s[3], (long)d[2], (long)d[3], valid ? 0 : (long)pad[4], valid ? 0 : (long)pad[6],
         (bool)[attrs containsString:@"include_zero_pad"]};
    return true;
}

static long whole(NSString *attrs, NSString *name) {
    NSArray *m = match([name stringByAppendingString:@" = (\\d+) : "], attrs);
    return m ? [m[1] integerValue] : 0;
}

// slice, strided_slice and broadcast_to: result element = input[offset + sum(coordinate * stride)] over `shape`
struct View { std::vector<long> shape, stride; long offset = 0; };
static bool viewOf(NSString *op, NSString *attrs, const std::vector<long> &in, const std::vector<const Tensor *> &args,
                   const std::vector<long> &out, View &v) {
    long rank = in.size();
    std::vector<long> s(rank, 1);
    for (long d = rank - 2; d >= 0; d--) s[d] = s[d + 1] * in[d + 1];
    if ([op isEqual:@"broadcast_to"]) {
        if ((long)out.size() < rank) return false;
        v.shape = out;
        v.stride.assign(out.size(), 0);
        for (long d = 0; d < rank; d++)
            if (in[d] != 1) v.stride[out.size() - rank + d] = s[d];
        return true;
    }
    v.shape = in;
    v.stride = s;
    if ([op isEqual:@"slice"] && args.size() == 4) {  // x, axis, begin, size
        long axis = (long)args[1]->v[0], begin = (long)args[2]->v[0], size = (long)args[3]->v[0];
        if (axis < 0) axis += rank;
        if (axis < 0 || axis >= rank) return false;
        if (begin < 0) begin += in[axis];
        if (begin < 0 || size < 0 || begin + size > in[axis]) return false;
        v.shape[axis] = size;
        v.offset = begin * s[axis];
        return true;
    }
    if (![op isEqual:@"strided_slice"] || args.size() != 4) return false;  // x, begin, end, stride
    long free_begin = whole(attrs, @"begin_mask"), free_end = whole(attrs, @"end_mask"), shrink = whole(attrs, @"shrink_axis_mask");
    if (whole(attrs, @"ellipsis_mask") || whole(attrs, @"new_axis_mask") || (long)args[1]->v.size() != rank) return false;
    for (long d = 0; d < rank; d++) {
        long step = (long)args[3]->v[args[3]->v.size() == 1 ? 0 : d], begin = (long)args[1]->v[d], end = (long)args[2]->v[d];
        if (step < 1) return false;
        if (begin < 0) begin += in[d];
        if ([attrs containsString:@"end_is_size"]) end = end < 0 ? in[d] : end + begin;   // the end operand is a size, -1: to the end
        else if (end < 0) end += in[d];
        if (free_begin >> d & 1) begin = 0;
        if (free_end >> d & 1) end = in[d];
        begin = std::min(std::max(begin, 0L), in[d]);
        end = std::min(std::max(end, 0L), in[d]);
        v.shape[d] = shrink >> d & 1 ? 1 : std::max((end - begin + step - 1) / step, 0L);
        v.stride[d] = s[d] * step;
        v.offset += begin * s[d];
    }
    return true;
}
static long viewIndex(long i, const View &v) {
    long at = v.offset;
    for (long d = (long)v.shape.size() - 1; d >= 0; d--) {
        at += (i % v.shape[d]) * v.stride[d];
        i /= v.shape[d];
    }
    return at;
}

// element-wise operations; the order is the GPU kernel's numbering, from 1
static NSArray *unaryOps() { return @[@"relu", @"sigmoid", @"tanh", @"absolute", @"square_root", @"logarithm", @"exponent", @"square", @"gelu", @"swish",
    @"sin", @"cos", @"tan", @"asin", @"acos", @"atan", @"sinh", @"cosh", @"asinh", @"atanh", @"ceil", @"floor", @"sign",
    @"reciprocal_square_root", @"reciprocal", @"erf", @"exponent_base_2", @"relu6", @"softplus", @"softsign", @"round", @"not", @"identity"]; }
static NSArray *binaryOps() { return @[@"add", @"subtract", @"multiply", @"divide", @"maximum", @"minimum", @"leaky_relu", @"floor_divide",
    @"elu", @"greater_equal", @"greater", @"less", @"less_equal", @"equal", @"not_equal", @"and", @"or", @"power", @"modulo"]; }

static float unary(long kind, float x) {
    switch (kind) {
        case 0: return std::max(x, 0.f);
        case 1: return 1 / (1 + std::exp(-x));
        case 2: return std::tanh(x);
        case 3: return std::fabs(x);
        case 4: return std::sqrt(x);
        case 5: return std::log(x);
        case 6: return std::exp(x);
        case 7: return x * x;
        case 8: return 0.5f * x * (1 + std::erf(x * (float)M_SQRT1_2));
        case 10: return std::sin(x);
        case 11: return std::cos(x);
        case 12: return std::tan(x);
        case 13: return std::asin(x);
        case 14: return std::acos(x);
        case 15: return std::atan(x);
        case 16: return std::sinh(x);
        case 17: return std::cosh(x);
        case 18: return std::asinh(x);
        case 19: return std::atanh(x);
        case 20: return std::ceil(x);
        case 21: return std::floor(x);
        case 22: return (x > 0) - (x < 0);
        case 23: return 1 / std::sqrt(x);
        case 24: return 1 / x;
        case 25: return std::erf(x);
        case 26: return std::exp2(x);
        case 27: return std::min(std::max(x, 0.f), 6.f);
        case 28: return x > 20 ? x : std::log1p(std::exp(x));
        case 29: return x / (1 + std::fabs(x));
        case 30: return std::nearbyint(x);   // halves go to the even neighbour
        case 31: return x == 0;
        case 32: return x;
        default: return x / (1 + std::exp(-x));
    }
}

static float binary(long kind, float a, float b) {
    switch (kind) {
        case 0: return a + b;
        case 1: return a - b;
        case 2: return a * b;
        case 3: return a / b;
        case 4: return std::max(a, b);
        case 5: return std::min(a, b);
        case 6: return a > 0 ? a : a * b;  // b is the slope
        case 7: return std::floor(a / b);
        case 8: return a > 0 ? a : b * (std::exp(a) - 1);  // elu, b is alpha
        case 9: return a >= b;
        case 10: return a > b;
        case 11: return a < b;
        case 12: return a <= b;
        case 13: return a == b;
        case 14: return a != b;
        case 15: return a != 0 && b != 0;
        case 16: return a != 0 || b != 0;
        case 18: return std::fmod(a, b);   // the result has the dividend's sign, as in Core ML
        default: return std::pow(a, b);
    }
}

static bool apply(NSString *op, NSString *attrs, const std::vector<const Tensor *> &in, Tensor &o) {
    long n = o.v.size();
    float *out = o.v.data();
    size_t args = in.size();
    NSUInteger one = [unaryOps() indexOfObject:op], two = [binaryOps() indexOfObject:op];
    if ([@[@"slice", @"strided_slice", @"broadcast_to"] containsObject:op] && args >= 1) {
        View v;
        if (!viewOf(op, attrs, in[0]->shape, in, o.shape, v) || count(v.shape) != n) return false;
        for (long i = 0; i < n; i++) out[i] = in[0]->v[viewIndex(i, v)];
    } else if (args == 3 && [op isEqual:@"pad"] && ![attrs containsString:@"<constant>"]) {   // reflect, symmetric, clampToEdge
        const Tensor &x = *in[0];
        long rank = x.shape.size();
        int mode = [attrs containsString:@"<reflect>"] ? 0 : [attrs containsString:@"<symmetric>"] ? 1 : [attrs containsString:@"<clampToEdge>"] ? 2 : -1;
        if (mode < 0 || (long)o.shape.size() != rank || (long)in[1]->v.size() != 2 * rank) return false;
        for (long i = 0; i < n; i++) {
            long rest = i, at = 0, scale = 1;
            for (long d = rank - 1; d >= 0; d--) {
                long len = x.shape[d], c = rest % o.shape[d] - (long)in[1]->v[2 * d];
                rest /= o.shape[d];
                if (mode == 2) c = std::min(std::max(c, 0L), len - 1);
                else for (int again = 0; again < 8 && (c < 0 || c >= len); again++)
                    c = c < 0 ? (mode == 0 ? -c : -c - 1) : (mode == 0 ? 2 * (len - 1) - c : 2 * len - 1 - c);
                if (c < 0 || c >= len) return false;
                at += c * scale;
                scale *= len;
            }
            out[i] = x.v[at];
        }
    } else if (args == 3 && [op isEqual:@"pad"] && [attrs containsString:@"<constant>"]) {  // x, before/after per dimension, value
        const Tensor &x = *in[0];
        long rank = x.shape.size();
        if ((long)o.shape.size() != rank || (long)in[1]->v.size() != 2 * rank) return false;
        for (long i = 0; i < n; i++) {
            long rest = i, at = 0, scale = 1;
            bool inside = true;
            for (long d = rank - 1; d >= 0; d--) {
                long c = rest % o.shape[d] - (long)in[1]->v[2 * d];
                rest /= o.shape[d];
                inside = inside && c >= 0 && c < x.shape[d];
                at += c * scale;
                scale *= x.shape[d];
            }
            out[i] = inside ? x.v[at] : in[2]->v[0];
        }
    } else if (args == 2 && [op isEqual:@"resize"] && o.shape.size() == 4 && in[0]->shape.size() == 4) {  // NCHW, x, size
        const Tensor &x = *in[0];
        bool nearest = [attrs containsString:@"<nearest>"], corners = [attrs containsString:@"align_corners"];
        if (!nearest && ![attrs containsString:@"<bilinear>"]) return false;
        long H = x.shape[2], W = x.shape[3], oh = o.shape[2], ow = o.shape[3], i = 0;
        auto source = [&](long d, long from, long to) -> float {
            if (nearest) return (float)(d * from / to);
            if (corners) return to > 1 ? (float)d * (from - 1) / (to - 1) : 0;
            return std::min(std::max((d + 0.5f) * from / to - 0.5f, 0.f), (float)(from - 1));
        };
        for (long c = 0; c < o.shape[0] * o.shape[1]; c++)
            for (long r = 0; r < oh; r++)
                for (long q = 0; q < ow; q++, i++) {
                    float y = source(r, H, oh), z = source(q, W, ow);
                    long y0 = (long)y, z0 = (long)z, y1 = std::min(y0 + 1, H - 1), z1 = std::min(z0 + 1, W - 1);
                    const float *p = x.v.data() + c * H * W;
                    float a = p[y0 * W + z0] + (z - z0) * (p[y0 * W + z1] - p[y0 * W + z0]);
                    float b = p[y1 * W + z0] + (z - z0) * (p[y1 * W + z1] - p[y1 * W + z0]);
                    out[i] = a + (y - y0) * (b - a);
                }
    } else if (args == 2 && ([op isEqual:@"reduction_argmax"] || [op isEqual:@"reduction_argmin"])) {
        const Tensor &x = *in[0];
        long rank = x.shape.size(), axis = (long)in[1]->v[0];
        if (axis < 0) axis += rank;
        if (axis < 0 || axis >= rank) return false;
        long len = x.shape[axis], stride = 1;
        for (long d = axis + 1; d < rank; d++) stride *= x.shape[d];
        if (!len || n * len != (long)x.v.size()) return false;
        bool top = [op isEqual:@"reduction_argmax"];
        for (long i = 0; i < n; i++) {
            long start = (i / stride) * stride * len + i % stride, best = 0;
            for (long k = 1; k < len; k++)
                if (top ? x.v[start + k * stride] > x.v[start + best * stride] : x.v[start + k * stride] < x.v[start + best * stride])
                    best = k;
            out[i] = best;
        }
    } else if (args >= 2 && [op isEqual:@"conv_2d_data_gradient"] && [attrs containsString:@"data_layout = #mps.tensor_data_layout<NCHW>"] &&
               [attrs containsString:@"weights_layout = #mps.tensor_data_layout<HWIO>"] && o.shape.size() == 4) {
        // transposed convolution; HWIO is that of the forward convolution: I counts the result's channels here
        const Tensor &x = *in[0], &w = *in[1];
        std::vector<float> stride = attr(attrs, @"strides", 4), dil = attr(attrs, @"dilation_rates", 4),
            pad = attr(attrs, @"explicit_padding", 8), groups = attr(attrs, @"groups", 1);
        bool valid = [attrs containsString:@"<TF_VALID>"];
        if (stride.empty() || dil.empty() || pad.empty() || groups.empty() || groups[0] != 1 ||
            !(valid || [attrs containsString:@"<EXPLICIT>"]))
            return false;
        long H = x.shape[2], W = x.shape[3], kh = w.shape[0], kw = w.shape[1], co = w.shape[2], ci = w.shape[3];
        long sh = stride[2], sw = stride[3], dh = dil[2], dw = dil[3], top = valid ? 0 : pad[4], left = valid ? 0 : pad[6], i = 0;
        for (long b = 0; b < o.shape[0]; b++)
            for (long c = 0; c < co; c++)
                for (long y = 0; y < o.shape[2]; y++)
                    for (long z = 0; z < o.shape[3]; z++, i++) {
                        float sum = 0;
                        for (long u = 0; u < kh; u++)
                            for (long v = 0; v < kw; v++) {
                                long r = y + top - u * dh, q = z + left - v * dw;
                                if (r < 0 || q < 0 || r % sh || q % sw || r / sh >= H || q / sw >= W) continue;
                                for (long k = 0; k < ci; k++)
                                    sum += x.v[((b * ci + k) * H + r / sh) * W + q / sw] * w.v[((u * kw + v) * co + c) * ci + k];
                            }
                        out[i] = sum;
                    }
    } else if (args == 1 && one != NSNotFound) {
        for (long i = 0; i < n; i++) out[i] = unary(one, in[0]->v[i]);
    } else if (args == 2 && two != NSNotFound) {
        for (long i = 0; i < n; i++)
            out[i] = binary(two, in[0]->v[broadcast(i, o.shape, in[0]->shape)], in[1]->v[broadcast(i, o.shape, in[1]->shape)]);
    } else if (args == 3 && [op isEqual:@"select"]) {
        for (long i = 0; i < n; i++)
            out[i] = in[0]->v[broadcast(i, o.shape, in[0]->shape)] != 0 ? in[1]->v[broadcast(i, o.shape, in[1]->shape)]
                                                                         : in[2]->v[broadcast(i, o.shape, in[2]->shape)];
    } else if (args == 3 && [op isEqual:@"sigmoid_hard"]) {
        for (long i = 0; i < n; i++)
            out[i] = std::min(std::max(in[1]->v[broadcast(i, o.shape, in[1]->shape)] * in[0]->v[broadcast(i, o.shape, in[0]->shape)] +
                                       in[2]->v[broadcast(i, o.shape, in[2]->shape)], 0.f), 1.f);
    } else if (args == 3 && [op isEqual:@"clamp"]) {
        for (long i = 0; i < n; i++)
            out[i] = std::min(std::max(in[0]->v[broadcast(i, o.shape, in[0]->shape)], in[1]->v[broadcast(i, o.shape, in[1]->shape)]),
                              in[2]->v[broadcast(i, o.shape, in[2]->shape)]);
    } else if (args == 2 && [op isEqual:@"cumulative_sum"]) {   // x, axis; attributes exclusive and reverse
        const Tensor &x = *in[0];
        long rank = x.shape.size(), axis = (long)in[1]->v[0];
        if (axis < 0) axis += rank;
        if (axis < 0 || axis >= rank || (long)x.v.size() != n) return false;
        long outer = 1, inner = 1, len = x.shape[axis];
        for (long d = 0; d < axis; d++) outer *= x.shape[d];
        for (long d = axis + 1; d < rank; d++) inner *= x.shape[d];
        bool exclusive = [attrs containsString:@"exclusive"], reverse = [attrs containsString:@"reverse"];
        for (long r = 0; r < outer; r++)
            for (long c = 0; c < inner; c++) {
                float sum = 0;
                for (long k = 0; k < len; k++) {
                    long at = (r * len + (reverse ? len - 1 - k : k)) * inner + c;
                    if (exclusive) { out[at] = sum; sum += x.v[at]; }
                    else { sum += x.v[at]; out[at] = sum; }
                }
            }
    } else if (args == 2 && [op isEqual:@"reverse"]) {   // x, axes
        const Tensor &x = *in[0];
        long rank = x.shape.size();
        std::vector<bool> flip(rank, false);
        for (float a : in[1]->v) { long d = (long)a < 0 ? (long)a + rank : (long)a; if (d < 0 || d >= rank) return false; flip[d] = true; }
        if ((long)x.v.size() != n) return false;
        for (long i = 0; i < n; i++) {
            long rest = i, at = 0, scale = 1;
            for (long d = rank - 1; d >= 0; d--) {
                long c = rest % x.shape[d];
                rest /= x.shape[d];
                at += (flip[d] ? x.shape[d] - 1 - c : c) * scale;
                scale *= x.shape[d];
            }
            out[i] = x.v[at];
        }
    } else if (args == 2 && [op isEqual:@"tile"]) {   // x, repeats per dimension
        const Tensor &x = *in[0];
        long rank = x.shape.size();
        if ((long)o.shape.size() != rank || (long)in[1]->v.size() != rank) return false;
        for (long i = 0; i < n; i++) {
            long rest = i, at = 0, scale = 1;
            for (long d = rank - 1; d >= 0; d--) {
                at += (rest % o.shape[d] % x.shape[d]) * scale;
                rest /= o.shape[d];
                scale *= x.shape[d];
            }
            out[i] = x.v[at];
        }
    } else if (args == 2 && [op isEqual:@"gather_nd"] && [attrs containsString:@"batch_dims = 0"]) {   // x, indices (last dimension: coordinates)
        const Tensor &x = *in[0], &ix = *in[1];
        long rank = x.shape.size(), k = ix.shape.empty() ? 0 : ix.shape.back();
        if (k < 1 || k > rank) return false;
        long inner = 1, rows = ix.v.size() / k;
        for (long d = k; d < rank; d++) inner *= x.shape[d];
        if (rows * inner != n) return false;
        for (long r = 0; r < rows; r++) {
            long at = 0, scale = inner;
            for (long d = k - 1; d >= 0; d--) {
                long c = (long)ix.v[r * k + d];
                if (c < 0) c += x.shape[d];
                if (c < 0 || c >= x.shape[d]) { at = -1; break; }
                at += c * scale;
                scale *= x.shape[d];
            }
            for (long j = 0; j < inner; j++) out[r * inner + j] = at < 0 ? 0 : x.v[at + j];
        }
    } else if ((args == 3 && [op isEqual:@"top_k"]) || (args == 2 && [op isEqual:@"sort"])) {   // x, axis, k  |  x, axis
        const Tensor &x = *in[0];
        long rank = x.shape.size(), axis = (long)in[1]->v[0];
        if (axis < 0) axis += rank;
        if (axis < 0 || axis >= rank) return false;
        long len = x.shape[axis], inner = 1, outer = 1;
        for (long d = axis + 1; d < rank; d++) inner *= x.shape[d];
        for (long d = 0; d < axis; d++) outer *= x.shape[d];
        bool topk = [op isEqual:@"top_k"], descending = topk || [attrs containsString:@"descending"], indices = [attrs containsString:@"WEXRESULT=1"];
        long keep = topk ? (long)in[2]->v[0] : len;
        if (keep < 0 || keep > len || outer * keep * inner != n) return false;
        std::vector<long> order(len);
        for (long r = 0; r < outer; r++)
            for (long c = 0; c < inner; c++) {
                for (long k = 0; k < len; k++) order[k] = k;
                const float *lane = x.v.data() + r * len * inner + c;
                std::stable_sort(order.begin(), order.end(), [&](long a, long b) {
                    return descending ? lane[a * inner] > lane[b * inner] : lane[a * inner] < lane[b * inner];
                });
                for (long k = 0; k < keep; k++) out[(r * keep + k) * inner + c] = indices ? (float)order[k] : lane[order[k] * inner];
            }
    } else if (args == 3 && [op isEqual:@"band_part"]) {   // x, lower, upper: keep the band of the last two dimensions
        const Tensor &x = *in[0];
        long rank = x.shape.size(), lower = (long)in[1]->v[0], upper = (long)in[2]->v[0];
        if (rank < 2 || (long)x.v.size() != n) return false;
        long rows = x.shape[rank - 2], cols = x.shape[rank - 1];
        for (long i = 0; i < n; i++) {
            long r = i / cols % rows, c = i % cols;
            out[i] = (lower < 0 || r - c <= lower) && (upper < 0 || c - r <= upper) ? x.v[i] : 0;
        }
    } else if (args == 3 && [op isEqual:@"gather_along_axis"]) {   // x, indices, axis: result[i] = x[i with its axis coordinate replaced]
        const Tensor &x = *in[0], &ix = *in[1];
        long rank = x.shape.size(), axis = (long)in[2]->v[0];
        if (axis < 0) axis += rank;
        if (axis < 0 || axis >= rank || (long)ix.shape.size() != rank) return false;
        std::vector<long> stride(rank, 1);
        for (long d = rank - 2; d >= 0; d--) stride[d] = stride[d + 1] * x.shape[d + 1];
        for (long i = 0; i < n; i++) {
            long rest = i, at = 0;
            for (long d = rank - 1; d >= 0; d--) {
                long c = rest % ix.shape[d];
                rest /= ix.shape[d];
                if (d == axis) { c = (long)ix.v[i]; if (c < 0) c += x.shape[d]; }
                if (c < 0 || c >= x.shape[d]) { at = -1; break; }
                at += c * stride[d];
            }
            out[i] = at < 0 ? 0 : x.v[at];
        }
    } else if ((args == 4 && [op isEqual:@"scatter"]) || (args == 3 && [op isEqual:@"scatter_nd"])) {   // data, updates, indices [, axis]
        const Tensor &data = *in[0], &up = *in[1], &ix = *in[2];
        NSArray *m = match(@"scatter_mode<(\\w+)>", attrs);
        NSString *mode = m ? m[1] : @"set";
        long rank = data.shape.size();
        if ((long)data.v.size() != n) return false;
        o.v = data.v;
        std::vector<long> stride(rank, 1);
        for (long d = rank - 2; d >= 0; d--) stride[d] = stride[d + 1] * data.shape[d + 1];
        auto combine = [&](float &dst, float v) {
            if ([mode isEqual:@"add"]) dst += v; else if ([mode isEqual:@"subtract"]) dst -= v;
            else if ([mode isEqual:@"multiply"]) dst *= v; else if ([mode isEqual:@"min"]) dst = std::min(dst, v);
            else if ([mode isEqual:@"max"]) dst = std::max(dst, v); else dst = v;
        };
        if ([op isEqual:@"scatter"]) {   // indices along one axis; updates have the data's shape with that axis replaced
            long axis = (long)in[3]->v[0];
            if (axis < 0) axis += rank;
            if (axis < 0 || axis >= rank || ix.v.size() != (size_t)up.shape[axis]) return false;
            for (long i = 0; i < (long)up.v.size(); i++) {
                long rest = i, at = 0;
                for (long d = rank - 1; d >= 0; d--) {
                    long c = rest % up.shape[d];
                    rest /= up.shape[d];
                    if (d == axis) { c = (long)ix.v[c]; if (c < 0) c += data.shape[d]; }
                    if (c < 0 || c >= data.shape[d]) { at = -1; break; }
                    at += c * stride[d];
                }
                if (at >= 0) combine(out[at], up.v[i]);
            }
        } else {   // scatter_nd: indices [..., k] address the first k dimensions
            long k = ix.shape.back(), inner = 1, rows = ix.v.size() / k;
            for (long d = k; d < rank; d++) inner *= data.shape[d];
            if (k < 1 || k > rank || (long)up.v.size() != rows * inner) return false;
            for (long r = 0; r < rows; r++) {
                long at = 0;
                for (long d = 0; d < k; d++) {
                    long c = (long)ix.v[r * k + d];
                    if (c < 0) c += data.shape[d];
                    if (c < 0 || c >= data.shape[d]) { at = -1; break; }
                    at += c * stride[d];
                }
                if (at >= 0) for (long j = 0; j < inner; j++) combine(out[at + j], up.v[r * inner + j]);
            }
        }
    } else if (args == 2 && [op isEqual:@"stencil"] && in[0]->shape.size() == 4 && in[1]->shape.size() == 4 &&
               [attrs containsString:@"reductionMode = #mps.reduction_mode<sum>"] && [attrs containsString:@"stencil_padding_mode<zero>"]) {
        // x, window weights: out = sum of window * x over a window around each element, zero outside (local response normalisation)
        const Tensor &x = *in[0], &w = *in[1];
        std::vector<float> stride = attr(attrs, @"strides", 4), dil = attr(attrs, @"dilation_rates", 4), pad = attr(attrs, @"explicit_padding", 8);
        bool same = [attrs containsString:@"<TF_SAME>"], valid = [attrs containsString:@"<TF_VALID>"];
        if (stride.empty() || dil.empty() || !(same || valid || !pad.empty())) return false;
        long before[4] = {0, 0, 0, 0};
        for (int d = 0; d < 4; d++) {
            long total = std::max((o.shape[d] - 1) * (long)stride[d] + (w.shape[d] - 1) * (long)dil[d] + 1 - x.shape[d], 0L);
            before[d] = same ? total / 2 : valid ? 0 : (long)pad[2 * d];
        }
        for (long i = 0; i < n; i++) {
            long rest = i, pos[4];
            for (int d = 3; d >= 0; d--) { pos[d] = rest % o.shape[d]; rest /= o.shape[d]; }
            float sum = 0;
            for (long a = 0; a < w.shape[0]; a++) for (long b = 0; b < w.shape[1]; b++)
                for (long c = 0; c < w.shape[2]; c++) for (long e = 0; e < w.shape[3]; e++) {
                    long p[4] = {a, b, c, e}, at = 0;
                    bool inside = true;
                    for (int d = 0; d < 4; d++) {
                        long q = pos[d] * (long)stride[d] - before[d] + p[d] * (long)dil[d];
                        inside = inside && q >= 0 && q < x.shape[d];
                        at = at * x.shape[d] + q;
                    }
                    if (inside) sum += w.v[((a * w.shape[1] + b) * w.shape[2] + c) * w.shape[3] + e] * x.v[at];
                }
            out[i] = sum;
        }
    } else if (([op isEqual:@"lstm"] && args == 4) || ([op isEqual:@"gru"] && args == 3) || ([op isEqual:@"singlegate_rnn"] && args == 3)) {
        // x already holds the input's share of every gate [T, B, gates * H] (the weights and the bias were applied before);
        // then the recurrent weights [gates * H, H] and the initial state(s) [B, H]. Gates in the order the layout names.
        const Tensor &x = *in[0], &w = *in[1];
        bool lstm = [op isEqual:@"lstm"], gru = [op isEqual:@"gru"];
        long gates = lstm ? 4 : gru ? 3 : 1;
        if (x.shape.size() != 3 || w.shape.size() != 2 || in[2]->shape.size() != 2) return false;
        long T = x.shape[0], B = x.shape[1], H = w.shape[1];
        if (x.shape[2] != gates * H || w.shape[0] != gates * H || in[2]->v.size() != (size_t)(B * H) || (lstm && in[3]->v.size() != (size_t)(B * H))) return false;
        auto has = [&](NSString *text) { return [attrs containsString:text]; };
        if (lstm && !(has(@"gate_layout = #mps.lstm_gate_layout<IFOZ>") && has(@"cell_activation = #mps.rnn_activation<tanh>") &&
                      has(@"zgate_activation = #mps.rnn_activation<tanh>") && has(@"igate_activation = #mps.rnn_activation<sigmoid>") &&
                      has(@"fgate_activation = #mps.rnn_activation<sigmoid>") && has(@"ogate_activation = #mps.rnn_activation<sigmoid>") &&
                      has(@"array<i32: 1, 1, 1, 1, 0, 0, 0>"))) return false;
        if (gru && !(has(@"gate_layout = #mps.gru_gate_layout<ROZ>") && has(@"ogate_activation = #mps.rnn_activation<tanh>") &&
                     has(@"rgate_activation = #mps.rnn_activation<sigmoid>") && has(@"zgate_activation = #mps.rnn_activation<sigmoid>"))) return false;
        if (!lstm && !gru && !has(@"activation = #mps.rnn_activation<tanh>")) return false;
        if (has(@"reverse") || (long)o.v.size() != T * B * H) return false;
        bool cells = lstm && has(@"WEXRESULT=1");   // the second result of an lstm: the cell state after every step
        std::vector<float> h = in[2]->v, c = lstm ? in[3]->v : std::vector<float>(), gate(gates * H);
        auto sig = [](float v) { return 1 / (1 + std::exp(-v)); };
        for (long t = 0; t < T; t++)
            for (long b = 0; b < B; b++) {
                const float *xin = x.v.data() + (t * B + b) * gates * H;
                float *prev = h.data() + b * H;
                for (long k = 0; k < gates * H; k++) {
                    float sum = xin[k];
                    for (long j = 0; j < H; j++) sum += w.v[k * H + j] * prev[j];
                    gate[k] = sum;
                }
                std::vector<float> now(H);
                for (long j = 0; j < H; j++) {
                    if (lstm) {   // I F O Z
                        float i = sig(gate[j]), f = sig(gate[H + j]), og = sig(gate[2 * H + j]), z = std::tanh(gate[3 * H + j]);
                        c[b * H + j] = f * c[b * H + j] + i * z;
                        now[j] = og * std::tanh(c[b * H + j]);
                    } else if (gru) {   // R O Z: the candidate takes the recurrent weights over the reset previous state
                        float r = sig(gate[j]), z = sig(gate[2 * H + j]), recurrent = 0;
                        for (long m = 0; m < H; m++) recurrent += w.v[(H + j) * H + m] * prev[m];
                        now[j] = (1 - z) * std::tanh(xin[H + j] + r * recurrent) + z * prev[j];
                    } else now[j] = std::tanh(gate[j]);
                }
                for (long j = 0; j < H; j++) {
                    prev[j] = now[j];
                    out[(t * B + b) * H + j] = cells ? c[b * H + j] : now[j];
                }
            }
    } else if (args == 2 && [op isEqual:@"conv_3d"] && [attrs containsString:@"data_layout = #mps.tensor_data_layout<NCDHW>"] &&
               [attrs containsString:@"weights_layout = #mps.tensor_data_layout<DHWIO>"] && in[0]->shape.size() == 5 && in[1]->shape.size() == 5 && o.shape.size() == 5) {
        const Tensor &x = *in[0], &w = *in[1];
        std::vector<float> stride = attr(attrs, @"strides", 5), dil = attr(attrs, @"dilation_rates", 5), pad = attr(attrs, @"explicit_padding", 10), groups = attr(attrs, @"groups", 1);
        bool same = [attrs containsString:@"<TF_SAME>"], valid = [attrs containsString:@"<TF_VALID>"];
        if (stride.empty() || dil.empty() || groups.empty() || !(same || valid || !pad.empty())) return false;
        long g = groups[0], ci = w.shape[3], co = w.shape[4], perGroup = co / g, before[3];
        long K[3] = {w.shape[0], w.shape[1], w.shape[2]};
        for (int d = 0; d < 3; d++) {
            long total = std::max((o.shape[2 + d] - 1) * (long)stride[2 + d] + (K[d] - 1) * (long)dil[2 + d] + 1 - x.shape[2 + d], 0L);
            before[d] = same ? total / 2 : valid ? 0 : (long)pad[4 + 2 * d];
        }
        long D = x.shape[2], H = x.shape[3], W = x.shape[4], i = 0;
        for (long b = 0; b < o.shape[0]; b++) for (long c = 0; c < co; c++)
            for (long a = 0; a < o.shape[2]; a++) for (long r = 0; r < o.shape[3]; r++) for (long q = 0; q < o.shape[4]; q++, i++) {
                float sum = 0;
                for (long k = 0; k < ci; k++) {
                    const float *vol = x.v.data() + (b * x.shape[1] + (c / perGroup) * ci + k) * D * H * W;
                    for (long u = 0; u < K[0]; u++) for (long v = 0; v < K[1]; v++) for (long t = 0; t < K[2]; t++) {
                        long z = a * (long)stride[2] - before[0] + u * (long)dil[2], y = r * (long)stride[3] - before[1] + v * (long)dil[3],
                             e = q * (long)stride[4] - before[2] + t * (long)dil[4];
                        if (z >= 0 && z < D && y >= 0 && y < H && e >= 0 && e < W)
                            sum += vol[(z * H + y) * W + e] * w.v[(((u * K[1] + v) * K[2] + t) * ci + k) * co + c];
                    }
                }
                out[i] = sum;
            }
    } else if (args == 2 && ([op isEqual:@"reduction_mean"] || [op isEqual:@"reduction_sum"] || [op isEqual:@"reduction_max"] || [op isEqual:@"reduction_min"] ||
                         [op isEqual:@"reduction_prod"] || [op isEqual:@"reduction_logsumexp"])) {
        std::vector<bool> gone;
        if (!axesOf(*in[1], in[0]->shape.size(), gone) || !n) return false;
        bool top = [op isEqual:@"reduction_max"] || [op isEqual:@"reduction_logsumexp"], low = [op isEqual:@"reduction_min"];
        bool product = [op isEqual:@"reduction_prod"], logsum = [op isEqual:@"reduction_logsumexp"];
        if (top || low) std::fill(o.v.begin(), o.v.end(), top ? -INFINITY : INFINITY);
        if (product) std::fill(o.v.begin(), o.v.end(), 1.f);
        for (long i = 0; i < (long)in[0]->v.size(); i++) {
            float &r = o.v[reducedIndex(i, in[0]->shape, gone)];
            r = top ? std::max(r, in[0]->v[i]) : low ? std::min(r, in[0]->v[i]) : product ? r * in[0]->v[i] : r + in[0]->v[i];
        }
        if (logsum) {   // log(sum(exp(x - max))) + max
            std::vector<float> peak = o.v;
            std::fill(o.v.begin(), o.v.end(), 0.f);
            for (long i = 0; i < (long)in[0]->v.size(); i++) {
                long k = reducedIndex(i, in[0]->shape, gone);
                o.v[k] += std::exp(in[0]->v[i] - peak[k]);
            }
            for (long i = 0; i < n; i++) out[i] = std::log(out[i]) + peak[i];
        }
        if ([op isEqual:@"reduction_mean"])
            for (long i = 0; i < n; i++) out[i] /= (float)(in[0]->v.size() / n);
    } else if (args == 5 && [op isEqual:@"normalization"]) {  // x, mean, variance, gamma, beta
        float eps = epsilonOf(attrs);
        if (std::isnan(eps)) return false;
        for (long i = 0; i < n; i++) {
            float v[5];
            for (int k = 0; k < 5; k++) v[k] = in[k]->v[broadcast(i, o.shape, in[k]->shape)];
            out[i] = (v[0] - v[1]) / std::sqrt(v[2] + eps) * v[3] + v[4];
        }
    } else if (args == 2 && [op isEqual:@"instance_norm"]) {  // x, axes
        std::vector<bool> gone;
        float eps = epsilonOf(attrs);
        const Tensor &x = *in[0];
        if (std::isnan(eps) || !axesOf(*in[1], x.shape.size(), gone)) return false;
        long groups = 1;
        for (size_t d = 0; d < x.shape.size(); d++)
            if (!gone[d]) groups *= x.shape[d];
        long len = n / groups;
        std::vector<float> mean(groups, 0), var(groups, 0);
        for (long i = 0; i < n; i++) mean[reducedIndex(i, x.shape, gone)] += x.v[i] / len;
        for (long i = 0; i < n; i++) {
            long g = reducedIndex(i, x.shape, gone);
            var[g] += (x.v[i] - mean[g]) * (x.v[i] - mean[g]) / len;
        }
        for (long i = 0; i < n; i++) {
            long g = reducedIndex(i, x.shape, gone);
            out[i] = (x.v[i] - mean[g]) / std::sqrt(var[g] + eps);
        }
    } else if (args >= 2 && [op isEqual:@"concat"]) {  // values..., axis
        long rank = o.shape.size(), axis = (long)in[args - 1]->v[0];
        if (axis < 0) axis += rank;
        if (axis < 0 || axis >= rank) return false;
        long outer = 1;
        for (long d = 0; d < axis; d++) outer *= o.shape[d];
        long row = n / outer, at = 0;
        for (size_t k = 0; k + 1 < args; k++) {
            long block = in[k]->v.size() / outer;
            if (at + block > row) return false;
            for (long r = 0; r < outer; r++) std::copy_n(in[k]->v.data() + r * block, block, out + r * row + at);
            at += block;
        }
        return at == row;
    } else if (args == 3 && [op isEqual:@"gather"] && [attrs containsString:@"batch_dims = 0"]) {  // x, indices, axis
        const Tensor &x = *in[0];
        long rank = x.shape.size(), axis = (long)in[2]->v[0];
        if (axis < 0) axis += rank;
        if (axis < 0 || axis >= rank) return false;
        long outer = 1, inner = 1, len = x.shape[axis], picks = in[1]->v.size();
        for (long d = 0; d < axis; d++) outer *= x.shape[d];
        for (long d = axis + 1; d < rank; d++) inner *= x.shape[d];
        if (outer * picks * inner != n) return false;
        for (long r = 0; r < outer; r++)
            for (long k = 0; k < picks; k++) {
                long at = (long)in[1]->v[k];
                if (at < 0) at += len;
                if (at >= 0 && at < len) std::copy_n(x.v.data() + (r * len + at) * inner, inner, out + (r * picks + k) * inner);
            }
    } else if (args == 1 && ([op isEqual:@"pooling_max"] || [op isEqual:@"pooling_average"]) && o.shape.size() == 4 &&
               [attrs rangeOfString:@"NHWC"].location == NSNotFound) {
        const Tensor &x = *in[0];
        Pool p;
        if (!poolOf(attrs, p)) return false;
        bool top = [op isEqual:@"pooling_max"];
        long H = x.shape[2], W = x.shape[3], oh = o.shape[2], ow = o.shape[3], i = 0;
        for (long c = 0; c < o.shape[0] * o.shape[1]; c++)
            for (long r = 0; r < oh; r++)
                for (long q = 0; q < ow; q++, i++) {
                    float sum = top ? -INFINITY : 0;
                    long seen = 0;
                    for (long u = 0; u < p.kh; u++)
                        for (long v = 0; v < p.kw; v++) {
                            long y = r * p.sh - p.top + u * p.dh, z = q * p.sw - p.left + v * p.dw;
                            if (y < 0 || y >= H || z < 0 || z >= W) continue;
                            float f = x.v[(c * H + y) * W + z];
                            sum = top ? std::max(sum, f) : sum + f;
                            seen++;
                        }
                    out[i] = top ? sum : sum / (float)(p.zeros ? p.kh * p.kw : std::max(seen, 1L));
                }
    } else if (args >= 1 && [op isEqual:@"reshape"]) {
        if ((long)in[0]->v.size() != n) return false;
        o.v = in[0]->v;
    } else if (args == 2 && [op isEqual:@"softmax"]) {
        long rank = o.shape.size(), axis = (long)in[1]->v[0];
        if (axis < 0) axis += rank;
        if (axis < 0 || axis >= rank) return false;
        long len = o.shape[axis], stride = 1;
        for (long d = axis + 1; d < rank; d++) stride *= o.shape[d];
        for (long start = 0; start < n; start++) {
            if ((start / stride) % len) continue;
            float top = -INFINITY, sum = 0;
            for (long k = 0; k < len; k++) top = std::max(top, in[0]->v[start + k * stride]);
            for (long k = 0; k < len; k++) sum += out[start + k * stride] = std::exp(in[0]->v[start + k * stride] - top);
            for (long k = 0; k < len; k++) out[start + k * stride] /= sum;
        }
    } else if (args == 2 && [op isEqual:@"permute"]) {
        const std::vector<long> &s = in[0]->shape;
        if (in[1]->v.size() != s.size() || o.shape.size() != s.size()) return false;
        for (long i = 0; i < n; i++) {
            std::vector<long> index(s.size());
            long rest = i, at = 0;
            for (long d = s.size() - 1; d >= 0; d--) {
                index[(long)in[1]->v[d]] = rest % o.shape[d];
                rest /= o.shape[d];
            }
            for (size_t d = 0; d < s.size(); d++) at = at * s[d] + index[d];
            out[i] = in[0]->v[at];
        }
    } else if (args == 2 && [op isEqual:@"matmul"]) {
        const Tensor &a = *in[0], &b = *in[1];
        size_t ar = a.shape.size(), br = b.shape.size(), rank = o.shape.size();
        if (ar < 2 || br < 2 || rank < 2) return false;
        bool ta = [attrs containsString:@"transpose_lhs = true"], tb = [attrs containsString:@"transpose_rhs = true"];
        long rows = o.shape[rank - 2], cols = o.shape[rank - 1], inner = a.shape[ar - (ta ? 2 : 1)];
        std::vector<long> batch(o.shape.begin(), o.shape.end() - 2), as(a.shape.begin(), a.shape.end() - 2),
            bs(b.shape.begin(), b.shape.end() - 2);
        for (long m = 0; m < count(batch); m++) {
            const float *x = a.v.data() + broadcast(m, batch, as) * a.shape[ar - 2] * a.shape[ar - 1];
            const float *y = b.v.data() + broadcast(m, batch, bs) * b.shape[br - 2] * b.shape[br - 1];
            for (long r = 0; r < rows; r++)
                for (long c = 0; c < cols; c++) {
                    float sum = 0;
                    for (long k = 0; k < inner; k++)
                        sum += x[ta ? k * rows + r : r * inner + k] * y[tb ? c * inner + k : k * cols + c];
                    out[(m * rows + r) * cols + c] = sum;
                }
        }
    } else if (args == 2 && [op isEqual:@"bias_add"] && [attrs containsString:@"<NCHW>"] && o.shape.size() == 4) {
        long plane = o.shape[2] * o.shape[3];
        for (long i = 0; i < n; i++) out[i] = in[0]->v[i] + in[1]->v[(i / plane) % o.shape[1]];
    } else if (args == 2 && [op isEqual:@"conv_2d"] && [attrs containsString:@"data_layout = #mps.tensor_data_layout<NCHW>"] &&
               [attrs containsString:@"weights_layout = #mps.tensor_data_layout<HWIO>"] && o.shape.size() == 4) {
        const Tensor &x = *in[0], &w = *in[1];
        std::vector<float> stride = attr(attrs, @"strides", 4), dil = attr(attrs, @"dilation_rates", 4),
            pad = attr(attrs, @"explicit_padding", 8), groups = attr(attrs, @"groups", 1);
        bool valid = [attrs containsString:@"<TF_VALID>"];
        if (stride.empty() || dil.empty() || pad.empty() || groups.empty() || !(valid || [attrs containsString:@"<EXPLICIT>"]))
            return false;
        long g = groups[0], H = x.shape[2], W = x.shape[3], kh = w.shape[0], kw = w.shape[1], ci = w.shape[2], co = w.shape[3];
        long oh = o.shape[2], ow = o.shape[3], perGroup = co / g;
        long top = valid ? 0 : pad[4], left = valid ? 0 : pad[6];
        long i = 0;
        for (long b = 0; b < o.shape[0]; b++)
            for (long c = 0; c < co; c++)
                for (long r = 0; r < oh; r++)
                    for (long q = 0; q < ow; q++, i++) {
                        float sum = 0;
                        for (long k = 0; k < ci; k++) {
                            const float *plane = x.v.data() + (b * x.shape[1] + (c / perGroup) * ci + k) * H * W;
                            for (long u = 0; u < kh; u++)
                                for (long t = 0; t < kw; t++) {
                                    long y = r * (long)stride[2] - top + u * (long)dil[2];
                                    long z = q * (long)stride[3] - left + t * (long)dil[3];
                                    if (y >= 0 && y < H && z >= 0 && z < W)
                                        sum += plane[y * W + z] * w.v[((u * kw + t) * ci + k) * co + c];
                                }
                        }
                        out[i] = sum;
                    }
    } else {
        return false;
    }
    return true;
}

}  // namespace wexml

// the package printed by MPSGraph, which is loaded only now: this code also sits in the driver copy of every Metal process
#ifndef NIBBLE_LOW
#define NIBBLE_LOW 0
#define NIBBLE_HIGH 4
#endif
static NSString *graphText(NSURL *package) {
    dlopen("/System/Library/Frameworks/MetalPerformanceShadersGraph.framework/MetalPerformanceShadersGraph", RTLD_NOW);
    id made = [NSClassFromString(@"MPSGraphExecutable") alloc];
    SEL load = NSSelectorFromString(@"initWithMPSGraphPackageAtURL:compilationDescriptor:");
    if (![made respondsToSelector:load]) return nil;
    NSURL *dir = [package URLByAppendingPathComponent:@"library.mpsgraphpackage"];
    made = ((id (*)(id, SEL, id, id))[made methodForSelector:load])(made, load, dir, nil);
    NSString *text = [made debugDescription];
    return [text stringByReplacingOccurrencesOfString:@" loc\\([^)]*\\)" withString:@""
                                              options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
}

struct Node {
    bool integer = false;        // si32/si64; computed in float (exact up to 2^24)
    NSString *op, *attrs;        // op is "argument" or "constant" for values that are given
    std::vector<int> in;
    wexml::Tensor t;             // shape; the values too for a constant
    bool half = false;
};
struct Graph {
    std::vector<Node> nodes;     // in the order they run
    std::vector<std::pair<std::string, int>> inputs, outputs;
};


using wexml::attr; using wexml::whole; using wexml::Tensor;

// Graph building blocks for the rewrites below
static int addConstant(Graph &g, const std::vector<long> &shape, const std::vector<float> &v, bool integer) {
    Node c;
    c.op = @"constant"; c.attrs = @"";
    c.t.shape = shape; c.t.v = v; c.integer = integer;
    g.nodes.push_back(c);
    return (int)g.nodes.size() - 1;
}
static int addNode(Graph &g, NSString *op, NSString *attrs, const std::vector<int> &in, const std::vector<long> &shape, bool half) {
    Node n;
    n.op = op; n.attrs = attrs; n.in = in; n.t.shape = shape; n.half = half;
    g.nodes.push_back(n);
    return (int)g.nodes.size() - 1;
}
static NSString *replaceAll(NSString *text, NSString *pattern, NSString *with) {
    return [text stringByReplacingOccurrencesOfString:pattern withString:with options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
}
// TensorFlow's SAME padding written out as explicit padding (the result shape is known, so the amount before is all anyone reads)
static NSString *sameToExplicit(NSString *attrs, const std::vector<long> &in, const std::vector<long> &window, const std::vector<long> &out) {
    std::vector<float> stride = attr(attrs, @"strides", 4), dil = attr(attrs, @"dilation_rates", 4);
    if (stride.empty() || dil.empty()) return nil;
    long before[2], after[2];
    for (int d = 0; d < 2; d++) {
        long total = std::max((out[2 + d] - 1) * (long)stride[2 + d] + (window[d] - 1) * (long)dil[2 + d] + 1 - in[2 + d], 0L);
        before[d] = total / 2; after[d] = total - before[d];
    }
    NSString *text = [attrs stringByReplacingOccurrencesOfString:@"<TF_SAME>" withString:@"<EXPLICIT>"];
    NSString *pads = [NSString stringWithFormat:@"explicit_padding = dense<[0, 0, 0, 0, %ld, %ld, %ld, %ld]> : tensor<8xui64>", before[0], after[0], before[1], after[1]];
    return replaceAll(text, @"explicit_padding = dense<.*?> : tensor<[0-9x]+xui64>", pads);
}

// Rewrites an operation into what the runners know. May add nodes before it (they come first in g.nodes); nil, or why not.
static NSString *graphNormalize(Graph &g, Node &node) {
    NSString *op = node.op;
    const std::vector<int> in = node.in;
    if ([op isEqual:@"depthwise_conv_3d"] && in.size() == 2 && g.nodes[in[0]].t.shape.size() == 4 && g.nodes[in[1]].t.shape.size() == 4 &&
        [g.nodes[in[1]].op isEqual:@"constant"] && whole(node.attrs, @"channelAxis") == 0) {
        // a depthwise convolution over height and width, each channel with its own window: a grouped convolution
        const std::vector<long> x = g.nodes[in[0]].t.shape, w = g.nodes[in[1]].t.shape;
        std::vector<float> stride = attr(node.attrs, @"strides", 3), dil = attr(node.attrs, @"dilation_rates", 3), pad = attr(node.attrs, @"explicit_padding", 6);
        if (w[0] != 1 || w[1] != x[1] || stride.empty() || dil.empty() || pad.empty() || ![node.attrs containsString:@"channelAxis = -3"]) return @"depthwise convolution";
        long C = w[1], kh = w[2], kw = w[3];
        std::vector<float> v(C * kh * kw);
        for (long c = 0; c < C; c++) for (long u = 0; u < kh; u++) for (long t = 0; t < kw; t++) v[(u * kw + t) * C + c] = g.nodes[in[1]].t.v[(c * kh + u) * kw + t];
        int weights = addConstant(g, {kh, kw, 1, C}, v, false);
        NSString *style = [node.attrs containsString:@"<TF_SAME>"] ? @"TF_SAME" : [node.attrs containsString:@"<TF_VALID>"] ? @"TF_VALID" : @"EXPLICIT";
        node.attrs = [NSString stringWithFormat:@"data_layout = #mps.tensor_data_layout<NCHW>, dilation_rates = dense<[1, 1, %ld, %ld]> : tensor<4xui64>, "
            "explicit_padding = dense<[0, 0, 0, 0, %ld, %ld, %ld, %ld]> : tensor<8xui64>, groups = %ld : ui64, padding_style = #mps.padding_style<%@>, "
            "strides = dense<[1, 1, %ld, %ld]> : tensor<4xui64>, weights_layout = #mps.tensor_data_layout<HWIO>", (long)dil[1], (long)dil[2],
            (long)pad[2], (long)pad[3], (long)pad[4], (long)pad[5], C, style, (long)stride[1], (long)stride[2]];
        node.op = @"conv_2d"; node.in = {in[0], weights};
        return graphNormalize(g, node);
    }
    if ([op isEqual:@"conv_2d"] && in.size() == 2 && g.nodes[in[0]].t.shape.size() == 4 && g.nodes[in[1]].t.shape.size() == 4) {
        if ([node.attrs containsString:@"weights_layout = #mps.tensor_data_layout<OIHW>"] && [g.nodes[in[1]].op isEqual:@"constant"]) {
            const Tensor &w = g.nodes[in[1]].t;
            long co = w.shape[0], ci = w.shape[1], kh = w.shape[2], kw = w.shape[3];
            std::vector<float> v(w.v.size());
            for (long c = 0; c < co; c++) for (long k = 0; k < ci; k++) for (long u = 0; u < kh; u++) for (long t = 0; t < kw; t++)
                v[((u * kw + t) * ci + k) * co + c] = w.v[((c * ci + k) * kh + u) * kw + t];
            node.in[1] = addConstant(g, {kh, kw, ci, co}, v, false);
            node.attrs = [node.attrs stringByReplacingOccurrencesOfString:@"weights_layout = #mps.tensor_data_layout<OIHW>"
                                                              withString:@"weights_layout = #mps.tensor_data_layout<HWIO>"];
        }
        const std::vector<long> w = g.nodes[node.in[1]].t.shape;
        if ([node.attrs containsString:@"<TF_SAME>"] && [node.attrs containsString:@"weights_layout = #mps.tensor_data_layout<HWIO>"]) {
            NSString *t = sameToExplicit(node.attrs, g.nodes[in[0]].t.shape, {w[0], w[1]}, node.t.shape);
            if (!t) return @"conv padding";
            node.attrs = t;
        }
    }
    if ([op hasPrefix:@"pooling_"] && in.size() == 1) {
        std::vector<long> inShape = g.nodes[in[0]].t.shape;
        if (inShape.size() == 3 && node.t.shape.size() == 3) {   // a window of 4 numbers on 3 dimensions: the height is the one that is left out
            std::vector<long> in4 = {inShape[0], inShape[1], 1, inShape[2]}, out4 = {node.t.shape[0], node.t.shape[1], 1, node.t.shape[2]};
            int flat = addNode(g, @"reshape", @"", {in[0]}, in4, node.half);
            Node pool = node;
            pool.in = {flat}; pool.t.shape = out4;
            NSString *why = graphNormalize(g, pool);
            if (why) return why;
            int made = addNode(g, pool.op, pool.attrs, pool.in, out4, node.half);
            node.op = @"reshape"; node.attrs = @""; node.in = {made};
            return nil;
        }
        if (inShape.size() == 4 && [node.attrs containsString:@"<TF_SAME>"]) {
            std::vector<float> window = attr(node.attrs, @"window_sizes", 4);
            if (window.empty()) return @"pooling window";
            NSString *t = sameToExplicit(node.attrs, inShape, {(long)window[2], (long)window[3]}, node.t.shape);
            if (!t) return @"pooling padding";
            node.attrs = t;
        }
    }
    if (([op isEqual:@"depth_to_space_2d"] || [op isEqual:@"space_to_depth_2d"]) && in.size() == 4 && g.nodes[in[0]].t.shape.size() == 4) {
        for (int k = 1; k < 4; k++)   // the width, height and channel axes of an NCHW tensor
            if (g.nodes[in[k]].t.v.empty() || (long)g.nodes[in[k]].t.v[0] != -k) return @"depth/space axes";
        long b = whole(node.attrs, @"block_size");
        const std::vector<long> x = g.nodes[in[0]].t.shape;
        bool pixel = [node.attrs containsString:@"pixel_shuffle"], back = [op isEqual:@"space_to_depth_2d"];
        if (b < 1) return @"block size";
        long N = x[0], C = back ? x[1] : x[1] / (b * b), H = back ? x[2] / b : x[2], W = back ? x[3] / b : x[3];
        std::vector<long> from, to;
        std::vector<float> perm;
        if (!back && !pixel) { from = {N, b, b, C, H, W}; perm = {0, 3, 4, 1, 5, 2}; }
        else if (!back) { from = {N, C, b, b, H, W}; perm = {0, 1, 4, 2, 5, 3}; }
        else { from = {N, C, H, b, W, b}; perm = {0, 3, 5, 1, 2, 4}; }
        for (float p : perm) to.push_back(from[(long)p]);
        int a = addNode(g, @"reshape", @"", {in[0]}, from, node.half);
        int pc = addConstant(g, {6}, perm, true);
        int m = addNode(g, @"permute", @"", {a, pc}, to, node.half);
        node.op = @"reshape"; node.attrs = @""; node.in = {m};
        return nil;
    }
    if ([op isEqual:@"crop"] && in.size() == 4 && g.nodes[in[0]].t.shape.size() >= 1) {   // x, axis, before, after
        const std::vector<long> x = g.nodes[in[0]].t.shape;
        long axis = (long)g.nodes[in[1]].t.v[0], rank = x.size();
        if (axis < 0) axis += rank;
        if (axis < 0 || axis >= rank) return @"crop axis";
        long before = (long)g.nodes[in[2]].t.v[0], after = (long)g.nodes[in[3]].t.v[0];
        int size = addConstant(g, {}, {(float)(x[axis] - before - after)}, true);
        node.op = @"slice"; node.in = {in[0], in[1], in[2], size};
        return nil;
    }
    if ([op isEqual:@"softplus_parametric"] && in.size() == 4) {   // alpha * softplus(beta * x), alpha and beta per channel
        const std::vector<long> x = g.nodes[in[0]].t.shape;
        long axis = (long)g.nodes[in[3]].t.v[0], rank = x.size();
        if (axis < 0) axis += rank;
        if (axis < 0 || axis >= rank || (long)g.nodes[in[1]].t.v.size() != x[axis] || (long)g.nodes[in[2]].t.v.size() != x[axis]) return @"softplus_parametric";
        std::vector<long> shape(rank, 1);
        shape[axis] = x[axis];
        int alpha = addConstant(g, shape, g.nodes[in[1]].t.v, false), beta = addConstant(g, shape, g.nodes[in[2]].t.v, false);
        int scaled = addNode(g, @"multiply", @"", {in[0], beta}, x, node.half);
        int soft = addNode(g, @"softplus", @"", {scaled}, x, node.half);
        node.op = @"multiply"; node.attrs = @""; node.in = {soft, alpha};
    }
    return nil;
}

// nil on success, else why the package cannot be read
static NSString *graphParse(NSURL *package, Graph &g) {
    using namespace wexml;
    NSString *text = graphText(package);
    if (!text) return @"package did not load";
    NSURL *dir = [package URLByAppendingPathComponent:@"library.mpsgraphpackage"];
    NSDictionary *manifest = [NSDictionary dictionaryWithContentsOfURL:[dir URLByAppendingPathComponent:@"manifest.plist"]];
    NSDictionary *offsets = [[manifest[@"Package Version"] allValues].firstObject objectForKey:@"Resource Offsets"];
    NSData *weights = [NSData dataWithContentsOfURL:[dir URLByAppendingPathComponent:@"resources.bin"]];

    std::map<std::string, int> value;
    NSString *header = nil;
    for (__strong NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if ([line containsString:@"func.func"]) {
            NSString *rest = line;
            NSArray *a;
            while ((a = match(@"(%arg\\d+): tensor<([^>]*)> \\{mps\\.arg\\d+ = \"([^\"]+)\"\\}(.*)$", rest))) {
                Node node;
                node.op = @"argument";
                NSString *element = type(a[2], node.t.shape);
                node.half = [element isEqual:@"f16"];
                node.integer = [element isEqual:@"si32"];
                if (!node.half && !node.integer && ![element isEqual:@"f32"]) return [@"input type " stringByAppendingString:element];
                value[[a[1] UTF8String]] = g.nodes.size();
                g.inputs.push_back({[a[3] UTF8String], (int)g.nodes.size()});
                g.nodes.push_back(node);
                rest = a[4];
            }
            header = line;
            continue;
        }
        NSArray *ret = match(@"^\\s*return (.*) : ", line);
        if (ret) {
            NSArray *ids = [ret[1] componentsSeparatedByString:@", "];
            for (NSUInteger k = 0; k < ids.count; k++) {
                NSArray *name = match([NSString stringWithFormat:@"mps\\.output%lu = \"([^\"]+)\"", (unsigned long)k], header);
                auto found = value.find([ids[k] UTF8String]);
                if (!name || found == value.end()) return @"cannot match the outputs";
                g.outputs.push_back({[name[1] UTF8String], found->second});
            }
            return g.outputs.empty() ? @"no outputs" : nil;
        }
        NSArray *two = match(@"^(\\s*%\\w+), %\\w+( = \"mps\\.pooling_max\".*) -> \\((tensor<[^>]*>), tensor<[^>]*>\\)\\s*$", line);
        if (two) line = [NSString stringWithFormat:@"%@%@ -> %@", two[1], two[2], two[3]];
        // two results (top_k, sort): one node for each, both computing the operation; WEXRESULT says which one this is
        NSArray *pair = match(@"^\\s*(%\\w+), (%\\w+) = \"mps\\.(\\w+)\"\\(([^)]*)\\)(.*) -> \\(tensor<([^>]*)>, tensor<([^>]*)>\\)\\s*$", line);
        if (pair) {
            for (int r = 0; r < 2; r++) {
                Node node;
                node.op = pair[3];
                node.attrs = [NSString stringWithFormat:@"%@ WEXRESULT=%d", pair[5], r];
                NSString *element = type(pair[6 + r], node.t.shape);
                node.half = [element isEqual:@"f16"];
                node.integer = [element hasPrefix:@"si"] || [element hasPrefix:@"ui"];
                for (NSString *a in [pair[4] componentsSeparatedByString:@", "]) {
                    auto found = value.find(a.UTF8String);
                    if (found == value.end()) return [@"unknown value " stringByAppendingString:a];
                    node.in.push_back(found->second);
                }
                value[[pair[1 + r] UTF8String]] = g.nodes.size();
                g.nodes.push_back(node);
            }
            continue;
        }
        NSArray *op = match(@"^\\s*(%\\w+) = \"mps\\.(\\w+)\"\\(([^)]*)\\)(.*) -> tensor<([^>]*)>\\s*$", line);
        if (!op) {
            if ([line containsString:@" = "] && [line containsString:@"%"]) return [@"cannot read: " stringByAppendingString:line];
            continue;
        }
        Node node;
        node.op = op[2];
        node.attrs = op[4];
        NSString *element = type(op[5], node.t.shape);
        node.half = [element isEqual:@"f16"];
        node.integer = [element hasPrefix:@"si"] || [element hasPrefix:@"ui"];
        long n = count(node.t.shape);
        if ([node.op isEqual:@"constant"]) {
            NSArray *buffer = match(@"#mps\\.buffer_tensor<\"?([^>\"]+)\"?>", op[4]);
            NSArray *dense = match(@"value = dense<(.*)> : tensor<", op[4]);
            if (buffer) {
                // resources.bin block: varint data length, varint alignment, data
                NSNumber *at = offsets[buffer[1]];
                const unsigned char *raw = (const unsigned char *)weights.bytes;
                size_t start = at.unsignedLongValue;
                size_t size = varint(raw, weights.length, start);
                varint(raw, weights.length, start);
                bool bytes8 = [element isEqual:@"ui8"] || [element isEqual:@"si8"];   // quantized weights: one byte each
                bool nibbles = [element isEqual:@"ui4"] || [element isEqual:@"si4"];  // or two to a byte
                if (!at || !(node.half || bytes8 || nibbles || [element isEqual:@"f32"]) || size != (nibbles ? (size_t)(n + 1) / 2 : (size_t)n * (bytes8 ? 1 : node.half ? 2 : 4)) || start + size > weights.length)
                    return [@"cannot load weight " stringByAppendingString:buffer[1]];
                if (bytes8) {
                    node.t.v.resize(n);
                    for (long k = 0; k < n; k++) node.t.v[k] = [element isEqual:@"ui8"] ? (float)raw[start + k] : (float)(int8_t)raw[start + k];
                } else if (nibbles) {
                    node.t.v.resize(n);
                    for (long k = 0; k < n; k++) {
                        int q = (raw[start + k / 2] >> (k % 2 ? NIBBLE_HIGH : NIBBLE_LOW)) & 15;
                        node.t.v[k] = [element isEqual:@"si4"] && q > 7 ? (float)(q - 16) : (float)q;
                    }
                } else load(raw + start, n, node.half, node.t.v);
            } else if (!dense || !numbers(dense[1], n, element, node.t.v)) {
                return [@"cannot read: " stringByAppendingString:line];
            }
        } else {
            for (NSString *a in [op[3] componentsSeparatedByString:@", "]) {
                auto found = value.find(a.UTF8String);
                if (found == value.end()) return [@"unknown value " stringByAppendingString:a];
                node.in.push_back(found->second);
            }
            if ([node.op isEqual:@"dequantize"] && node.in.size() == 4) {
                // (data - zero point) * scale + bias, with every operand a constant: worked out now, kept as a float constant
                for (int k : node.in)
                    if (![g.nodes[k].op isEqual:@"constant"]) return @"dequantize of a value that is not a constant";
                const Tensor &d = g.nodes[node.in[0]].t, &sc = g.nodes[node.in[1]].t, &zp = g.nodes[node.in[2]].t, &bi = g.nodes[node.in[3]].t;
                node.t.v.resize(n);
                for (long k = 0; k < n; k++) {
                    float r = (d.v[blocks(k, node.t.shape, d.shape)] - zp.v[blocks(k, node.t.shape, zp.shape)]) *
                              sc.v[blocks(k, node.t.shape, sc.shape)] + bi.v[blocks(k, node.t.shape, bi.shape)];
                    node.t.v[k] = node.half ? (float)(_Float16)r : r;
                }
                node.op = @"constant"; node.in.clear();
            }
        }
        if (![node.op isEqual:@"constant"] && ![node.op isEqual:@"argument"]) {
            NSString *why = graphNormalize(g, node);
            if (why) return [@"cannot read: " stringByAppendingString:why];
        }
        value[[op[1] UTF8String]] = g.nodes.size();
        g.nodes.push_back(node);
    }
    return @"no return";
}

// inputs and the result: name -> row-order data in the type the graph declares. nil with *why set on failure.
static NSDictionary<NSString *, NSData *> *graphRun(const Graph &g, NSDictionary<NSString *, NSData *> *inputs, NSString **why) {
    using namespace wexml;
    std::vector<Tensor> value(g.nodes.size());
    for (auto &in : g.inputs) {
        const Node &node = g.nodes[in.second];
        NSData *d = inputs[@(in.first.c_str())];
        if ((long)d.length != count(node.t.shape) * (node.half ? 2 : 4)) {
            *why = [@"missing or wrong size: input " stringByAppendingString:@(in.first.c_str())];
            return nil;
        }
        value[in.second].shape = node.t.shape;
        load(d.bytes, count(node.t.shape), node.half, value[in.second].v);
        if (node.integer)
            for (size_t i = 0; i < value[in.second].v.size(); i++) value[in.second].v[i] = ((const int32_t *)d.bytes)[i];
    }
    for (size_t i = 0; i < g.nodes.size(); i++) {
        const Node &node = g.nodes[i];
        if ([node.op isEqual:@"argument"]) continue;
        if ([node.op isEqual:@"constant"]) { value[i] = node.t; continue; }
        std::vector<const Tensor *> in;
        for (int k : node.in) in.push_back(&value[k]);
        value[i].shape = node.t.shape;
        value[i].v.assign(count(node.t.shape), 0);
        bool done = [node.op isEqual:@"cast"] && in.size() == 1 && in[0]->v.size() == value[i].v.size();
        if (done)
            for (size_t k = 0; k < value[i].v.size(); k++)
                value[i].v[k] = node.integer ? std::trunc(in[0]->v[k]) : node.half ? (float)(_Float16)in[0]->v[k] : in[0]->v[k];
        if (!done && !apply(node.op, node.attrs, in, value[i])) { *why = [@"unsupported op mps." stringByAppendingString:node.op]; return nil; }
        if (node.half)  // a float16 result holds only what a half holds, as in Core ML
            for (float &f : value[i].v) f = (float)(_Float16)f;
    }
    NSMutableDictionary *results = [NSMutableDictionary dictionary];
    for (auto &out : g.outputs) {
        const Tensor &t = value[out.second];
        bool half = g.nodes[out.second].half;
        NSMutableData *d = [NSMutableData dataWithLength:t.v.size() * (half ? 2 : 4)];
        for (size_t i = 0; i < t.v.size(); i++)
            if (g.nodes[out.second].integer) ((int32_t *)d.mutableBytes)[i] = (int32_t)t.v[i];
            else if (half) ((_Float16 *)d.mutableBytes)[i] = t.v[i];
            else ((float *)d.mutableBytes)[i] = t.v[i];
        results[@(out.first.c_str())] = d;
    }
    return results;
}

static NSDictionary<NSString *, NSData *> *runGraph(NSURL *package, NSDictionary<NSString *, NSData *> *inputs, NSString **why) {
    Graph g;
    if ((*why = graphParse(package, g))) return nil;
    return graphRun(g, inputs, why);
}
