#!/usr/bin/env python3
"""Live demo of the lab. Run demo/server.py, then open http://127.0.0.1:8088.

Every button runs a real request against the VMs. Nothing is simulated.
"""

import json
import os
import re
import shlex
import subprocess
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LAB = Path(os.getenv("WAF_LAB_DIR", Path.home() / ".cache/waf-lab"))
CA = str(LAB / "tls/ca.crt")
PORT = 8088
URL = "https://gateway.lab"
BACKEND = "http://10.56.0.20:8000"
lock = threading.Lock()


def run(args, stdin=""):
    done = subprocess.run(
        args, check=False, input=stdin, capture_output=True, text=True, timeout=30
    )
    return done.returncode, (done.stdout + done.stderr).strip()


def vm(name, command):
    code, out = run([str(ROOT / "infrastructure/vm/lab.sh"), "ssh", name, command])
    if code == 255:
        raise RuntimeError(f"Cannot reach the {name} VM: {out}")
    return out


def curl(*args, stdin=""):
    """Return (HTTP status, output, command as shown on the page)."""
    base = ["--cacert", CA, "--resolve", "gateway.lab:443:192.168.56.10"]
    code, out = run(
        ["curl", "-sS", "-g", "--max-time", "10", *base, *args], stdin=stdin
    )
    match = re.search(r"^HTTP/\S+ (\d+)", out, re.MULTILINE)
    shown = "curl --cacert ca.crt " + shlex.join(
        a for a in args if a not in ("-K", "-")
    )
    return int(match[1]) if match else -code, out.replace("\r", ""), shown


def result(ok, verdict, *steps, rules=()):
    return {
        "ok": ok,
        "verdict": verdict,
        "steps": [{"command": c, "output": o} for c, o in steps],
        "rules": list(rules),
    }


def audit(marker):
    found = {}
    log = "/var/log/nginx/modsec_audit.log"
    for line in vm("gateway", f"sudo grep -F {marker} {log}").splitlines():
        for m in json.loads(line)["transaction"]["messages"]:
            found[m["details"]["ruleId"]] = m["message"]
    return [{"id": k, "message": v} for k, v in sorted(found.items())]


def normal():
    status, out, cmd = curl("-i", f"{URL}/health")
    return result(
        status == 200, "The request passed the WAF and FastAPI answered.", (cmd, out)
    )


def redirect():
    code, out = run(["curl", "-sSI", "--max-time", "10", "http://192.168.56.10/health"])
    ok = code == 0 and " 301 " in out and "https://gateway.lab/health" in out
    return result(
        ok,
        "Plain HTTP is redirected to HTTPS.",
        ("curl -I http://192.168.56.10/health", out),
    )


def tls():
    steps, ok = [], True
    for flag, wanted in (
        ("-tls1_3", "Cipher is TLS_"),
        ("-tls1_2", "Cipher is ECDHE"),
        ("-tls1_1", "alert protocol version"),
        ("-tls1", "alert protocol version"),
    ):
        args = ["openssl", "s_client", "-connect", "192.168.56.10:443", flag]
        if "alert" in wanted:
            args += ["-cipher", "DEFAULT:@SECLEVEL=0"]
        _, out = run([*args, "-CAfile", CA])
        ok &= wanted in out
        lines = [
            x.strip()
            for x in out.splitlines()
            if re.search(r"^New,|alert|^Verif", x.strip())
        ]
        steps.append((shlex.join(args), "\n".join(lines)))
    return result(
        ok, "TLS 1.3 and 1.2 connect. The gateway refuses 1.1 and 1.0.", *steps
    )


def crud():
    token = vm("backend", "sudo sed -n s/^API_TOKEN=//p /etc/waf-backend/env")
    auth = f'header = "Authorization: Bearer {token}"'
    js = ("-H", "Content-Type: application/json")
    steps = []

    def call(wanted, *args):
        status, out, cmd = curl("-i", "-K", "-", *args, stdin=auth)
        body = out.split("\n\n", 1)[-1] if "\n\n" in out else ""
        steps.append((cmd + "   # token hidden", f"{status} {body}".strip()))
        return status == wanted, body

    ok, body = call(
        201, "-X", "POST", *js, "-d", '{"name":"Demo item"}', f"{URL}/items"
    )
    if ok:
        item = f"{URL}/items/{json.loads(body)['id']}"
        ok &= call(200, item)[0]
        ok &= call(200, "-X", "PATCH", *js, "-d", '{"name":"Renamed"}', item)[0]
        ok &= call(204, "-X", "DELETE", item)[0]
    status, _, cmd = curl("-i", f"{URL}/items")
    steps.append((cmd + "   # no token", str(status)))
    return result(
        ok and status == 401,
        "Normal API use works. A request without a token gets 401.",
        *steps,
    )


def attack(query):
    def go():
        marker = "demo-" + uuid.uuid4().hex[:12]
        status, out, cmd = curl("-i", f"{URL}/health/{marker}?{query}")
        rules = audit(marker)
        return result(
            status == 403 and bool(rules),
            "Blocked by the WAF with 403.",
            (cmd, out),
            rules=rules,
        )

    return go


def modes():
    marker = "demo-" + uuid.uuid4().hex[:12]
    target = f"{URL}/health/{marker}?q=<script>alert(1)</script>"
    try:
        vm("gateway", "sudo waf-mode DetectionOnly")
        time.sleep(1.5)  # let the old nginx workers finish
        seen, out1, cmd = curl("-i", target)
        rules = audit(marker)
    finally:
        restored = "WAF mode: On" in vm("gateway", "sudo waf-mode On")
    time.sleep(1.5)
    blocked, out2, _ = curl("-i", target)
    return result(
        restored and seen == 404 and bool(rules) and blocked == 403,
        "Detection-only logs the attack but lets it through to FastAPI (404, no such page). Blocking stops it with 403.",
        ("sudo waf-mode DetectionOnly\n" + cmd, out1),
        ("sudo waf-mode On\n" + cmd, out2),
        rules=rules,
    )


def headers():
    status, out, cmd = curl("-sS", "-o", "/dev/null", "-D", "-", f"{URL}/health")
    wanted = (
        "strict-transport-security",
        "x-content-type-options",
        "x-frame-options",
        "referrer-policy",
        "content-security-policy",
    )
    ok = status == 200 and all(h in out.lower() for h in wanted)
    return result(ok, "All five security headers are present.", (cmd, out))


def bypass():
    def drops():
        rules = vm("backend", "sudo nft list chain inet waf_filter input")
        return int(re.search(r"dport 8000 counter packets (\d+)", rules)[1])

    before = drops()
    code, out = run(["curl", "-sS", "--max-time", "3", f"{BACKEND}/health"])
    after = drops()
    inside = vm("gateway", f"curl -sS --max-time 5 {BACKEND}/health")
    return result(
        code == 28 and after > before and "ok" in inside,
        "The client cannot go around the gateway. Only the gateway reaches the backend.",
        (f"client$ curl {BACKEND}/health", out),
        ("backend$ nft counter for dropped packets", f"{before} -> {after}"),
        (f"gateway$ curl {BACKEND}/health", inside),
    )


def service():
    show = "systemctl show waf-backend -p ActiveState,UnitFileState,User,NRestarts"
    account = "getent passwd waf-api"
    out, acct = vm("backend", show), vm("backend", account)
    ok = all(
        x in out
        for x in ("ActiveState=active", "UnitFileState=enabled", "User=waf-api")
    )
    return result(
        ok and "nologin" in acct,
        "FastAPI runs under systemd as an account that cannot log in, and starts at boot.",
        ("backend$ " + show, out),
        ("backend$ " + account, acct),
    )


STEPS = {
    "normal": ("Normal use", "Normal HTTPS request", normal),
    "crud": ("Normal use", "Create, read, update, delete", crud),
    "redirect": ("TLS", "HTTP redirects to HTTPS", redirect),
    "tls": ("TLS", "Old TLS versions refused", tls),
    "headers": ("TLS", "Security headers", headers),
    "xss": ("WAF", "Cross-site scripting", attack("q=<script>alert(1)</script>")),
    "sqli": ("WAF", "SQL injection", attack("id=1'%20OR%20'1'='1'--%20")),
    "traversal": ("WAF", "Path traversal", attack("file=../../../../etc/passwd")),
    "command": ("WAF", "Command injection", attack("cmd=;cat%20/etc/passwd")),
    "modes": ("WAF", "Detection-only vs blocking", modes),
    "bypass": ("Isolation", "Try to bypass the gateway", bypass),
    "service": ("Isolation", "Hardened backend service", service),
}


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, kind, body):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def local(self):
        """Refuse other websites that try to drive the demo from a browser."""
        hosts = {f"127.0.0.1:{PORT}", f"localhost:{PORT}"}
        origin = self.headers.get("Origin")
        return self.headers.get("Host") in hosts and (
            origin is None or origin.removeprefix("http://") in hosts
        )

    def do_GET(self):
        if not self.local() or self.path != "/":
            return self.reply(404, "text/plain", b"Not found")
        steps = [{"id": k, "group": g, "title": t} for k, (g, t, _) in STEPS.items()]
        page = (ROOT / "demo/index.html").read_text()
        self.reply(
            200,
            "text/html; charset=utf-8",
            page.replace("/*STEPS*/[]", json.dumps(steps)).encode(),
        )

    def do_POST(self):
        step = STEPS.get(self.path.removeprefix("/run/"))
        if not self.local() or step is None:
            return self.reply(404, "text/plain", b"Not found")
        with lock:  # one at a time: a step may switch the WAF mode
            try:
                data = step[2]()
            except Exception as error:  # noqa: BLE001 - shown on the page
                data = result(False, f"The check could not run: {error}")
        self.reply(200, "application/json", json.dumps(data).encode())

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    print(f"Demo running at http://127.0.0.1:{PORT} (Ctrl+C to stop)")
    try:
        ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
    except KeyboardInterrupt:
        pass
