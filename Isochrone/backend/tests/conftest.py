import base64
import pytest
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import decode_dss_signature
from fastapi.testclient import TestClient

from app.config import get_settings
from app.main import create_app


@pytest.fixture
def client(monkeypatch):
    monkeypatch.setenv("AUTH_REQUIRED", "false")
    get_settings.cache_clear()
    app = create_app(use_memory_repo=True, enable_background_loops=False)
    with TestClient(app) as tc:
        yield tc
    get_settings.cache_clear()


@pytest.fixture
def p256_keypair():
    priv = ec.generate_private_key(ec.SECP256R1())
    pub_pem = priv.public_key().public_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PublicFormat.SubjectPublicKeyInfo,
    ).decode("utf-8")
    return priv, pub_pem


def sign_der_b64(priv: ec.EllipticCurvePrivateKey, nonce: str) -> str:
    sig = priv.sign(nonce.encode("utf-8"), ec.ECDSA(hashes.SHA256()))
    return base64.b64encode(sig).decode("ascii")


def sign_webcrypto_p1363_b64(priv: ec.EllipticCurvePrivateKey, nonce: str) -> str:
    sig_der = priv.sign(nonce.encode("utf-8"), ec.ECDSA(hashes.SHA256()))
    r, s = decode_dss_signature(sig_der)
    raw = r.to_bytes(32, "big") + s.to_bytes(32, "big")
    return base64.b64encode(raw).decode("ascii")
