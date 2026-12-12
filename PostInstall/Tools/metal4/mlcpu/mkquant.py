#!/usr/bin/env python3
"""Quantized models made by coremltools (the hand-written ones in mkmodel.py cannot make int4): run.sh calls this only when
coremltools is importable (COREMLPY=<python> to name one). Writes fp, i8, i4, u4 .mlpackage files into the folder given."""
import sys, os
import numpy as np, coremltools as ct, coremltools.optimize.coreml as cto
from coremltools.converters.mil import Builder as mb
os.chdir(sys.argv[1])
rng = np.random.RandomState(1)
W1 = (rng.randn(64, 200) * 0.1).astype(np.float32); W2 = (rng.randn(200, 10) * 0.1).astype(np.float32)
@mb.program(input_specs=[mb.TensorSpec(shape=(8, 64))], opset_version=ct.target.iOS18)
def prog(x):
    h = mb.relu(x=mb.matmul(x=x, y=W1))
    return mb.softmax(x=mb.matmul(x=h, y=W2), axis=-1)
m = ct.convert(prog, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS18, compute_precision=ct.precision.FLOAT32)
m.save("fp.mlpackage")
def q(name, cfg):
    cto.linear_quantize_weights(m, cto.OptimizationConfig(global_config=cfg)).save(name + ".mlpackage")
q("i8", cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=1))
q("i4", cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int4", granularity="per_block", block_size=16, weight_threshold=1))
q("u4", cto.OpLinearQuantizerConfig(mode="linear", dtype="uint4", granularity="per_channel", weight_threshold=1))
print("fp i8 i4 u4")
