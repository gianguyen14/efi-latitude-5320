#!/bin/sh
# Test for the machine learning encoder: Core ML against our .mtlpackage reader on the CPU (no GPU submission),
# or with WEXML_GPU=1 against our kernels on the GPU.
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d) || exit 1
cases="mlp half mix conv math math2 act cmp reduce pool edge edgehalf shapes deconv tokens quant quanth"
python3 -I "$here/mkmodel.py" "$tmp" || exit 1
py=${COREMLPY:-python3}
if "$py" -c "import coremltools, numpy" 2>/dev/null; then   # int8, int4 and uint4 weights need coremltools to be written
    "$py" "$here/mkquant.py" "$tmp" >/dev/null 2>&1 && cases="$cases fp i8 i4 u4"
fi
clang++ -std=c++17 -O2 -fobjc-arc "$here/check.mm" -framework Foundation -framework CoreML -framework Metal -o "$tmp/check" || exit 1
for n in $cases; do
    xcrun metal-package-builder "$tmp/$n.mlpackage" -o "$tmp/$n.mtlpackage" >/dev/null || exit 1
done
"$tmp/check" "$tmp" $cases; status=$?
rm -rf "$tmp"
exit $status
