#!/bin/sh
# Every GPU check, one after another, stopping at the first that fails (save your work first: a bad one can hang the GPU).
#   sh gpu_all.sh <dir>     through the driver copy ../rt/bundle.sh built in <dir>
#   sh gpu_all.sh           the installed driver where a test can use it
# The log is kept in ~/gpu-tools/gpu_all.log.
set -u
here=$(cd "$(dirname "$0")" && pwd)
log=$HOME/gpu-tools/gpu_all.log; : > "$log"
if [ $# -gt 0 ]; then export BUNDLES=$(cd "$1" && pwd); else export SYSTEM=1; fi
step() {
    name=$1; shift
    printf '== %s\n' "$name" | tee -a "$log"
    "$@" > "$log.step" 2>&1; rc=$?
    cat "$log.step" >> "$log"
    grep -v '^rtshim\|^redirect\|^wexrt\|^build' "$log.step" | grep -i 'wrong\|refused\|fail\|error\|stop\|dB\|MiB' | cut -c1-160
    [ $rc -eq 0 ] || { echo "STOP: $name failed (exit $rc), see $log"; exit 1; }
}
step features    sh "$here/features.sh" run
step flags       sh "$here/flags.sh" run
step dylib       sh "$here/../rt/dylib.sh" run
step recursion   sh "$here/../rt/rec.sh" run
step "render added functions" sh "$here/../rt/rendadd.sh" run
for m in linked binary added; do step "tables in argument buffers ($m)" env MODE=$m sh "$here/../rt/argtab.sh" run; done
for c in full cells object objects threads indirect indirectobject toomany arrays mixed large full1024 odd lines points; do
    step "mesh $c" sh "$here/../mesh/run.sh" run $c
done
if [ -n "${BUNDLES:-}" ]; then step raytracing sh "$here/../rt/redirect.sh" run
else step raytracing sh "$here/../rt/system.sh" run; fi
unset SYSTEM
step "MetalFX and MTLIO (installed driver)" sh "$here/run.sh" run
echo "all passed; log in $log"
