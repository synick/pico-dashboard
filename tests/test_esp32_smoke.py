import pytest

from tools import esp32_smoke as s


class FakeServer:
    """Answers the three endpoints the smoke test reads."""

    def __init__(self, shadow, metrics, histories):
        self.shadow, self.metrics, self.histories = shadow, metrics, histories

    def get(self, path):
        if path == "/api/shadow":
            return self.shadow
        if path == "/api/metrics":
            return self.metrics
        from urllib.parse import parse_qs, urlparse
        key = parse_qs(urlparse(path).query)["key"][0]
        source = "pico" if key.startswith("barometer.") else "local"
        return {"key": key, "source": source, "points": self.histories.get(key, [])}


def _server(board_soc=92.0, bms=True, last_ago=12.0):
    metrics = {"battery.28.soc_pct": 92.0, "tank.1.level_pct": 87.0, "barometer.1.pressure_mbar": 991.1}
    hist = {
        "battery.28.soc_pct": [[600, 92.0], [660, 92.0]],
        "esp32.xiao.battery.28.soc_pct": [[600, board_soc], [660, 92.0]],
        "tank.1.level_pct": [[600, 87.0]],
        "esp32.xiao.tank.1.level_pct": [[600, 87.4]],
        "esp32.xiao.barometer.1.pressure_mbar": [[600, 990.9], [660, 991.0]],
    }
    if bms:
        metrics["bms.house.soc_pct"] = 77.0
        hist["bms.house.soc_pct"] = [[600, 77.0]]
        hist["esp32.xiao.bms.house.soc_pct"] = [[600, 76.0]]
    # The shape /api/metrics really answers with.
    shaped = {k: {"value": v, "label": k, "unit": ""} for k, v in metrics.items()}
    shaped["battery.28.name"] = "Main"                      # anything else is skipped
    return FakeServer({"xiao": {"records": 40, "last_ago": last_ago}}, shaped, hist)


def test_matching_board_passes():
    problems, results, passed = s.run(_server().get, "xiao")
    assert problems == [] and passed
    by_key = {r.key: r for r in results}
    assert by_key["battery.28.soc_pct"].status == "ok" and by_key["battery.28.soc_pct"].buckets == 2
    # Barometer history comes from the Pico's own record: compared with the reading now.
    assert by_key["barometer.1.pressure_mbar"].status == "ok"
    assert by_key["bms.house.soc_pct"].diff == 1.0     # within the battery's wider room
    assert "battery.28.name" not in by_key                 # not a reading


def test_a_differing_reading_fails_and_says_which():
    problems, results, passed = s.run(_server(board_soc=80.0).get, "xiao")
    assert not passed
    bad = [r for r in results if r.status == "differs"]
    assert [r.key for r in bad] == ["battery.28.soc_pct"] and bad[0].diff == 6.0 and bad[0].worst == 12.0
    assert "DIFFERS battery.28.soc_pct" in s.report("xiao", problems, results, passed)


def test_device_name_is_matched_the_way_the_server_files_it():
    assert s.device_slug("XIAO S3") == "xiao-s3"
    assert s.run(_server().get, "XIAO")[2]                           # "XIAO" is filed as "xiao"


def test_one_bucket_off_while_a_load_switches_does_not_fail():
    """The board and the container sample at different moments: when a load
    switches on within a minute one bucket can differ a lot. The mean decides."""
    srv = _server()
    srv.metrics["current.22.current_a"] = {"value": -5.5, "label": "", "unit": ""}
    srv.histories["current.22.current_a"] = [[t, -5.5] for t in range(0, 600, 60)]
    board = [[t, -5.5] for t in range(0, 600, 60)]
    board[4] = [240, -9.4]                                   # the fridge kicked in
    srv.histories["esp32.xiao.current.22.current_a"] = board
    problems, results, passed = s.run(srv.get, "xiao")
    r = {r.key: r for r in results}["current.22.current_a"]
    assert passed and r.status == "ok" and r.worst == pytest.approx(3.9) and r.diff == pytest.approx(0.39)


def test_board_never_heard():
    problems, results, passed = s.run(_server().get, "duinotech")
    assert not passed and results == []
    assert "never heard from 'duinotech'" in problems[0] and "xiao" in problems[0]


def test_silent_board_and_missing_battery_are_problems():
    srv = _server(last_ago=400)
    del srv.histories["esp32.xiao.bms.house.soc_pct"]
    problems, _, passed = s.run(srv.get, "xiao")
    assert not passed
    assert any("400 s ago" in p for p in problems)
    assert any("no battery readings" in p for p in problems)
    problems, _, _ = s.run(srv.get, "xiao", expect_battery=False)      # --no-battery
    assert not any("no battery readings" in p for p in problems)


def test_failed_battery_reads_are_not_battery_readings():
    srv = _server()
    del srv.histories["esp32.xiao.bms.house.soc_pct"]
    srv.metrics["bms.house.online"] = {"value": 1.0, "label": "", "unit": ""}
    srv.histories["esp32.xiao.bms.house.online"] = [[600, 0.0]]      # every read timed out
    problems, _, passed = s.run(srv.get, "xiao")
    assert not passed and any("no battery readings" in p for p in problems)


def test_cell_spread_in_whole_millivolts():
    assert s.tolerance("bms.house.cell_delta_mv", 1.8) == 3.0 * s.BMS_FACTOR


def test_tolerances():
    assert s.tolerance("battery.28.voltage_v", 13.2) == 0.05
    assert s.tolerance("current.1.current_a", 40.0) == 2.0           # 5 % of a big current
    assert s.tolerance("bms.house.voltage_v", 13.2) == pytest.approx(0.15)   # battery: three times the room
    assert s.tolerance("pico.online", 1.0) == 0.0
    assert s.tolerance("something.else", 100.0) == 2.0               # default: 2 %


def test_main_reports_an_unreachable_server(capsys):
    assert s.main(["--server", "http://127.0.0.1:9", "--device", "xiao"]) == 2
    assert "Can't reach" in capsys.readouterr().out
