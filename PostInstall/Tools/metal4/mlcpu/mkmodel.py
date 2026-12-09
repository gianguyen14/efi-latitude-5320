#!/usr/bin/env python3
"""Write test .mlpackage files, one per case, into a folder. No coremltools needed.

Every case: input "x", output "out", weights as constants inside the model.
"""
import json, os, struct, sys

F16, F32, I32, BOOL, STRING = 10, 11, 23, 1, 2


def num(v):
    v &= (1 << 64) - 1
    out = b""
    while v > 127:
        out += bytes([v & 127 | 128])
        v >>= 7
    return out + bytes([v])


def i(field, v):
    return num(field << 3) + num(v)


def s(field, v):
    v = v.encode() if isinstance(v, str) else v
    return num(field << 3 | 2) + num(len(v)) + v


def kind(dtype, shape):  # MIL ValueType
    return s(1, i(1, dtype) + i(2, len(shape)) + b"".join(s(3, s(1, i(1, d))) for d in shape))


def named(name, dtype, shape):
    return s(1, name) + s(2, kind(dtype, shape))


def feature(name, dtype, shape):  # Core ML FeatureDescription, multiarray
    return s(1, name) + s(3, s(5, b"".join(i(1, d) for d in shape) + i(2, {F16: 65552, F32: 65568, I32: 131104}[dtype])))


class Model:
    def __init__(self, dtype, shape, xtype=None):
        self.dtype, self.x, self.ops, self.count = dtype, shape, [], 0
        self.xtype = xtype or dtype

    def name(self):
        self.count += 1
        return "c%d" % self.count

    def const(self, dtype, shape, values, name=None):
        name = name or self.name()
        if dtype in (F32, F16):  # RepeatedFloats, or raw bytes for half
            tensor = s(1, s(1, struct.pack("<%df" % len(values), *values))) if dtype == F32 else \
                s(7, s(1, struct.pack("<%de" % len(values), *values)))
        elif dtype == I32:
            tensor = s(2, s(1, b"".join(num(v) for v in values)))
        elif dtype == BOOL:
            tensor = s(3, s(1, b"".join(num(v) for v in values)))
        else:
            tensor = s(4, b"".join(s(1, v) for v in values))
        value = s(2, kind(dtype, shape)) + s(3, s(1, tensor))
        self.ops.append(s(1, "const") + s(3, named(name, dtype, shape)) + s(5, s(1, "val") + s(2, value)))
        return name

    def ints(self, *v):
        return self.const(I32, (len(v),), v)

    def number(self, v):
        return self.const(I32, (), [v])

    def flag(self, v):
        return self.const(BOOL, (), [v])

    def text(self, v):
        return self.const(STRING, (), [v])

    def weight(self, *shape):
        n = 1
        for d in shape:
            n *= d
        return self.const(self.dtype, shape, [((k * 7) % 23) * 0.125 - 1.25 for k in range(n)])

    def op(self, kind_, out, name=None, of=None, **args):
        name = name or "v%d" % len(self.ops)
        bound = b"".join(s(2, s(1, k) + s(2, b"".join(s(1, s(1, n)) for n in (v if isinstance(v, list) else [v]))))
                         for k, v in args.items())
        self.ops.append(s(1, kind_) + bound + s(3, named(name, of or self.dtype, out)))
        return name

    def real(self, v):  # a scalar of the model's float type
        return self.const(self.dtype, (), [v])

    def matmul(self, a, b, shape, ta=False, tb=False, name=None):
        return self.op("matmul", shape, name, x=a, y=b, transpose_x=self.flag(ta), transpose_y=self.flag(tb))

    def write(self, root, out_shape, out_type=None):
        block = s(2, "out") + b"".join(s(3, o) for o in self.ops)
        function = s(1, named("x", self.xtype, self.x)) + s(2, "CoreML6") + s(3, s(1, "CoreML6") + s(2, block))
        program = i(1, 1) + s(2, s(1, "main") + s(2, function))
        description = s(1, feature("x", self.xtype, self.x)) + s(10, feature("out", out_type or self.dtype, out_shape))
        os.makedirs(root + "/Data/com.apple.CoreML", exist_ok=True)
        open(root + "/Data/com.apple.CoreML/model.mlmodel", "wb").write(i(1, 7) + s(2, description) + s(502, program))
        uid = "00000000-0000-0000-0000-000000000001"
        json.dump({"fileFormatVersion": "1.0.0", "rootModelIdentifier": uid, "itemInfoEntries": {uid: {
            "author": "com.apple.CoreML", "description": "CoreML Model Specification", "name": "model.mlmodel",
            "path": "com.apple.CoreML/model.mlmodel"}}}, open(root + "/Manifest.json", "w"))


def mlp(dtype):  # two weighted layers with bias, softmax at the end
    m = Model(dtype, (8, 16))
    h = m.matmul("x", m.weight(16, 200), (8, 200))
    h = m.op("add", (8, 200), x=h, y=m.weight(200))
    h = m.op("relu", (8, 200), x=h)
    h = m.matmul(h, m.weight(10, 200), (8, 10), tb=True)
    m.op("softmax", (8, 10), "out", x=h, axis=m.number(-1))
    return m, (8, 10)


def mix():  # element-wise ops, broadcasting, reshape, transpose, batched matmul
    m = Model(F32, (2, 3, 4))
    h = m.op("mul", (2, 3, 4), x="x", y=m.weight(1, 3, 1))
    h = m.op("sub", (2, 3, 4), x=h, y=m.weight(4))
    g = m.op("sigmoid", (2, 3, 4), x=h)
    h = m.op("tanh", (2, 3, 4), x=h)
    h = m.op("add", (2, 3, 4), x=h, y=g)
    h = m.op("transpose", (2, 4, 3), x=h, perm=m.ints(0, 2, 1))
    h = m.matmul(h, m.weight(2, 3, 5), (2, 4, 5))
    m.op("reshape", (4, 10), "out", x=h, shape=m.ints(4, 10))
    return m, (4, 10)


def conv():  # a small convolution net
    m = Model(F32, (2, 3, 9, 9))
    h = m.op("conv", (2, 4, 9, 9), x="x", weight=m.weight(4, 3, 3, 3), bias=m.weight(4), strides=m.ints(1, 1),
             pad_type=m.text("custom"), pad=m.ints(1, 1, 1, 1), dilations=m.ints(1, 1), groups=m.number(1))
    h = m.op("relu", (2, 4, 9, 9), x=h)
    m.op("conv", (2, 6, 4, 4), "out", x=h, weight=m.weight(6, 2, 3, 3), strides=m.ints(2, 2),
         pad_type=m.text("valid"), pad=m.ints(0, 0, 0, 0), dilations=m.ints(1, 1), groups=m.number(2))
    return m, (2, 6, 4, 4)


def math():  # unary and binary math
    m = Model(F32, (3, 8))
    S = (3, 8)
    h = m.op("abs", S, x="x")
    h = m.op("add", S, x=h, y=m.real(0.5))
    a = m.op("sqrt", S, x=h)
    b = m.op("log", S, x=h, epsilon=m.real(1e-6))
    c = m.op("exp", S, x="x")
    h = m.op("real_div", S, x=a, y=h)
    h = m.op("maximum", S, x=h, y=b)
    h = m.op("minimum", S, x=h, y=c)
    h = m.op("pow", S, x=h, y=m.real(2.0))
    h = m.op("gelu", S, x=h, mode=m.text("EXACT"))
    h = m.op("silu", S, x=h)
    h = m.op("sub", S, x=h, y="x")
    h = m.op("leaky_relu", S, x=h, alpha=m.real(0.125))
    h = m.op("clip", S, x=h, alpha=m.real(-0.5), beta=m.real(1.5))
    m.op("gelu", S, "out", x=h, mode=m.text("TANH_APPROXIMATION"))
    return m, S


def math2():  # the other unary functions; arguments kept inside each function's domain
    m = Model(F32, (3, 8))
    S = (3, 8)
    s = m.op("mul", S, x=m.op("tanh", S, x="x"), y=m.real(0.9))
    p = m.op("add", S, x=m.op("abs", S, x="x"), y=m.real(0.5))
    parts = [m.op("sin", S, x="x"), m.op("cos", S, x="x"), m.op("tan", S, x=s), m.op("asin", S, x=s),
             m.op("acos", S, x=s), m.op("atan", S, x="x"), m.op("sinh", S, x=s), m.op("cosh", S, x=s),
             m.op("asinh", S, x="x"), m.op("atanh", S, x=s), m.op("ceil", S, x="x"), m.op("floor", S, x="x"),
             m.op("sign", S, x="x"), m.op("rsqrt", S, x=p, epsilon=m.real(1e-6)),
             m.op("inverse", S, x=p, epsilon=m.real(1e-6)), m.op("erf", S, x="x"), m.op("exp2", S, x=s)]
    m.op("concat", (3, 8 * len(parts)), "out", values=parts, axis=m.number(1), interleave=m.flag(False))
    return m, (3, 8 * len(parts))


def act():  # the remaining activations
    m = Model(F32, (3, 8))
    S = (3, 8)
    x2 = m.op("mul", S, x="x", y=m.real(4.0))
    parts = [m.op("relu6", S, x=x2), m.op("elu", S, x=x2, alpha=m.real(1.0)), m.op("softplus", S, x=x2),
             m.op("softsign", S, x=x2), m.op("sigmoid_hard", S, x=x2, alpha=m.real(0.2), beta=m.real(0.5)),
             m.op("thresholded_relu", S, x=x2, alpha=m.real(0.5)),
             m.op("scaled_tanh", S, x=x2, alpha=m.real(1.7), beta=m.real(0.6)),
             m.op("linear_activation", S, x=x2, alpha=m.real(0.3), beta=m.real(0.1))]
    m.op("concat", (3, 8 * len(parts)), "out", values=parts, axis=m.number(1), interleave=m.flag(False))
    return m, (3, 8 * len(parts))


def cmp():  # comparisons, logic, select, power, elu
    m = Model(F32, (3, 8))
    S = (3, 8)
    h = m.op("mul", S, x="x", y=m.real(3.0))
    gt = m.op("greater", S, of=BOOL, x=h, y=m.real(0.25))
    lt = m.op("less", S, of=BOOL, x=h, y=m.real(2.0))
    le = m.op("less_equal", S, of=BOOL, x=h, y=m.real(1.0))
    ne = m.op("not_equal", S, of=BOOL, x=h, y=m.real(0.0))
    eq = m.op("equal", S, of=BOOL, x=h, y=h)
    both = m.op("logical_and", S, of=BOOL, x=gt, y=lt)
    either = m.op("logical_or", S, of=BOOL, x=le, y=ne)
    pick = m.op("select", S, cond=both, a="x", b=h)
    big = m.op("add", S, x=m.op("abs", S, x="x"), y=m.real(0.5))
    power = m.op("pow", S, x=big, y=m.op("mul", S, x="x", y=m.real(2.0)))
    parts = [m.op("cast", S, x=v, dtype=m.text("fp32")) for v in (gt, lt, le, ne, eq, both, either)]
    parts += [pick, power, m.op("elu", S, x=h, alpha=m.real(0.7))]
    m.op("concat", (3, 8 * len(parts)), "out", values=parts, axis=m.number(1), interleave=m.flag(False))
    return m, (3, 8 * len(parts))


def reduce():  # reductions and joining
    m = Model(F32, (2, 3, 4))
    a = m.op("reduce_mean", (2, 3, 1), x="x", axes=m.ints(2), keep_dims=m.flag(True))
    b = m.op("reduce_sum", (2, 3, 1), x="x", axes=m.ints(2), keep_dims=m.flag(True))
    c = m.op("reduce_max", (2, 3, 1), x="x", axes=m.ints(-1), keep_dims=m.flag(True))
    h = m.op("concat", (2, 3, 7), values=["x", a, b, c], axis=m.number(2), interleave=m.flag(False))
    h = m.op("reduce_mean", (3, 7), x=h, axes=m.ints(0), keep_dims=m.flag(False))
    m.op("gather", (5, 7), "out", x=h, indices=m.ints(2, 0, 1, 2, 0), axis=m.number(0))
    return m, (5, 7)


def pool():  # pooling and normalisation
    m = Model(F32, (2, 3, 8, 8))
    S = (2, 3, 8, 8)
    h = m.op("batch_norm", S, x="x", mean=m.weight(3), variance=m.const(F32, (3,), [1.0, 2.0, 0.5]), gamma=m.const(F32, (3,), [2.0, 0.5, -1.5]),
             beta=m.weight(3), epsilon=m.real(1e-5))
    h = m.op("max_pool", (2, 3, 4, 4), x=h, kernel_sizes=m.ints(2, 2), strides=m.ints(2, 2), pad_type=m.text("valid"),
             pad=m.ints(0, 0, 0, 0), ceil_mode=m.flag(False))
    h = m.op("avg_pool", (2, 3, 4, 4), x=h, kernel_sizes=m.ints(3, 3), strides=m.ints(1, 1), pad_type=m.text("custom"),
             pad=m.ints(1, 1, 1, 1), exclude_padding_from_average=m.flag(True), ceil_mode=m.flag(False))
    h = m.op("avg_pool", (2, 3, 4, 4), x=h, kernel_sizes=m.ints(3, 3), strides=m.ints(1, 1), pad_type=m.text("custom"),
             pad=m.ints(1, 1, 1, 1), exclude_padding_from_average=m.flag(False), ceil_mode=m.flag(False))
    h = m.op("layer_norm", (2, 3, 4, 4), x=h, axes=m.ints(-1), gamma=m.weight(4), beta=m.weight(4), epsilon=m.real(1e-5))
    m.op("reduce_mean", (2, 3), "out", x=h, axes=m.ints(2, 3), keep_dims=m.flag(False))
    return m, (2, 3)


def edge(dtype):  # other axes, padding, batched and transposed products
    m = Model(dtype, (2, 3, 5, 6))
    S = (2, 3, 5, 6)
    a = m.op("max_pool", S, x="x", kernel_sizes=m.ints(3, 3), strides=m.ints(1, 1), pad_type=m.text("custom"),
             pad=m.ints(1, 1, 1, 1), ceil_mode=m.flag(False))
    h = m.op("concat", (2, 6, 5, 6), values=["x", a], axis=m.number(1), interleave=m.flag(False))
    h = m.op("concat", (4, 6, 5, 6), values=[h, h], axis=m.number(0), interleave=m.flag(False))
    h = m.op("gather", (4, 6, 3, 6), x=h, indices=m.ints(4, 0, 2), axis=m.number(2))
    h = m.op("softmax", (4, 6, 3, 6), x=h, axis=m.number(1))
    h = m.matmul(h, h, (4, 6, 6, 6), ta=True)
    h = m.op("reduce_sum", (4, 6), x=h, axes=m.ints(1, 2), keep_dims=m.flag(False))
    m.op("transpose", (6, 4), "out", x=h, perm=m.ints(1, 0))
    return m, (6, 4)


def shapes():  # resize, pad, slice, split dimensions
    m = Model(F32, (1, 2, 4, 5))
    a = m.op("upsample_nearest_neighbor", (1, 2, 8, 15), x="x", scale_factor_height=m.number(2), scale_factor_width=m.number(3))
    b = m.op("upsample_bilinear", (1, 2, 8, 15), x="x", scale_factor_height=m.number(2), scale_factor_width=m.number(3),
             align_corners=m.flag(False))
    c = m.op("upsample_bilinear", (1, 2, 8, 15), x="x", scale_factor_height=m.number(2), scale_factor_width=m.number(3),
             align_corners=m.flag(True))
    h = m.op("add", (1, 2, 8, 15), x=a, y=m.op("add", (1, 2, 8, 15), x=b, y=c))
    h = m.op("pad", (1, 2, 11, 18), x=h, pad=m.ints(0, 0, 0, 0, 1, 2, 3, 0), mode=m.text("constant"), constant_val=m.real(0.5))
    h = m.op("slice_by_index", (2, 5, 9), x=h, begin=m.ints(0, 0, 1, 0), end=m.ints(1, 2, 11, 18), stride=m.ints(1, 1, 2, 2),
             begin_mask=m.const(BOOL, (4,), [0, 0, 0, 0]), end_mask=m.const(BOOL, (4,), [0, 0, 0, 0]),
             squeeze_mask=m.const(BOOL, (4,), [1, 0, 0, 0]))
    h = m.op("expand_dims", (2, 1, 5, 9), x=h, axes=m.ints(1))
    h = m.op("tile", (2, 2, 5, 9), x=h, reps=m.ints(1, 2, 1, 1))
    h = m.op("squeeze", (4, 5, 9), x=m.op("reshape", (4, 1, 5, 9), x=h, shape=m.ints(4, 1, 5, 9)), axes=m.ints(1))
    m.op("stack", (2, 4, 5, 9), "out", values=[h, h], axis=m.number(0))
    return m, (2, 4, 5, 9)


def deconv():
    m = Model(F32, (1, 3, 4, 5))
    h = m.op("conv_transpose", (1, 4, 8, 10), x="x", weight=m.weight(3, 4, 3, 3), bias=m.weight(4), strides=m.ints(2, 2),
             pad_type=m.text("custom"), pad=m.ints(1, 0, 1, 0), dilations=m.ints(1, 1), groups=m.number(1))
    m.op("conv_transpose", (1, 2, 10, 12), "out", x=h, weight=m.weight(4, 2, 3, 3), strides=m.ints(1, 1),
         pad_type=m.text("valid"), pad=m.ints(0, 0, 0, 0), dilations=m.ints(1, 1), groups=m.number(1))
    return m, (1, 2, 10, 12)


def tokens():  # integer ids in, a table looked up, argmax out
    m = Model(F32, (2, 5), xtype=I32)
    h = m.op("gather", (2, 5, 12), x=m.weight(23, 12), indices="x", axis=m.number(0))
    h = m.op("reduce_sum", (2, 12), x=h, axes=m.ints(1), keep_dims=m.flag(False))
    m.op("reduce_argmax", (2,), "out", of=I32, x=h, axis=m.number(1), keep_dims=m.flag(False))
    return m, (2,), I32


def unknown():  # an operation that is not written: pipeline creation must fail, with its name
    m = Model(F32, (1, 3, 2, 4))   # local_response_norm becomes mps.stencil, which is not written
    m.op("local_response_norm", (1, 3, 2, 4), "out", x="x", size=m.number(3), alpha=m.real(0.0001), beta=m.real(0.75), k=m.real(1.0))
    return m, (1, 3, 2, 4)


def big(k):  # one large product, for timing: rows x inner x cols = k * 200 * 200 * 1000
    m = Model(F32, (200 * k, 200))
    h = m.matmul("x", m.weight(200, 1000), (200 * k, 1000))
    m.op("reduce_sum", (200 * k,), "out", x=h, axes=m.ints(1), keep_dims=m.flag(False))
    return m, (200 * k,)


UINT8, INT8 = 31, 21


def quantized(m, dtype, shape, data, scale, zero, axis, name):  # weights kept as 8-bit numbers, widened to float when the model runs
    # constexpr operations take their parameters as attributes, not inputs
    def attribute(key, dt, sh, tensor):
        return s(5, s(1, key) + s(2, s(2, kind(dt, sh)) + s(3, s(1, tensor))))
    n = 1
    for d in shape:
        n *= d
    q = attribute("quantized_data", dtype, shape, s(7, s(1, bytes(data(k) % 256 for k in range(n)))))
    z = attribute("zero_point", dtype, (len(zero),) if len(zero) > 1 else (), s(7, s(1, bytes(zero))))
    f = (lambda v: s(7, s(1, struct.pack("<%de" % len(v), *v)))) if m.dtype == F16 else (lambda v: s(1, s(1, struct.pack("<%df" % len(v), *v))))
    c = attribute("scale", m.dtype, (len(scale),) if len(scale) > 1 else (), f(scale))
    a = attribute("axis", I32, (), s(2, s(1, num(axis))))
    m.ops.append(s(1, "constexpr_affine_dequantize") + q + z + c + a + s(3, named(name, m.dtype, shape)))
    return name


def quant(dtype):  # unsigned and signed 8-bit weights, one scale or one per row / column
    m = Model(dtype, (8, 16))
    w1 = quantized(m, UINT8, (16, 200), lambda k: (k * 37) % 251, [0.01], [128], 0, "w1")
    h = m.op("relu", (8, 200), x=m.matmul("x", w1, (8, 200)))
    w2 = quantized(m, UINT8, (200, 10), lambda k: (k * 13) % 241, [0.02 + 0.001 * j for j in range(10)], [100 + j for j in range(10)], 1, "w2")
    m.op("softmax", (8, 10), "out", x=m.matmul(h, w2, (8, 10)), axis=m.number(-1))
    return m, (8, 10)


if __name__ == "__main__":
    if len(sys.argv) > 2:
        model, out = big(int(sys.argv[2]))
        model.write(sys.argv[1] + "/big.mlpackage", out)
        sys.exit()
    for name, (model, *out) in (("mlp", mlp(F32)), ("half", mlp(F16)), ("mix", mix()), ("conv", conv()), ("math", math()), ("math2", math2()), ("act", act()), ("cmp", cmp()),
                               ("reduce", reduce()), ("pool", pool()), ("edge", edge(F32)), ("edgehalf", edge(F16)), ("unknown", unknown()), ("shapes", shapes()), ("deconv", deconv()), ("tokens", tokens()), ("quant", quant(F32)), ("quanth", quant(F16))):
        model.write("%s/%s.mlpackage" % (sys.argv[1], name), *out)
