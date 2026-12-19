"""
Readings kept on flash while the server can't be reached, sent oldest first
once it can (backfill).

Two files: buf.jsonl takes new lines; when it passes MAX_BYTES it becomes
buf.old.jsonl (replacing the previous one), so at most ~2 x MAX_BYTES is kept
and the oldest readings go first. Nothing is written while the server
answers, which spares the flash.
"""

import json
import os

CUR = "buf.jsonl"
OLD = "buf.old.jsonl"
MAX_BYTES = 256 * 1024


def _size(path):
    try:
        return os.stat(path)[6]
    except OSError:
        return 0


def append(record):
    if _size(CUR) > MAX_BYTES:
        try:
            os.remove(OLD)
        except OSError:
            pass
        os.rename(CUR, OLD)
    with open(CUR, "a") as f:
        f.write(json.dumps(record))
        f.write("\n")


def pending():
    return _size(CUR) + _size(OLD) > 0


def take(limit):
    """Up to `limit` of the oldest records, and the file they came from."""
    path = OLD if _size(OLD) else CUR
    out = []
    try:
        with open(path) as f:
            for line in f:
                if len(out) >= limit:
                    break
                try:
                    out.append(json.loads(line))
                except ValueError:
                    out.append(None)      # a torn line: counted, then dropped
    except OSError:
        pass
    return path, out


def drop(path, n):
    """Remove the first `n` lines of `path` (they were sent)."""
    rest = []
    with open(path) as f:
        for i, line in enumerate(f):
            if i >= n:
                rest.append(line)
    if rest:
        with open(path, "w") as f:
            for line in rest:
                f.write(line)
    else:
        os.remove(path)
