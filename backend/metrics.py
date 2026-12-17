"""Flatten a Pico snapshot into named numeric metrics for history and alarms."""

from __future__ import annotations

from typing import Any

# group -> {field: (label, unit)}
METRIC_FIELDS: dict[str, dict[str, tuple[str, str]]] = {
    "batteries": {"soc_pct": ("State of charge", "%"), "voltage_v": ("Voltage", "V"),
                  "current_a": ("Current", "A"), "remaining_ah": ("Remaining", "Ah")},
    "tanks": {"level_pct": ("Level", "%"), "volume_l": ("Volume", "L")},
    "temperatures": {"temp_c": ("Temperature", "°C")},
    "barometers": {"pressure_mbar": ("Pressure", "mbar"), "trend_mbar_h": ("Trend", "mbar/h")},
    "inclinometers": {"angle_deg": ("Angle", "°")},
    "currents": {"current_a": ("Current", "A"), "charge_ah": ("Net charge", "Ah")},
    "voltages": {"voltage_v": ("Voltage", "V")},
}


def flatten(snapshot: dict[str, Any]) -> dict[str, dict[str, Any]]:
    """{metric_key: {"value", "label", "unit"}} for every numeric reading."""
    out: dict[str, dict[str, Any]] = {}
    for group, fields in METRIC_FIELDS.items():
        for dev in snapshot.get(group, []):
            for fname, (flabel, unit) in fields.items():
                val = dev.get(fname)
                if isinstance(val, (int, float)):
                    out[f"{dev['key']}.{fname}"] = {
                        "value": float(val), "label": f"{dev['name']} {flabel.lower()}",
                        "unit": unit}
    supply = snapshot.get("pico", {}).get("supply_v")
    if isinstance(supply, (int, float)):
        out["pico.supply_v"] = {"value": float(supply), "label": "Pico supply", "unit": "V"}
    out["pico.online"] = {"value": 1.0 if snapshot.get("online") else 0.0,
                          "label": "Pico online", "unit": ""}
    return out
