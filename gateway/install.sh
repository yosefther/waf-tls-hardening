#!/usr/bin/env bash
# Configure the gateway VM (Ubuntu 24.04). Safe to run again.
# Usage: sudo gateway/install.sh TLS_DIR   (holds server.crt and server.key)
set -euo pipefail
tls=$(realpath "${1:?usage: install.sh TLS_DIR}")
root=$(cd "$(dirname "$0")/.." && pwd)
crs_version=4.25.3
crs_sha256=1cadbaa1fd9b916d0f55a7645a64912695bbfaa9468700c41e4dae01c96dc3c7

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq nginx libnginx-mod-http-modsecurity nftables curl >/dev/null

archive=$(mktemp)
trap 'rm -f "$archive"' EXIT
curl -fsSL -o "$archive" "https://github.com/coreruleset/coreruleset/releases/download/v$crs_version/coreruleset-$crs_version-minimal.tar.gz"
echo "$crs_sha256  $archive" | sha256sum -c --quiet
install -d /etc/nginx/modsec "/etc/nginx/modsec/crs-$crs_version"
tar xzf "$archive" -C "/etc/nginx/modsec/crs-$crs_version" --strip-components=1 --no-same-owner
cp "/etc/nginx/modsec/crs-$crs_version/crs-setup.conf.example" "/etc/nginx/modsec/crs-$crs_version/crs-setup.conf"
# Rule 901181 needs libmodsecurity 3.0.16; Ubuntu 24.04 has 3.0.12 and cannot
# parse it. It only exempts XML attributes from inspection, so removing it makes
# the WAF stricter, not weaker.
sed -i '/^SecRule TX:crs_xml_attr_inspect "@eq 0"/,/^$/d' \
  "/etc/nginx/modsec/crs-$crs_version/rules/REQUEST-901-INITIALIZATION.conf"
ln -sfn "crs-$crs_version" /etc/nginx/modsec/crs

install -m 644 "$root/gateway/waf/main.conf" "$root/gateway/waf/crs-overrides.conf" /etc/nginx/modsec/
install -m 755 "$root/gateway/waf/set-mode.sh" /usr/local/sbin/waf-mode
[[ -f /etc/nginx/modsec/engine.conf ]] || echo "SecRuleEngine On" > /etc/nginx/modsec/engine.conf

install -d -m 700 /etc/nginx/tls
install -m 644 "$tls/server.crt" /etc/nginx/tls/server.crt
install -m 600 "$tls/server.key" /etc/nginx/tls/server.key

install -m 644 "$root/gateway/nginx/waf-gateway.conf" /etc/nginx/conf.d/waf-gateway.conf
rm -f /etc/nginx/sites-enabled/default
nginx -t -q
systemctl enable -q nginx
systemctl restart nginx

install -m 755 "$root/infrastructure/nftables/gateway.nft" /etc/nftables.conf
nft -c -f /etc/nftables.conf
systemctl enable -q nftables
systemctl restart nftables
echo "gateway installed"
