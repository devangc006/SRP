import base64
import hashlib
import hmac
import json
import time

import pytest
from fastapi.testclient import TestClient

from app.config import get_settings
from app.main import create_app


def _make_hs256_jwt(payload: dict, secret: str) -> str:
    def enc(data: bytes) -> str:
        return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")

    header = enc(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode("utf-8"))
    body = enc(json.dumps(payload, separators=(",", ":")).encode("utf-8"))
    sig = hmac.new(secret.encode("utf-8"), f"{header}.{body}".encode("ascii"), hashlib.sha256).digest()
    return f"{header}.{body}.{enc(sig)}"


@pytest.fixture
def rbac_client(monkeypatch):
    secret = "supervisor-rbac-test-secret"
    monkeypatch.setenv("AUTH_REQUIRED", "true")
    monkeypatch.setenv("SUPABASE_JWT_SECRET", secret)
    monkeypatch.setenv("SUPABASE_URL", "https://example.supabase.co")
    monkeypatch.setenv("SUPABASE_ANON_KEY", "anon-test-key")
    get_settings.cache_clear()

    app = create_app(use_memory_repo=True, enable_background_loops=False)
    with TestClient(app) as tc:
        yield tc, secret

    get_settings.cache_clear()


def test_supervisor_web_login_and_zone_scoping(rbac_client, monkeypatch):
    tc, secret = rbac_client

    async def fake_login(email: str, password: str):
        return {
            "access_token": "tok-sup",
            "refresh_token": "ref-sup",
            "expires_in": 3600,
            "token_type": "bearer",
            "user": {"id": "sup-1", "email": email},
        }

    monkeypatch.setattr("app.routers.auth.supabase_password_login", fake_login)

    # SI (KCH-EC-06, ZONE-CENTRAL) can log into web portal as SUPERVISOR
    r_login = tc.post(
        "/api/v1/auth/login",
        json={"badge_no": "KCH-EC-06", "password": "pw-ok", "client": "web"},
    )
    assert r_login.status_code == 200
    assert r_login.json()["unit"]["role"] == "SUPERVISOR"
    assert r_login.json()["unit"]["scope"] == "ZONE"

    # Build tokens
    now = int(time.time())
    si_hdr = {
        "Authorization": f"Bearer {_make_hs256_jwt({'sub': 'si-1', 'email': 'kch-ec-06@kochi.police', 'exp': now + 600}, secret)}"
    }
    acp_hdr = {
        "Authorization": f"Bearer {_make_hs256_jwt({'sub': 'acp-1', 'email': 'kch-ed-12@kochi.police', 'exp': now + 600}, secret)}"
    }
    off_hdr = {
        "Authorization": f"Bearer {_make_hs256_jwt({'sub': 'off-1', 'email': 'kch-fk-01@kochi.police', 'exp': now + 600}, secret)}"
    }

    # SI only sees ZONE-CENTRAL units & beats
    si_units = tc.get("/api/v1/units", headers=si_hdr)
    assert si_units.status_code == 200
    assert all(u["zone_id"] == "ZONE-CENTRAL" for u in si_units.json()["units"])
    assert tc.get("/api/v1/units?zone_id=ZONE-WEST", headers=si_hdr).status_code == 403
    assert tc.get("/api/v1/beats?zone_id=ZONE-WEST", headers=si_hdr).status_code == 403
    assert tc.get("/api/v1/coverage?zone_id=ZONE-WEST", headers=si_hdr).status_code == 403

    si_cov = tc.get("/api/v1/coverage", headers=si_hdr)
    assert si_cov.status_code == 200
    assert all(b["zone_id"] == "ZONE-CENTRAL" for b in si_cov.json()["beats"])

    # SI cannot access Admin-only endpoints
    assert tc.get("/api/v1/dashboard/overview", headers=si_hdr).status_code == 403
    assert tc.post("/api/v1/operations", headers=si_hdr, json={"title": "Blocked", "dest_lat": 9.97, "dest_lon": 76.28}).status_code == 403
    assert tc.post("/api/v1/coverage/beats/BEAT-MT-01/assign-reserve", headers=si_hdr, json={"unit_id": "unit-res-cent"}).status_code == 403

    # SI can update duty status for unit in own zone, blocked for another zone
    assert tc.patch("/api/v1/units/unit-md-07/duty-status", headers=si_hdr, json={"duty_status": "RESERVE"}).status_code == 200
    assert tc.patch("/api/v1/units/unit-fk-01/duty-status", headers=si_hdr, json={"duty_status": "RESERVE"}).status_code == 403

    # ACP (city-wide supervisor) sees all zones on /units & /coverage, still blocked from Admin mutations
    acp_units = tc.get("/api/v1/units", headers=acp_hdr)
    assert acp_units.status_code == 200
    assert len({u["zone_id"] for u in acp_units.json()["units"]}) == 5
    assert tc.post("/api/v1/operations", headers=acp_hdr, json={"title": "Blocked", "dest_lat": 9.97, "dest_lon": 76.28}).status_code == 403

    # Field Officer (ASI) blocked from /coverage & /dashboard/overview
    assert tc.get("/api/v1/coverage", headers=off_hdr).status_code == 403
    assert tc.get("/api/v1/dashboard/overview", headers=off_hdr).status_code == 403
