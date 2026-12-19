"""Certificates for the cloud: a root, an intermediate that signs devices,
the broker's server certificate and the ingest service's client certificate.

Keys are EC P-256 throughout: small, fast on an ESP32 (mbedTLS), and
supported by Mosquitto and AWS IoT alike.
"""

from __future__ import annotations

import datetime as dt
import ipaddress
import secrets

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import ExtendedKeyUsageOID, NameOID

DEVICE_DAYS = 825          # renewal comes before this (see cloud/README.md)
SERVER_DAYS = 825
INTERMEDIATE_DAYS = 5 * 365
ROOT_DAYS = 20 * 365


class CsrError(ValueError):
    """A certificate request we won't sign."""


def new_key() -> ec.EllipticCurvePrivateKey:
    return ec.generate_private_key(ec.SECP256R1())


def key_pem(key) -> bytes:
    return key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                             serialization.NoEncryption())


def cert_pem(cert: x509.Certificate) -> bytes:
    return cert.public_bytes(serialization.Encoding.PEM)


def load_key(pem: bytes):
    return serialization.load_pem_private_key(pem, password=None)


def load_cert(pem: bytes) -> x509.Certificate:
    return x509.load_pem_x509_certificate(pem)


def _name(cn: str) -> x509.Name:
    return x509.Name([x509.NameAttribute(NameOID.ORGANIZATION_NAME, "campvan-dash"),
                      x509.NameAttribute(NameOID.COMMON_NAME, cn)])


def _builder(subject: x509.Name, issuer: x509.Name, public_key, days: int) -> x509.CertificateBuilder:
    now = dt.datetime.now(dt.timezone.utc)
    return (x509.CertificateBuilder()
            .subject_name(subject).issuer_name(issuer).public_key(public_key)
            .serial_number(int.from_bytes(secrets.token_bytes(16), "big") >> 1)
            .not_valid_before(now - dt.timedelta(minutes=5))
            .not_valid_after(now + dt.timedelta(days=days))
            .add_extension(x509.SubjectKeyIdentifier.from_public_key(public_key), critical=False))


def make_root(cn: str = "campvan-dash root CA"):
    key = new_key()
    cert = (_builder(_name(cn), _name(cn), key.public_key(), ROOT_DAYS)
            .add_extension(x509.BasicConstraints(ca=True, path_length=1), critical=True)
            .add_extension(x509.KeyUsage(False, False, False, False, False, True, True, False, False),
                           critical=True)
            .sign(key, hashes.SHA256()))
    return key, cert


def make_intermediate(root_key, root_cert: x509.Certificate, cn: str = "campvan-dash device CA"):
    key = new_key()
    cert = (_builder(_name(cn), root_cert.subject, key.public_key(), INTERMEDIATE_DAYS)
            .add_extension(x509.BasicConstraints(ca=True, path_length=0), critical=True)
            .add_extension(x509.KeyUsage(False, False, False, False, False, True, True, False, False),
                           critical=True)
            .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(root_key.public_key()),
                           critical=False)
            .sign(root_key, hashes.SHA256()))
    return key, cert


def _leaf(ca_key, ca_cert: x509.Certificate, public_key, cn: str, days: int,
          eku: list, sans: list[str] | None = None) -> x509.Certificate:
    b = (_builder(_name(cn), ca_cert.subject, public_key, days)
         .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
         .add_extension(x509.KeyUsage(True, False, False, False, True, False, False, False, False),
                        critical=True)
         .add_extension(x509.ExtendedKeyUsage(eku), critical=False)
         .add_extension(x509.AuthorityKeyIdentifier.from_issuer_public_key(ca_key.public_key()),
                        critical=False))
    if sans:
        names: list[x509.GeneralName] = []
        for s in sans:
            try:
                names.append(x509.IPAddress(ipaddress.ip_address(s)))
            except ValueError:
                names.append(x509.DNSName(s))
        b = b.add_extension(x509.SubjectAlternativeName(names), critical=False)
    return b.sign(ca_key, hashes.SHA256())


def make_server(ca_key, ca_cert, hostnames: list[str]):
    """The broker's certificate: every name and address clients use for it."""
    key = new_key()
    cert = _leaf(ca_key, ca_cert, key.public_key(), hostnames[0], SERVER_DAYS,
                 [ExtendedKeyUsageOID.SERVER_AUTH], sans=hostnames)
    return key, cert


def make_client(ca_key, ca_cert, cn: str, days: int = DEVICE_DAYS):
    """A client certificate with a key made here (the ingest service's own)."""
    key = new_key()
    return key, _leaf(ca_key, ca_cert, key.public_key(), cn, days, [ExtendedKeyUsageOID.CLIENT_AUTH])


def sign_device_csr(csr_pem: bytes, ca_key, ca_cert: x509.Certificate, device_id: str) -> x509.Certificate:
    """Sign a gateway's request. The device id we assign becomes the CN,
    whatever the request asked for: the broker uses the CN as the username,
    and the ACL confines that username to its own topics."""
    try:
        csr = x509.load_pem_x509_csr(csr_pem)
    except ValueError as exc:
        raise CsrError("not a PEM certificate request") from exc
    if not csr.is_signature_valid:
        raise CsrError("request signature does not verify")
    pub = csr.public_key()
    if isinstance(pub, ec.EllipticCurvePublicKey):
        if pub.curve.name not in ("secp256r1", "secp384r1"):
            raise CsrError("EC keys must be P-256 or P-384")
    else:
        from cryptography.hazmat.primitives.asymmetric import rsa
        if not isinstance(pub, rsa.RSAPublicKey) or pub.key_size < 2048:
            raise CsrError("key must be EC P-256/P-384 or RSA 2048+")
    return _leaf(ca_key, ca_cert, pub, device_id, DEVICE_DAYS, [ExtendedKeyUsageOID.CLIENT_AUTH])


def common_name(cert: x509.Certificate) -> str:
    return cert.subject.get_attributes_for_oid(NameOID.COMMON_NAME)[0].value
