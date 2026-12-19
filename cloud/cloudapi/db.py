"""Postgres. Every query that returns readings or devices takes the user id
and filters on it: the user id comes from the access token, never from the
request, so one account can't name another's device."""

from __future__ import annotations

import datetime as dt
import json
from typing import Any

import asyncpg

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    id           text PRIMARY KEY,
    tier         text,                       -- bronze | silver | gold | NULL (none)
    sub_expires  timestamptz,
    offline_alert_s integer NOT NULL DEFAULT 7200,
    created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS claims (
    code_hash    text PRIMARY KEY,
    user_id      text NOT NULL REFERENCES users(id),
    expires_at   timestamptz NOT NULL,
    used_at      timestamptz
);
CREATE TABLE IF NOT EXISTS devices (
    id           text PRIMARY KEY,
    user_id      text NOT NULL REFERENCES users(id),
    name         text NOT NULL DEFAULT '',
    cert_serial  text NOT NULL,
    created_at   timestamptz NOT NULL DEFAULT now(),
    revoked_at   timestamptz,
    last_seen    timestamptz,
    status       text,                       -- online | offline (from the broker)
    latest       jsonb,
    latest_ts    timestamptz,
    offline_alerted boolean NOT NULL DEFAULT false
);
CREATE INDEX IF NOT EXISTS devices_user ON devices(user_id);
CREATE TABLE IF NOT EXISTS readings (
    device_id    text NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
    ts           timestamptz NOT NULL,
    m            jsonb NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS readings_device_ts ON readings(device_id, ts);  -- QoS 1 resends
CREATE TABLE IF NOT EXISTS alerts (
    id           bigserial PRIMARY KEY,
    device_id    text NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
    kind         text NOT NULL,              -- offline | online
    at           timestamptz NOT NULL DEFAULT now()
);
"""


def _ts(t: float) -> dt.datetime:
    return dt.datetime.fromtimestamp(t, dt.timezone.utc)


class Db:
    def __init__(self, dsn: str):
        self.dsn = dsn
        self.pool: asyncpg.Pool | None = None

    async def open(self) -> None:
        self.pool = await asyncpg.create_pool(self.dsn, min_size=1, max_size=5)
        async with self.pool.acquire() as c:
            await c.execute(SCHEMA)

    async def close(self) -> None:
        if self.pool:
            await self.pool.close()

    # ── accounts and subscriptions ──────────────────────────────────────
    async def ensure_user(self, user_id: str) -> None:
        await self.pool.execute("INSERT INTO users(id) VALUES($1) ON CONFLICT DO NOTHING", user_id)

    async def set_subscription(self, user_id: str, tier: str | None, expires: float | None,
                               offline_alert_s: int | None = None) -> None:
        await self.ensure_user(user_id)
        await self.pool.execute(
            "UPDATE users SET tier=$2, sub_expires=$3, offline_alert_s=COALESCE($4, offline_alert_s) WHERE id=$1",
            user_id, tier, _ts(expires) if expires else None, offline_alert_s)

    async def user(self, user_id: str) -> dict[str, Any] | None:
        r = await self.pool.fetchrow(
            "SELECT id, tier, date_part('epoch', sub_expires) AS sub_expires, offline_alert_s "
            "FROM users WHERE id=$1", user_id)
        return dict(r) if r else None

    # ── claim codes ─────────────────────────────────────────────────────
    async def add_claim(self, code_hash: str, user_id: str, expires: float) -> None:
        await self.pool.execute("INSERT INTO claims(code_hash, user_id, expires_at) VALUES($1,$2,$3)",
                                code_hash, user_id, _ts(expires))

    async def redeem_claim(self, code_hash: str) -> str | None:
        """Use a claim code once. Returns its user id, or None."""
        return await self.pool.fetchval(
            "UPDATE claims SET used_at=now() WHERE code_hash=$1 AND used_at IS NULL "
            "AND expires_at > now() RETURNING user_id", code_hash)

    # ── devices ─────────────────────────────────────────────────────────
    async def add_device(self, device_id: str, user_id: str, name: str, serial: str) -> None:
        await self.pool.execute("INSERT INTO devices(id, user_id, name, cert_serial) VALUES($1,$2,$3,$4)",
                                device_id, user_id, name, serial)

    async def devices(self, user_id: str) -> list[dict[str, Any]]:
        rows = await self.pool.fetch(
            "SELECT id, name, status, date_part('epoch', last_seen) AS last_seen, "
            "date_part('epoch', created_at) AS created_at FROM devices "
            "WHERE user_id=$1 AND revoked_at IS NULL ORDER BY created_at", user_id)
        return [dict(r) for r in rows]

    async def device(self, user_id: str, device_id: str) -> dict[str, Any] | None:
        r = await self.pool.fetchrow(
            "SELECT id, name, status, latest, date_part('epoch', latest_ts) AS latest_ts, "
            "date_part('epoch', last_seen) AS last_seen FROM devices "
            "WHERE id=$1 AND user_id=$2 AND revoked_at IS NULL", device_id, user_id)
        if not r:
            return None
        d = dict(r)
        d["latest"] = json.loads(d["latest"]) if d["latest"] else None
        return d

    async def revoke(self, user_id: str, device_id: str) -> bool:
        res = await self.pool.execute(
            "UPDATE devices SET revoked_at=now() WHERE id=$1 AND user_id=$2 AND revoked_at IS NULL",
            device_id, user_id)
        return res.endswith(" 1")

    async def device_owner(self, device_id: str) -> dict[str, Any] | None:
        """For ingest: who owns a live device, and on what tier (None if the
        device is unknown or unpaired)."""
        r = await self.pool.fetchrow(
            "SELECT d.user_id, u.tier, date_part('epoch', u.sub_expires) AS sub_expires "
            "FROM devices d JOIN users u ON u.id=d.user_id "
            "WHERE d.id=$1 AND d.revoked_at IS NULL", device_id)
        return dict(r) if r else None

    # ── readings ────────────────────────────────────────────────────────
    async def store(self, device_id: str, records: list[tuple[float, dict]], keep_history: bool) -> None:
        ts, m = records[-1]
        async with self.pool.acquire() as c, c.transaction():
            await c.execute(
                "UPDATE devices SET last_seen=now(), "
                "latest = CASE WHEN latest_ts IS NULL OR latest_ts <= $3 THEN $2::jsonb ELSE latest END, "
                "latest_ts = GREATEST(latest_ts, $3) WHERE id=$1",
                device_id, json.dumps(m), _ts(ts))
            if keep_history:
                await c.executemany("INSERT INTO readings(device_id, ts, m) VALUES($1,$2,$3::jsonb) ON CONFLICT DO NOTHING",
                                    [(device_id, _ts(t), json.dumps(mm)) for t, mm in records])

    async def seen(self, device_id: str, status: str | None = None) -> None:
        await self.pool.execute(
            "UPDATE devices SET last_seen=now(), status=COALESCE($2, status) "
            "WHERE id=$1", device_id, status)

    async def history(self, user_id: str, device_id: str, key: str, hours: float,
                      points: int) -> list[list[float]]:
        size = max(hours * 3600 / points, 60)
        rows = await self.pool.fetch(
            "SELECT floor(date_part('epoch', r.ts) / $5) * $5 AS t, avg((r.m->>$3)::float) AS v "
            "FROM readings r JOIN devices d ON d.id=r.device_id "
            "WHERE r.device_id=$1 AND d.user_id=$2 AND d.revoked_at IS NULL "
            "AND r.ts > now() - make_interval(secs => $4) AND r.m ? $3 "
            "GROUP BY 1 ORDER BY 1", device_id, user_id, key, hours * 3600, size)
        return [[int(r["t"]), round(r["v"], 3)] for r in rows]

    async def prune(self) -> int:
        """Drop readings past each owner's tier retention (and all readings
        of lapsed or Bronze accounts)."""
        res = await self.pool.execute("""
            DELETE FROM readings r USING devices d, users u
            WHERE r.device_id=d.id AND d.user_id=u.id AND r.ts < now() - make_interval(days =>
              CASE WHEN u.sub_expires < now() THEN 0
                   WHEN u.tier='gold' THEN 30 WHEN u.tier='silver' THEN 7 ELSE 0 END)""")
        return int(res.split()[-1])

    # ── offline alerts (Gold) ───────────────────────────────────────────
    async def gold_devices(self) -> list[dict[str, Any]]:
        rows = await self.pool.fetch(
            "SELECT d.id, d.user_id, d.name, d.offline_alerted, u.offline_alert_s, "
            "date_part('epoch', d.last_seen) AS last_seen, date_part('epoch', d.created_at) AS created_at "
            "FROM devices d JOIN users u ON u.id=d.user_id "
            "WHERE d.revoked_at IS NULL AND u.tier='gold' AND (u.sub_expires IS NULL OR u.sub_expires > now())")
        return [dict(r) for r in rows]

    async def mark_alert(self, device_id: str, kind: str) -> None:
        async with self.pool.acquire() as c, c.transaction():
            await c.execute("UPDATE devices SET offline_alerted=$2 WHERE id=$1", device_id, kind == "offline")
            await c.execute("INSERT INTO alerts(device_id, kind) VALUES($1,$2)", device_id, kind)

    async def alerts(self, user_id: str, device_id: str) -> list[dict[str, Any]]:
        rows = await self.pool.fetch(
            "SELECT a.kind, date_part('epoch', a.at) AS at FROM alerts a JOIN devices d ON d.id=a.device_id "
            "WHERE a.device_id=$1 AND d.user_id=$2 ORDER BY a.at DESC LIMIT 50", device_id, user_id)
        return [dict(r) for r in rows]
