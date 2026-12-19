"""
Compare an ESP32 running side by side with the container, metric by metric.

The ESP32 posts to /api/shadow, stored in history.db as esp32.<device>.<key>;
the container's own reading of the same thing is <key>. Both are averaged
into BUCKET_S buckets and compared where both have data.

    python tools/compare_shadow.py data/history.db [--device esp32-xiao] [--hours 24]
    docker exec pico-dash python tools/compare_shadow.py /data/history.db
"""

from __future__ import annotations

import argparse
import sqlite3
import sys
import time
from pathlib import Path


def compare(db_path: Path, device: str | None, hours: float, bucket_s: int = 300) -> list[dict]:
    since = int(time.time() - hours * 3600)
    db = sqlite3.connect(db_path)
    keys = [r[0] for r in db.execute("SELECT DISTINCT key FROM samples WHERE key LIKE 'esp32.%' AND ts >= ?",
                                     (since,))]
    out = []
    for key in sorted(keys):
        _, dev, rest = key.split(".", 2)
        if device and dev != device:
            continue

        def buckets(k: str) -> dict[int, float]:
            return {b: v for b, v in db.execute(
                "SELECT (ts / ?) * ?, AVG(value) FROM samples WHERE key = ? AND ts >= ? GROUP BY 1",
                (bucket_s, bucket_s, k, since))}

        esp, ref = buckets(key), buckets(rest)
        both = sorted(set(esp) & set(ref))
        diffs = [abs(esp[b] - ref[b]) for b in both]
        out.append({
            "device": dev, "key": rest, "esp_buckets": len(esp), "ref_buckets": len(ref),
            "both": len(both),
            "coverage_pct": round(100 * len(both) / len(ref), 1) if ref else None,
            "mean_abs_diff": round(sum(diffs) / len(diffs), 4) if diffs else None,
            "max_abs_diff": round(max(diffs), 4) if diffs else None,
        })
    return out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("db", type=Path, nargs="?", default=Path("data/history.db"))
    ap.add_argument("--device")
    ap.add_argument("--hours", type=float, default=24)
    ap.add_argument("--bucket", type=int, default=300, help="seconds per compared bucket")
    a = ap.parse_args(argv)
    rows = compare(a.db, a.device, a.hours, a.bucket)
    if not rows:
        print("No ESP32 readings in that time.")
        return 0
    print(f"{'device':14} {'metric':36} {'coverage':>9} {'mean diff':>10} {'max diff':>10}")
    for r in rows:
        cov = "no ref" if r["coverage_pct"] is None else f"{r['coverage_pct']:.0f} %"
        md = "-" if r["mean_abs_diff"] is None else f"{r['mean_abs_diff']:.3f}"
        mx = "-" if r["max_abs_diff"] is None else f"{r['max_abs_diff']:.3f}"
        print(f"{r['device']:14} {r['key']:36} {cov:>9} {md:>10} {mx:>10}")
    print("\ncoverage = share of the container's buckets the ESP32 also has; "
          "'no ref' = the container has nothing to compare with (e.g. pico.online isn't stored)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
