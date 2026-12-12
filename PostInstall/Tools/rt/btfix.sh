#!/bin/sh
# gupaixao's "cause 2" (WhateverXe #239, 2026-12-11): the Metal driver always programs 31 binding table entries to prefetch
# in the compute interface descriptor; the hardware prefetches junk and faults. One immediate in the driver is changed from
# 0x...001f to 0x...0000 (file offset 0x3904a, the third byte of  49 bb 1f 00 ff ff ff ff 00 00).
#   sh btfix.sh build [dir]       copy of /Library/GPUBundles/WexRT with the byte changed, signed with the wex-signing chain
#                                 (asks for the key's passphrase), default dir ~/gpu-tools/btfix; nothing is installed
#   sudo sh btfix.sh install [dir]  swaps it in, keeps the old one as WexRT.beforebt, puts it back by itself if
#                                 programs with library validation lose the GPU (lv.sh). Nothing runs on the GPU.
#   sudo sh btfix.sh restore      puts WexRT.beforebt back
set -u
here=$(cd "$(dirname "$0")" && pwd)
bundles=/Library/GPUBundles
name=AppleIntelTGLGraphicsMTLDriver
exe=WexRT/$name.bundle/Contents/MacOS/$name
off=$((0x3904a))
# the file is checked on its own: inside its bundle codesign also wants the sealed resources the original had
verify() { c=$(mktemp /tmp/btfix.v.XXXXXX) && cp "$1" "$c" && codesign -v "$c"; r=$?; rm -f "$c"; return $r; }
case ${1:-} in
build)
    out=${2:-$HOME/gpu-tools/btfix}; out=${out%/}
    ca=${WEXCA:-$HOME/gpu-tools/wex-signing}
    rcodesign=${RCODESIGN:-$HOME/gpu-tools/dl-rcodesign/apple-codesign-0.29.0-x86_64-apple-darwin/rcodesign}
    openssl=openssl; [ -x /opt/local/bin/openssl ] && openssl=/opt/local/bin/openssl
    [ -f "$ca/leaf.key.enc" ] && [ -x "$rcodesign" ] || { echo "STOP: no signing chain or rcodesign"; exit 1; }
    f=$out/$exe
    if [ -f "$f" ] && [ -z "${REBUILD:-}" ]; then verify "$f" && echo "already built: $out (REBUILD=1 to start over)" && exit 0; fi
    umask 022; mkdir -p "$out" && cp -R "$bundles/WexRT" "$out/WexRT" || exit 1
    python3 -I - "$f" "$off" <<'EOF' || { echo "STOP: the driver does not have the expected bytes"; exit 1; }
import sys
p, off = sys.argv[1], int(sys.argv[2])
d = bytearray(open(p, "rb").read())
pat = bytes.fromhex("49bb1f00ffffffff0000")
if d.count(pat) != 1 or d.find(pat) + 2 != off: raise SystemExit(1)
d[off] = 0
open(p, "wb").write(d)
EOF
    tmp=$(mktemp -d /tmp/btfix.XXXXXX); trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
    (umask 077; "$openssl" pkey -in "$ca/leaf.key.enc" ${WEXCA_PASS:+-passin "$WEXCA_PASS"} -out "$tmp/leaf.key") || exit 1
    "$rcodesign" sign -C /dev/null --timestamp-url none --pem-file "$tmp/leaf.key" --pem-file "$ca/leaf.cert.pem" \
        --pem-file "$ca/intermediate.cert.pem" --pem-file "$ca/root.cert.pem" "$f" "$tmp/exe" > "$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
    cp "$tmp/exe" "$f"; chmod 755 "$f"
    verify "$f" || exit 1
    echo "built $out (one byte differs from the installed driver; the same file with the byte put back is identical to it)" ;;
install)
    [ "$(id -u)" = 0 ] || { echo "STOP: run with sudo"; exit 1; }
    user=${SUDO_USER:?run with sudo from your own account}
    new=${2:-$HOME/gpu-tools/btfix}/WexRT
    [ -d "$new" ] || { echo "STOP: no $new (sh btfix.sh build)"; exit 1; }
    verify "$new/${exe#WexRT/}" || exit 1
    [ ! -e "$bundles/WexRT.beforebt" ] && [ ! -e "$bundles/WexRT.new" ] || { echo "STOP: WexRT.beforebt or WexRT.new exists"; exit 1; }
    cp -R "$new" "$bundles/WexRT.new" && chown -R root:wheel "$bundles/WexRT.new" || exit 1
    mv "$bundles/WexRT" "$bundles/WexRT.beforebt" && mv "$bundles/WexRT.new" "$bundles/WexRT" || exit 1
    if sudo -u "$user" sh "$here/lv.sh"; then echo "installed; the previous copy is $bundles/WexRT.beforebt"
    else mv "$bundles/WexRT" "$bundles/WexRT.bt.$$" && mv "$bundles/WexRT.beforebt" "$bundles/WexRT"
         echo "STOP: library validation check failed, the previous copy is back"; exit 1; fi ;;
restore)
    [ "$(id -u)" = 0 ] || { echo "STOP: run with sudo"; exit 1; }
    [ -d "$bundles/WexRT.beforebt" ] || { echo "STOP: no WexRT.beforebt"; exit 1; }
    mv "$bundles/WexRT" "$bundles/WexRT.bt.$$" && mv "$bundles/WexRT.beforebt" "$bundles/WexRT" && echo "previous copy is back" ;;
*) echo "usage: sh btfix.sh build [dir] | sudo sh btfix.sh install [dir] | sudo sh btfix.sh restore"; exit 2 ;;
esac
