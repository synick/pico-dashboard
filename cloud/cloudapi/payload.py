"""The messages on the wire, both directions.

Topics (DEVICE = the CN of the van's certificate, e.g. dev_0123456789abcdef):
  d/DEVICE/up      van -> cloud   readings (QoS 1)
  d/DEVICE/status  van -> cloud   "online" (retained) / "offline" (last will)
  d/DEVICE/cmd     cloud -> van   {"live_s": N}: send every second for N s

An "up" message is one reading or a batch (a backfill after a gap):
  {"v": 1, "ts": 1797683485, "m": {"battery.0.soc_pct": 87.5, ...}}
  {"v": 1, "batch": [{"ts": ..., "m": {...}}, ...]}
"""

from __future__ import annotations

import json
import math
from typing import Any

MAX_RECORDS = 1500         # a day of 1-a-minute readings, and a bit
MAX_METRICS = 400
MAX_KEY = 80
MAX_BYTES = 256 * 1024
MAX_AGE_S = 31 * 86400
MAX_AHEAD_S = 300


class PayloadError(ValueError):
    pass


def topic_device(topic: str) -> tuple[str, str] | None:
    """'d/<device>/<kind>' -> (device, kind), else None."""
    parts = topic.split("/")
    if len(parts) != 3 or parts[0] != "d":
        return None
    return parts[1], parts[2]


def _metrics(m: Any) -> dict[str, float]:
    if not isinstance(m, dict):
        return {}
    out = {}
    for k, v in list(m.items())[:MAX_METRICS]:
        if isinstance(k, str) and 0 < len(k) <= MAX_KEY and isinstance(v, (int, float)) \
                and not isinstance(v, bool) and math.isfinite(v):
            out[k] = float(v)
    return out


def parse_up(raw: bytes, now: float) -> list[tuple[float, dict[str, float]]]:
    """Readings from an 'up' message, oldest first. Records with no clock
    are stamped now; records from the far past or future are dropped."""
    if len(raw) > MAX_BYTES:
        raise PayloadError("message too large")
    try:
        msg = json.loads(raw)
    except (ValueError, UnicodeDecodeError) as exc:
        raise PayloadError("not JSON") from exc
    if not isinstance(msg, dict) or msg.get("v") != 1:
        raise PayloadError("unknown message version")
    records = msg["batch"] if isinstance(msg.get("batch"), list) else [msg]
    if len(records) > MAX_RECORDS:
        raise PayloadError("too many records")
    out = []
    for rec in records:
        if not isinstance(rec, dict):
            continue
        ts = rec.get("ts")
        if not isinstance(ts, (int, float)) or isinstance(ts, bool):
            ts = now
        if not now - MAX_AGE_S <= ts <= now + MAX_AHEAD_S:
            continue
        m = _metrics(rec.get("m"))
        if m:
            out.append((float(ts), m))
    out.sort(key=lambda r: r[0])
    return out


def cmd_live(seconds: int) -> bytes:
    return json.dumps({"live_s": int(seconds)}).encode()
