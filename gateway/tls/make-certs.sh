#!/usr/bin/env bash
# Create a test CA and a gateway certificate. Usage: make-certs.sh OUTPUT_DIR
# Keep OUTPUT_DIR outside the repository. ca.key never goes to a VM.
set -euo pipefail
out=${1:?usage: make-certs.sh OUTPUT_DIR}
umask 077
mkdir -p "$out"
cd "$out"

if [[ ! -f ca.key ]]; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
    -keyout ca.key -out ca.crt -days 365 -subj "/CN=WAF Lab Test CA" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
fi

openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
  -keyout server.key -out server.csr -subj "/CN=gateway.lab" 2>/dev/null
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial \
  -out server.crt -days 90 -extfile <(cat <<'EXT'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=DNS:gateway.lab,IP:192.168.56.10
EXT
) 2>/dev/null
rm server.csr
openssl verify -CAfile ca.crt server.crt
