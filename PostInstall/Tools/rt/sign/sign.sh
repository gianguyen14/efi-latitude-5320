#!/bin/sh
# Signs the libraries a bundle.sh copy replaces with the chain ca.sh made, into a new directory.
#   sh sign.sh <dir given to bundle.sh> [signing directory]      writes <dir>-signed; asks for the key's passphrase
# RCODESIGN: rcodesign 0.29.0 (default under ~/gpu-tools/dl-rcodesign)
set -eu
umask 022
from=${1:?usage: sh sign.sh <dir> [signing directory]}; from=${from%/}
ca=${2:-$HOME/gpu-tools/wex-signing}
rcodesign=${RCODESIGN:-$HOME/gpu-tools/dl-rcodesign/apple-codesign-0.29.0-x86_64-apple-darwin/rcodesign}
openssl=openssl; [ -x /opt/local/bin/openssl ] && openssl=/opt/local/bin/openssl
to=$from-signed
[ -f "$ca/leaf.key.enc" ] || { echo "STOP: no chain in $ca (sh ca.sh)"; exit 1; }
[ -x "$rcodesign" ] || { echo "STOP: no rcodesign at $rcodesign"; exit 1; }
[ ! -e "$to" ] || { echo "STOP: $to exists already"; exit 1; }
tmp=$(mktemp -d /tmp/wexsign.XXXXXX); trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
(umask 077; "$openssl" pkey -in "$ca/leaf.key.enc" ${WEXCA_PASS:+-passin "$WEXCA_PASS"} -out "$tmp/leaf.key")
mkdir "$to"; cp -R "$from/WexRT" "$to/WexRT"
macos=$to/WexRT/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS
for f in impostor_xe.dylib impostor.dylib wexav1.dylib; do
    [ -f "$macos/$f" ] || continue
    "$rcodesign" sign -C /dev/null --timestamp-url none --pem-file "$tmp/leaf.key" --pem-file "$ca/leaf.cert.pem" \
        --pem-file "$ca/intermediate.cert.pem" --pem-file "$ca/root.cert.pem" "$macos/$f" "$tmp/$f" > "$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
    "$rcodesign" verify "$tmp/$f" > "$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
    cp "$tmp/$f" "$macos/$f"; chmod 755 "$macos/$f"
    codesign -v "$macos/$f" || exit 1
done
echo "signed copy in $to"
