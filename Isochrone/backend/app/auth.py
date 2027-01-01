import base64
import hashlib
import hmac
import json
import time
from typing import Any, Optional

import httpx
from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature
from fastapi import Header, HTTPException, Request, WebSocket

from .config import get_settings

_JWKS_CACHE: dict[str, tuple[float, list[dict[str, Any]]]] = {}
_JWKS_TTL_S = 300.0


def _b64url_decode(segment: str) -> bytes:
    padded = segment + "=" * (-len(segment) % 4)
    return base64.urlsafe_b64decode(padded.encode("ascii"))


def _b64url_to_int(segment: str) -> int:
    return int.from_bytes(_b64url_decode(segment), "big")


SUPERVISOR_RANKS = {"SI", "CI", "ACP", "DCP"}
CITY_WIDE_SUPERVISOR_RANKS = {"ACP", "DCP", "ADMIN"}


def get_unit_role(unit: dict[str, Any]) -> str:
    rank_up = str(unit.get("rank", "")).strip().upper()
    if rank_up == "ADMIN":
        return "ADMIN"
    if rank_up in SUPERVISOR_RANKS:
        return "SUPERVISOR"
    return "OFFICER"


def is_admin_unit(unit: dict[str, Any]) -> bool:
    return get_unit_role(unit) == "ADMIN"


def is_supervisor_unit(unit: dict[str, Any]) -> bool:
    return get_unit_role(unit) == "SUPERVISOR"


def is_city_wide_viewer(unit: dict[str, Any]) -> bool:
    return str(unit.get("rank", "")).strip().upper() in CITY_WIDE_SUPERVISOR_RANKS


def can_view_zone(unit: Optional[dict[str, Any]], zone_id: str) -> bool:
    if unit is None:
        return True
    if is_city_wide_viewer(unit):
        return True
    return is_supervisor_unit(unit) and str(unit.get("zone_id")) == str(zone_id)


def badge_to_email(badge_no: str) -> str:
    domain = get_settings().auth_email_domain.strip().lstrip("@")
    return f"{badge_no.strip().lower()}@{domain}"


def sanitize_unit_profile(unit: dict[str, Any]) -> dict[str, Any]:
    role = get_unit_role(unit)
    rank_up = str(unit.get("rank", "")).strip().upper()
    scope = "CITY_WIDE" if rank_up in CITY_WIDE_SUPERVISOR_RANKS else ("ZONE" if role == "SUPERVISOR" else "UNIT")
    return {
        "unit_id": unit["unit_id"],
        "badge_no": unit.get("badge_no") or str(unit["callsign"]).upper(),
        "callsign": unit["callsign"],
        "rank": unit["rank"],
        "station_id": unit["station_id"],
        "zone_id": unit["zone_id"],
        "zone_name": unit.get("zone_name"),
        "beat_id": unit.get("beat_id"),
        "beat_name": unit.get("beat_name"),
        "profile_type": unit["profile_type"],
        "duty_status": unit.get("duty_status", "PATROLLING"),
        "shift_label": unit.get("shift_label", "DAY"),
        "role": role,
        "scope": scope,
        "public_key_registered": bool(unit.get("public_key_pem")),
        "fcm_registered": bool(unit.get("fcm_token")),
        "last_seen": unit.get("ts").isoformat() if hasattr(unit.get("ts"), "isoformat") else unit.get("ts"),
        "active_operation_id": unit.get("active_operation_id"),
    }


def _verify_ec_sig(jwk: dict[str, Any], signing_input: bytes, signature: bytes) -> bool:
    if jwk.get("crv") != "P-256":
        return False
    x = _b64url_to_int(jwk["x"])
    y = _b64url_to_int(jwk["y"])
    pub = ec.EllipticCurvePublicNumbers(x, y, ec.SECP256R1()).public_key()
    # JWS ES256 signatures are raw 64-byte IEEE P1363 (r || s).
    if len(signature) != 64:
        return False
    r = int.from_bytes(signature[:32], "big")
    s = int.from_bytes(signature[32:], "big")
    der = encode_dss_signature(r, s)
    try:
        pub.verify(der, signing_input, ec.ECDSA(hashes.SHA256()))
        return True
    except InvalidSignature:
        return False


def _verify_rsa_sig(jwk: dict[str, Any], signing_input: bytes, signature: bytes) -> bool:
    n = _b64url_to_int(jwk["n"])
    e = _b64url_to_int(jwk["e"])
    pub = rsa.RSAPublicNumbers(e, n).public_key()
    try:
        pub.verify(signature, signing_input, padding.PKCS1v15(), hashes.SHA256())
        return True
    except InvalidSignature:
        return False


async def _fetch_jwks(supabase_url: str) -> list[dict[str, Any]]:
    base = supabase_url.rstrip("/")
    now = time.time()
    cached = _JWKS_CACHE.get(base)
    if cached and (now - cached[0]) < _JWKS_TTL_S:
        return cached[1]
    async with httpx.AsyncClient(timeout=8.0) as client:
        resp = await client.get(f"{base}/auth/v1/.well-known/jwks.json")
        resp.raise_for_status()
        keys = resp.json().get("keys", [])
        if isinstance(keys, list):
            _JWKS_CACHE[base] = (now, keys)
            return keys
    return []


async def verify_supabase_jwt(token: str) -> dict[str, Any]:
    """
    Verify a Supabase Auth JWT without external PyJWT dependency.
    Supports both HS256 (SUPABASE_JWT_SECRET) and ES256/RS256 (Supabase JWKS).
    """
    settings = get_settings()
    parts = token.strip().split(".")
    if len(parts) != 3:
        raise ValueError("Malformed JWT")

    header_b64, payload_b64, sig_b64 = parts
    try:
        header = json.loads(_b64url_decode(header_b64).decode("utf-8"))
        payload = json.loads(_b64url_decode(payload_b64).decode("utf-8"))
        sig = _b64url_decode(sig_b64)
    except Exception as exc:
        raise ValueError("Invalid JWT encoding") from exc

    signing_input = f"{header_b64}.{payload_b64}".encode("ascii")
    alg = str(header.get("alg", "")).upper()
    verified = False

    if alg == "HS256":
        secret = settings.supabase_jwt_secret
        if not secret:
            raise ValueError("SUPABASE_JWT_SECRET is not configured for HS256 token verification")
        expected = hmac.new(secret.encode("utf-8"), signing_input, hashlib.sha256).digest()
        verified = hmac.compare_digest(expected, sig)
    elif alg in ("ES256", "RS256"):
        if not settings.supabase_url:
            raise ValueError("SUPABASE_URL is not configured for JWKS verification")
        keys = await _fetch_jwks(settings.supabase_url)
        kid = header.get("kid")
        candidates = [k for k in keys if not kid or k.get("kid") == kid]
        for jwk in candidates:
            if alg == "ES256" and jwk.get("kty") == "EC" and _verify_ec_sig(jwk, signing_input, sig):
                verified = True
                break
            if alg == "RS256" and jwk.get("kty") == "RSA" and _verify_rsa_sig(jwk, signing_input, sig):
                verified = True
                break
    else:
        raise ValueError(f"Unsupported JWT algorithm: {alg}")

    if not verified:
        raise ValueError("Invalid JWT signature")

    exp = payload.get("exp")
    if isinstance(exp, (int, float)) and time.time() > float(exp) + 30.0:
        raise ValueError("JWT has expired")

    if not payload.get("sub"):
        raise ValueError("JWT missing subject claim")

    return payload


async def supabase_password_login(email: str, password: str) -> dict[str, Any]:
    """Authenticate against Supabase Auth REST API using email + password."""
    settings = get_settings()
    if not settings.supabase_url or not settings.supabase_anon_key:
        raise HTTPException(
            status_code=503,
            detail="Supabase Auth is not configured (set SUPABASE_URL and SUPABASE_ANON_KEY in .env)",
        )
    url = f"{settings.supabase_url.rstrip('/')}/auth/v1/token?grant_type=password"
    headers = {"apikey": settings.supabase_anon_key, "Content-Type": "application/json"}
    async with httpx.AsyncClient(timeout=10.0) as client:
        resp = await client.post(url, headers=headers, json={"email": email, "password": password})
    if resp.status_code != 200:
        raise HTTPException(status_code=401, detail="Invalid Badge No or password")
    return resp.json()


async def supabase_refresh_session(refresh_token: str) -> dict[str, Any]:
    """Refresh a Supabase Auth session."""
    settings = get_settings()
    if not settings.supabase_url or not settings.supabase_anon_key:
        raise HTTPException(
            status_code=503,
            detail="Supabase Auth is not configured (set SUPABASE_URL and SUPABASE_ANON_KEY in .env)",
        )
    url = f"{settings.supabase_url.rstrip('/')}/auth/v1/token?grant_type=refresh_token"
    headers = {"apikey": settings.supabase_anon_key, "Content-Type": "application/json"}
    async with httpx.AsyncClient(timeout=10.0) as client:
        resp = await client.post(url, headers=headers, json={"refresh_token": refresh_token})
    if resp.status_code != 200:
        raise HTTPException(status_code=401, detail="Session expired. Please sign in again.")
    return resp.json()


def _extract_bearer(authorization: Optional[str]) -> Optional[str]:
    if not authorization:
        return None
    parts = authorization.strip().split(" ", 1)
    if len(parts) == 2 and parts[0].lower() == "bearer" and parts[1].strip():
        return parts[1].strip()
    return None


async def resolve_unit_from_token(request_or_ws: Any, token: str) -> dict[str, Any]:
    claims = await verify_supabase_jwt(token)
    runtime = request_or_ws.app.state.runtime
    unit = await runtime.repo.get_unit_by_auth_user(
        auth_user_id=str(claims.get("sub")),
        email=claims.get("email"),
    )
    if not unit:
        raise HTTPException(status_code=403, detail="Account is not linked to any Kochi Police unit")
    return unit


async def get_current_unit(
    request: Request,
    authorization: Optional[str] = Header(default=None),
) -> Optional[dict[str, Any]]:
    """
    Resolve authenticated unit from Bearer JWT.
    - When AUTH_REQUIRED=true: missing/invalid token raises 401.
    - When AUTH_REQUIRED=false: returns unit if Bearer token is sent, else None.
    """
    settings = get_settings()
    token = _extract_bearer(authorization)
    if not token:
        if settings.auth_required:
            raise HTTPException(status_code=401, detail="Authentication required")
        return None
    try:
        return await resolve_unit_from_token(request, token)
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=401, detail=f"Invalid token: {exc}") from exc


async def require_authenticated_unit(
    request: Request,
    authorization: Optional[str] = Header(default=None),
) -> dict[str, Any]:
    """Always require a valid Bearer JWT (used by /api/v1/auth/me)."""
    token = _extract_bearer(authorization)
    if not token:
        raise HTTPException(status_code=401, detail="Authentication required")
    try:
        return await resolve_unit_from_token(request, token)
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=401, detail=f"Invalid token: {exc}") from exc


async def require_admin(
    request: Request,
    authorization: Optional[str] = Header(default=None),
) -> Optional[dict[str, Any]]:
    """Enforce Control Room Admin access when AUTH_REQUIRED=true (or token is supplied)."""
    unit = await get_current_unit(request, authorization)
    if unit is None:
        return None
    if not is_admin_unit(unit):
        raise HTTPException(status_code=403, detail="Control Room Admin access required")
    return unit


async def require_supervisor_or_admin(
    request: Request,
    authorization: Optional[str] = Header(default=None),
) -> Optional[dict[str, Any]]:
    """Enforce Control Room Admin or Supervisory (SI/CI/ACP/DCP) access."""
    unit = await get_current_unit(request, authorization)
    if unit is None:
        return None
    if get_unit_role(unit) not in {"ADMIN", "SUPERVISOR"}:
        raise HTTPException(status_code=403, detail="Supervisor or Admin access required")
    return unit


def assert_unit_access(current_unit: Optional[dict[str, Any]], target_unit_id: str) -> None:
    """Allow Admin or the exact owning officer unit; block cross-unit spoofing."""
    if current_unit is None:
        return
    if is_admin_unit(current_unit):
        return
    if current_unit["unit_id"] != target_unit_id:
        raise HTTPException(status_code=403, detail="Forbidden: cannot access another unit")


async def verify_ws_token(
    websocket: WebSocket,
    *,
    expected_unit_id: Optional[str] = None,
    admin_only: bool = False,
    allowed_roles: Optional[set[str]] = None,
    expected_zone_id: Optional[str] = None,
) -> Optional[dict[str, Any]]:
    """Validate optional `?token=` query parameter for WebSocket connections."""
    settings = get_settings()
    token = websocket.query_params.get("token")
    if not token:
        if settings.auth_required:
            await websocket.close(code=1008, reason="Authentication required")
            raise PermissionError("WS auth required")
        return None
    try:
        unit = await resolve_unit_from_token(websocket, token)
    except Exception:
        await websocket.close(code=1008, reason="Invalid token")
        raise PermissionError("Invalid WS token")
    role = get_unit_role(unit)
    if admin_only and role != "ADMIN":
        await websocket.close(code=1008, reason="Admin access required")
        raise PermissionError("Admin WS access required")
    if allowed_roles is not None and role not in allowed_roles:
        await websocket.close(code=1008, reason="Role access forbidden")
        raise PermissionError("Role WS access forbidden")
    if expected_zone_id and not can_view_zone(unit, expected_zone_id):
        await websocket.close(code=1008, reason="Zone access forbidden")
        raise PermissionError("Zone WS access forbidden")
    if expected_unit_id and role != "ADMIN" and unit["unit_id"] != expected_unit_id:
        await websocket.close(code=1008, reason="Unit access forbidden")
        raise PermissionError("Unit WS access forbidden")
    return unit
