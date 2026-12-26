#!/usr/bin/env bash
# Run every lab check. Pass --reboot to include the backend reboot check.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
rc=0

# TLS and WAF checks are independent. Integration runs alone, as it may reboot.
tls/test_tls.sh >"$out/tls" 2>&1 & tls=$!
waf/test_waf.sh >"$out/waf" 2>&1 & waf=$!
wait $tls || rc=1
wait $waf || rc=1
echo "== TLS"; cat "$out/tls"
echo "== WAF"; cat "$out/waf"
echo "== Integration ${1:-}"
integration/test_integration.sh "$@" || rc=1

if ((rc == 0)); then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi
exit $rc
