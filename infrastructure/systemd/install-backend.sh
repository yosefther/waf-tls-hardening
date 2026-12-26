#!/usr/bin/env bash
# Configure the backend VM (Ubuntu 24.04). Safe to run again.
# Usage: sudo infrastructure/systemd/install-backend.sh
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq postgresql python3-venv nftables curl >/dev/null

id waf-api &>/dev/null || useradd --system --home-dir /opt/waf-backend --shell /usr/sbin/nologin waf-api

# Secrets are generated here once and are readable only by root.
if [[ ! -f /etc/waf-backend/env ]]; then
  install -d -m 700 /etc/waf-backend
  password=$(openssl rand -hex 24)
  (umask 077; cat > /etc/waf-backend/env <<ENV
DATABASE_URL=postgresql+psycopg://waf_api:$password@127.0.0.1:5432/waf_api
API_TOKEN=$(openssl rand -hex 32)
ENV
  )
fi
password=$(sed -n 's|^DATABASE_URL=.*//waf_api:\([^@]*\)@.*|\1|p' /etc/waf-backend/env)
cd /
[[ -n $(sudo -u postgres psql -qAtc "SELECT 1 FROM pg_roles WHERE rolname='waf_api'") ]] ||
  sudo -u postgres createuser waf_api
sudo -u postgres psql -q <<<"ALTER ROLE waf_api LOGIN PASSWORD '$password'"
[[ -n $(sudo -u postgres psql -qAtc "SELECT 1 FROM pg_database WHERE datname='waf_api'") ]] ||
  sudo -u postgres createdb -O waf_api waf_api

install -d /opt/waf-backend/app
rm -rf /opt/waf-backend/app/{app,migrations}
cp -R "$root"/backend/{app,migrations,alembic.ini,requirements.txt} /opt/waf-backend/app/
[[ -d /opt/waf-backend/venv ]] || python3 -m venv /opt/waf-backend/venv
/opt/waf-backend/venv/bin/pip install -q -r /opt/waf-backend/app/requirements.txt
(cd /opt/waf-backend/app; set -a; . /etc/waf-backend/env; set +a; ../venv/bin/alembic upgrade head)

install -m 644 "$root/infrastructure/systemd/waf-backend.service" /etc/systemd/system/
systemctl daemon-reload
systemctl enable -q waf-backend
systemctl restart waf-backend

install -m 755 "$root/infrastructure/nftables/backend.nft" /etc/nftables.conf
nft -c -f /etc/nftables.conf
systemctl enable -q nftables
systemctl restart nftables

for _ in {1..30}; do
  curl -fs -o /dev/null http://10.56.0.20:8000/health && { echo "backend installed"; exit; }
  sleep 1
done
echo "backend did not answer on /health; see journalctl -u waf-backend" >&2
exit 1
