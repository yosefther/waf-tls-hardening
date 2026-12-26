# Network topology

| Network | Subnet | Members |
| --- | --- | --- |
| `waf-client` | 192.168.56.0/24 | Host (client) .1, gateway `client0` .10 |
| `waf-private` | 10.56.0.0/24 | Host (administration) .1, gateway `private0` .10, backend `private0` .20 |

```text
Client -> HTTPS/443 -> 192.168.56.10 gateway 10.56.0.10 -> HTTP/8000 -> 10.56.0.20 backend
                                                                  PostgreSQL on loopback
```

The libvirt networks are defined in `infrastructure/networking/`. Both use NAT
so the VMs can install packages. The host acts as the client. It also has an
address on the private network for SSH, which makes the isolation check strict:
the host has a route to the backend, and only the firewall stops it.

## Firewall

The nftables rules are in `infrastructure/nftables/`. Both VMs drop inbound
traffic by default and forward nothing.

| VM | Allowed inbound (besides ICMP) |
| --- | --- |
| Gateway | 80 and 443 on `client0`; SSH from 192.168.56.1 |
| Backend | 8000 from 10.56.0.10; SSH from 10.56.0.1 |

## Connectivity checks

`tests/integration/test_integration.sh` checks that the gateway reaches the
backend, that the client cannot, and that the firewall counted the drop.
