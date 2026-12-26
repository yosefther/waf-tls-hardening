#!/usr/bin/env bash
# Switch the WAF between blocking (On) and detection-only (DetectionOnly).
set -euo pipefail
case "${1:-}" in
  On|DetectionOnly) ;;
  *) echo "usage: sudo waf-mode On|DetectionOnly" >&2; exit 2 ;;
esac
echo "SecRuleEngine $1" > /etc/nginx/modsec/engine.conf
nginx -t -q 2>/dev/null || nginx -t
systemctl reload nginx
echo "WAF mode: $1"
