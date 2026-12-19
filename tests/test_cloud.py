"""The cloud's pure parts: certificates, tier policy, claim codes, payloads,
and the van-side uplink's logic. The running stack is tested by cloud/e2e.py."""

import json
import sys
from collections import deque
from pathlib import Path

import pytest
from cryptography import x509
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec, rsa
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "cloud"))
from cloudapi import payload, pki, policy  # noqa: E402
from backend import uplink  # noqa: E402


@pytest.fixture(scope="module")
def ca():
    root_key, root = pki.make_root()
    key, cert = pki.make_intermediate(root_key, root)
    return root, key, cert


def _csr(key, cn="anything"):
    return (x509.CertificateSigningRequestBuilder()
            .subject_name(x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, cn)]))
            .sign(key, hashes.SHA256())).public_bytes(pki.serialization.Encoding.PEM)


# ── certificates ─────────────────────────────────────────────────────────
def test_device_cert_chains_to_root_and_is_client_only(ca):
    root, ca_key, ca_cert = ca
    _, csr = uplink.make_key_and_csr()
    cert = pki.sign_device_csr(csr, ca_key, ca_cert, "dev_0123456789abcdef")
    cert.verify_directly_issued_by(ca_cert)
    ca_cert.verify_directly_issued_by(root)
    eku = cert.extensions.get_extension_for_class(x509.ExtendedKeyUsage).value
    assert list(eku) == [ExtendedKeyUsageOID.CLIENT_AUTH]
    assert not cert.extensions.get_extension_for_class(x509.BasicConstraints).value.ca


def test_cn_is_ours_whatever_the_request_asks_for(ca):
    """A van asking for the ingest service's name must not get it: the CN
    is the broker username, and svc-ingest may read every van."""
    _, ca_key, ca_cert = ca
    csr = _csr(ec.generate_private_key(ec.SECP256R1()), cn="svc-ingest")
    cert = pki.sign_device_csr(csr, ca_key, ca_cert, "dev_aaaaaaaaaaaaaaaa")
    assert pki.common_name(cert) == "dev_aaaaaaaaaaaaaaaa"


def test_weak_or_broken_requests_are_refused(ca):
    _, ca_key, ca_cert = ca
    with pytest.raises(pki.CsrError):
        pki.sign_device_csr(b"not a csr", ca_key, ca_cert, "dev_aaaaaaaaaaaaaaaa")
    weak = _csr(rsa.generate_private_key(public_exponent=65537, key_size=1024))
    with pytest.raises(pki.CsrError):
        pki.sign_device_csr(weak, ca_key, ca_cert, "dev_aaaaaaaaaaaaaaaa")
    tampered = _csr(ec.generate_private_key(ec.SECP256R1())).replace(b"A", b"B", 1)
    with pytest.raises(pki.CsrError):
        pki.sign_device_csr(tampered, ca_key, ca_cert, "dev_aaaaaaaaaaaaaaaa")


def test_intermediate_cannot_sign_further_cas(ca):
    _, _, ca_cert = ca
    assert ca_cert.extensions.get_extension_for_class(x509.BasicConstraints).value.path_length == 0


def test_server_cert_names(ca):
    _, ca_key, ca_cert = ca
    _, cert = pki.make_server(ca_key, ca_cert, ["mqtt.example.com", "127.0.0.1"])
    san = cert.extensions.get_extension_for_class(x509.SubjectAlternativeName).value
    assert san.get_values_for_type(x509.DNSName) == ["mqtt.example.com"]
    assert [str(i) for i in san.get_values_for_type(x509.IPAddress)] == ["127.0.0.1"]


# ── policy ───────────────────────────────────────────────────────────────
def test_history_limited_by_tier():
    assert policy.history_hours(policy.TIERS["bronze"], 24) == 0
    assert policy.history_hours(policy.TIERS["silver"], 24 * 30) == 24 * 7
    assert policy.history_hours(policy.TIERS["gold"], 24 * 30) == 24 * 30
    assert policy.TIERS["gold"].offline_alerts and not policy.TIERS["silver"].offline_alerts


def test_claim_codes():
    code = policy.new_claim_code()
    assert len(code) == 9 and code[4] == "-"
    assert not set(code.replace("-", "")) & set("01OIL")
    pepper = b"p"
    assert policy.claim_hash(code.lower().replace("-", " "), pepper) == policy.claim_hash(code, pepper)
    assert policy.claim_hash(code, b"other") != policy.claim_hash(code, pepper)
    assert policy.DEVICE_ID_RE.match(policy.new_device_id())


def test_offline_counts_from_the_latest_of_seen_paired_and_our_reconnect():
    h = 7200
    assert policy.is_offline(10_000, last_seen=1_000, created=0, ingest_since=0, threshold_s=h)
    assert not policy.is_offline(10_000, last_seen=5_000, created=0, ingest_since=0, threshold_s=h)
    # Our broker connection came back recently: give vans time to reconnect.
    assert not policy.is_offline(10_000, last_seen=1_000, created=0, ingest_since=9_000, threshold_s=h)
    # Never heard from, but only just paired.
    assert not policy.is_offline(10_000, last_seen=None, created=9_000, ingest_since=0, threshold_s=h)
    # Our ingest is down: can't tell, so nobody is offline.
    assert not policy.is_offline(10_000, last_seen=0, created=0, ingest_since=None, threshold_s=h)


# ── payloads ─────────────────────────────────────────────────────────────
NOW = 1_800_000_000


def test_parse_single_and_batch():
    one = json.dumps({"v": 1, "ts": NOW, "m": {"battery.0.soc_pct": 87.5}}).encode()
    assert payload.parse_up(one, NOW) == [(NOW, {"battery.0.soc_pct": 87.5})]
    batch = json.dumps({"v": 1, "batch": [{"ts": NOW - 60, "m": {"a": 1}}, {"ts": NOW - 120, "m": {"a": 2}}]})
    assert [t for t, _ in payload.parse_up(batch.encode(), NOW)] == [NOW - 120, NOW - 60]


def test_parse_drops_junk():
    msg = {"v": 1, "batch": [
        {"ts": NOW, "m": {"ok": 1, "bool": True, "str": "x", "nan": float("nan"), "k" * 81: 1}},
        {"ts": NOW - 40 * 86400, "m": {"old": 1}},        # too old
        {"ts": NOW + 3600, "m": {"future": 1}},           # clock way ahead
        {"m": {"noclock": 2}},                            # stamped now
        "garbage"]}
    assert payload.parse_up(json.dumps(msg).encode(), NOW) == [(NOW, {"ok": 1.0}), (NOW, {"noclock": 2.0})]
    for bad in (b"nope", b"[]", json.dumps({"v": 2}).encode()):
        with pytest.raises(payload.PayloadError):
            payload.parse_up(bad, NOW)


def test_topics():
    assert payload.topic_device("d/dev_x/up") == ("dev_x", "up")
    assert payload.topic_device("d/dev_x/up/more") is None
    assert payload.topic_device("x/dev_x/up") is None


# ── van-side uplink ──────────────────────────────────────────────────────
def test_live_mode_and_interval():
    assert uplink.interval(100, live_until=0, base=60) == 60
    until = uplink.live_until_from(payload.cmd_live(120), 100)
    assert until == 220 and uplink.interval(150, until, 60) == 1.0
    assert uplink.live_until_from(b'{"live_s": 99999}', 0) == uplink.MAX_LIVE_S
    for bad in (b"x", b'{"live_s": -1}', b'{"live_s": true}', b"[]"):
        assert uplink.live_until_from(bad, 0) is None


def test_queue_becomes_messages_the_cloud_accepts():
    q = deque(uplink.record({"a": 1.23456, "b": True, "c": 2}, NOW - i) for i in reversed(range(450)))   # oldest first, as queued
    msgs = uplink.messages(q)
    assert len(msgs) == 3                                   # 200 + 200 + 50
    got = [r for m in msgs for r in payload.parse_up(m, NOW)]
    assert len(got) == 450 and got[-1] == (NOW, {"a": 1.235, "c": 2.0})
    single = uplink.messages(deque([uplink.record({"a": 1}, NOW)]))
    assert payload.parse_up(single[0], NOW) == [(NOW, {"a": 1.0})]
    assert uplink.record({"flag": True}, NOW) is None
