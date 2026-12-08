#!/bin/sh
# CPU reference test for the machine learning encoder. No GPU submission.
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d) || exit 1
python3 -I "$here/mkmodel.py" "$tmp/t.mlpackage" || exit 1
clang -O2 -fobjc-arc "$here/check.m" -framework Foundation -framework CoreML -framework MetalPerformanceShadersGraph -o "$tmp/check" || exit 1
xcrun metal-package-builder "$tmp/t.mlpackage" -o "$tmp/t.mtlpackage" >/dev/null || exit 1
"$tmp/check" "$tmp/t.mlpackage" "$tmp/t.mtlpackage"; status=$?
rm -rf "$tmp"
exit $status
