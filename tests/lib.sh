# Shared helpers for the lab checks. Run from the client (the libvirt host).
# shellcheck shell=bash disable=SC2034
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
ca=${WAF_LAB_DIR:-$HOME/.cache/waf-lab}/tls/ca.crt
gateway_ip=192.168.56.10
backend_ip=10.56.0.20
url=https://gateway.lab
failures=0

on_vm() { "$root/infrastructure/vm/lab.sh" ssh "$@" </dev/null; }
request() { curl -sS --max-time 10 --cacert "$ca" --resolve "gateway.lab:443:$gateway_ip" "$@"; }
status() { request -o /dev/null -w '%{http_code}' "$@"; }

# check NAME EXPECTED ACTUAL: EXPECTED is a bash pattern.
check() {
  # shellcheck disable=SC2053
  if [[ $3 == $2 ]]; then
    printf 'PASS  %s\n      got: %s\n' "$1" "${3//$'\n'/ | }"
  else
    printf 'FAIL  %s\n      expected: %s\n      got: %s\n' "$1" "$2" "${3//$'\n'/ | }"
    failures=$((failures + 1))
  fi
}
finish() { ((failures == 0)); }
