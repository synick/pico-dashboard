"""
Simarine Pico protocol for MicroPython: a port of backend/simarine/protocol.py
and the reading decode in backend/simarine/devices.py.

Runs unchanged under CPython too (tests/test_esp32_port.py checks it against
the container's decoder on the same capture). No dataclasses, no signed
from_bytes: MicroPython builds differ on both.
"""

HEADER_LEN = 14
HEADER_PREFIX = b"\x00\x00\x00\x00\x00\xff"
REQUEST_MAGIC = b"\x04\x8c\x55\x4b"
MSG_DEVICE_COUNT = 0x02
MSG_DEVICE_INFO = 0x41
MSG_SENSOR_STATE = 0xB0
NOT_AVAILABLE = 0x7FFFFFFF

# type code -> (kind, slots); same table as backend/simarine/devices.py
KINDS = {
    0: ("null", 0), 1: ("voltage", 1), 2: ("current", 2), 3: ("temperature", 1),
    4: ("unknown", 1), 5: ("barometer", 2), 6: ("resistive", 1), 7: ("unknown", 1),
    8: ("tank", 1), 9: ("battery", 5), 10: ("system", 1), 13: ("inclinometer", 1),
    14: ("module", 1),
}
PICO_INTERNAL_SLOTS = 6


class ProtocolError(ValueError):
    pass


def u16(b, off):
    return (b[off] << 8) | b[off + 1]


def s16(b, off):
    v = u16(b, off)
    return v - 0x10000 if v & 0x8000 else v


def u32(b, off):
    return (b[off] << 24) | (b[off + 1] << 16) | (b[off + 2] << 8) | b[off + 3]


def s32(b, off):
    v = u32(b, off)
    return v - 0x100000000 if v & 0x80000000 else v


def crc16(data, poly=0x1189):
    crc = 0
    for byte in data:
        for bit in range(8):
            if ((byte >> (7 - bit)) & 1) ^ ((crc >> 15) & 1):
                crc = ((crc << 1) & 0xFFFF) ^ poly
            else:
                crc = (crc << 1) & 0xFFFF
    return crc


def parse_frame(raw, verify=True):
    """-> (msg_type, payload)"""
    if len(raw) < HEADER_LEN + 2:
        raise ProtocolError("frame too short")
    if raw[:6] != HEADER_PREFIX or raw[13] != 0xFF:
        raise ProtocolError("bad header")
    if len(raw) - 13 != u16(raw, 11):
        raise ProtocolError("bad length")
    if verify and crc16(raw[1:-3]) != u16(raw, len(raw) - 2):
        raise ProtocolError("CRC mismatch")
    return raw[6], raw[HEADER_LEN:-2]


def make_request(msg_type, data=b""):
    length = 3 + len(data)
    frame = (HEADER_PREFIX + bytes([msg_type]) + REQUEST_MAGIC
             + bytes([length >> 8, length & 0xFF]) + b"\xff" + data)
    crc = crc16(frame[1:-1])
    return frame + bytes([crc >> 8, crc & 0xFF])


def device_count_request():
    return make_request(MSG_DEVICE_COUNT)


def device_info_request(device_id):
    return make_request(MSG_DEVICE_INFO, b"\x00\x01\x00\x00\x00" + bytes([device_id & 0xFF])
                        + b"\xff\x01\x03\x00\x00\x00\x00\xff\x00\x00\x00\x00\xff")


def parse_properties(data):
    """-> (values {id: 4 bytes}, strings {id: str})"""
    values, strings = {}, {}
    off, n = 0, len(data)
    while off + 2 <= n:
        pid, ptype = data[off], data[off + 1]
        if ptype == 1:
            values[pid] = bytes(data[off + 2:off + 6])
            off += 7
        elif ptype == 3:
            values[pid] = bytes(data[off + 7:off + 11])
            off += 12
        elif ptype == 4:
            end = off + 7
            while end < n and data[end] != 0:
                end += 1
            if end >= n:
                raise ProtocolError("unterminated string")
            strings[pid] = bytes(data[off + 7:end]).decode()
            off = end + 2
        else:
            raise ProtocolError("unknown property type %d" % ptype)
    return values, strings


class Device:
    __slots__ = ("id", "kind", "type_code", "name", "slots", "start", "capacity_ah")

    def __init__(self, dev_id, values, strings):
        t = values.get(1)
        self.type_code = s16(t, 2) if t else -1
        self.kind, self.slots = KINDS.get(self.type_code, ("unknown", 1))
        self.name = strings.get(3, "").strip()
        self.id = dev_id
        self.start = 0
        self.capacity_ah = None
        if self.type_code == 1 and self.name == "PICO INTERNAL":
            self.kind, self.slots = "pico_internal", PICO_INTERNAL_SLOTS
        elif self.kind == "battery" and 5 in values:
            self.capacity_ah = s16(values[5], 2) / 100

    @property
    def key(self):
        return "%s.%d" % (self.kind, self.id)


def assign_slots(devices):
    start = 0
    for d in sorted(devices, key=lambda d: d.id):
        d.start = start
        start += d.slots
    return start


def _ok(v):
    return v is not None and u32(v, 0) != NOT_AVAILABLE


def decode(dev, state):
    """Readings for one device, with the same names (and scaling) as the
    container's metrics, so the two can be compared key for key."""
    slot = [state.get(dev.start + i) for i in range(dev.slots)]
    s0 = slot[0] if slot else None
    r = {}
    k = dev.kind
    if k == "battery":
        if s0:
            r["soc_pct"] = round(s16(s0, 0) / 160, 1)
            r["remaining_ah"] = s16(s0, 2) / 100
        if slot[1]:
            r["current_a"] = s16(slot[1], 2) / 100
        if slot[2]:
            r["voltage_v"] = s16(slot[2], 2) / 1000
    elif k == "tank" and s0:
        r["level_pct"] = s16(s0, 0) / 10
        r["volume_l"] = s16(s0, 2) / 10
    elif k == "temperature" and s0:
        r["temp_c"] = s16(s0, 2) / 10
    elif k == "barometer" and s0:
        r["pressure_mbar"] = u32(s0, 0) / 100
        if len(slot) > 1 and _ok(slot[1]):
            r["trend_mbar_h"] = s32(slot[1], 0) / 100
    elif k == "pico_internal" and s0:
        r["supply_v"] = s16(s0, 2) / 1000
    elif k == "voltage" and s0:
        r["voltage_v"] = s16(s0, 2) / 1000
    elif k == "current" and s0:
        r["current_a"] = s16(s0, 2) / 100
        if len(slot) > 1 and _ok(slot[1]):
            r["charge_ah"] = s32(slot[1], 0) / 1000
    elif k == "inclinometer" and s0:
        r["angle_deg"] = s16(s0, 2) / 10
    elif k == "system" and s0:
        r["clock_utc"] = u32(s0, 0)
    return r


# Which readings become metrics, per kind (the container's METRIC_FIELDS).
METRICS = {
    "battery": ("soc_pct", "voltage_v", "current_a", "remaining_ah"),
    "tank": ("level_pct", "volume_l"),
    "temperature": ("temp_c",),
    "barometer": ("pressure_mbar", "trend_mbar_h"),
    "inclinometer": ("angle_deg",),
    "current": ("current_a", "charge_ah"),
    "voltage": ("voltage_v",),
}


def metrics(devices, state):
    """{metric_key: value}, keyed like the container's /api/metrics."""
    out = {}
    for d in devices:
        r = decode(d, state)
        if d.kind == "pico_internal" and "supply_v" in r:
            out["pico.supply_v"] = r["supply_v"]
        for f in METRICS.get(d.kind, ()):
            if f in r:
                out["%s.%s" % (d.key, f)] = r[f]
    return out


def pico_clock(devices, state):
    """The Pico's own UTC clock (Unix seconds), or None: a time source when
    there's no internet for NTP."""
    for d in devices:
        if d.kind == "system":
            v = state.get(d.start)
            if _ok(v) and u32(v, 0) > 1600000000:
                return u32(v, 0)
    return None
