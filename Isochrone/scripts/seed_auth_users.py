#!/usr/bin/env python3
"""
Pre-create Kochi City Police accounts in Supabase Auth and link them to `units`.

Usage (run once from Isochrone/ after enabling Auth & running migrations):
  SUPABASE_URL=https://xxx.supabase.co \
  SUPABASE_SERVICE_ROLE_KEY=eyJ... \
  ./backend/.venv/bin/python scripts/seed_auth_users.py

Optional env overrides:
  DEFAULT_OFFICER_PASSWORD=...   (otherwise random passwords are generated & printed once)
  DEFAULT_ADMIN_PASSWORD=...
  AUTH_EMAIL_DOMAIN=kochi.police
"""

from __future__ import annotations

import asyncio
import os
import secrets
import sys
from pathlib import Path
from typing import Any

import httpx

ROOT_DIR = Path(__file__).resolve().parent.parent
BACKEND_DIR = ROOT_DIR / "backend"
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from dotenv import load_dotenv

from app.db import run_migrations  # noqa: E402
from app.storage import SpatialRepository  # noqa: E402

load_dotenv(ROOT_DIR / ".env", override=False)


async def _find_existing_user_by_email(
    client: httpx.AsyncClient,
    base_url: str,
    headers: dict[str, str],
    email: str,
) -> dict[str, Any] | None:
    target = email.strip().lower()
    page = 1
    while True:
        resp = await client.get(
            f"{base_url}/auth/v1/admin/users",
            headers=headers,
            params={"page": page, "per_page": 200},
        )
        resp.raise_for_status()
        users = resp.json().get("users", [])
        if not isinstance(users, list) or not users:
            return None
        for user in users:
            if str(user.get("email") or "").lower() == target:
                return user
        if len(users) < 200:
            return None
        page += 1


async def _create_or_update_user(
    client: httpx.AsyncClient,
    base_url: str,
    headers: dict[str, str],
    *,
    email: str,
    password: str,
    metadata: dict[str, Any],
    reset_password: bool = False,
) -> tuple[str, bool]:
    existing = await _find_existing_user_by_email(client, base_url, headers, email)
    if existing and existing.get("id"):
        uid = str(existing["id"])
        # Keep role/rank/zone metadata in sync (e.g., SI/CI/ACP promoted to SUPERVISOR)
        payload: dict[str, Any] = {"user_metadata": metadata}
        if reset_password:
            payload["password"] = password
        resp = await client.put(
            f"{base_url}/auth/v1/admin/users/{uid}",
            headers=headers,
            json=payload,
        )
        resp.raise_for_status()
        return uid, False

    resp = await client.post(
        f"{base_url}/auth/v1/admin/users",
        headers=headers,
        json={
            "email": email,
            "password": password,
            "email_confirm": True,
            "user_metadata": metadata,
        },
    )
    resp.raise_for_status()
    data = resp.json()
    return str(data["id"]), True


async def main() -> None:
    supabase_url = os.getenv("SUPABASE_URL", "").strip().rstrip("/")
    service_key = os.getenv("SUPABASE_SERVICE_ROLE_KEY", "").strip()
    if not supabase_url or not service_key:
        print(
            "ERROR: Set SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY in your environment.",
            file=sys.stderr,
        )
        sys.exit(1)

    officer_pw_override = os.getenv("DEFAULT_OFFICER_PASSWORD", "").strip()
    admin_pw_override = os.getenv("DEFAULT_ADMIN_PASSWORD", "").strip()
    reset_passwords = (
        "--reset-passwords" in sys.argv
        or os.getenv("RESET_EXISTING_PASSWORDS", "0").strip().lower() in {"1", "true", "yes"}
    )
    email_domain = os.getenv("AUTH_EMAIL_DOMAIN", "kochi.police").strip().lstrip("@")

    run_mig = "--migrate" in sys.argv
    if run_mig:
        await run_migrations()
    repo = SpatialRepository(use_memory=False)
    units = await repo.list_units_with_positions()

    headers = {
        "apikey": service_key,
        "Authorization": f"Bearer {service_key}",
        "Content-Type": "application/json",
    }

    print(f"\nSeeding {len(units)} Supabase Auth accounts ({email_domain})...\n")
    print(f"{'BADGE NO':<14} {'ROLE':<8} {'RANK':<6} {'ZONE':<14} {'STATUS':<10} {'PASSWORD'}")
    print("-" * 82)

    async with httpx.AsyncClient(timeout=15.0) as client:
        for u in units:
            unit_id = u["unit_id"]
            badge_no = str(u.get("badge_no") or u["callsign"]).upper()
            rank = str(u["rank"])
            rank_up = rank.upper()
            if rank_up == "ADMIN":
                role = "ADMIN"
            elif rank_up in {"SI", "CI", "ACP", "DCP"}:
                role = "SUPERVISOR"
            else:
                role = "OFFICER"
            email = f"{badge_no.lower()}@{email_domain}"

            if role == "ADMIN":
                pw = admin_pw_override or f"Adm-{secrets.token_urlsafe(9)}"
            else:
                pw = officer_pw_override or f"Kch-{secrets.token_urlsafe(9)}"

            auth_id, created = await _create_or_update_user(
                client,
                supabase_url,
                headers,
                email=email,
                password=pw,
                metadata={
                    "unit_id": unit_id,
                    "badge_no": badge_no,
                    "rank": rank,
                    "zone_id": u["zone_id"],
                    "role": role,
                },
                reset_password=reset_passwords,
            )
            await repo.link_unit_auth_user(unit_id, auth_id, email)
            status = "CREATED" if created else ("PW_RESET" if reset_passwords else "UPDATED")
            shown_pw = pw if (created or reset_passwords) else "(unchanged - existing user)"
            print(f"{badge_no:<14} {role:<10} {rank:<6} {u['zone_id']:<14} {status:<10} {shown_pw}")

    print("\nDone! Next steps:")
    print("  1. Save these credentials securely (passwords are not stored in the repo).")
    print("  2. Set AUTH_REQUIRED=true in Isochrone/.env and restart the backend.\n")


if __name__ == "__main__":
    asyncio.run(main())
