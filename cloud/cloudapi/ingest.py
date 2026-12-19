"""The cloud's own MQTT client: takes the vans' readings off the broker and
asks a van to send faster while someone is looking at it."""

from __future__ import annotations

import asyncio
import logging
import ssl
import time
from pathlib import Path

import aiomqtt

from . import payload, policy
from .db import Db

log = logging.getLogger("cloud.ingest")
OWNER_CACHE_S = 60
LIVE_S = 120                # a viewer keeps a van on 1-a-second for this long
LIVE_RESEND_S = 30


class Ingest:
    def __init__(self, db: Db, host: str, port: int, cert_dir: Path):
        self.db, self.host, self.port, self.cert_dir = db, host, port, cert_dir
        self.client: aiomqtt.Client | None = None
        self.since: float | None = None          # when we last (re)connected; None while down
        self._owners: dict[str, tuple[float, dict | None]] = {}
        self._live_sent: dict[str, float] = {}
        self.received = 0
        self.dropped = 0

    def _tls(self) -> ssl.SSLContext:
        ctx = ssl.create_default_context(cafile=str(self.cert_dir / "root.pem"))
        ctx.load_cert_chain(self.cert_dir / "ingest.crt", self.cert_dir / "ingest.key")
        return ctx

    async def run(self) -> None:
        while True:
            try:
                async with aiomqtt.Client(self.host, self.port, tls_context=self._tls(),
                                          identifier="svc-ingest", keepalive=30) as client:
                    self.client = client
                    await client.subscribe("d/+/up", qos=1)
                    await client.subscribe("d/+/status", qos=1)
                    self.since = time.time()
                    log.info("ingest connected to %s:%d", self.host, self.port)
                    async for msg in client.messages:
                        try:
                            await self.handle(str(msg.topic), bytes(msg.payload))
                        except Exception:
                            log.exception("message on %s failed", msg.topic)
            except aiomqtt.MqttError as exc:
                log.warning("broker connection lost: %s", exc)
            except asyncio.CancelledError:
                raise
            except Exception:
                log.exception("ingest failed")
            self.client, self.since = None, None
            await asyncio.sleep(5)

    async def _owner(self, device: str) -> dict | None:
        now = time.monotonic()
        hit = self._owners.get(device)
        if hit and now - hit[0] < OWNER_CACHE_S:
            return hit[1]
        owner = await self.db.device_owner(device)
        self._owners[device] = (now, owner)
        return owner

    def forget(self, device: str) -> None:
        self._owners.pop(device, None)

    async def handle(self, topic: str, raw: bytes) -> None:
        parsed = payload.topic_device(topic)
        if not parsed or not policy.DEVICE_ID_RE.match(parsed[0]):
            return
        device, kind = parsed
        owner = await self._owner(device)
        now = time.time()
        t = policy.tier(owner and owner["tier"])
        if not owner or not t or (owner["sub_expires"] and owner["sub_expires"] < now):
            self.dropped += 1                # unpaired, or no active subscription
            return
        self.received += 1
        if kind == "up":
            records = payload.parse_up(raw, now)
            if records:
                await self.db.store(device, records, keep_history=t.history_days > 0)
        elif kind == "status":
            status = raw.decode(errors="replace").strip()
            if status == "online":       # it (re)connected: any live request it had is gone
                self._live_sent.pop(device, None)
            await self.db.seen(device, status if status in ("online", "offline") else None)

    async def live(self, device: str) -> bool:
        """Ask a van to send every second for a while (a viewer is watching)."""
        now = time.monotonic()
        if now - self._live_sent.get(device, 0) < LIVE_RESEND_S:
            return True
        if not self.client:
            return False
        await self.client.publish(f"d/{device}/cmd", payload.cmd_live(LIVE_S), qos=1)
        self._live_sent[device] = now
        return True
