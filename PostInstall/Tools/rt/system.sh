#!/bin/sh
# After booting with -wexrt (and waiting 3 minutes): does a plain program, with nothing inserted, get ray tracing?
#   sh system.sh                 compile and encode only (safe)
#   sh system.sh run [case...]   execute on the GPU (can hang the GPU, save your work)
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /tmp/rtsys.XXXXXX); trap 'rm -rf "$out"' EXIT
echo "driver given to new processes: $(ioreg -r -c IntelAccelerator -d 1 -w0 | sed -n 's/.*"MetalPluginName" = "\(.*\)"/\1/p')"
echo "up for: $(( $(date +%s) - $(sysctl -n kern.boottime | sed 's/.*{ sec = \([0-9]*\).*/\1/') )) s"
clang -fobjc-arc -O2 -DPLAIN -framework Metal -framework Foundation "$here/rt_cases.m" -o "$out/program" || exit 1
mode=; if [ "${1:-}" = run ]; then mode=run; shift; fi
all=; [ $# -gt 0 ] || all=yes
[ $# -gt 0 ] || set -- many query inst refit compact box render primdata primgeo primrefit motion curve ift alpha rift
for c in "$@"; do
    "$out/program" "$here/cases/all.metal" $c $mode > "$out/$c.run" 2>&1; rc=$?
    grep -v '^build' "$out/$c.run"
    [ $rc -eq 0 ] || { echo "$c: exit $rc, stopping"; exit 1; }
done
[ -n "$all" ] || exit 0
clang -fobjc-arc -O2 -framework Metal -framework Foundation "$here/vis_check.m" -o "$out/vis" || exit 1
"$out/vis" "$here/cases/vis.metal" $mode 2>&1 | grep -v '^build'
"$out/vis" "$here/cases/vis.metal" split $mode 2>&1 | grep -v '^build'
clang -fobjc-arc -O2 -I "$here" -framework Metal -framework Foundation "$here/pack_check.m" -o "$out/pack" || exit 1
"$out/pack" ${mode:-compile} || exit 1
clang -fobjc-arc -O2 -framework Metal -framework Foundation -framework MetalFX "$here/../metal3/metal3_check.m" -o "$out/fx" || exit 1
TEMPORAL=1 "$out/fx" fx $mode
