#!/bin/sh
# Puts the driver copy that bundle.sh built in place of the installed /Library/GPUBundles/WexRT.
#   sudo sh driver.sh install <dir>   <dir> is what bundle.sh was given; the installed copy is kept as WexRT.beforemesh,
#                                     and is put back by itself unless the checks pass (nothing runs on the GPU)
#   sudo sh driver.sh restore         put WexRT.beforemesh back, undone if programs with library validation lose the GPU
# lv.sh is that last check. Copies built by bundle.sh are ad-hoc signed and do not pass it: test them per process
# (redirect.c, WEXPLUGIN) instead of installing them.
# The mesh check needs the adapter that compiles mesh shaders (adapter.sh install) to be in place first.
set -u
here=$(cd "$(dirname "$0")" && pwd)
bundles=/Library/GPUBundles
[ "$(id -u)" = 0 ] || { echo "STOP: run with sudo"; exit 1; }
user=${SUDO_USER:?run with sudo from your own account}
lv() { sudo -u "$user" sh "$here/lv.sh"; }
swap_back() { mv "$bundles/WexRT" "$bundles/WexRT.mesh.$$" && mv "$bundles/WexRT.beforemesh" "$bundles/WexRT" && echo "the previous driver copy is back (the new one: $bundles/WexRT.mesh.$$)"; }
case ${1:-} in
restore)
    [ -d "$bundles/WexRT.beforemesh" ] || { echo "STOP: no $bundles/WexRT.beforemesh"; exit 1; }
    swap_back || exit 1
    lv || { mv "$bundles/WexRT" "$bundles/WexRT.beforemesh" && mv "$bundles/WexRT.mesh.$$" "$bundles/WexRT"
            echo "STOP: restore undone, that copy fails the library validation check"; exit 1; } ;;
install)
    new=${2:?usage: sudo sh driver.sh install <dir>}/WexRT
    codesign -v "$new/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/impostor.dylib" || exit 1
    [ ! -e "$bundles/WexRT.beforemesh" ] && [ ! -e "$bundles/WexRT.new" ] || { echo "STOP: $bundles/WexRT.beforemesh or WexRT.new exists already"; exit 1; }
    cp -R "$new" "$bundles/WexRT.new" && chown -R root:wheel "$bundles/WexRT.new" || exit 1
    mv "$bundles/WexRT" "$bundles/WexRT.beforemesh" || exit 1
    mv "$bundles/WexRT.new" "$bundles/WexRT" || { mv "$bundles/WexRT.beforemesh" "$bundles/WexRT"; exit 1; }
    trap swap_back EXIT
    trap 'exit 1' HUP INT TERM
    lv || { echo "STOP: the library validation check failed"; exit 1; }
    sudo -u "$user" env SYSTEM=1 sh "$here/../mesh/run.sh" || { echo "STOP: the mesh check failed"; exit 1; }
    sudo -u "$user" env SYSTEM=1 sh "$here/../metal4/run.sh" | tee /dev/stderr | grep -q "not executed" || { echo "STOP: the Metal 4 check failed"; exit 1; }
    sudo -u "$user" sh "$here/system.sh" many || { echo "STOP: the ray tracing check failed"; exit 1; }
    trap - EXIT
    echo "installed; the previous driver copy is $bundles/WexRT.beforemesh" ;;
*) echo "usage: sudo sh driver.sh install <dir> | restore"; exit 2 ;;
esac
