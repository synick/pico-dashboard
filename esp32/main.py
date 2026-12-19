"""
ESP32 van telemetry (MicroPython), the prototype that may replace the MeLE
container one day. For now it runs alongside it and sends what it reads to
the container's /api/shadow, which stores it as esp32.<device>.* so the two
can be compared (tools/compare_shadow.py).

  - Pico: listens for its UDP broadcasts, reads the device list over TCP
    5001 (then lets go: the Pico serves one TCP client at a time).
  - Battery: once a minute connects to the Enerdrive BMS over Bluetooth,
    listens a few seconds, disconnects (it allows one connection at a time,
    so the owner's app and the MeLE's bridge get the rest of the minute).
  - Offline: readings go to flash (buffer.py) and are sent, oldest first,
    once the server answers again.
  - Time: NTP when there's internet, else the Pico's own UTC clock.
  - A hardware watchdog resets the board if the loop ever hangs.

Needs aioble:  mpremote mip install aioble
"""

import asyncio
import gc
import json
import socket
import time

import machine
import network

import buffer
import config
import simarine as sm

try:
    import aioble
    import bluetooth
except ImportError:
    aioble = None

EPOCH_FIX = 946684800 if time.gmtime(0)[0] == 2000 else 0   # older ports count from 2000
FRESH_S = 5

# Memory. When MicroPython's own heap runs short it borrows from the heap
# Wi-Fi and Bluetooth share, and keeps it: on the ESP32-C3 that left Wi-Fi
# with no buffers (548 bytes free), still "connected" but passing nothing.
# So: allocate little, collect often, and restart if it happens anyway.
QUEUE_MAX = 8            # records held in RAM before they go to flash
SEND_MAX = 5             # records per POST
IDF_LOW = 8000           # Wi-Fi/Bluetooth heap below this twice in a row: restart
STUCK_S = 180            # Pico and server both unreachable this long: restart
gc.threshold(4096)


def idf_free():
    try:
        import esp32
        return sum(h[2] for h in esp32.idf_heap_info(esp32.HEAP_DATA))
    except Exception:
        return None


class _NoWdt:
    def feed(self):
        pass


# Started in main(), and only with WATCHDOG = True: once on, an ESP32
# watchdog can't be stopped, so the board resets 2 min after you stop the
# script from Thonny. Leave it off while trying things out.
wdt = _NoWdt()


def log(*a):
    print("[%d]" % (time.ticks_ms() // 1000), *a)


# ── time ───────────────────────────────────────────────────────────────────

class Clock:
    ntp_ok = False
    pico_utc = None      # (pico clock, ticks_ms when heard)

    def now(self):
        if self.ntp_ok:
            return time.time() + EPOCH_FIX
        if self.pico_utc:
            utc, at = self.pico_utc
            return utc + time.ticks_diff(time.ticks_ms(), at) // 1000
        return None

    def try_ntp(self):
        try:
            import ntptime
            ntptime.settime()
            self.ntp_ok = True
            log("time from NTP")
        except Exception as e:
            log("NTP failed:", e)


clock = Clock()


# ── Wi-Fi ──────────────────────────────────────────────────────────────────

wlan = network.WLAN(network.STA_IF)


async def wifi_task():
    wlan.active(True)
    while True:
        if not wlan.isconnected():
            log("Wi-Fi: connecting to", config.WIFI_SSID)
            try:
                wlan.connect(config.WIFI_SSID, config.WIFI_PASSWORD)
            except OSError as e:
                log("Wi-Fi:", e)
            for _ in range(30):
                if wlan.isconnected():
                    break
                await asyncio.sleep(1)
            if wlan.isconnected():
                log("Wi-Fi up", wlan.ifconfig()[0], "RSSI", wlan.status("rssi"))
                if not clock.ntp_ok:
                    clock.try_ntp()
        await asyncio.sleep(5)


# ── Pico ───────────────────────────────────────────────────────────────────

class Pico:
    def __init__(self):
        self.ip = config.PICO_IP
        self.devices = []
        self.slots = 0
        self.state = {}
        self.last_ms = None
        self.want_devices = True
        self.gaps = 0

    def fresh(self):
        return self.last_ms is not None and time.ticks_diff(time.ticks_ms(), self.last_ms) < FRESH_S * 1000

    def handle(self, data, ip):
        """Called ~10 times a second: only a cheap header check here. The
        packet is decoded (CRC and all) when a sample is taken."""
        if self.ip and ip != self.ip:
            return
        if len(data) < 16 or data[6] != sm.MSG_SENSOR_STATE or data[:6] != sm.HEADER_PREFIX:
            return
        if not self.ip:
            self.ip = ip
            log("Pico heard at", ip)
        if not self.fresh() and self.last_ms is not None:
            self.gaps += 1
            log("Pico back after", time.ticks_diff(time.ticks_ms(), self.last_ms) // 1000, "s")
        self.raw = data
        self.last_ms = time.ticks_ms()

    def decode(self):
        """Decode the latest packet into self.state; False if it was bad."""
        raw, self.raw = getattr(self, "raw", None), None
        if raw is None:
            return bool(self.state)
        try:
            _, payload = sm.parse_frame(raw)
            values, _ = sm.parse_properties(payload)
        except sm.ProtocolError:
            return False
        self.state = values
        if self.devices and values and max(values) >= self.slots:
            self.want_devices = True
        utc = sm.pico_clock(self.devices, values)
        if utc:
            clock.pico_utc = (utc, self.last_ms)
        return True


pico = Pico()


async def pico_udp_task():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("0.0.0.0", config.PICO_UDP_PORT))
    s.setblocking(False)
    while True:
        for _ in range(20):          # drain, ~10 packets a second arrive
            try:
                data, addr = s.recvfrom(1500)
            except OSError:
                break
            pico.handle(data, addr[0])
        await asyncio.sleep_ms(50)


async def _read_frame(reader, timeout=5):
    buf = b""
    while len(buf) < 13 or len(buf) < 13 + sm.u16(buf, 11):
        chunk = await asyncio.wait_for(reader.read(512), timeout)
        if not chunk:
            raise OSError("Pico closed the connection")
        buf += chunk
    return buf


async def read_devices():
    reader, writer = await asyncio.wait_for(asyncio.open_connection(pico.ip, config.PICO_TCP_PORT), 5)
    try:
        async def ask(req):
            writer.write(req)
            await writer.drain()
            return sm.parse_frame(await _read_frame(reader))

        msg, payload = await ask(sm.device_count_request())
        count = payload[5] + 1
        devices = []
        for i in range(count):
            _, payload = await ask(sm.device_info_request(i))
            values, strings = sm.parse_properties(payload)
            devices.append(sm.Device(i, values, strings))
    finally:
        writer.close()
        await writer.wait_closed()
    return devices


async def pico_devices_task():
    backoff = 5
    last_ok = None
    while True:
        due = last_ok is None or time.ticks_diff(time.ticks_ms(), last_ok) > 600_000
        if pico.ip and wlan.isconnected() and (pico.want_devices or due
                                               or (pico.devices and not pico.fresh())):
            try:
                devs = await read_devices()
                pico.slots = sm.assign_slots(devs)
                pico.devices = devs
                pico.want_devices = False
                last_ok = time.ticks_ms()
                backoff = 5
                log("Pico: %d devices, %d slots" % (len(devs), pico.slots))
                gc.collect()
            except Exception as e:
                log("Pico device list failed:", repr(e))
                await asyncio.sleep(backoff)
                backoff = min(backoff * 2, 60)
                continue
        await asyncio.sleep(20)


# ── battery over Bluetooth ─────────────────────────────────────────────────

async def read_bms():
    import topband
    addr_type = getattr(config, "BMS_ADDR_TYPE", aioble.ADDR_PUBLIC)
    dev = aioble.Device(addr_type, config.BMS_ADDRESS)
    conn = await dev.connect(timeout_ms=8000)
    chunks = []
    async with conn:
        svc = await conn.service(bluetooth.UUID(0xFFE0))
        ch = await svc.characteristic(bluetooth.UUID(0xFFE4))
        await ch.subscribe(notify=True)
        end = time.ticks_add(time.ticks_ms(), config.BMS_LISTEN_S * 1000)
        while time.ticks_diff(end, time.ticks_ms()) > 0:
            try:
                chunks.append(bytes(await ch.notified(timeout_ms=max(time.ticks_diff(end, time.ticks_ms()), 1))))
            except asyncio.TimeoutError:
                break
    frames = topband.frames_from_chunks(chunks)
    if not frames:
        raise OSError("connected, but no complete reading (%d chunks)" % len(chunks))
    return topband.decode(frames[-1])


async def bms_task(out):
    if not (aioble and config.BMS_ADDRESS):
        log("Battery: not configured")
        return
    # Bluetooth on once, after Wi-Fi has connected, and left on. Tested on the
    # ESP32-C3 (MicroPython 1.29): switched on before Wi-Fi connected, Wi-Fi
    # died within a minute; switched on by the first connect, the controller
    # asserted (emi.c 164). Wi-Fi first, then Bluetooth, runs both fine.
    while not wlan.isconnected():
        await asyncio.sleep(1)
    await asyncio.sleep(2)
    bluetooth.BLE().active(True)
    log("Bluetooth on")
    while True:
        # Wait for our slot in the minute, so we don't collide with the bridge.
        now = clock.now()
        if now is not None:
            wait = (config.BMS_OFFSET_S - now % config.BMS_EVERY_S) % config.BMS_EVERY_S
        else:
            wait = config.BMS_EVERY_S
        await asyncio.sleep(wait or config.BMS_EVERY_S)
        try:
            r = await read_bms()
            m = {"bms.%s.%s" % (config.BMS_ID, k): v for k, v in r.items() if isinstance(v, (int, float))}
            m["bms.%s.online" % config.BMS_ID] = 1
            out.add("bms", m, problems=r.get("problems"))
            log("Battery: %s %% %.2f V %.2f A" % (r["soc_pct"], r["voltage_v"], r["current_a"]))
        except Exception as e:
            # Busy (the app or the bridge has it), out of range: try next minute.
            log("Battery read failed:", repr(e))
            out.add("bms", {"bms.%s.online" % config.BMS_ID: 0}, error=repr(e)[:120])
        gc.collect()


# ── sending ────────────────────────────────────────────────────────────────

async def http_post(url, body, token, timeout=8):
    assert url.startswith("http://")
    hostport, _, path = url[7:].partition("/")
    host, _, port = hostport.partition(":")
    reader, writer = await asyncio.wait_for(asyncio.open_connection(host, int(port or 80)), timeout)
    try:
        data = json.dumps(body).encode()
        writer.write(("POST /%s HTTP/1.0\r\nHost: %s\r\nContent-Type: application/json\r\n"
                      "Authorization: Bearer %s\r\nContent-Length: %d\r\n\r\n")
                     % (path, hostport, token, len(data)))
        writer.write(data)
        await writer.drain()
        line = await asyncio.wait_for(reader.readline(), timeout)
        return int(line.split()[1])
    finally:
        writer.close()
        await writer.wait_closed()


class Outbox:
    def __init__(self):
        self.queue = []
        self.online = None
        self.sent = 0

    def add(self, src, metrics, **extra):
        rec = {"ts": clock.now(), "src": src, "m": metrics}
        rec.update({k: v for k, v in extra.items() if v})
        if rec["ts"] is None:
            rec["up_ms"] = time.ticks_ms()   # no clock yet: the server uses arrival time
        self.queue.append(rec)
        if len(self.queue) > QUEUE_MAX:      # not sending: keep RAM small
            self.spill()

    def spill(self):
        for rec in self.queue:
            buffer.append(rec)
        self.queue = []

    async def send(self, records):
        status = await http_post(config.SERVER_URL, {"device": config.DEVICE_ID, "records": records},
                                 config.SHADOW_TOKEN)
        if status != 200:
            raise OSError("server answered HTTP %d" % status)

    async def run(self):
        while True:
            await asyncio.sleep(2 if self.online else 30)
            if not wlan.isconnected():
                self.spill()
                continue
            try:
                if self.queue:
                    batch, self.queue = self.queue[:SEND_MAX], self.queue[SEND_MAX:]
                    try:
                        await self.send(batch)
                    except Exception:
                        self.queue = batch + self.queue
                        raise
                    self.sent += len(batch)
                while buffer.pending():           # backfill, oldest first
                    path, batch = buffer.take(min(config.SEND_BATCH, SEND_MAX))
                    good = [r for r in batch if r]
                    if good:
                        await self.send(good)
                    buffer.drop(path, len(batch))
                    self.sent += len(good)
                    del batch, good
                    gc.collect()
                    wdt.feed()
                if not self.online:
                    log("Server reachable")
                self.online = True
            except Exception as e:
                if self.online is not False:
                    log("Server unreachable, buffering:", repr(e))
                self.online = False
                self.spill()
            gc.collect()


outbox = Outbox()


async def sample_task():
    while True:
        await asyncio.sleep(config.SAMPLE_EVERY_S)
        wdt.feed()
        m = {"pico.online": 1 if pico.fresh() else 0}
        if pico.fresh() and pico.devices and pico.decode():
            m.update(sm.metrics(pico.devices, pico.state))
        outbox.add("pico", m, rssi=wlan.status("rssi") if wlan.isconnected() else None)


async def main():
    global wdt
    log("van telemetry", config.DEVICE_ID)
    if getattr(config, "WATCHDOG", False):
        wdt = machine.WDT(timeout=120000)
    for coro in (wifi_task(), pico_udp_task(), pico_devices_task(), sample_task(),
                 bms_task(outbox), outbox.run()):
        asyncio.create_task(coro)
    low = 0
    stuck_since = None
    while True:
        await asyncio.sleep(30)
        wdt.feed()
        gc.collect()
        idf = idf_free()
        log("mem %d free, wifi/bt heap %s, queue %d, sent %d, Pico %s, gaps %d" % (
            gc.mem_free(), idf, len(outbox.queue), outbox.sent,
            "fresh" if pico.fresh() else "silent", pico.gaps))
        # Safety net: restart rather than sit "connected" with no traffic.
        # Readings waiting on flash survive it.
        low = low + 1 if idf is not None and idf < IDF_LOW else 0
        stuck = wlan.isconnected() and not pico.fresh() and outbox.online is False
        stuck_since = (stuck_since or time.ticks_ms()) if stuck else None
        reason = None
        if low >= 2:
            reason = "Wi-Fi/Bluetooth heap low (%d bytes)" % idf
        elif stuck_since and time.ticks_diff(time.ticks_ms(), stuck_since) > STUCK_S * 1000:
            reason = "no Pico and no server for %d s" % STUCK_S
        if reason:
            log("Restarting:", reason)
            outbox.spill()
            await asyncio.sleep(1)
            machine.reset()


asyncio.run(main())
