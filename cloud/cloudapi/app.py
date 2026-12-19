"""campvan-dash cloud API.

  POST   /v1/claims                  a one-time code to pair a van (needs a subscription)
  POST   /v1/provision               {claim_code, csr, name}: the van gets its certificate
  GET    /v1/me                      tier, expiry and devices
  GET    /v1/devices/{id}/latest     last reading; also asks the van to send live for 2 min
  GET    /v1/devices/{id}/history    ?key=&hours=&points= (limited by tier)
  GET    /v1/devices/{id}/alerts     offline/online alerts sent (Gold)
  DELETE /v1/devices/{id}            unpair
  GET    /healthz

Development only (CLOUD_DEV=1, and the X-Dev-Key header = CLOUD_DEV_KEY),
standing in for Sign in with Apple and StoreKit:
  POST   /v1/dev/token               {user}: an access token
  POST   /v1/dev/subscription        {tier, days}: set your own tier
"""

from __future__ import annotations

import asyncio
import hmac
import logging
import os
import time
from collections import defaultdict
from contextlib import asynccontextmanager
from pathlib import Path

import jwt
from fastapi import Depends, FastAPI, HTTPException, Query, Request
from pydantic import BaseModel, Field

from . import pki, policy
from .db import Db
from .ingest import Ingest

logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO"),
                    format="%(asctime)s  %(levelname)-8s  %(name)s  %(message)s")
log = logging.getLogger("cloud")

DEV = os.getenv("CLOUD_DEV", "") == "1"
DEV_KEY = os.getenv("CLOUD_DEV_KEY", "")
if DEV and not DEV_KEY:
    raise SystemExit("CLOUD_DEV=1 needs CLOUD_DEV_KEY (python cloud/ca.py server adds one to cloud.env)")
JWT_SECRET = os.environ["JWT_SECRET"]
CLAIM_PEPPER = os.environ["CLAIM_PEPPER"].encode()
CA_DIR = Path(os.getenv("CA_DIR", "/ca"))
MQTT_HOST = os.getenv("MQTT_HOST", "mosquitto")
MQTT_PORT = int(os.getenv("MQTT_PORT", "8883"))
PUBLIC_MQTT_HOST = os.getenv("PUBLIC_MQTT_HOST", "localhost")
PUBLIC_MQTT_PORT = int(os.getenv("PUBLIC_MQTT_PORT", "8883"))
TOKEN_TTL_S = 3600
WATCHDOG_S = float(os.getenv("WATCHDOG_S", "60"))

db = Db(os.environ["DATABASE_URL"])
ingest = Ingest(db, MQTT_HOST, MQTT_PORT, CA_DIR)
_ca_key = pki.load_key((CA_DIR / "intermediate.key").read_bytes())
_ca_cert = pki.load_cert((CA_DIR / "intermediate.crt").read_bytes())
_root_pem = (CA_DIR / "root.pem").read_text()


def push(user_id: str, device: dict, kind: str) -> None:
    """Stand-in for APNs: the iOS app and its push token come later."""
    log.warning("PUSH to %s: %s is %s", user_id, device.get("name") or device["id"], kind)


async def watchdog_once(now: float | None = None) -> None:
    now = now or time.time()
    for d in await db.gold_devices():
        off = policy.is_offline(now, d["last_seen"], d["created_at"], ingest.since, d["offline_alert_s"])
        if off and not d["offline_alerted"]:
            push(d["user_id"], d, "offline")
            await db.mark_alert(d["id"], "offline")
        elif not off and d["offline_alerted"] and ingest.since is not None:
            push(d["user_id"], d, "back online")
            await db.mark_alert(d["id"], "online")


async def _every(seconds: float, fn) -> None:
    while True:
        await asyncio.sleep(seconds)
        try:
            await fn()
        except Exception:
            log.exception("%s failed", fn.__name__)


async def prune() -> None:
    n = await db.prune()
    if n:
        log.info("pruned %d readings past retention", n)


@asynccontextmanager
async def lifespan(app: FastAPI):
    await db.open()
    tasks = [asyncio.create_task(ingest.run()), asyncio.create_task(_every(WATCHDOG_S, watchdog_once)),
             asyncio.create_task(_every(3600, prune))]
    log.info("cloud API started%s", " (dev endpoints on)" if DEV else "")
    try:
        yield
    finally:
        for t in tasks:
            t.cancel()
        await db.close()


app = FastAPI(title="campvan-dash cloud", lifespan=lifespan)


# ── auth ─────────────────────────────────────────────────────────────────
def _token(user_id: str) -> str:
    now = int(time.time())
    return jwt.encode({"sub": user_id, "iat": now, "exp": now + TOKEN_TTL_S, "aud": "campvan-app"},
                      JWT_SECRET, algorithm="HS256")


async def current_user(request: Request) -> str:
    auth = request.headers.get("authorization", "")
    if not auth.startswith("Bearer "):
        raise HTTPException(401, "sign in first")
    try:
        claims = jwt.decode(auth[7:], JWT_SECRET, algorithms=["HS256"], audience="campvan-app",
                            options={"require": ["sub", "exp"]})
    except jwt.PyJWTError:
        raise HTTPException(401, "sign in again")
    return claims["sub"]


async def subscribed_user(user_id: str = Depends(current_user)) -> tuple[str, policy.Tier]:
    u = await db.user(user_id)
    t = policy.tier(u and u["tier"])
    if not u or not t or (u["sub_expires"] and u["sub_expires"] < time.time()):
        raise HTTPException(402, "no active subscription")
    return user_id, t


# ── development stand-ins ────────────────────────────────────────────────
class DevToken(BaseModel):
    user: str = Field(min_length=1, max_length=64, pattern=r"^[A-Za-z0-9_.-]+$")


class DevSub(BaseModel):
    tier: str | None
    days: float = 31
    offline_alert_s: int | None = Field(None, ge=1, le=7 * 86400)   # Gold; default 2 h


async def dev_key(request: Request) -> None:
    if not hmac.compare_digest(request.headers.get("x-dev-key", ""), DEV_KEY):
        raise HTTPException(403, "dev endpoints need X-Dev-Key")


if DEV:
    @app.post("/v1/dev/token", dependencies=[Depends(dev_key)])
    async def dev_token(body: DevToken):
        await db.ensure_user("dev:" + body.user)
        return {"token": _token("dev:" + body.user), "expires_in": TOKEN_TTL_S}

    @app.post("/v1/dev/subscription", dependencies=[Depends(dev_key)])
    async def dev_subscription(body: DevSub, user_id: str = Depends(current_user)):
        if body.tier is not None and not policy.tier(body.tier):
            raise HTTPException(400, "tier is bronze, silver, gold or null")
        await db.set_subscription(user_id, body.tier, time.time() + body.days * 86400 if body.tier else None,
                                  body.offline_alert_s)
        return {"ok": True}


# ── pairing ──────────────────────────────────────────────────────────────
@app.post("/v1/claims")
async def new_claim(sub=Depends(subscribed_user)):
    user_id, _ = sub
    code = policy.new_claim_code()
    await db.add_claim(policy.claim_hash(code, CLAIM_PEPPER), user_id, time.time() + policy.CLAIM_TTL_S)
    return {"code": code, "expires_in": policy.CLAIM_TTL_S}


class Provision(BaseModel):
    claim_code: str = Field(max_length=20)
    csr: str = Field(max_length=8000)
    name: str = Field("", max_length=60)


_failures: dict[str, list[float]] = defaultdict(list)
MAX_FAILURES = 20            # per address per 10 minutes


@app.post("/v1/provision")
async def provision(body: Provision, request: Request):
    ip = request.client.host if request.client else "?"
    now = time.time()
    recent = [t for t in _failures[ip] if now - t < 600]
    _failures[ip] = recent
    if len(recent) >= MAX_FAILURES:
        raise HTTPException(429, "too many failed attempts; wait a few minutes")
    user_id = await db.redeem_claim(policy.claim_hash(body.claim_code, CLAIM_PEPPER))
    if not user_id:
        recent.append(now)
        raise HTTPException(403, "claim code unknown, used or expired")
    device_id = policy.new_device_id()
    try:
        cert = pki.sign_device_csr(body.csr.encode(), _ca_key, _ca_cert, device_id)
    except pki.CsrError as exc:
        raise HTTPException(400, str(exc))
    await db.add_device(device_id, user_id, body.name.strip(), format(cert.serial_number, "x"))
    log.info("paired %s to %s", device_id, user_id)
    return {"device_id": device_id, "cert": pki.cert_pem(cert).decode(), "ca": _root_pem,
            "mqtt_host": PUBLIC_MQTT_HOST, "mqtt_port": PUBLIC_MQTT_PORT}


# ── reading ──────────────────────────────────────────────────────────────
@app.get("/v1/me")
async def me(user_id: str = Depends(current_user)):
    u = await db.user(user_id) or {}
    return {"user": user_id, "tier": u.get("tier"), "sub_expires": u.get("sub_expires"),
            "devices": await db.devices(user_id)}


async def _device(user_id: str, device_id: str) -> dict:
    d = await db.device(user_id, device_id) if policy.DEVICE_ID_RE.match(device_id) else None
    if not d:
        raise HTTPException(404, "no such device")     # same answer for someone else's
    return d


@app.get("/v1/devices/{device_id}/latest")
async def latest(device_id: str, sub=Depends(subscribed_user)):
    d = await _device(sub[0], device_id)
    live = await ingest.live(device_id)
    return {**d, "live_requested": live}


@app.get("/v1/devices/{device_id}/history")
async def history(device_id: str, key: str = Query(max_length=80), hours: float = Query(24, gt=0, le=24 * 31),
                  points: int = Query(300, ge=10, le=2000), sub=Depends(subscribed_user)):
    user_id, t = sub
    await _device(user_id, device_id)
    allowed = policy.history_hours(t, hours)
    if allowed <= 0:
        raise HTTPException(402, f"history isn't part of {t.name}")
    return {"key": key, "hours": allowed, "points": await db.history(user_id, device_id, key, allowed, points)}


@app.get("/v1/devices/{device_id}/alerts")
async def alerts(device_id: str, user_id: str = Depends(current_user)):
    await _device(user_id, device_id)
    return await db.alerts(user_id, device_id)


@app.delete("/v1/devices/{device_id}")
async def unpair(device_id: str, user_id: str = Depends(current_user)):
    if not policy.DEVICE_ID_RE.match(device_id) or not await db.revoke(user_id, device_id):
        raise HTTPException(404, "no such device")
    ingest.forget(device_id)
    return {"ok": True}


@app.get("/healthz")
async def healthz():
    return {"ok": True, "ingest_connected": ingest.since is not None,
            "received": ingest.received, "dropped": ingest.dropped}
