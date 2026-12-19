"""
Smoke test for an ESP32 running side by side with the container: is the
board being heard, and do its readings match the container's own?

The board posts to /api/shadow and its readings are stored as
esp32.<device>.<key>, next to the container's <key>. This asks the
container over HTTP (no database access needed, so it runs from a laptop):

  1. /api/shadow: has the board posted in the last --stale seconds?
  2. /api/metrics: which readings does the container have now?
  3. /api/history, for each one: the board's and the container's averages
     over the same time buckets in the last --minutes. The two averages over
     those minutes must agree within a tolerance that suits the reading
     (close for the Pico's own numbers, wider for the battery, which the two
     read at different moments): a decoding or scaling mistake shows up there.
     Single buckets can differ more when a load switches on or off within a
     minute, since the two sample at different moments: the worst one is
     shown, but doesn't fail the test.

    python tools/esp32_smoke.py --server http://<mele-address>:8080 --device esp32-xiao

Add --no-battery for a board without BMS_ADDRESS.

Exit status: 0 all good, 1 a check failed, 2 the server couldn't be reached.
Give the board a few minutes after it starts: it sends every 10 s, the
battery once a minute, and the container stores one sample a minute.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable
from dataclasses import dataclass
from typing import Any

Get = Callable[[str], Any]

# Allowed difference by the end of the metric name: (absolute, share of the value).
# Pico numbers come from the same broadcasts, so they should agree closely;
# the battery's BMS is read by each side at its own moment, so give it room.
TOLERANCE: dict[str, tuple[float, float]] = {
    "soc_pct": (2.0, 0.0),
    "level_pct": (2.0, 0.0),
    "volume_l": (1.0, 0.02),
    "voltage_v": (0.05, 0.0),
    "current_a": (0.5, 0.05),
    "power_w": (10.0, 0.05),
    "temp_c": (0.5, 0.0),
    "_mv": (3.0, 0.0),        # whole millivolts (cell spread): 1 or 2 mV apart is one step
    "pressure_mbar": (1.0, 0.0),
    "remaining_ah": (2.0, 0.01),
    "charge_ah": (2.0, 0.01),
    "time_remaining_s": (1800.0, 0.2),
    "online": (0.0, 0.0),
}
DEFAULT_TOLERANCE = (0.05, 0.02)
BMS_FACTOR = 3.0          # battery readings: three times the room above


def tolerance(key: str, ref: float) -> float:
    suffix = key.rsplit(".", 1)[-1]
    absolute, share = DEFAULT_TOLERANCE
    for end, tol in TOLERANCE.items():
        if suffix.endswith(end):
            absolute, share = tol
            break
    allowed = max(absolute, abs(ref) * share)
    if key.startswith("bms.") and suffix != "online":
        allowed *= BMS_FACTOR
    return allowed


@dataclass
class Result:
    key: str
    status: str            # "ok", "differs", "missing", "no ref"
    board: float | None = None
    container: float | None = None
    diff: float | None = None          # difference between the two averages over the buckets compared
    allowed: float | None = None
    buckets: int = 0
    worst: float | None = None         # largest single-bucket difference, for information


def device_slug(name: str) -> str:
    """The name the server files a board under (same rule as backend.bms.slug)."""
    return re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:32] or "battery"


def http_getter(server: str, timeout: float = 10) -> Get:
    base = server.rstrip("/")

    def get(path: str) -> Any:
        with urllib.request.urlopen(base + path, timeout=timeout) as r:
            return json.loads(r.read().decode())
    return get


def history(get: Get, key: str, minutes: float) -> tuple[dict[int, float], str]:
    q = urllib.parse.urlencode({"key": key, "hours": max(minutes / 60, 0.01), "points": 2000})
    h = get(f"/api/history?{q}")
    return {int(t): float(v) for t, v in h.get("points", [])}, h.get("source", "local")


def compare_key(get: Get, device: str, key: str, now_value: float, minutes: float) -> Result:
    board, _ = history(get, f"esp32.{device}.{key}", minutes)
    if not board:
        return Result(key, "missing", container=now_value)
    ref, source = history(get, key, minutes)
    if source != "local":
        # The container answers barometer history from the Pico's own (coarser)
        # record: compare the board's latest with the container's reading now.
        last = board[max(board)]
        allowed = tolerance(key, now_value)
        diff = abs(last - now_value)
        return Result(key, "ok" if diff <= allowed else "differs", last, now_value, diff, allowed, 1, diff)
    both = sorted(set(board) & set(ref))
    if not both:
        return Result(key, "no ref", board=board[max(board)], container=now_value)
    board_avg = sum(board[b] for b in both) / len(both)
    ref_avg = sum(ref[b] for b in both) / len(both)
    diff = abs(board_avg - ref_avg)
    allowed = tolerance(key, ref_avg)
    return Result(key, "ok" if diff <= allowed else "differs", board_avg, ref_avg, diff, allowed,
                  len(both), max(abs(board[b] - ref[b]) for b in both))


def run(get: Get, device: str, minutes: float = 10, stale_s: float = 90,
        expect_battery: bool = True) -> tuple[list[str], list[Result], bool]:
    """Returns (problems with the board as a whole, per-metric results, passed)."""
    problems: list[str] = []
    device = device_slug(device)
    seen = get("/api/shadow")
    me = seen.get(device)
    if me is None:
        heard = ", ".join(sorted(seen)) or "none"
        problems.append(f"the container has never heard from {device!r} (boards heard: {heard}). "
                        "Check SERVER_URL, SHADOW_TOKEN (same on the board and in the container's .env) "
                        "and the board's log for 'Server reachable'.")
        return problems, [], False
    if me.get("last_ago", 1e9) > stale_s:
        problems.append(f"{device} last posted {me['last_ago']:.0f} s ago (more than {stale_s:.0f} s): "
                        "is it running, and on Wi-Fi?")

    # /api/metrics: {key: {"value": 13.2, "label": ..., "unit": ...}}
    metrics = get("/api/metrics")
    numeric = {k: float(m["value"]) for k, m in metrics.items()
               if isinstance(m, dict) and isinstance(m.get("value"), (int, float))
               and not isinstance(m.get("value"), bool)}
    results = [compare_key(get, device, k, v, minutes) for k, v in sorted(numeric.items())]

    sent = [r for r in results if r.status != "missing"]
    pico = [r for r in sent if not r.key.startswith("bms.")]
    if not pico:
        problems.append(f"no Pico readings from {device} in the last {minutes:.0f} min: "
                        "the board's log should say 'Pico heard at …' and 'Pico: N devices'.")
    if expect_battery and any(k.startswith("bms.") for k in numeric) \
            and not any(r.key.startswith("bms.") and not r.key.endswith(".online") for r in sent):
        # The board sends bms.<id>.online = 0 when a read fails: that's not a reading.
        problems.append(f"no battery readings from {device}: check BMS_ADDRESS and BMS_ID on the board "
                        "(BMS_ID must match the container's bms.<id>), and its log for 'Battery:' lines. "
                        "'Battery read failed: TimeoutError' every minute usually means the MeLE's "
                        "Bluetooth bridge holds the battery: run it with --interval 60.")
    passed = not problems and not any(r.status == "differs" for r in results)
    return problems, results, passed


def report(device: str, problems: list[str], results: list[Result], passed: bool) -> str:
    lines = []
    for r in results:
        if r.status == "missing":
            continue
        if r.status == "no ref":
            lines.append(f"  {'-':7} {r.key:40} board {r.board:.3f}, nothing stored by the container to compare")
            continue
        mark = "ok" if r.status == "ok" else "DIFFERS"
        lines.append(f"  {mark:7} {r.key:40} board {r.board:.3f}  container {r.container:.3f}  "
                     f"diff {r.diff:.3f} (allowed {r.allowed:.3f}; worst minute {r.worst:.3f}, "
                     f"{r.buckets} minutes)")
    # The board sends a battery's problems as a list in its record, not as a reading.
    missing = [r.key for r in results if r.status == "missing" and not r.key.endswith(".problems")]
    out = [f"ESP32 smoke test: {device}"]
    out += [f"PROBLEM: {p}" for p in problems]
    if lines:
        out.append(f"{len(lines)} readings compared:")
        out += lines
    if missing:
        out.append(f"{len(missing)} container readings the board hasn't sent: " + ", ".join(missing[:12])
                   + (" …" if len(missing) > 12 else ""))
    out.append("PASS" if passed else "FAIL")
    return "\n".join(out)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--server", default="http://localhost:8080", help="the container's address")
    ap.add_argument("--device", required=True, help="the board's DEVICE_ID")
    ap.add_argument("--minutes", type=float, default=10, help="how far back to compare")
    ap.add_argument("--stale", type=float, default=90, help="seconds since the last post that count as silent")
    ap.add_argument("--no-battery", action="store_true",
                    help="the board has no BMS_ADDRESS: don't expect Bluetooth battery readings from it")
    a = ap.parse_args(argv)
    try:
        problems, results, passed = run(http_getter(a.server), a.device, a.minutes, a.stale,
                                       expect_battery=not a.no_battery)
    except (urllib.error.URLError, OSError, ValueError) as e:
        print(f"Can't reach {a.server}: {e}")
        return 2
    print(report(a.device, problems, results, passed))
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
