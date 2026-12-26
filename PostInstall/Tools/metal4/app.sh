#!/bin/sh
# Runs a program on the driver copy that bundle.sh built in <dir> (not the installed one), Metal 4 on, with the log.
#   sh app.sh <dir given to bundle.sh> <program> [seconds]     the program is stopped after that many seconds (default 10)
# The log goes to <program>.m4log next to the directory you run this from. This runs on the GPU.
set -u
here=$(cd "$(dirname "$0")" && pwd)
dir=${1:?usage: sh app.sh <dir> <program> [seconds]}; prog=${2:?}; secs=${3:-10}
[ -d "$dir/WexRT/AppleIntelTGLGraphicsMTLDriver.bundle" ] || { echo "STOP: no copy in $dir"; exit 1; }
out=$(mktemp -d /tmp/m4app.XXXXXX); trap 'rm -rf "$out"' EXIT
clang -O2 -dynamiclib -framework CoreFoundation -framework IOKit "$here/../rt/redirect.c" -o "$out/redirect.dylib" || exit 1
log=$(basename "$prog").m4log
RTVERBOSE=1 WEXMETAL4_LOG=1 WEXRT_METAL4=1 WEXPLUGIN="../..$(cd "$dir" && pwd)/WexRT/AppleIntelTGLGraphicsMTLDriver" DYLD_INSERT_LIBRARIES="$out/redirect.dylib" "$prog" > "$log" 2>&1 &
pid=$!
sleep "$secs"
sample $pid 2 -file "$log.sample" > /dev/null 2>&1
kill $pid 2>/dev/null; wait $pid 2>/dev/null
echo "log: $log ($(wc -l < "$log") lines)"
grep -q "wexrt: ray tracing added to $(cd "$dir" && pwd)/WexRT/" "$log" && echo "the copy in $dir was the driver in use" || echo "STOP: the program did NOT use the copy in $dir (the installed driver, or none)"
