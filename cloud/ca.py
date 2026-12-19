#!/usr/bin/env python3
"""Make the cloud's certificates and secrets, under cloud/secrets/ (git ignores it).

  python cloud/ca.py init [--host NAME ...]    root, intermediate, broker, ingest, cloud.env
  python cloud/ca.py server --host NAME ...    re-issue the broker's certificate (new hostname)

Layout:
  secrets/root/     root key + cert. Mounted nowhere. Keep it OFF any server:
                    copy it somewhere safe and delete it here once you deploy.
  secrets/ca/       intermediate (signs vans), ingest client cert, root.pem   -> api:/ca
  secrets/broker/   broker cert chain + key, clients-ca.pem                   -> mosquitto
  secrets/cloud.env JWT_SECRET, CLAIM_PEPPER, POSTGRES_PASSWORD, CLOUD_DEV_KEY
"""

from __future__ import annotations

import argparse
import os
import secrets
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from cloudapi import pki  # noqa: E402

SECRETS = HERE / "secrets"
DEFAULT_HOSTS = ["localhost", "mosquitto", "127.0.0.1", "host.docker.internal"]


def _write(path: Path, data: bytes, private: bool = False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    # The broker runs as its own user in the container and must read its key.
    os.chmod(path, 0o640 if private else 0o644)


def _server(ca_key, ca_cert, hosts: list[str]) -> None:
    key, cert = pki.make_server(ca_key, ca_cert, hosts)
    b = SECRETS / "broker"
    _write(b / "server.key", pki.key_pem(key), private=True)
    # Send the intermediate along, so clients only need the root.
    _write(b / "server.crt", pki.cert_pem(cert) + pki.cert_pem(ca_cert))
    print("broker certificate for:", ", ".join(hosts))


def init(hosts: list[str]) -> None:
    if (SECRETS / "root" / "root.key").exists():
        sys.exit("secrets/root already exists; refusing to overwrite it")
    root_key, root = pki.make_root()
    _write(SECRETS / "root" / "root.key", pki.key_pem(root_key), private=True)
    _write(SECRETS / "root" / "root.pem", pki.cert_pem(root))

    ca_key, ca = pki.make_intermediate(root_key, root)
    c = SECRETS / "ca"
    _write(c / "intermediate.key", pki.key_pem(ca_key), private=True)
    _write(c / "intermediate.crt", pki.cert_pem(ca))
    _write(c / "root.pem", pki.cert_pem(root))
    ik, ic = pki.make_client(ca_key, ca, "svc-ingest")
    _write(c / "ingest.key", pki.key_pem(ik), private=True)
    _write(c / "ingest.crt", pki.cert_pem(ic))

    _write(SECRETS / "broker" / "clients-ca.pem", pki.cert_pem(ca) + pki.cert_pem(root))
    _server(ca_key, ca, hosts)

    ensure_env()
    print("made secrets/ (root, ca, broker, cloud.env)")


ENV_KEYS = {"JWT_SECRET": 32, "CLAIM_PEPPER": 32, "POSTGRES_PASSWORD": 24,
            # Required by /v1/dev/* (X-Dev-Key), so a dev server on the internet
            # doesn't hand out accounts and subscriptions to anyone.
            "CLOUD_DEV_KEY": 24}


def ensure_env() -> None:
    """Add any secret cloud.env is missing; never change one already there."""
    path = SECRETS / "cloud.env"
    text = path.read_text() if path.exists() else ""
    have = {line.split("=", 1)[0] for line in text.splitlines() if "=" in line}
    add = "".join(f"{k}={secrets.token_urlsafe(n)}\n" for k, n in ENV_KEYS.items() if k not in have)
    if add:
        _write(path, (text + add).encode(), private=True)


def server(hosts: list[str]) -> None:
    ensure_env()
    c = SECRETS / "ca"
    _server(pki.load_key((c / "intermediate.key").read_bytes()),
            pki.load_cert((c / "intermediate.crt").read_bytes()), hosts)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cmd", choices=["init", "server"])
    ap.add_argument("--host", action="append", default=[], help="a name or address clients use for the broker")
    a = ap.parse_args()
    hosts = list(dict.fromkeys(a.host + DEFAULT_HOSTS))
    init(hosts) if a.cmd == "init" else server(hosts)


if __name__ == "__main__":
    main()
