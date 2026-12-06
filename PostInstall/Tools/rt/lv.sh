#!/bin/sh
# Does a program with library validation (Chrome, Apple's own services) still get the GPU from the driver new processes are
# given? An ad-hoc signed driver file is refused in such a program, which then has no Metal device at all, while plain
# test programs work as usual. Only creates the device; nothing runs on the GPU.
#   sh lv.sh        exit 0 only if the device comes from /Library/GPUBundles/WexRT (needs -wexrt, 3 minutes after boot)
set -u
out=$(mktemp -d /tmp/rtlv.XXXXXX); trap 'rm -rf "$out"' EXIT
cat > "$out/lv.m" <<'END'
#import <Metal/Metal.h>
#include <mach-o/dyld.h>
int main(void) { @autoreleasepool {
    id<MTLDevice> d = MTLCreateSystemDefaultDevice();
    if (!d) { puts("library validation: NO Metal device"); return 1; }
    for (uint32_t i = 0; i < _dyld_image_count(); i++)
        if (strstr(_dyld_get_image_name(i), "/GPUBundles/WexRT/")) { printf("library validation: ok, %s\n", d.name.UTF8String); return 0; }
    puts("library validation: new processes are not given the WexRT driver, nothing was checked"); return 1;
} }
END
clang -fobjc-arc -framework Metal -framework Foundation "$out/lv.m" -o "$out/lv" || exit 1
codesign -f -s - -o runtime,library "$out/lv" 2>/dev/null || exit 1
"$out/lv"
