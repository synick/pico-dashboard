"""The ESP32's MicroPython port decodes the same capture to the same numbers
as the container, and the container stores what the board sends."""

import importlib.util
import os
from pathlib import Path

import pytest

from backend import bms as ref_bms
from backend.metrics import flatten
from backend.simarine import protocol as p
from backend.simarine.client import PicoClient
from backend.simarine.devices import device_from_properties
from test_bms import CHUNKS

ESP32 = Path(__file__).resolve().parent.parent / "esp32"


def _load(name):
    spec = importlib.util.spec_from_file_location(f"esp32_{name}", ESP32 / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


sm = _load("simarine")
tb = _load("topband")


def test_requests_match_the_container():
    assert sm.device_count_request() == p.device_count_request()
    assert all(sm.device_info_request(i) == p.device_info_request(i) for i in range(40))


def test_metrics_match_the_container_for_every_captured_packet(capture):
    devs = []
    for i, h in enumerate(capture["device_info_responses"]):
        _, payload = sm.parse_frame(bytes.fromhex(h))
        devs.append(sm.Device(i, *sm.parse_properties(payload)))
    sm.assign_slots(devs)

    client = PicoClient(replay_file="x")
    client._install_devices([device_from_properties(i, p.parse_properties(p.parse_frame(bytes.fromhex(h)).payload))
                             for i, h in enumerate(capture["device_info_responses"])])
    compared = 0
    for h in capture["sensor_state_packets"]:
        raw = bytes.fromhex(h)
        _, payload = sm.parse_frame(raw)
        esp = sm.metrics(devs, sm.parse_properties(payload)[0])
        client.handle_datagram(raw, ("replay", 43210))
        ref = {k: v["value"] for k, v in flatten(client.snapshot()).items() if k != "pico.online"}
        assert esp.keys() == ref.keys()
        for k in ref:
            assert esp[k] == pytest.approx(ref[k]), k
        compared += len(ref)
    assert compared > 100


def test_bad_crc_rejected(capture):
    raw = bytearray(bytes.fromhex(capture["sensor_state_packets"][0]))
    raw[20] ^= 1
    with pytest.raises(sm.ProtocolError):
        sm.parse_frame(bytes(raw))


def test_bms_decode_matches_the_container():
    esp = tb.decode(tb.frames_from_chunks(CHUNKS)[0])
    ref = ref_bms.decode(ref_bms.frames_from_chunks(CHUNKS)[0])
    for k, v in esp.items():
        assert v == pytest.approx(ref[k]) if not isinstance(v, list) else v == ref[k], k


def test_shadow_rows_keys_and_limits():
    os.environ.setdefault("MDNS_ADVERTISE", "false")
    import main
    now = 2_000_000_000.0
    rows = main.shadow_rows("xiao", [
        {"ts": now - 60, "m": {"battery.28.soc_pct": 77.5, "pico.online": 1}},
        {"ts": None, "m": {"bms.main.voltage_v": 13.3, "flag": True, "s": "x"}},
        {"ts": now - 90 * 86400, "m": {"battery.28.soc_pct": 1}},     # too old
    ], now)
    assert rows == [(int(now - 60), "esp32.xiao.battery.28.soc_pct", 77.5),
                    (int(now - 60), "esp32.xiao.pico.online", 1.0),
                    (int(now), "esp32.xiao.bms.main.voltage_v", 13.3)]
