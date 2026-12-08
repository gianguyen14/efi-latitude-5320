#!/usr/bin/env python3
"""Write t.mlpackage: out = relu(matmul(x, w)), x 8x16, w 16x4, float32. No coremltools needed."""
import json, os, sys


def num(v):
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


def tensor(name, shape):  # MIL NamedValueType, float32
    dims = b"".join(s(3, s(1, i(1, d))) for d in shape)
    return s(1, name) + s(2, s(1, i(1, 11) + i(2, len(shape)) + dims))


def feature(name, shape):  # Core ML FeatureDescription, float32 multiarray
    return s(1, name) + s(3, s(5, b"".join(i(1, d) for d in shape) + i(2, 65568)))


def op(kind, args, name, shape):
    bound = b"".join(s(2, s(1, k) + s(2, s(1, s(1, v)))) for k, v in args)
    return s(1, kind) + bound + s(3, tensor(name, shape))


def false(name):  # const op holding a scalar bool
    kind = s(1, i(1, 1) + i(2, 0))
    value = s(2, kind) + s(3, s(1, s(3, i(1, 0))))
    return s(1, "const") + s(3, s(1, name) + s(2, kind)) + s(5, s(1, "val") + s(2, value))


X, W, Y = (8, 16), (16, 4), (8, 4)
block = s(2, "out") + s(3, false("no")) + s(3, op("matmul", [("x", "x"), ("y", "w"), ("transpose_x", "no"), ("transpose_y", "no")], "p", Y)) + s(3, op("relu", [("x", "p")], "out", Y))
function = s(1, tensor("x", X)) + s(1, tensor("w", W)) + s(2, "CoreML6") + s(3, s(1, "CoreML6") + s(2, block))
program = i(1, 1) + s(2, s(1, "main") + s(2, function))
description = s(1, feature("x", X)) + s(1, feature("w", W)) + s(10, feature("out", Y))
model = i(1, 7) + s(2, description) + s(502, program)

root = sys.argv[1]
os.makedirs(root + "/Data/com.apple.CoreML", exist_ok=True)
open(root + "/Data/com.apple.CoreML/model.mlmodel", "wb").write(model)
uid = "00000000-0000-0000-0000-000000000001"
json.dump({"fileFormatVersion": "1.0.0", "rootModelIdentifier": uid, "itemInfoEntries": {uid: {
    "author": "com.apple.CoreML", "description": "CoreML Model Specification", "name": "model.mlmodel",
    "path": "com.apple.CoreML/model.mlmodel"}}}, open(root + "/Manifest.json", "w"))
