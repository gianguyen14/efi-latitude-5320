#!/bin/sh
# Metal 4 emulation (rt/metal4.mm): known work, compared with the CPU.
#   sh run.sh               build objects and replay them into Metal 3 command buffers; nothing is committed to the GPU
#   sh run.sh run [case]    execute on the GPU (cases in check.m; can hang the GPU, save your work)
#   SYSTEM=1 ...            nothing inserted: what is installed (needs WexRT.metal4 and the driver copy with metal4.mm)
#   BUNDLES=<dir> ...       the driver copy bundle.sh built in <dir>, loaded into the test process
#   WEXMETAL4_LOG=1         say what the emulation does
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/metal4.XXXXXX) || exit 1
trap 'rm -rf "$out"' EXIT
clang -fobjc-arc -O2 -Wall -Wno-missing-braces -framework Foundation -framework Metal -framework QuartzCore -framework CoreML "$here/check.m" -o "$out/check" || exit 1
# the model of the machine learning case
python3 -I "$here/mlcpu/mkmodel.py" "$out" && export WEXML_DIR="$out"
py=${COREMLPY:-python3}   # more models, when coremltools can be imported: int8/int4 weights, operations mkmodel.py cannot write
if "$py" -c "import coremltools, numpy" 2>/dev/null; then
    extra=""
    for script in mkquant mkops mkops2 mkops3 mkmatmul mkfuse; do extra="$extra $("$py" "$here/mlcpu/$script.py" "$out" 2>/dev/null | tail -1)"; done
    export WEXML_EXTRA="$extra"
fi
# classifiers that macOS carries, when they are there: models nobody wrote for this test
n=0
for m in /Library/Trial/v7/AssetStore/assets/*/*/content/BlackPearlM*.mlpackage \
    /System/Library/PrivateFrameworks/MCCKitCategorization_macOS.framework/Versions/A/Resources/BlackPearlAssets/*/*/BlackPearlSender.mlpackage; do
    [ -d "$m" ] && n=$((n+1)) && ln -s "$m" "$out/real$n.mlpackage"
done
for m in "$out"/*.mlpackage; do xcrun metal-package-builder "$m" -o "${m%.mlpackage}.mtlpackage" >/dev/null || unset WEXML_DIR; done
case "${1:-}" in run) ;; *) export WEXMETAL4_DRYRUN=1 ;; esac
[ -z "${SYSTEM:-}" ] || { WEXM4_MESH=1 WEXRT_METAL4=1 "$out/check" "$@"; exit; }
if [ -n "${BUNDLES:-}" ]; then
    [ -d "$BUNDLES/WexRT/AppleIntelTGLGraphicsMTLDriver.bundle" ] || { echo "STOP: no copy in $BUNDLES (sh ../rt/bundle.sh $BUNDLES)"; exit 1; }
    clang -O2 -dynamiclib -framework CoreFoundation -framework IOKit "$here/../rt/redirect.c" -o "$out/redirect.dylib" || exit 1
    WEXM4_MESH=1 WEXRT_METAL4=1 WEXPLUGIN="../..$(cd "$BUNDLES" && pwd)/WexRT/AppleIntelTGLGraphicsMTLDriver" DYLD_INSERT_LIBRARIES="$out/redirect.dylib" "$out/check" "$@"
    exit
fi
clang++ -std=c++17 -fobjc-arc -O2 -Wall -Wno-protocol -Wno-incomplete-implementation -Wno-property-attribute-mismatch -Wno-objc-protocol-property-synthesis -DWEXMETAL4TEST -dynamiclib -framework Foundation -framework Metal "$here/../rt/metal4.mm" -o "$out/metal4.dylib" || exit 1
WEXRT_DISABLE=1 DYLD_INSERT_LIBRARIES="$out/metal4.dylib" "$out/check" "$@"
