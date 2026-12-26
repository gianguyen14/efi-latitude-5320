#!/bin/sh
# Test for the machine learning encoder: Core ML against our .mtlpackage reader on the CPU (no GPU submission),
# or with WEXML_GPU=1 against our kernels on the GPU.
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d) || exit 1
cases="mlp half mix conv math math2 act cmp reduce pool edge edgehalf shapes deconv tokens quant quanth"
python3 -I "$here/mkmodel.py" "$tmp" || exit 1
py=${COREMLPY:-python3}
if "$py" -c "import coremltools, numpy" 2>/dev/null; then   # int8/int4 weights and the operations mkmodel.py cannot write need coremltools
    for script in mkquant mkops mkops2 mkops3 mkmatmul mkfuse; do cases="$cases $("$py" "$here/$script.py" "$tmp" 2>/dev/null | tail -1)"; done
fi
clang++ -std=c++17 -O2 -fobjc-arc ${CHECKFLAGS:-} "$here/check.mm" -framework Foundation -framework CoreML -framework Metal -o "$tmp/check" || exit 1
for n in $cases; do
    xcrun metal-package-builder "$tmp/$n.mlpackage" -o "$tmp/$n.mtlpackage" >/dev/null || exit 1
done
"$tmp/check" "$tmp" $cases; status=$?
rm -rf "$tmp"
exit $status
