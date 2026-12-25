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
def auth_client(monkeypatch):
    secret = "unit-test-super-secret-jwt-key"
    monkeypatch.setenv("AUTH_REQUIRED", "true")
    monkeypatch.setenv("SUPABASE_JWT_SECRET", secret)
    monkeypatch.setenv("SUPABASE_URL", "https://example.supabase.co")
    monkeypatch.setenv("SUPABASE_ANON_KEY", "anon-test-key")
    get_settings.cache_clear()

    app = create_app(use_memory_repo=True, enable_background_loops=False)
    with TestClient(app) as tc:
        yield tc, app.state.runtime, secret

    get_settings.cache_clear()


@pytest.mark.asyncio
async def test_auth_gateway_portal_enforcement(auth_client, monkeypatch):
    tc, runtime, _secret = auth_client

    async def fake_login(email: str, password: str):
        assert password == "valid-pass"
        return {
            "access_token": "tok-123",
            "refresh_token": "ref-123",
            "expires_in": 3600,
            "token_type": "bearer",
            "user": {"id": "u-1", "email": email},
        }

    monkeypatch.setattr("app.routers.auth.supabase_password_login", fake_login)

    # Officer allowed on mobile, rejected on web
    r_ok = tc.post("/api/v1/auth/login", json={"badge_no": "kch-fk-01", "password": "valid-pass", "client": "mobile"})
    assert r_ok.status_code == 200
    assert r_ok.json()["unit"]["unit_id"] == "unit-fk-01"
    assert r_ok.json()["unit"]["role"] == "OFFICER"

    r_web_block = tc.post("/api/v1/auth/login", json={"badge_no": "KCH-FK-01", "password": "valid-pass", "client": "web"})
    assert r_web_block.status_code == 403

    # Admin allowed on web, rejected on mobile
    r_adm_ok = tc.post("/api/v1/auth/login", json={"badge_no": "KCH-CMD-00", "password": "valid-pass", "client": "web"})
    assert r_adm_ok.status_code == 200
    assert r_adm_ok.json()["unit"]["role"] == "ADMIN"

    r_adm_block = tc.post("/api/v1/auth/login", json={"badge_no": "KCH-CMD-00", "password": "valid-pass", "client": "mobile"})
    assert r_adm_block.status_code == 403

    # Unknown badge -> 401
    r_unknown = tc.post("/api/v1/auth/login", json={"badge_no": "NO-SUCH-UNIT", "password": "valid-pass", "client": "mobile"})
    assert r_unknown.status_code == 401


def test_auth_required_enforces_roles_and_unit_scoping(auth_client):
    tc, _runtime, secret = auth_client
    now = int(time.time())

    officer_token = _make_hs256_jwt(
        {"sub": "off-1", "email": "kch-fk-01@kochi.police", "exp": now + 600},
        secret,
    )
    admin_token = _make_hs256_jwt(
        {"sub": "adm-1", "email": "kch-cmd-00@kochi.police", "exp": now + 600},
        secret,
    )
    expired_token = _make_hs256_jwt(
        {"sub": "off-1", "email": "kch-fk-01@kochi.police", "exp": now - 120},
        secret,
    )

    officer_hdr = {"Authorization": f"Bearer {officer_token}"}
    admin_hdr = {"Authorization": f"Bearer {admin_token}"}

    # Unauthenticated & expired tokens blocked
    assert tc.get("/api/v1/auth/me").status_code == 401
    assert tc.get("/api/v1/auth/me", headers={"Authorization": f"Bearer {expired_token}"}).status_code == 401
    assert tc.post("/api/v1/operations", json={"title": "Test", "dest_lat": 9.97, "dest_lon": 76.28}).status_code == 401

    # /me resolves unit profile from JWT
    me = tc.get("/api/v1/auth/me", headers=officer_hdr)
    assert me.status_code == 200
    assert me.json()["unit"]["unit_id"] == "unit-fk-01"

    # Officer cannot call Admin endpoints
    assert tc.post(
        "/api/v1/operations",
        headers=officer_hdr,
        json={"title": "Unauthorized Op", "dest_lat": 9.97, "dest_lon": 76.28},
    ).status_code == 403
    assert tc.post(
        "/api/v1/traffic/mode",
        headers=officer_hdr,
        json={"mode": "SIMULATED", "preset": "KOCHI_PEAK"},
    ).status_code == 403
    assert tc.post(
        "/api/v1/simulator/control",
        headers=officer_hdr,
        json={"action": "start"},
    ).status_code == 403

    # Admin creates op
    op_resp = tc.post(
        "/api/v1/operations",
        headers=admin_hdr,
        json={
            "title": "Auth Test Convergence",
            "dest_lat": 9.9742,
            "dest_lon": 76.2815,
            "deadline_minutes": 15,
            "unit_ids": ["unit-fk-01", "unit-ec-06"],
        },
    )
    assert op_resp.status_code == 200
    op_id = op_resp.json()["id"]

    # Officer can update own telemetry & acknowledge, blocked on other unit
    assert tc.post(
        "/api/v1/units/telemetry",
        headers=officer_hdr,
        json={"unit_id": "unit-fk-01", "lat": 9.9658, "lon": 76.2421, "speed_kmh": 12.0},
    ).status_code == 200
    assert tc.post(
        "/api/v1/units/telemetry",
        headers=officer_hdr,
        json={"unit_id": "unit-ec-06", "lat": 9.9765, "lon": 76.2836, "speed_kmh": 12.0},
    ).status_code == 403
    assert tc.post(f"/api/v1/operations/{op_id}/units/unit-fk-01/acknowledge", headers=officer_hdr).status_code == 200
    assert tc.post(f"/api/v1/operations/{op_id}/units/unit-ec-06/acknowledge", headers=officer_hdr).status_code == 403
    assert tc.get("/api/v1/units/unit-fk-01/tactical-view", headers=officer_hdr).status_code == 200
    assert tc.get("/api/v1/units/unit-ec-06/tactical-view", headers=officer_hdr).status_code == 403

    # Officer passing viewer_rank=Admin cannot bypass supervisor visibility filter (ASI gets 0 exact units)
    op_as_officer = tc.get(f"/api/v1/operations/{op_id}?viewer_rank=Admin", headers=officer_hdr)
    assert op_as_officer.status_code == 200
    assert len(op_as_officer.json()["units"]) == 0

    # Admin gets full exact unit list
    op_as_admin = tc.get(f"/api/v1/operations/{op_id}", headers=admin_hdr)
    assert op_as_admin.status_code == 200
    assert len(op_as_admin.json()["units"]) == 2
