#!/usr/bin/env bash
# INFRA-01 and INFRA-02: isolation, proxying, CRUD and the systemd service.
# With --reboot, reboots the backend VM first and checks that data survives.
set -uo pipefail
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/../lib.sh"

token=$(on_vm backend 'sudo sed -n s/^API_TOKEN=//p /etc/waf-backend/env')
api() { # METHOD PATH [JSON] -> "status body"; the token stays out of argv
  local data=(); [[ -z ${3:-} ]] || data=(-H 'Content-Type: application/json' -d "$3")
  request -X "$1" -w '\n%{http_code}' "${data[@]}" -K - "$url$2" <<<"header = \"Authorization: Bearer $token\"" |
    { mapfile -t l; echo "${l[-1]} ${l[*]:0:${#l[@]}-1}"; }
}

created=$(api POST /items '{"name":"Lab check","description":"A normal item"}')
check "create an item through the gateway" '201 *"name":"Lab check"*' "$created"
id=$(sed -n 's/.*"id":\([0-9]*\).*/\1/p' <<<"$created")

if [[ ${1:-} == --reboot ]]; then
  before=$(on_vm backend cat /proc/sys/kernel/random/boot_id)
  on_vm backend 'sudo systemctl reboot' || true
  after=$before
  for _ in {1..60}; do
    sleep 2
    after=$(on_vm backend cat /proc/sys/kernel/random/boot_id 2>/dev/null) && [[ $after != "$before" ]] && break
  done
  check "backend VM rebooted" "changed" "$([[ -n $after && $after != "$before" ]] && echo changed || echo unchanged)"
  for _ in {1..30}; do [[ $(status "$url/health") == 200 ]] && break; sleep 1; done
fi

check "read it back" '200 *"name":"Lab check"*' "$(api GET "/items/$id")"
check "update it (PATCH passes the WAF)" '200 *"name":"Renamed"*' "$(api PATCH "/items/$id" '{"name":"Renamed"}')"
check "delete it (DELETE passes the WAF)" "204 *" "$(api DELETE "/items/$id")"
check "requests without a token are refused" 401 "$(status "$url/items")"

check "gateway reaches the backend on the private network" '{"status":"ok"}' \
  "$(on_vm gateway "curl -sS --max-time 5 http://$backend_ip:8000/health")"
drops() { on_vm backend 'sudo nft list chain inet waf_filter input' | sed -n 's/.*dport 8000 counter packets \([0-9]*\).*/\1/p'; }
before=$(drops)
check "client cannot connect directly to the backend (curl exit 28, timeout)" 28 \
  "$(curl -s --max-time 4 "http://$backend_ip:8000/health" >/dev/null; echo $?)"
check "the backend firewall rule dropped that attempt" yes "$( (($(drops) > before)) && echo yes || echo no)"
check "PostgreSQL listens on loopback only" "127.0.0.1:5432" \
  "$(on_vm backend "ss -Hltn 'sport = :5432'" | awk '{print $4}' | grep -v '^\[::1\]' | sort -u)"

check "service is active and enabled" $'active\nenabled' "$(on_vm backend 'systemctl is-active waf-backend; systemctl is-enabled waf-backend')"
check "service runs as the dedicated account" waf-api "$(on_vm backend 'ps -o user= -p "$(systemctl show -P MainPID waf-backend)"')"
check "service account cannot log in" "*nologin" "$(on_vm backend 'getent passwd waf-api')"
check "logs are in journalctl for this boot" "*Uvicorn running on http://$backend_ip:8000*" \
  "$(on_vm backend 'sudo journalctl -b -u waf-backend --no-pager -o cat' | grep 'Uvicorn running' | tail -1)"
check "firewall is enabled on both VMs" "enabled enabled" \
  "$(on_vm gateway 'systemctl is-enabled nftables') $(on_vm backend 'systemctl is-enabled nftables')"
finish
