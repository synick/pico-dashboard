#!/usr/bin/env python3
"""End-to-end check of the running cloud stack (dev mode), from the laptop.

  docker compose -f cloud/docker-compose.yml up -d --build
  .venv/bin/python cloud/e2e.py [--api http://localhost:8000] [--mqtt-host localhost]

Pairs two vans to two accounts with the real uplink code, sends readings,
and checks that each account sees only its own van, that a van's
certificate can't publish or listen on another van's topics, the tier
limits, live mode, unpairing and the Gold offline alert. Run it with
WATCHDOG_S=2 in the api's environment so the offline alert is quick.
"""

from __future__ import annotations

import argparse
import asyncio
import ssl
import sys
import tempfile
import time
import uuid
from pathlib import Path

import aiomqtt
import httpx

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
from backend.uplink import Uplink  # noqa: E402

failures: list[str] = []
MQTT_HOST = "localhost"


def dev_key() -> str:
    for line in (ROOT / "cloud" / "secrets" / "cloud.env").read_text().splitlines():
        if line.startswith("CLOUD_DEV_KEY="):
            return line.split("=", 1)[1]
    sys.exit("no CLOUD_DEV_KEY in cloud/secrets/cloud.env (run: python cloud/ca.py server)")


def check(ok: bool, what: str) -> None:
    print(("  ok    " if ok else "  FAIL  ") + what)
    if not ok:
        failures.append(what)


class Account:
    def __init__(self, api: httpx.AsyncClient, name: str):
        self.api, self.name, self.h = api, name, {}

    async def login(self, tier: str | None, **extra) -> "Account":
        r = await self.api.post("/v1/dev/token", json={"user": self.name})
        self.h = {"Authorization": f"Bearer {r.json()['token']}"}
        await self.sub(tier, **extra)
        return self

    async def sub(self, tier: str | None, **extra) -> None:
        r = await self.api.post("/v1/dev/subscription", json={"tier": tier, **extra}, headers=self.h)
        r.raise_for_status()

    async def get(self, path: str, **params) -> httpx.Response:
        return await self.api.get(path, params=params, headers=self.h)


def tls(d: Path) -> ssl.SSLContext:
    ctx = ssl.create_default_context(cafile=str(d / "cloud" / "ca.pem"))
    ctx.load_cert_chain(d / "cloud" / "cert.pem", d / "cloud" / "key.pem")
    return ctx


async def wait_for(fn, timeout: float = 10.0, step: float = 0.5):
    end = time.time() + timeout
    while time.time() < end:
        got = await fn()
        if got:
            return got
        await asyncio.sleep(step)
    return None


async def main(api_url: str) -> int:
    run = uuid.uuid4().hex[:6]
    async with httpx.AsyncClient(base_url=api_url, timeout=15, headers={"X-Dev-Key": dev_key()}) as api:
        print("accounts")
        r = await api.post("/v1/dev/token", json={"user": "x"}, headers={"X-Dev-Key": "wrong"})
        check(r.status_code == 403, "dev endpoints refuse a wrong dev key")
        alice = await Account(api, f"alice{run}").login("gold", offline_alert_s=4)
        bob = await Account(api, f"bob{run}").login("silver")
        carol = await Account(api, f"carol{run}").login(None)
        check((await api.post("/v1/claims", headers=carol.h)).status_code == 402,
              "no subscription: no claim code")
        check((await api.get("/v1/me")).status_code == 401, "no token: refused")
        check((await api.get("/v1/me", headers={"Authorization": "Bearer forged"})).status_code == 401,
              "forged token: refused")

        print("pairing (backend/uplink.py, as the van runs it)")
        tmp = Path(tempfile.mkdtemp(prefix="e2e-"))
        readings = {"a": {"battery.0.soc_pct": 81.5, "tank.0.level_pct": 40}, "b": {"battery.0.soc_pct": 55}}
        vans = {}
        for key, acct in (("a", alice), ("b", bob)):
            code = (await api.post("/v1/claims", headers=acct.h)).json()["code"]
            up = Uplink(tmp / key, lambda k=key: readings[k], cloud_url=api_url)
            vans[key] = (up, await up.pair(code, name=f"van {key}"))
            if key == "a":
                again = Uplink(tmp / "again", lambda: {}, cloud_url=api_url)
                try:
                    await again.pair(code)
                    check(False, "a claim code works only once")
                except Exception:
                    check(True, "a claim code works only once")
        a_id, b_id = vans["a"][1]["device_id"], vans["b"][1]["device_id"]
        check(a_id != b_id and a_id.startswith("dev_"), f"paired {a_id} and {b_id}")
        check(oct((tmp / "a" / "cloud" / "key.pem").stat().st_mode & 0o777) == "0o600",
              "the van's private key is readable only by its owner")

        tasks = [asyncio.create_task(up.run()) for up, _ in vans.values()]

        async def latest(acct, dev, want=None):
            r = await acct.get(f"/v1/devices/{dev}/latest")
            if r.status_code != 200 or not r.json().get("latest"):
                return None
            return r.json() if want is None or r.json()["latest"] == want else None

        got = await wait_for(lambda: latest(alice, a_id, readings["a"]))
        check(got is not None, "alice sees her van's reading")
        check(await wait_for(lambda: latest(bob, b_id, readings["b"])) is not None, "bob sees his van's reading")

        print("isolation")
        check((await bob.get(f"/v1/devices/{a_id}/latest")).status_code == 404, "bob can't read alice's van")
        check((await bob.get(f"/v1/devices/{a_id}/history", key="battery.0.soc_pct")).status_code == 404,
              "bob can't read alice's history")
        check([d["id"] for d in (await bob.get("/v1/me")).json()["devices"]] == [b_id],
              "bob's device list has only his van")

        # Van A's certificate, used directly: publish on B's topic, listen on B's commands.
        async with aiomqtt.Client(MQTT_HOST, 8883, tls_context=tls(tmp / "a"), identifier=f"x{run}") as rogue:
            await rogue.subscribe(f"d/{b_id}/cmd", qos=1)
            await rogue.publish(f"d/{b_id}/up", b'{"v":1,"m":{"battery.0.soc_pct":1}}', qos=1)
            await bob.get(f"/v1/devices/{b_id}/latest")          # makes the cloud send B a live command
            try:
                msg = await asyncio.wait_for(anext(rogue.messages), 3)
                check(False, f"van A heard van B's command: {msg.payload!r}")
            except asyncio.TimeoutError:
                check(True, "van A can't listen to van B's commands")
        await asyncio.sleep(1.5)
        r = (await bob.get(f"/v1/devices/{b_id}/latest")).json()
        check(r["latest"] == readings["b"], "van A can't publish readings as van B")

        print("live mode")
        async def viewer_live():
            await alice.get(f"/v1/devices/{a_id}/latest")       # the app polls while open
            return vans["a"][0].status()["live"]
        check(await wait_for(viewer_live, 5) is True,
              "a viewer switches the van to 1-a-second")
        readings["a"] = {"battery.0.soc_pct": 80.0, "tank.0.level_pct": 39}
        check(await wait_for(lambda: latest(alice, a_id, readings["a"]), 5) is not None,
              "a change shows up within seconds while live")

        print("tiers")
        h = await wait_for(lambda: _points(alice, a_id), 5)
        check(bool(h), "gold: history is kept")
        r = await alice.get(f"/v1/devices/{a_id}/history", key="battery.0.soc_pct", hours=24 * 30)
        check(r.json()["hours"] == 24 * 30, "gold: 30 days allowed")
        r = await bob.get(f"/v1/devices/{b_id}/history", key="battery.0.soc_pct", hours=24 * 30)
        check(r.json()["hours"] == 24 * 7, "silver: capped at 7 days")
        await bob.sub("bronze")
        r = await bob.get(f"/v1/devices/{b_id}/history", key="battery.0.soc_pct")
        check(r.status_code == 402, "bronze: no history")
        check((await bob.get(f"/v1/devices/{b_id}/latest")).status_code == 200, "bronze: live reading still works")
        await bob.sub(None)
        check((await bob.get(f"/v1/devices/{b_id}/latest")).status_code == 402, "lapsed: nothing")

        print("gold offline alert (needs WATCHDOG_S=2 on the api)")
        tasks[0].cancel()                                     # van A goes quiet
        quiet = time.time()
        offline = await wait_for(lambda: _alert(alice, a_id, "offline", quiet), 15, 1)
        check(bool(offline), "van silent past the threshold: offline alert")
        tasks[0] = asyncio.create_task(vans["a"][0].run())
        back = await wait_for(lambda: _alert(alice, a_id, "online", quiet), 15, 1)
        check(bool(back), "van back: back-online alert")

        print("unpairing")
        check((await api.delete(f"/v1/devices/{a_id}", headers=bob.h)).status_code == 404,
              "bob can't unpair alice's van")
        check((await api.delete(f"/v1/devices/{a_id}", headers=alice.h)).status_code == 200, "alice unpairs")
        check((await alice.get(f"/v1/devices/{a_id}/latest")).status_code == 404, "unpaired van is gone")
        before = (await api.get("/healthz")).json()["dropped"]
        async with aiomqtt.Client(MQTT_HOST, 8883, tls_context=tls(tmp / "a"), identifier=f"y{run}") as van:
            await van.publish(f"d/{a_id}/up", b'{"v":1,"m":{"battery.0.soc_pct":10}}', qos=1)
        await asyncio.sleep(1.5)
        check((await api.get("/healthz")).json()["dropped"] > before, "its readings are now dropped")

        for t in tasks:
            t.cancel()
    print(f"\n{'ALL PASSED' if not failures else f'{len(failures)} FAILED'}")
    return 1 if failures else 0


async def _points(acct, dev):
    r = await acct.get(f"/v1/devices/{dev}/history", key="battery.0.soc_pct", hours=1)
    return r.json().get("points") if r.status_code == 200 else None


async def _alert(acct, dev, kind, since):
    r = await acct.get(f"/v1/devices/{dev}/alerts")
    return [a for a in r.json() if a["kind"] == kind and a["at"] > since] if r.status_code == 200 else None


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--api", default="http://localhost:8000")
    ap.add_argument("--mqtt-host", default="localhost")
    args = ap.parse_args()
    MQTT_HOST = args.mqtt_host
    sys.exit(asyncio.run(main(args.api)))
