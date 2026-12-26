#!/usr/bin/env bash
# WAF-01 and WAF-02: detection-only mode, blocking, and audit log rule IDs.
# Briefly switches the gateway to detection-only, then always restores blocking.
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"
run=$RANDOM$RANDOM
trap 'on_vm gateway "sudo waf-mode On" >/dev/null' EXIT

# Attack requests carry a unique path so their audit entries can be found.
# (id, request) pairs; the pattern is the CRS rule family expected to match.
attacks=(
  "xss|941*|/health/$run-MODE-xss?q=<script>alert(1)</script>"
  "sqli|942*|/health/$run-MODE-sqli?id=1'%20OR%20'1'='1'--%20"
  "traversal|930*|/health/$run-MODE-traversal?file=../../../../etc/passwd"
  "command|932*|/health/$run-MODE-command?cmd=;cat%20/etc/passwd"
)
rule_ids() { # audit entries for a path -> "http_code rule rule ..."
  on_vm gateway "sudo grep -F '$1' /var/log/nginx/modsec_audit.log" | python3 -c '
import json, sys
for line in sys.stdin:
    t = json.loads(line)["transaction"]
    print(t["response"]["http_code"], *sorted({m["details"]["ruleId"] for m in t["messages"]}))' | tail -1
}
run_attacks() { # MODE EXPECTED_STATUS
  local entry name family path
  for entry in "${attacks[@]}"; do
    IFS='|' read -r name family path <<<"$entry"
    path=${path/MODE/$1}
    check "$1: $name request returns $2" "$2" "$(status -g "$url$path")"
    check "$1: $name is in the audit log with a $family rule" "$2 *$family*" "$(rule_ids "${path%%\?*}")"
  done
}

check "nginx runs with ModSecurity and CRS loaded" "*rules loaded inline/local/remote: 0/[1-9]*" \
  "$(on_vm gateway 'systemctl is-active -q nginx && sudo nginx -t 2>&1' | grep 'rules loaded')"

check "switch to detection-only" "WAF mode: DetectionOnly" "$(on_vm gateway 'sudo waf-mode DetectionOnly')"
sleep 2 # let the old nginx workers finish
run_attacks DetectionOnly 404 # reaches the backend, which has no such path

check "switch to blocking" "WAF mode: On" "$(on_vm gateway 'sudo waf-mode On')"
sleep 2
run_attacks On 403
check "On: SQL injection in a JSON body is blocked" 403 \
  "$(status -X POST -H 'Content-Type: application/json' -d "{\"name\":\"x' OR 1=1 UNION SELECT password FROM users-- \"}" "$url/items")"
check "On: a normal request reaches the backend" '{"status":"ok"}' "$(request "$url/health")"
check "audit log holds no bearer tokens" 0 "$(on_vm gateway 'sudo grep -ci "bearer " /var/log/nginx/modsec_audit.log')"
finish
