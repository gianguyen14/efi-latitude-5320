#!/bin/sh
# The same plain program, signed with App Sandbox and the hardened runtime, with the shim inserted: does the linking
# still work there? Compiles and encodes only. The python build of the shim is the control (it should fail).
#   sh sandbox.sh                compile and encode only (safe)
#   sh sandbox.sh run [case...]  execute on the GPU inside the sandbox (can hang the GPU, save your work)
# Creates ~/Library/Containers/dev.wex.rtsandboxtest.
set -u
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d /private/tmp/rtsbx.XXXXXX)
trap 'rm -rf "$out"' EXIT
sh "$here/build-shim.sh" "$out/native.dylib" native || exit 1
sh "$here/build-shim.sh" "$out/python.dylib" || exit 1
cat > "$out/probe.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
int sandbox_check(pid_t, const char *, int, ...);
__attribute__((constructor)) static void probe(void) {
    char d[] = "/tmp/wexprobe.XXXXXX"; int tmp = mkdtemp(d) != 0; if (tmp) rmdir(d);
    fprintf(stderr, "sandboxed: %s, can write /tmp: %s, may start processes: %s\n", sandbox_check(getpid(), 0, 0) ? "yes" : "NO", tmp ? "yes" : "no", sandbox_check(getpid(), "process-fork", 0) ? "no" : "yes");
}
C
cat > "$out/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>dev.wex.rtsandboxtest</string><key>CFBundleName</key><string>rtsandboxtest</string></dict></plist>
P
cat > "$out/ent.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.cs.allow-dyld-environment-variables</key><true/>
<key>com.apple.security.cs.disable-library-validation</key><true/>
<key>com.apple.security.temporary-exception.files.absolute-path.read-only</key><array><string>$out/</string><string>$here/</string></array>
</dict></plist>
P
clang -c "$out/probe.c" -o "$out/probe.o" || exit 1
clang -fobjc-arc -O2 -DPLAIN -framework Metal -framework Foundation "$here/rt_cases.m" "$out/probe.o" -Wl,-sectcreate,__TEXT,__info_plist,"$out/Info.plist" -o "$out/program" || exit 1
codesign -f -s - -o runtime --entitlements "$out/ent.plist" "$out/program" || exit 1
cp "$here/cases/all.metal" "$out/all.metal"
mode=; if [ "${1:-}" = run ]; then mode=run; shift; fi
[ $# -gt 0 ] || set -- many query inst refit compact box render primdata primgeo primrefit motion curve ift alpha
failed=0
for c in "$@"; do
    RTVERBOSE=1 DYLD_INSERT_LIBRARIES="$out/native.dylib" "$out/program" "$out/all.metal" $c $mode > "$out/$c.run" 2>&1; rc=$?
    grep -v '^build' "$out/$c.run"
    grep -q 'rtshim: linked in this process, [1-9]' "$out/$c.run" && ! grep -q 'LEFT AS SHIPPED\|linking failed' "$out/$c.run" || { echo "$c: linking did not happen"; failed=1; }
    [ $rc -eq 0 ] || { echo "$c: exit $rc"; failed=1; [ -n "$mode" ] && { echo "stopping after the first failure"; exit 1; }; }
done
[ -n "$mode" ] && exit $failed
echo "control, shim that needs python:"
RTVERBOSE=1 DYLD_INSERT_LIBRARIES="$out/python.dylib" "$out/program" "$out/all.metal" many 2>&1 | grep -v "^builder pipeline"
exit $failed
