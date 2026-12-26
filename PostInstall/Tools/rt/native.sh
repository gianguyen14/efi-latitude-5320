#!/bin/sh
# The native linker (wexlink.mm) against link.py: every test library, Apple's builder library and, when present,
# Apple's sample, linked by both and compared. Compiles only, nothing is sent to the GPU.
set -u
export WEXRT_DISABLE=1      # the libraries must reach the linkers unlinked
here=$(cd "$(dirname "$0")" && pwd)
SAMPLE=${SAMPLE:-$HOME/gpu-tools/apple-rt-sample}
out=${OUT:-$(mktemp -d /tmp/rtnative.XXXXXX)}
[ -n "${OUT:-}" ] || trap 'rm -rf "$out"' EXIT
(cd "$here" && xxd -i builtins.ll) > "$out/builtins.inc" || exit 1
xcrun metal -std=metal4.0 -O2 -S -emit-llvm "$here/tensorops.metal" -o "$out/tensorops.ll" || exit 1
(cd "$out" && xxd -i tensorops.ll) > "$out/tensorops.inc" || exit 1
clang++ -std=c++17 -fobjc-arc -O2 -I "$out" -I "$here" -framework Foundation "$here/wexlink.mm" "$here/wexlink_main.mm" -lz -o "$out/wexlink" || exit 1
swiftc -O "$here/dump.swift" -o "$out/dump" || exit 1
for c in many query inst box render primdata primgeo motion curve all vis pack; do
    "$out/dump" "$here/cases/$c.metal" "$out/$c.metallib" >/dev/null || exit 1
done
cp /System/Library/Frameworks/Metal.framework/Versions/A/Resources/MTLBVHBuilder.metallib "$out/builder.metallib" || exit 1
names="many query inst box render primdata primgeo motion curve all vis pack builder"
if [ -f "$SAMPLE/Renderer/Shaders.metal" ]; then
    for api in metal2 metal3; do
        python3 -I -c 'import sys; s=open(sys.argv[1]+"/Shaders.metal").read().replace("#include \"ShaderTypes.h\"",open(sys.argv[1]+"/ShaderTypes.h").read()); open(sys.argv[2],"w").write(("#define SUPPORTS_METAL_3 1\n" if sys.argv[3]=="metal3" else "")+s)' "$SAMPLE/Renderer" "$out/$api.metal" $api || exit 1
        "$out/dump" "$out/$api.metal" "$out/$api.metallib" >/dev/null || exit 1
        names="$names $api"
    done
fi
failed=0
for n in $names; do
    mkdir -p "$out/py" "$out/cc"; cp "$out/$n.metallib" "$out/py/"; cp "$out/$n.metallib" "$out/cc/"
    s=$(date +%s); python3 -I "$here/link.py" "$here" "$out/py/$n" > "$out/py/$n.log" 2>&1; a=$?; t=$(date +%s)
    "$out/wexlink" "$out/cc/$n" > "$out/cc/$n.log" 2>&1; b=$?; u=$(date +%s)
    if [ $a -ne 0 ] || [ $b -ne 0 ]; then echo "$n: python exit $a, native exit $b"; tail -3 "$out/py/$n.log" "$out/cc/$n.log"; failed=1; continue; fi
    if cmp -s "$out/py/$n.linked.metallib" "$out/cc/$n.linked.metallib"; then same="identical"; else same="DIFFERENT"; failed=1; fi
    echo "$n: $same, $(tail -1 "$out/cc/$n.log"), python $((t-s))s native $((u-t))s"
done
exit $failed
