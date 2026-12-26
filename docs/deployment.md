# Deployment

## Requirements

A Linux host with KVM, libvirt, `virt-install`, `xorriso`, `curl`, and
`openssl`, and a user in the `libvirt` group. The VMs use 3 GB of memory.

## Build the lab

```bash
infrastructure/vm/lab.sh up             # create and deploy both VMs
infrastructure/vm/lab.sh deploy         # redeploy after changing files
infrastructure/vm/lab.sh ssh gateway    # or: ssh backend
infrastructure/vm/lab.sh down           # delete the VMs, disks, and networks
```

`up` downloads the Ubuntu 24.04 cloud image, checks its SHA-256 sum, and creates
the VMs described in [network topology](network-topology.md). The image, SSH
key, and certificates are kept in `~/.cache/waf-lab`, outside the repository.
SSH allows only key login as `wafadmin`.

## Certificates and trust

`gateway/tls/make-certs.sh DIR` creates a test CA and a 90-day certificate for
`gateway.lab`. `lab.sh` runs it on the first deployment. Only `server.crt` and
`server.key` are copied to the gateway; `ca.key` stays on the host. To renew the
certificate, run the script again and then `lab.sh deploy`.

Clients must trust the test CA:

```bash
curl --cacert ~/.cache/waf-lab/tls/ca.crt \
  --resolve gateway.lab:443:192.168.56.10 https://gateway.lab/health
```

## WAF

| Component | Version |
| --- | --- |
| Ubuntu | 24.04 |
| Nginx | 1.24.0 (Ubuntu package) |
| libmodsecurity | 3.0.12 (Ubuntu package) |
| ModSecurity-nginx connector | 1.0.3 (Ubuntu package) |
| OWASP CRS | 4.25.3, pinned by SHA-256 |

The gateway blocks by default. Switch modes on the gateway with
`sudo waf-mode DetectionOnly` or `sudo waf-mode On`.

The audit log is `/var/log/nginx/modsec_audit.log`, one JSON object per line
with the matching rule IDs. Request headers and bodies are not logged, because
they contain bearer tokens. CRS changes are in `gateway/waf/crs-overrides.conf`:
PATCH and DELETE are allowed for the items API, and no rules are excluded.

The installer removes CRS rule 901181, which needs libmodsecurity 3.0.16. The
rule only exempts XML attributes from inspection, so without it they are
inspected. The API does not accept XML.

## Backend service

`waf-backend.service` runs Uvicorn as the `waf-api` system account, which has no
login shell. The installer generates the database password and API token once,
in `/etc/waf-backend/env`, readable only by root, and runs the migrations. On
the backend VM:

```bash
systemctl status waf-backend
sudo systemctl restart waf-backend
sudo journalctl -u waf-backend -f
sudo sed -n 's/^API_TOKEN=//p' /etc/waf-backend/env   # token for /items
```

The service starts at boot; `tests/run.sh --reboot` checks this.
