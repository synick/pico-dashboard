"""
Topband BMS (Enerdrive B-TEC) readings for MicroPython: a port of the decode
in backend/bms.py. Runs under CPython too, for the tests.

The battery streams a reading every ~2.8 s on characteristic FFE4 (service
FFE0) once notifications are on; nothing is ever written to it. A reading is
113 ASCII bytes: one non-hex start byte, then hex for 56 bytes, little-endian,
whose last two bytes (big-endian) are the 16-bit sum of the others.
"""

from binascii import unhexlify

FRAME_LEN = 113
MAX_CELLS = 16
_HEX = set(b"0123456789ABCDEF")   # ints: c in _HEX

PROBLEMS = ("Too hot to charge", "Too hot to discharge", "Too cold to charge",
            "Too cold to discharge", "Discharge overcurrent", "Charge overcurrent",
            "Pack undervoltage", "Pack overvoltage")


def _is_hex(c):
    return c in _HEX


def frames_from_chunks(chunks):
    """Notification chunks -> decoded readings (bytes), same rules as backend/bms.py."""
    out = []
    frame = bytearray()
    for data in chunks:
        start = -1
        for i, c in enumerate(data):
            if not _is_hex(c):
                start = i
        if start != -1 and (len(frame) + start <= FRAME_LEN or not frame):
            data = data[start:]
            frame = bytearray()
        frame.extend(data)
        if len(frame) < FRAME_LEN:
            continue
        raw = bytes(frame[:FRAME_LEN])
        frame = bytearray()
        while raw and not _is_hex(raw[-1]):
            raw = raw[:-1]
        body = raw[1:]
        if len(body) % 2 or not all(_is_hex(c) for c in body):
            continue
        dec = unhexlify(body)
        if len(dec) < 24 or sum(dec[:-2]) & 0xFFFF != (dec[-2] << 8 | dec[-1]):
            continue
        out.append(dec)
    return out


def _u(dec, off, n, signed=False):
    v = 0
    for i in range(n - 1, -1, -1):
        v = (v << 8) | dec[off + i]
    if signed and v & (1 << (8 * n - 1)):
        v -= 1 << (8 * n)
    return v


def decode(dec):
    """One reading -> values named like the container's bms.<id>.* metrics."""
    soc = _u(dec, 14, 2)
    full = _u(dec, 8, 4) / 1000
    cells = [_u(dec, 22 + 2 * i, 2) / 1000 for i in range(MAX_CELLS) if 24 + 2 * i <= len(dec) - 2]
    cells = [c for c in cells if c > 0]
    out = {
        "voltage_v": _u(dec, 0, 4) / 1000,
        "current_a": _u(dec, 4, 4, True) / 1000,
        "full_ah": full,
        "soc_pct": soc,
        "temp_c": round(_u(dec, 16, 2) / 10 - 273.15, 1),
        "problems": [p for i, p in enumerate(PROBLEMS) if dec[18] & (1 << i)],
    }
    if cells:
        out["cell_min_v"] = min(cells)
        out["cell_max_v"] = max(cells)
        out["cell_delta_mv"] = round((max(cells) - min(cells)) * 1000)
    return out
