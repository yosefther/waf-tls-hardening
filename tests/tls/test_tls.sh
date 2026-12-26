#!/usr/bin/env bash
# TLS-01 and TLS-02: certificate, redirect, protocols, ciphers and headers.
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"

handshake() { openssl s_client -connect "$gateway_ip:443" -servername gateway.lab -CAfile "$ca" -verify_return_error "$@" </dev/null 2>&1; }
summary() { grep -E '^ *(New|Protocol *:|Verif)|alert' <<<"$1" | head -3; }

check "certificate validates with the test CA" 200 "$(status "$url/health")"
check "certificate is rejected without the test CA" 60 \
  "$(curl -s -o /dev/null --max-time 10 --resolve "gateway.lab:443:$gateway_ip" "$url/health"; echo $?)"
check "HTTP redirects to HTTPS" "301 https://gateway.lab/health?a=1" \
  "$(curl -s -o /dev/null --max-time 10 -w '%{http_code} %{redirect_url}' "http://$gateway_ip/health?a=1")"
check "TLS 1.2 is accepted" "*TLSv1.2, Cipher is ECDHE*" "$(summary "$(handshake -tls1_2)")"
check "TLS 1.3 is accepted" "*TLSv1.3, Cipher is TLS_*" "$(summary "$(handshake -tls1_3)")"
# Requiring the server's alert proves the refusal came from the gateway, not from
# a local OpenSSL build that cannot offer the old version.
for v in 1 1_1; do
  check "TLS 1.$((${#v} / 3)) is rejected by the gateway" "*alert protocol version*" \
    "$(handshake "-tls$v" -cipher 'DEFAULT:@SECLEVEL=0' | grep -m1 alert)"
done
check "a CBC-only TLS 1.2 client is rejected" "*handshake failure*" \
  "$(handshake -tls1_2 -cipher 'ECDHE-ECDSA-AES128-SHA' | grep -m1 alert)"

for path in "/health" "/health?q=<script>alert(1)</script>"; do
  headers=$(request -g -o /dev/null -D - "$url$path" | tr -d '\r' | tr '[:upper:]' '[:lower:]')
  for h in "strict-transport-security: max-age=86400" "x-content-type-options: nosniff" \
    "x-frame-options: deny" "referrer-policy: no-referrer" "content-security-policy: default-src 'none'; frame-ancestors 'none'"; do
    check "${h%%:*} on $(head -1 <<<"$headers")" "$h" "$(grep "^${h%%:*}:" <<<"$headers")"
  done
done
finish
