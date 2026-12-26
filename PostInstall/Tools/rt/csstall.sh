#!/bin/sh
# EXPERIMENT against the WindowServer GPU hang (signatures 803/813): a command streamer stall after every 10 draws, in
# WindowServer only. What and why: csstall.py. Not proven to help: compare the number of .gpuRestart files after days of use.
#   sh csstall.sh build [dir]       patched copy of /Library/GPUBundles/WexRT, checked on the CPU and signed with the
#                                   wex-signing chain (asks for the key's passphrase), default dir ~/gpu-tools/csstall
#   sudo sh csstall.sh install [dir]  swaps it in, keeps the old one as WexRT.beforecs, puts it back by itself if programs
#                                   with library validation lose the GPU (lv.sh). WindowServer takes it at the next start.
#   sudo sh csstall.sh restore      puts WexRT.beforecs back
# No desktop after installing: start once without -wexrt in boot-args (the plain driver is used), then restore.
set -u
here=$(cd "$(dirname "$0")" && pwd)
bundles=/Library/GPUBundles
name=AppleIntelTGLGraphicsMTLDriver
exe=WexRT/$name.bundle/Contents/MacOS/$name
# the file is checked on its own: inside its bundle codesign also wants the sealed resources the original had
verify() { c=$(mktemp /tmp/csstall.v.XXXXXX) && cp "$1" "$c" && codesign -v "$c"; r=$?; rm -f "$c"; return $r; }
case ${1:-} in
build)
    out=${2:-$HOME/gpu-tools/csstall}; out=${out%/}
    ca=${WEXCA:-$HOME/gpu-tools/wex-signing}
    rcodesign=${RCODESIGN:-$HOME/gpu-tools/dl-rcodesign/apple-codesign-0.29.0-x86_64-apple-darwin/rcodesign}
    openssl=openssl; [ -x /opt/local/bin/openssl ] && openssl=/opt/local/bin/openssl
    [ -f "$ca/leaf.key.enc" ] && [ -x "$rcodesign" ] || { echo "STOP: no signing chain or rcodesign"; exit 1; }
    f=$out/$exe
    if [ -f "$f" ] && [ -z "${REBUILD:-}" ]; then verify "$f" && echo "already built: $out (REBUILD=1 to start over)" && exit 0; fi
    # an unfinished or older build is moved aside, never copied into and never deleted
    [ ! -e "$out/WexRT" ] || mv "$out/WexRT" "$out/WexRT.old.$$" || exit 1
    umask 022; mkdir -p "$out" && cp -R "$bundles/WexRT" "$out/WexRT" || exit 1
    python3 -I "$here/csstall.py" "$f" || exit 1
    tmp=$(mktemp -d /tmp/csstall.XXXXXX); trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
    # an ad-hoc signed copy runs on a made-up encoder: 10 draws, one stall, and nothing in any other program
    cp "$f" "$tmp/$name" && codesign -f -s - "$tmp/$name" 2>/dev/null && cp -R "$out/WexRT/$name.bundle" "$tmp/b.bundle" &&
        cp "$tmp/$name" "$tmp/b.bundle/Contents/MacOS/$name" || exit 1
    for p in WindowServer other; do
        clang -arch x86_64 "$here/csstall_check.c" -o "$tmp/$p" && "$tmp/$p" "$tmp/b.bundle/Contents/MacOS/$name" || { echo "STOP: check failed"; exit 1; }
    done
    (umask 077; "$openssl" pkey -in "$ca/leaf.key.enc" ${WEXCA_PASS:+-passin "$WEXCA_PASS"} -out "$tmp/leaf.key") || exit 1
    "$rcodesign" sign -C /dev/null --timestamp-url none --pem-file "$tmp/leaf.key" --pem-file "$ca/leaf.cert.pem" \
        --pem-file "$ca/intermediate.cert.pem" --pem-file "$ca/root.cert.pem" "$f" "$tmp/exe" > "$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
    python3 -I -c 'import sys; a, b = (open(p, "rb").read()[0x10d0:0x4a8000] for p in sys.argv[1:]); sys.exit(a != b)' \
        "$f" "$tmp/exe" || { echo "STOP: signing changed the code"; exit 1; }
    cp "$tmp/exe" "$f"; chmod 755 "$f"
    verify "$f" || exit 1
    echo "built $out" ;;
install)
    [ "$(id -u)" = 0 ] || { echo "STOP: run with sudo"; exit 1; }
    user=${SUDO_USER:?run with sudo from your own account}
    new=${2:-$HOME/gpu-tools/csstall}/WexRT
    [ -d "$new" ] || { echo "STOP: no $new (sh csstall.sh build)"; exit 1; }
    verify "$new/${exe#WexRT/}" || exit 1
    [ ! -e "$bundles/WexRT.beforecs" ] && [ ! -e "$bundles/WexRT.new" ] || { echo "STOP: WexRT.beforecs or WexRT.new exists"; exit 1; }
    cp -R "$new" "$bundles/WexRT.new" && chown -R root:wheel "$bundles/WexRT.new" || exit 1
    mv "$bundles/WexRT" "$bundles/WexRT.beforecs" && mv "$bundles/WexRT.new" "$bundles/WexRT" || exit 1
    if sudo -u "$user" sh "$here/lv.sh"; then echo "installed; the previous copy is $bundles/WexRT.beforecs"
    else mv "$bundles/WexRT" "$bundles/WexRT.cs.$$" && mv "$bundles/WexRT.beforecs" "$bundles/WexRT"
         echo "STOP: library validation check failed, the previous copy is back"; exit 1; fi ;;
restore)
    [ "$(id -u)" = 0 ] || { echo "STOP: run with sudo"; exit 1; }
    [ -d "$bundles/WexRT.beforecs" ] || { echo "STOP: no WexRT.beforecs"; exit 1; }
    mv "$bundles/WexRT" "$bundles/WexRT.cs.$$" && mv "$bundles/WexRT.beforecs" "$bundles/WexRT" && echo "previous copy is back" ;;
*) echo "usage: sh csstall.sh build [dir] | sudo sh csstall.sh install [dir] | sudo sh csstall.sh restore"; exit 2 ;;
esac
