# Testing

## Available checks

From `backend/` with the dependencies installed:

```bash
python -m pytest -q tests
python -m ruff check app tests migrations
python -m ruff format --check app tests migrations
```

The tests check `GET /health`, bearer authentication, item CRUD, validation,
and 404 responses. With `TEST_DATABASE_URL` set, the PostgreSQL test runs the
Alembic migration and checks that an item survives an application restart.
CI provides PostgreSQL, runs these checks, and compiles the Python files.
A missing module usually means the virtual environment is inactive or
requirements were not installed.

## Lab checks

With the lab running (see [deployment](deployment.md)), run from the host:

```bash
tests/run.sh            # all checks
tests/run.sh --reboot   # also reboots the backend VM
```

Each check prints PASS or FAIL with the value it got, and the exit status is
non-zero if any check fails. The suites can also be run on their own:

| Script | Covers |
| --- | --- |
| `tests/tls/test_tls.sh` | CA validation, HTTPS redirect, TLS versions, ciphers, headers |
| `tests/waf/test_waf.sh` | Detection-only mode, blocking, audit log rule IDs |
| `tests/integration/test_integration.sh` | CRUD through the gateway, isolation, systemd, firewall |

The WAF suite switches the gateway to detection-only for a few seconds, then
restores blocking. The latest run is in [test-results.txt](test-results.txt).

CI does not run these checks because they need the two VMs. It runs the backend
tests and lints the shell scripts.
