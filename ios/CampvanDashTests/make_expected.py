"""Regenerate expected_decode.json from the Python decoder.

    cd <repo> && .venv/bin/python ios/CampvanDashTests/make_expected.py
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from backend.simarine import protocol as p  # noqa: E402
from backend.simarine.devices import assign_slots, decode_device, device_from_properties  # noqa: E402

cap = json.loads((ROOT / "tests/fixtures/pico_capture.json").read_text())
devs = [device_from_properties(i, p.parse_properties(p.parse_frame(bytes.fromhex(h)).payload))
        for i, h in enumerate(cap["device_info_responses"])]
used = assign_slots(devs)
state = p.parse_properties(p.parse_frame(bytes.fromhex(cap["sensor_state_packets"][0])).payload).values
out = {"device_count": p.parse_device_count(p.parse_frame(bytes.fromhex(cap["device_count_response"]))),
       "slots_used": used, "devices": {}}
keep = ["soc_pct", "remaining_ah", "current_a", "voltage_v", "power_w", "time_remaining_s", "level_pct",
        "volume_l", "temp_c", "pressure_mbar", "trend_mbar_h", "charge_ah", "capacity_l", "capacity_ah",
        "fluid", "chemistry"]
for d in devs:
    if d.kind in ("battery", "tank", "temperature", "barometer", "current", "voltage"):
        r = {**d.public(), **decode_device(d, state)}
        out["devices"][d.key] = {"name": d.name, **{k: r[k] for k in keep if r.get(k) is not None}}
(Path(__file__).parent / "expected_decode.json").write_text(json.dumps(out, indent=1) + "\n")
