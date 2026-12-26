"""More models made with coremltools (see mkops.py): each operation and layout variant the runners are written for; prints the names.
run.sh calls this only when coremltools can be imported."""
import numpy as np, coremltools as ct, sys, os
from coremltools.converters.mil import Builder as mb
os.chdir(sys.argv[1])
PREFIX = "t_"
r = np.random.RandomState(5)
f = lambda *s: (r.randn(*s) * 0.3).astype(np.float32)
C = {}
def case(name, shape, fn): C[name] = (shape, fn)
case("cs2same", (1,3,9,9), lambda x: mb.conv(x=x, weight=f(4,3,3,3), strides=[2,2], pad_type="same"))
case("cs2same_even", (1,3,8,8), lambda x: mb.conv(x=x, weight=f(4,3,4,4), strides=[2,2], pad_type="same"))
case("cdw", (1,4,7,7), lambda x: mb.conv(x=x, weight=f(4,1,3,3), groups=4, pad_type="same"))
case("cpad", (1,2,7,7), lambda x: mb.conv(x=x, weight=f(3,2,3,3), pad_type="custom", pad=[1,2,0,1]))
case("cbias", (1,2,6,6), lambda x: mb.conv(x=x, weight=f(3,2,3,3), bias=f(3), pad_type="valid"))
case("ct2", (1,2,5,5), lambda x: mb.conv_transpose(x=x, weight=f(2,3,4,4), strides=[2,2], pad_type="custom", pad=[1,1,1,1]))
case("c1dd", (1,2,10), lambda x: mb.conv(x=x, weight=f(3,2,3), strides=[2], dilations=[2], pad_type="valid"))
case("apsame", (1,2,7,7), lambda x: mb.avg_pool(x=x, kernel_sizes=[3,3], strides=[2,2], pad_type="same"))
case("apsamez", (1,2,7,7), lambda x: mb.avg_pool(x=x, kernel_sizes=[3,3], strides=[2,2], pad_type="same", exclude_padding_from_average=False))
case("mp1same", (1,3,9), lambda x: mb.max_pool(x=x, kernel_sizes=[3], strides=[2], pad_type="same"))
case("ap1", (2,3,8), lambda x: mb.avg_pool(x=x, kernel_sizes=[2], strides=[2], pad_type="valid"))
case("d2s3", (1,18,2,3), lambda x: mb.depth_to_space(x=x, block_size=3))
case("s2d3", (2,2,6,3), lambda x: mb.space_to_depth(x=x, block_size=3))
case("scup", (4,3), lambda x: mb.scatter(data=x, indices=np.array([1,3],dtype=np.int32), updates=f(2,3), axis=0, mode="update"))
case("scmul", (4,3), lambda x: mb.scatter(data=x, indices=np.array([1,3],dtype=np.int32), updates=f(2,3), axis=0, mode="mul"))
case("scsub", (4,3), lambda x: mb.scatter(data=x, indices=np.array([0,2],dtype=np.int32), updates=f(2,3), axis=0, mode="sub"))
case("scax1", (3,5), lambda x: mb.scatter(data=x, indices=np.array([4,0],dtype=np.int32), updates=f(3,2), axis=1, mode="add"))
case("scndup", (4,3), lambda x: mb.scatter_nd(data=x, indices=np.array([[1],[3]],dtype=np.int32), updates=f(2,3), mode="update"))
case("scnd2", (3,4,2), lambda x: mb.scatter_nd(data=x, indices=np.array([[0,1],[2,3]],dtype=np.int32), updates=f(2,2), mode="add"))
case("gax1", (3,5), lambda x: mb.gather_along_axis(x=x, indices=np.array([[4,0],[1,1],[2,3]],dtype=np.int32), axis=1))
case("band_neg", (5,5), lambda x: mb.band_part(x=x, lower=-1, upper=0))
case("band3", (2,4,4), lambda x: mb.band_part(x=x, lower=0, upper=-1))
case("lstmB", (6,3,4), lambda x: mb.lstm(x=x, initial_h=f(3,5), initial_c=f(3,5), weight_ih=f(20,4), weight_hh=f(20,5), bias=f(20), output_sequence=True)[0])
case("lstmC", (6,3,4), lambda x: mb.lstm(x=x, initial_h=f(3,5), initial_c=f(3,5), weight_ih=f(20,4), weight_hh=f(20,5), bias=f(20), output_sequence=True)[2])
case("lstmlast", (6,2,4), lambda x: mb.lstm(x=x, initial_h=f(2,5), initial_c=f(2,5), weight_ih=f(20,4), weight_hh=f(20,5), bias=f(20), output_sequence=False)[0])
case("lstmrev", (6,2,4), lambda x: mb.lstm(x=x, initial_h=f(2,5), initial_c=f(2,5), weight_ih=f(20,4), weight_hh=f(20,5), bias=f(20), direction="reverse", output_sequence=True)[0])
case("grub", (6,3,4), lambda x: mb.gru(x=x, initial_h=f(3,5), weight_ih=f(15,4), weight_hh=f(15,5), bias=f(15), output_sequence=True)[0])
case("grurev", (6,2,4), lambda x: mb.gru(x=x, initial_h=f(2,5), weight_ih=f(15,4), weight_hh=f(15,5), bias=f(15), direction="reverse", output_sequence=True)[0])
case("rnnB", (6,3,4), lambda x: mb.rnn(x=x, initial_h=f(3,5), weight_ih=f(5,4), weight_hh=f(5,5), bias=f(5), output_sequence=True)[0])
case("c3s", (1,2,5,6,6), lambda x: mb.conv(x=x, weight=f(3,2,3,3,3), strides=[2,2,2], pad_type="same"))
case("c3g", (1,4,4,4,4), lambda x: mb.conv(x=x, weight=f(4,2,2,2,2), groups=2, pad_type="valid"))
case("sbsx", (5,6,4), lambda x: mb.slice_by_size(x=x, begin=[1,0,2], size=[3,-1,2]))
case("crop2", (1,3,7,8), lambda x: mb.crop(x=x, crop_height=[2,1], crop_width=[3,0]))
case("notx", (3,4), lambda x: mb.cast(x=mb.logical_not(x=mb.less(x=x, y=0.1)), dtype="fp32"))
names = []
for name, (shape, fn) in C.items():
    try:
        @mb.program(input_specs=[mb.TensorSpec(shape=shape)], opset_version=ct.target.iOS18)
        def p(x): return fn(x)
        ct.convert(p, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS18, compute_precision=ct.precision.FLOAT32).save(PREFIX + name + ".mlpackage")
        names.append(PREFIX + name)
    except Exception as e:
        print("builder-skip", name, str(e)[:90].replace("\n", " "), file=sys.stderr)
print(" ".join(names))
