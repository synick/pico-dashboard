#!/usr/bin/env python3
"""A short-lived Vultr server for testing the cloud stack (cloud/).

  python tools/vps.py plan               what `up` would create, and its price (changes nothing)
  python tools/vps.py status             test servers running now, and what they've cost so far
  python tools/vps.py up [--yes]         create a server and deploy the stack (billed hourly)
  python tools/vps.py deploy             push the current cloud/ to the running server
  python tools/vps.py e2e                run cloud/e2e.py against it
  python tools/vps.py ssh                a shell on it
  python tools/vps.py down [--yes]       destroy it (servers are billed until destroyed, even powered off)

Only servers labelled and tagged "campvan-test" are ever created, listed,
deployed to or destroyed. Anything else on the account is left alone.

The API key comes from VULTR_API_KEY, or from the macOS Keychain item named
by VULTR_KEYCHAIN_SERVICE (default "vultr-api"):
  security add-generic-password -a "$USER" -s vultr-api -w
It is never printed.

The API is served over HTTPS at https://<a-b-c-d>.sslip.io (a name that
resolves to the server's own address, so Caddy can get a Let's Encrypt
certificate without any DNS set-up). The broker listens on 8883 under the
same name, with a certificate from the cloud's own CA.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import subprocess
import sys
import time
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parent.parent
CLOUD = ROOT / "cloud"
API = "https://api.vultr.com/v2"
LABEL = "campvan-test"
FIREWALL = "campvan-test"
OPEN_PORTS = ["22", "80", "443", "8883"]
REMOTE_DIR = "/opt/campvan-cloud"
KNOWN_HOSTS = Path.home() / ".ssh" / "known_hosts_campvan"
DEFAULTS = {"region": "syd", "plan": "vc2-1c-2gb", "os": "Debian 13 x64"}


def api_key() -> str:
    if os.getenv("VULTR_API_KEY"):
        return os.environ["VULTR_API_KEY"]
    service = os.getenv("VULTR_KEYCHAIN_SERVICE", "vultr-api")
    r = subprocess.run(["security", "find-generic-password", "-s", service, "-w"],
                       capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f"no API key: set VULTR_API_KEY or add a Keychain item named {service!r}")
    return r.stdout.strip()


class Vultr:
    def __init__(self):
        self.http = httpx.Client(base_url=API, timeout=30,
                                 headers={"Authorization": f"Bearer {api_key()}"})

    def call(self, method: str, path: str, **kw) -> dict:
        r = self.http.request(method, path, **kw)
        if r.status_code >= 400:
            sys.exit(f"Vultr {method} {path}: {r.status_code} {r.text[:300]}")
        return r.json() if r.content else {}

    def list(self, path: str, field: str, **params) -> list[dict]:
        out, cursor = [], ""
        while True:
            page = self.call("GET", path, params={"per_page": 500, **params, **({"cursor": cursor} if cursor else {})})
            out += page.get(field, [])
            cursor = page.get("meta", {}).get("links", {}).get("next", "")
            if not cursor:
                return out

    def mine(self) -> list[dict]:
        """Our test servers only: the label AND the tag must both match."""
        return [i for i in self.list("/instances", "instances", label=LABEL)
                if i.get("label") == LABEL and LABEL in (i.get("tags") or [])]

    def plan(self, plan_id: str) -> dict:
        for p in self.list("/plans", "plans"):
            if p["id"] == plan_id:
                return p
        sys.exit(f"no plan {plan_id!r}")

    def os_id(self, name: str) -> int:
        for o in self.list("/os", "os"):     # e.g. "Debian 13 x64 (trixie)"
            if o["name"] == name or o["name"].startswith(name + " ("):
                return o["id"]
        sys.exit(f"no OS image {name!r}")

    def ssh_key_id(self, pub: str) -> str:
        want = " ".join(pub.split()[:2])
        for k in self.list("/ssh-keys", "ssh_keys"):
            if " ".join(k["ssh_key"].split()[:2]) == want:
                return k["id"]
        return self.call("POST", "/ssh-keys", json={"name": "campvan-deploy", "ssh_key": pub})["ssh_key"]["id"]

    def firewall_id(self) -> str:
        for f in self.list("/firewalls", "firewall_groups"):
            if f["description"] == FIREWALL:
                return f["id"]
        fid = self.call("POST", "/firewalls", json={"description": FIREWALL})["firewall_group"]["id"]
        for port in OPEN_PORTS:
            self.call("POST", f"/firewalls/{fid}/rules", json={
                "ip_type": "v4", "protocol": "tcp", "subnet": "0.0.0.0", "subnet_size": 0, "port": port,
                "notes": "campvan test"})
        return fid


# ── ssh ──────────────────────────────────────────────────────────────────
def ssh_opts(key: Path) -> list[str]:
    return ["-i", str(key), "-o", f"UserKnownHostsFile={KNOWN_HOSTS}", "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=8", "-o", "BatchMode=yes"]


def ssh(ip: str, key: Path, cmd: str, check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(["ssh", *ssh_opts(key), f"root@{ip}", cmd], check=check)


def host_name(ip: str) -> str:
    return ip.replace(".", "-") + ".sslip.io"


def hours_since(iso: str) -> float:
    from datetime import datetime
    return (time.time() - datetime.fromisoformat(iso).timestamp()) / 3600


def confirm(what: str, yes: bool) -> None:
    if yes:
        return
    if not sys.stdin.isatty():
        sys.exit(f"{what}\nRe-run with --yes to go ahead.")
    if input(f"{what}\nGo ahead? [y/N] ").strip().lower() != "y":
        sys.exit("stopped")


# ── commands ─────────────────────────────────────────────────────────────
def cmd_plan(v: Vultr, a) -> dict:
    p = v.plan(a.plan)
    if a.region not in p.get("locations", []):
        sys.exit(f"{a.plan} isn't offered in {a.region}")
    print(f"would create: {a.plan} ({p['vcpu_count']} vCPU, {p['ram']} MB, {p['disk']} GB) in {a.region}, "
          f"{DEFAULTS['os']}, label/tag {LABEL!r}")
    print(f"price: ${p.get('hourly_cost', p['monthly_cost'] / 730):.3f}/hour, ${p['monthly_cost']}/month if left on")
    return p


def cmd_status(v: Vultr, a) -> list[dict]:
    mine = v.mine()
    if not mine:
        print(f"no {LABEL} servers running")
        return []
    total = 0.0
    for i in mine:
        p = v.plan(i["plan"])
        hrs = hours_since(i["date_created"])
        cost = min(hrs * p.get("hourly_cost", p["monthly_cost"] / 730), p["monthly_cost"])
        total += cost
        print(f"{i['id']}  {i['region']}  {i['plan']}  {i['main_ip']}  {i['status']}/{i['power_status']}  "
              f"up {hrs:.1f} h  ~${cost:.2f} so far  https://{host_name(i['main_ip'])}")
    print(f"total so far: ~${total:.2f}")
    return mine


def only_server(v: Vultr) -> dict:
    mine = v.mine()
    if len(mine) != 1:
        sys.exit(f"expected one {LABEL} server, found {len(mine)} (see `status`)")
    return mine[0]


def cmd_up(v: Vultr, a) -> None:
    if v.mine():
        sys.exit(f"a {LABEL} server is already running: use `deploy`, or `down` first")
    pub_path = a.ssh_key.with_suffix(".pub")
    if not pub_path.exists():
        sys.exit(f"no SSH public key at {pub_path}")
    p = cmd_plan(v, a)
    confirm(f"This creates a billed server (${p.get('hourly_cost', 0):.3f}/hour until `down`).", a.yes)
    body = {
        "region": a.region, "plan": a.plan, "os_id": v.os_id(DEFAULTS["os"]), "label": LABEL, "tags": [LABEL],
        "hostname": LABEL, "sshkey_id": [v.ssh_key_id(pub_path.read_text().strip())],
        "firewall_group_id": v.firewall_id(), "backups": "disabled", "enable_ipv6": False,
        "user_data": base64.b64encode((CLOUD / "deploy" / "cloud-init.yaml").read_bytes()).decode(),
    }
    inst = v.call("POST", "/instances", json=body)["instance"]
    print(f"created {inst['id']}; waiting for it to boot ...")
    deadline = time.time() + 600
    while time.time() < deadline:
        i = v.call("GET", f"/instances/{inst['id']}")["instance"]
        if i["status"] == "active" and i["power_status"] == "running" and i["main_ip"] != "0.0.0.0":
            break
        time.sleep(10)
    else:
        sys.exit("still not running after 10 minutes: check `status`, and `down` if it's stuck")
    ip = i["main_ip"]
    print(f"running at {ip}; waiting for SSH and cloud-init ...")
    subprocess.run(["ssh-keygen", "-R", ip, "-f", str(KNOWN_HOSTS)], capture_output=True)
    while time.time() < deadline:
        if ssh(ip, a.ssh_key, "cloud-init status --wait >/dev/null; docker info >/dev/null", check=False).returncode == 0:
            break
        time.sleep(10)
    else:
        sys.exit("no SSH after 10 minutes: check `status`, and `down` if it's stuck")
    deploy(ip, a)


def cmd_deploy(v: Vultr, a) -> None:
    deploy(only_server(v)["main_ip"], a)


def deploy(ip: str, a) -> None:
    name = host_name(ip)
    subprocess.run([sys.executable, str(CLOUD / "ca.py"), "server", "--host", name, "--host", ip], check=True)
    env = (f"CLOUD_HOST={name}\nPUBLIC_MQTT_HOST={name}\nPUBLIC_MQTT_PORT=8883\n"
           f"CLOUD_DEV=1\nWATCHDOG_S={a.watchdog}\n")
    rsync = ["rsync", "-az", "--delete", "-e", "ssh " + " ".join(ssh_opts(a.ssh_key)),
             "--exclude", "secrets/root/", "--exclude", "__pycache__/", "--exclude", ".env",
             f"{CLOUD}/", f"root@{ip}:{REMOTE_DIR}/"]
    subprocess.run(rsync, check=True)
    ssh(ip, a.ssh_key, f"cat > {REMOTE_DIR}/.env <<'EOF'\n{env}EOF\nchmod 600 {REMOTE_DIR}/.env")
    compose = "docker compose" if ssh(ip, a.ssh_key, "docker compose version >/dev/null 2>&1",
                                      check=False).returncode == 0 else "docker-compose"
    print("building and starting the stack on the server ...")
    ssh(ip, a.ssh_key, f"cd {REMOTE_DIR} && {compose} -f docker-compose.yml -f deploy/compose.vps.yml "
                       f"up -d --build --remove-orphans")
    url = f"https://{name}/healthz"
    for _ in range(40):
        try:
            if httpx.get(url, timeout=5).json().get("ingest_connected"):
                print(f"up: https://{name}  (broker {name}:8883)")
                return
        except (httpx.HTTPError, ValueError):
            pass
        time.sleep(5)
    sys.exit(f"{url} isn't answering yet; check with `ssh` and `docker compose logs`")


def cmd_e2e(v: Vultr, a) -> None:
    name = host_name(only_server(v)["main_ip"])
    sys.exit(subprocess.run([sys.executable, str(CLOUD / "e2e.py"), "--api", f"https://{name}",
                             "--mqtt-host", name]).returncode)


def cmd_ssh(v: Vultr, a) -> None:
    ip = only_server(v)["main_ip"]
    os.execvp("ssh", ["ssh", *ssh_opts(a.ssh_key)[:-2], f"root@{ip}"])


def cmd_down(v: Vultr, a) -> None:
    mine = cmd_status(v, a)
    if not mine:
        return
    confirm(f"This destroys {len(mine)} {LABEL} server(s) and everything on them.", a.yes)
    for i in mine:
        v.call("DELETE", f"/instances/{i['id']}")
        subprocess.run(["ssh-keygen", "-R", i["main_ip"], "-f", str(KNOWN_HOSTS)], capture_output=True)
        print(f"destroyed {i['id']} ({i['main_ip']})")
    for _ in range(30):
        if not v.mine():
            print(f"no {LABEL} servers left")
            return
        time.sleep(5)
    print("Vultr still lists a server being destroyed; check `status` in a minute")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", choices=["plan", "status", "up", "deploy", "e2e", "ssh", "down"])
    ap.add_argument("--region", default=DEFAULTS["region"])
    ap.add_argument("--plan", default=DEFAULTS["plan"])
    ap.add_argument("--ssh-key", type=Path, default=Path.home() / ".ssh" / "id_ed25519")
    ap.add_argument("--watchdog", type=float, default=2, help="seconds between offline checks (2 for e2e)")
    ap.add_argument("--yes", action="store_true", help="don't ask before creating or destroying")
    a = ap.parse_args()
    globals()[f"cmd_{a.cmd}"](Vultr(), a)


if __name__ == "__main__":
    main()
