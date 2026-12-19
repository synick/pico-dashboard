"""tools/vps.py must only ever touch its own test servers."""

from tools import vps


def test_only_servers_with_both_label_and_tag(monkeypatch):
    servers = [
        {"id": "1", "label": "campvan-test", "tags": ["campvan-test"]},
        {"id": "2", "label": "campvan-test", "tags": []},             # label alone isn't enough
        {"id": "3", "label": "VPN1", "tags": ["campvan-test"]},       # nor the tag alone
        {"id": "4", "label": "web", "tags": None},
    ]
    v = vps.Vultr.__new__(vps.Vultr)
    monkeypatch.setattr(v, "list", lambda path, field, **kw: servers, raising=False)
    assert [s["id"] for s in v.mine()] == ["1"]


def test_sslip_name():
    assert vps.host_name("203.0.113.7") == "203-0-113-7.sslip.io"
