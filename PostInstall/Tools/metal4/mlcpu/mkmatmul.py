"""Matrix products of the shapes the GPU kernels split differently (a vector times a matrix, few rows, odd sizes, transposes), made
with coremltools. run.sh calls this only when coremltools can be imported; prints the names."""
import numpy as np, coremltools as ct, sys, os
from coremltools.converters.mil import Builder as mb
os.chdir(sys.argv[1])
names = []
def case(name, rows, inner, cols, transpose_y=False, batch=()):
    rs = np.random.RandomState(sum(map(ord, name)))
    w = (rs.randn(*batch, cols, inner) if transpose_y else rs.randn(*batch, inner, cols)).astype(np.float32) * 0.1
    @mb.program(input_specs=[mb.TensorSpec(shape=(*batch, rows, inner))], opset_version=ct.target.iOS16)
    def prog(x):
        return mb.matmul(x=x, y=w, transpose_y=transpose_y, name="out")
    ct.convert(prog, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS16, compute_precision=ct.precision.FLOAT32).save(name + ".mlpackage")
    names.append(name)
for rows in (1, 2, 4, 5):
    for cols in (1, 2, 3, 8, 20, 64):
        case("mm_%d_%d_%d" % (rows, 256, cols), rows, 256, cols)
case("mm_t_1_300_30", 1, 300, 30, transpose_y=True)
case("mm_t_3_200_17", 3, 200, 17, transpose_y=True)
case("mm_b_1_160_40", 1, 160, 40, batch=(3,))
case("mm_big_70_90_50", 70, 90, 50)
case("mm_odd_33_129_37", 33, 129, 37)
print(" ".join(names))
