"""One small model for each operation that mkmodel.py cannot write by hand, made with coremltools; prints the names it made.
run.sh calls this only when coremltools can be imported (COREMLPY=<python> names one)."""
import numpy as np, coremltools as ct, sys, os
from coremltools.converters.mil import Builder as mb
os.chdir(sys.argv[1])
S = (3, 8)
cases = {
 "round": lambda x: mb.round(x=mb.mul(x=x, y=3.3)),
 "mod": lambda x: mb.mod(x=mb.mul(x=x, y=5.0), y=1.7),
 "cumsum": lambda x: mb.cumsum(x=x, axis=1),
 "cumsumr": lambda x: mb.cumsum(x=x, axis=1, reverse=True, exclusive=True),
 "topk": lambda x: mb.topk(x=x, k=3, axis=1)[0],
 "topki": lambda x: mb.cast(x=mb.topk(x=x, k=3, axis=1)[1], dtype="fp32"),
 "prod": lambda x: mb.reduce_prod(x=mb.add(x=x, y=1.5), axes=[1], keep_dims=False),
 "argsort": lambda x: mb.cast(x=mb.argsort(x=x, axis=1), dtype="fp32"),
 "logsm": lambda x: mb.reduce_log_sum_exp(x=x, axes=[1], keep_dims=False),
 "sumsq": lambda x: mb.reduce_sum_square(x=x, axes=[1], keep_dims=False),
 "mean": lambda x: mb.reduce_mean(x=x, axes=[0, 1], keep_dims=True),
 "clip": lambda x: mb.clip(x=x, alpha=-0.3, beta=0.4),
 "thr": lambda x: mb.threshold(x=x, alpha=0.1),
 "gather": lambda x: mb.gather(x=x, indices=np.array([2, 0, 5], dtype=np.int32), axis=1),
 "gatherN": lambda x: mb.gather_nd(x=x, indices=np.array([[0, 1], [2, 3]], dtype=np.int32)),
 "tile": lambda x: mb.tile(x=x, reps=[2, 1]),
 "pad": lambda x: mb.pad(x=x, pad=[1, 2], mode="reflect"),
 "padr": lambda x: mb.pad(x=x, pad=[1, 2], mode="replicate"),
 "padc": lambda x: mb.pad(x=x, pad=[1, 2, 0, 1], mode="constant", constant_val=0.5),
 "round2": lambda x: mb.round(x=mb.mul(x=mb.cast(x=mb.cast(x=mb.mul(x=x, y=4.0), dtype="int32"), dtype="fp32"), y=0.5)),
 "flip": lambda x: mb.reverse(x=x, axes=[1]),
 "stack": lambda x: mb.stack(values=[x, mb.mul(x=x, y=2.0)], axis=0),
 "range": lambda x: mb.add(x=x, y=mb.cast(x=mb.range_1d(start=0, end=8, step=1), dtype="fp32")),
 "sign": lambda x: mb.sign(x=x),
 "gelu_t": lambda x: mb.gelu(x=x, mode="TANH_APPROXIMATION"),
 "silu": lambda x: mb.silu(x=x),
 "lnorm": lambda x: mb.layer_norm(x=x, axes=[1]),
 "inorm": lambda x: mb.instance_norm(x=mb.reshape(x=x, shape=(1, 3, 2, 4)), epsilon=1e-5),
}
names = []
for name, f in cases.items():
    try:
        @mb.program(input_specs=[mb.TensorSpec(shape=S)], opset_version=ct.target.iOS18)
        def p(x): return f(x)
        ct.convert(p, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS18, compute_precision=ct.precision.FLOAT32).save(name + ".mlpackage")
        names.append(name)
    except Exception as e:
        pass

print(" ".join(names))
