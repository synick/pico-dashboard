"""What each tier gets, claim codes, and when a van counts as offline.
No I/O here, so it's all unit-tested (tests/test_cloud.py)."""

from __future__ import annotations

import hashlib
import hmac
import re
import secrets
from dataclasses import dataclass


@dataclass(frozen=True)
class Tier:
    name: str
    history_days: int      # 0 = live and last reading only, nothing stored
    offline_alerts: bool


TIERS = {
    "bronze": Tier("bronze", 0, False),
    "silver": Tier("silver", 7, False),
    "gold": Tier("gold", 30, True),
}
DEFAULT_OFFLINE_ALERT_S = 2 * 3600


def tier(name: str | None) -> Tier | None:
    return TIERS.get(name or "")


def history_hours(t: Tier, asked: float) -> float:
    """How far back a history request may go on this tier (0 = none)."""
    return max(0.0, min(asked, t.history_days * 24.0))


# Claim codes: 8 characters from an alphabet with no look-alikes
# (no 0/O, 1/I/L), shown as XXXX-XXXX. 32^8 = 2^40 combinations, one use,
# valid for CLAIM_TTL_S: plenty against guessing in that window.
CLAIM_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
CLAIM_TTL_S = 300


def new_claim_code() -> str:
    raw = "".join(secrets.choice(CLAIM_ALPHABET) for _ in range(8))
    return f"{raw[:4]}-{raw[4:]}"


def normalize_claim(code: str) -> str:
    return re.sub(r"[^A-Z0-9]", "", code.upper())


def claim_hash(code: str, pepper: bytes) -> str:
    """Only a keyed hash of the code is stored, so a database dump alone
    can't redeem an outstanding code."""
    return hmac.new(pepper, normalize_claim(code).encode(), hashlib.sha256).hexdigest()


def new_device_id() -> str:
    return "dev_" + secrets.token_hex(8)


DEVICE_ID_RE = re.compile(r"^dev_[0-9a-f]{16}$")


def is_offline(now: float, last_seen: float | None, created: float, ingest_since: float | None,
               threshold_s: float) -> bool:
    """Has this van been silent for longer than threshold_s?

    The clock starts at the latest of: the van's last message, when it was
    paired, and when our own ingest last (re)connected to the broker. So a
    restart or broker outage on our side never makes every van look offline.
    While ingest is down we can't tell at all, so nothing is offline."""
    if ingest_since is None:
        return False
    start = max(last_seen or 0.0, created, ingest_since)
    return now - start > threshold_s
