#!/bin/sh
# Makes a private signing chain and the AMFIAnchor injector kext that tells the kernel to trust it.
#   sh ca.sh [directory]       default ~/gpu-tools/wex-signing; asks for a passphrase for the signing key
# Whatever is signed with that key gets platform trust on a machine booted with the injector. Keep the directory private,
# never put it in the repository. Only the signing key is kept, under the passphrase; the two CA keys are thrown away
# once the chain is issued, so a new chain means a new injector and a reboot.
# AMFIANCHOR: checkout of github.com/b00t0x/AMFIAnchor (default ~/gpu-tools/dl-amfianchor/AMFIAnchor)
set -eu
umask 077
repo=${AMFIANCHOR:-$HOME/gpu-tools/dl-amfianchor/AMFIAnchor}
out=${1:-$HOME/gpu-tools/wex-signing}
openssl=openssl; [ -x /opt/local/bin/openssl ] && openssl=/opt/local/bin/openssl
[ -f "$repo/Docs/signing-ca.cnf" ] || { echo "STOP: no AMFIAnchor checkout in $repo"; exit 1; }
[ ! -e "$out" ] || { echo "STOP: $out exists already"; exit 1; }
tmp=$(mktemp -d /tmp/wexca.XXXXXX); trap 'rm -rf "$tmp"' EXIT; trap 'exit 1' HUP INT TERM
mkdir "$out"
cnf=$repo/Docs/signing-ca.cnf
key() { "$openssl" genpkey -quiet -algorithm RSA -pkeyopt rsa_keygen_bits:"$1" -out "$2"; }
request() { "$openssl" req -new -sha256 -key "$1" -subj "$2" -config "$cnf" -out "$3"; }
key 4096 "$tmp/root.key"
"$openssl" req -new -x509 -sha256 -days 3650 -key "$tmp/root.key" -subj '/CN=WexRT Local Root CA' -config "$cnf" -extensions root_ca -out "$out/root.cert.pem"
key 4096 "$tmp/mid.key"
request "$tmp/mid.key" '/CN=WexRT Local Code Signing CA' "$tmp/mid.csr"
"$openssl" x509 -req -sha256 -days 3650 -in "$tmp/mid.csr" -CA "$out/root.cert.pem" -CAkey "$tmp/root.key" -set_serial 2 -extfile "$cnf" -extensions intermediate_ca -out "$out/intermediate.cert.pem" 2>/dev/null
key 2048 "$tmp/leaf.key"
request "$tmp/leaf.key" '/CN=WexRT Local Software Signing' "$tmp/leaf.csr"
"$openssl" x509 -req -sha256 -days 3650 -in "$tmp/leaf.csr" -CA "$out/intermediate.cert.pem" -CAkey "$tmp/mid.key" -set_serial 3 -extfile "$cnf" -extensions code_signing -out "$out/leaf.cert.pem" 2>/dev/null
"$openssl" verify -CAfile "$out/root.cert.pem" -untrusted "$out/intermediate.cert.pem" "$out/leaf.cert.pem" >/dev/null
echo "passphrase for the signing key:"
"$openssl" pkey -in "$tmp/leaf.key" -aes256 ${WEXCA_PASS:+-passout "$WEXCA_PASS"} -out "$out/leaf.key.enc"
PATH=$(dirname "$(command -v "$openssl")"):$PATH python3 -I "$repo/tools/make_injector.py" --certificate "$out/root.cert.pem" \
    --bundle "$out/WexAnchor.kext" --bundle-id local.wexrt.WexAnchor --anchor-id local.wexrt.code-signing >/dev/null
echo "made $out: signing key (under the passphrase), certificates, WexAnchor.kext"
