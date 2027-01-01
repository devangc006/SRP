"""
Optional Firebase Cloud Messaging (FCM HTTP v1) dispatch notifier.

Uses Python `cryptography` + `httpx` directly (no firebase-admin SDK required).
Safely no-ops when FCM_ENABLED=false or service account credentials are missing.
"""

from __future__ import annotations

import asyncio
import base64
import json
import time
from pathlib import Path
from typing import Any, Optional

import httpx
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding

from .config import get_settings

_FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging"
_GOOGLE_TOKEN_URL = "https://oauth2.googleapis.com/token"


def _b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _load_service_account(raw_or_path: str) -> Optional[dict[str, Any]]:
    raw = raw_or_path.strip()
    if not raw:
        return None
    if raw.startswith("{"):
        return json.loads(raw)
    path = Path(raw)
    if path.is_file():
        return json.loads(path.read_text(encoding="utf-8"))
    return None


class FcmNotifier:
    def __init__(self) -> None:
        self._cached_token: Optional[str] = None
        self._cached_exp: float = 0.0

    def is_configured(self) -> bool:
        settings = get_settings()
        return bool(
            settings.fcm_enabled
            and settings.fcm_project_id.strip()
            and settings.fcm_service_account_json.strip()
        )

    async def _get_access_token(self, sa: dict[str, Any]) -> str:
        now = time.time()
        if self._cached_token and now < self._cached_exp - 60:
            return self._cached_token

        header = _b64url(json.dumps({"alg": "RS256", "typ": "JWT"}, separators=(",", ":")).encode("utf-8"))
        claims = _b64url(
            json.dumps(
                {
                    "iss": sa["client_email"],
                    "scope": _FCM_SCOPE,
                    "aud": _GOOGLE_TOKEN_URL,
                    "iat": int(now),
                    "exp": int(now) + 3600,
                },
                separators=(",", ":"),
            ).encode("utf-8")
        )
        signing_input = f"{header}.{claims}".encode("ascii")
        priv_key = serialization.load_pem_private_key(sa["private_key"].encode("utf-8"), password=None)
        sig = priv_key.sign(signing_input, padding.PKCS1v15(), hashes.SHA256())
        assertion = f"{header}.{claims}.{_b64url(sig)}"

        async with httpx.AsyncClient(timeout=10.0) as client:
            resp = await client.post(
                _GOOGLE_TOKEN_URL,
                data={
                    "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer",
                    "assertion": assertion,
                },
            )
            resp.raise_for_status()
            data = resp.json()
            self._cached_token = str(data["access_token"])
            self._cached_exp = now + float(data.get("expires_in", 3600))
            return self._cached_token

    async def send_dispatch_alert(
        self,
        *,
        tokens: list[str],
        operation_id: str,
        title: str,
        body: str,
        event_type: str = "OPERATION_DISPATCH",
    ) -> int:
        """Send high-priority dispatch notification to officer FCM tokens. Returns sent count."""
        clean_tokens = [t.strip() for t in tokens if t and t.strip()]
        if not clean_tokens or not self.is_configured():
            return 0

        settings = get_settings()
        sa = _load_service_account(settings.fcm_service_account_json)
        if not sa:
            return 0

        try:
            access_token = await self._get_access_token(sa)
        except Exception:
            return 0

        endpoint = f"https://fcm.googleapis.com/v1/projects/{settings.fcm_project_id.strip()}/messages:send"
        headers = {"Authorization": f"Bearer {access_token}", "Content-Type": "application/json"}
        async def _send_one(client: httpx.AsyncClient, tok: str) -> bool:
            payload = {
                "message": {
                    "token": tok,
                    "notification": {"title": title, "body": body},
                    "data": {
                        "event_type": event_type,
                        "operation_id": operation_id,
                    },
                    "android": {
                        "priority": "high",
                        "notification": {"channel_id": "dispatch_alerts"},
                    },
                }
            }
            try:
                resp = await client.post(endpoint, headers=headers, json=payload)
                return 200 <= resp.status_code < 300
            except Exception:
                return False

        async with httpx.AsyncClient(timeout=8.0) as client:
            results = await asyncio.gather(*(_send_one(client, tok) for tok in clean_tokens))
        return sum(1 for ok in results if ok)
