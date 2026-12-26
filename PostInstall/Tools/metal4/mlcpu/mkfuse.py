"""Chains of element-wise operations of the shapes the GPU encoder fuses into one kernel (and ones it must not fuse), made with
coremltools. run.sh calls this only when coremltools can be imported; prints the names."""
import numpy as np, coremltools as ct, sys, os
from coremltools.converters.mil import Builder as mb
os.chdir(sys.argv[1])
names = []
rs = np.random.RandomState(7)
def case(name, build, shape=(2, 3, 5)):
    @mb.program(input_specs=[mb.TensorSpec(shape=shape)], opset_version=ct.target.iOS16)
    def prog(x):
        return mb.identity(x=build(x), name="out")
    ct.convert(prog, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS16, compute_precision=ct.precision.FLOAT32).save("fu_" + name + ".mlpackage")
    names.append("fu_" + name)
f = lambda v: np.float32(v)
t = lambda *s: (rs.randn(*s) * 0.5).astype(np.float32)
case("scalars", lambda x: mb.tanh(x=mb.mul(x=mb.add(x=mb.relu(x=x), y=f(0.3)), y=f(1.7))))
case("long", lambda x: mb.sigmoid(x=mb.sub(x=mb.mul(x=mb.add(x=mb.relu(x=mb.tanh(x=mb.mul(x=x, y=f(2)))), y=f(0.1)), y=f(0.5)), y=f(0.2))))
case("tensor", lambda x: mb.relu(x=mb.add(x=mb.mul(x=x, y=t(2, 3, 5)), y=t(2, 3, 5))))
case("reversed", lambda x: mb.relu(x=mb.add(x=t(2, 3, 5), y=mb.mul(x=x, y=f(2)))))
case("reversed_sub", lambda x: mb.relu(x=mb.sub(x=f(1.5), y=mb.mul(x=x, y=f(2)))))   # not commutative: not fused
case("twice", lambda x: mb.add(x=mb.relu(x=x), y=mb.mul(x=mb.relu(x=x), y=f(3))))
def shared(x):
    a = mb.mul(x=x, y=f(2)); return mb.add(x=mb.relu(x=a), y=mb.tanh(x=a))   # a used twice: not fused into its consumer
case("shared", shared)
case("bias_rank", lambda x: mb.relu(x=mb.add(x=mb.matmul(x=x, y=t(5, 4)), y=t(4))), shape=(1, 5))
case("bias_rows", lambda x: mb.relu(x=mb.add(x=mb.mul(x=mb.matmul(x=x, y=t(300, 40)), y=f(2)), y=t(40))), shape=(3, 300))
case("compare", lambda x: mb.select(cond=mb.greater(x=mb.add(x=x, y=f(0.1)), y=f(0.2)), a=x, b=mb.mul(x=x, y=f(-1))))
case("pow_div", lambda x: mb.real_div(x=mb.pow(x=mb.add(x=mb.abs(x=x), y=f(0.5)), y=f(2)), y=f(3)))
case("max_min", lambda x: mb.minimum(x=mb.maximum(x=mb.add(x=x, y=f(0.1)), y=f(-0.2)), y=f(0.4)))
print(" ".join(names))
