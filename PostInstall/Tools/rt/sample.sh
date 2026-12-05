#!/bin/sh
# Apple's path tracing sample on the linked software ray tracing. Needs the sample downloaded from
# developer.apple.com ("Accelerating ray tracing using Metal"); set SAMPLE to its folder.
#   sh sample.sh            build and create the pipelines only (safe)
#   sh sample.sh run        render on the GPU in a window, save PNGs (can hang the GPU, save your work)
#   sh sample.sh app        build ~/gpu-tools/RTSample.app, which uses the installed system driver (no shim); safe,
#                           opening the app renders on the GPU
set -u
here=$(cd "$(dirname "$0")" && pwd)
SAMPLE=${SAMPLE:-$HOME/gpu-tools/apple-rt-sample}
[ -f "$SAMPLE/Renderer/Shaders.metal" ] || { echo "STOP: sample not found in $SAMPLE"; exit 1; }
out=$(mktemp -d /tmp/rtsample.XXXXXX)
trap 'rm -rf "$out"' EXIT
swiftc -O "$here/dump.swift" -o "$out/dump" || exit 1
export WEXRT_DISABLE=1      # the installed driver must not link while the shaders are only being compiled to a file
clang -fobjc-arc -O2 -dynamiclib -framework Metal -framework Foundation "-DRTDIR=\"$here\"" "$here/rtshim.m" -lz -o "$out/rtshim.dylib" || exit 1
mkdir -p "$HOME/gpu-snapshots"
if [ "${1:-}" = app ]; then
    app=$HOME/gpu-tools/RTSample.app
    python3 -I -c 'import sys; s=open(sys.argv[1]+"/Shaders.metal").read().replace("#include \"ShaderTypes.h\"",open(sys.argv[1]+"/ShaderTypes.h").read()); open(sys.argv[2],"w").write("#define SUPPORTS_METAL_3 1\n"+s)' "$SAMPLE/Renderer" "$out/s.metal" || exit 1
    rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    "$out/dump" "$out/s.metal" "$app/Contents/Resources/default.metallib" >/dev/null || exit 1
    clang++ -fobjc-arc -O2 -std=c++17 -w -DSUPPORTS_METAL_3=1 -I "$SAMPLE/Renderer" "$here/sample_main.mm" "$SAMPLE/Renderer/Renderer.mm" "$SAMPLE/Renderer/Scene.mm" "$SAMPLE/Renderer/Transforms.mm" \
        -framework Cocoa -framework Metal -framework MetalKit -framework ImageIO -framework QuartzCore -o "$app/Contents/MacOS/RTSample" || exit 1
    /usr/libexec/PlistBuddy -c "Add CFBundleExecutable string RTSample" -c "Add CFBundleIdentifier string dev.wex.rtsample" -c "Add CFBundlePackageType string APPL" -c "Add NSHighResolutionCapable bool true" "$app/Contents/Info.plist" >/dev/null || exit 1
    codesign -f -s - "$app" || exit 1
    env -u WEXRT_DISABLE "$app/Contents/MacOS/RTSample" check || exit 1
    echo "built $app"; exit 0
fi
# WEXRT_DISABLE stays set: two copies of the hooks (inserted shim and installed driver) must not stack
for api in metal2 metal3; do
    def=; [ $api = metal3 ] && def=-DSUPPORTS_METAL_3=1
    mkdir "$out/$api"
    # no Metal command line toolchain needed: compile the shaders through the device, with the header inlined
    python3 -I -c 'import sys; s=open(sys.argv[1]+"/Shaders.metal").read().replace("#include \"ShaderTypes.h\"",open(sys.argv[1]+"/ShaderTypes.h").read()); open(sys.argv[2],"w").write(("#define SUPPORTS_METAL_3 1\n" if sys.argv[3] else "")+s)' "$SAMPLE/Renderer" "$out/$api/s.metal" "$def" || exit 1
    "$out/dump" "$out/$api/s.metal" "$out/$api/default.metallib" >/dev/null || exit 1
    clang++ -fobjc-arc -O2 -std=c++17 -w $def -I "$SAMPLE/Renderer" "$here/sample_main.mm" "$SAMPLE/Renderer/Renderer.mm" "$SAMPLE/Renderer/Scene.mm" "$SAMPLE/Renderer/Transforms.mm" \
        -framework Cocoa -framework Metal -framework MetalKit -framework ImageIO -framework QuartzCore -o "$out/$api/sample" || exit 1
    for spheres in 0 1; do      # without and with the sample's custom sphere intersection function
        name=$api; [ $spheres = 1 ] && name=$api-spheres
        arg=check; [ "${1:-}" = run ] && arg="$HOME/gpu-snapshots/rt-sample-$name.png"
        echo "== $name"
        SPHERES=$spheres DYLD_INSERT_LIBRARIES="$out/rtshim.dylib" "$out/$api/sample" "$arg" || { echo "$name: exit $?, stopping"; exit 1; }
    done
done
