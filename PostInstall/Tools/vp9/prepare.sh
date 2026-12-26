#!/bin/sh
# Builds XeVP9's library, applies its detour to a copy of the installed Tiger Lake video driver and signs the copy with
# the chain rt/sign/ca.sh made. Nothing in /Library is touched.
#   sh prepare.sh [stage directory]      default ~/gpu-tools/vp9/stage; asks for the signing key's passphrase
# XEVP9: checkout of rodgod-rr/XeVP9 at the reviewed commit below (default ~/gpu-tools/dl-xevp9/XeVP9)
set -eu
umask 022
stage=${1:-$HOME/gpu-tools/vp9/stage}
xevp9=${XEVP9:-$HOME/gpu-tools/dl-xevp9/XeVP9}
commit=717b5d1e182443258da5bebe6b57624fe834cb74
ca=${WEXCA:-$HOME/gpu-tools/wex-signing}
rcodesign=${RCODESIGN:-$HOME/gpu-tools/dl-rcodesign/apple-codesign-0.29.0-x86_64-apple-darwin/rcodesign}
openssl=openssl; [ -x /opt/local/bin/openssl ] && openssl=/opt/local/bin/openssl
name=AppleIntelTGLGraphicsVADriver.bundle
from=/Library/GPUBundles/$name
[ "$(git -C "$xevp9" rev-parse HEAD)" = "$commit" ] && [ -z "$(git -C "$xevp9" status --porcelain)" ] ||
    { echo "STOP: $xevp9 is not the clean reviewed commit"; exit 1; }
[ -f "$ca/leaf.key.enc" ] || { echo "STOP: no chain in $ca"; exit 1; }
[ -x "$rcodesign" ] || { echo "STOP: no rcodesign at $rcodesign"; exit 1; }
[ ! -e "$stage" ] || { echo "STOP: $stage exists already"; exit 1; }
tmp=$(mktemp -d /tmp/vp9.XXXXXX); trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM

# before anything is written, so that a mistyped passphrase leaves nothing behind
(umask 077; "$openssl" pkey -in "$ca/leaf.key.enc" ${WEXCA_PASS:+-passin "$WEXCA_PASS"} -out "$tmp/leaf.key")

cp -R "$xevp9" "$tmp/src"
(cd "$tmp/src" && bash build.sh > "$tmp/log" 2>&1) || { cat "$tmp/log"; exit 1; }
mkdir -p "$stage/$name"; cp -R "$from/Contents" "$stage/$name/Contents"
macos=$stage/$name/Contents/MacOS
python3 -I "$tmp/src/tools/desvio.py" "$from/Contents/MacOS/AppleIntelTGLGraphicsVADriver" "$tmp/driver"
python3 -I "$tmp/src/tools/tglva_dep.py" "$from/Contents/MacOS/TGLVA" "$tmp/TGLVA"
cat "$tmp/driver" > "$macos/AppleIntelTGLGraphicsVADriver"; cat "$tmp/TGLVA" > "$macos/TGLVA"
cp "$tmp/src/build/V9" "$macos/V9"; chmod 755 "$macos"/*

sign() {
    "$rcodesign" sign -C /dev/null --timestamp-url none --pem-file "$tmp/leaf.key" --pem-file "$ca/leaf.cert.pem" \
        --pem-file "$ca/intermediate.cert.pem" --pem-file "$ca/root.cert.pem" "$@" > "$tmp/log" 2>&1 || { cat "$tmp/log"; exit 1; }
}
for f in V9 TGLVA; do sign "$macos/$f" "$tmp/$f.signed"; cat "$tmp/$f.signed" > "$macos/$f"; done
# the bundle signature signs the main executable and seals the rest
sign "$stage/$name" "$tmp/$name"
rm -rf "${stage:?}/$name"; cp -R "$tmp/$name" "$stage/$name"
codesign --verify --deep --strict "$stage/$name"
for f in "$macos"/*; do codesign -dvv "$f" 2>&1 | grep -m1 '^Authority=' | sed "s|^|$(basename "$f"): |"; done
echo "signed driver copy in $stage"
