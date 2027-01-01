from typing import Literal

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from ..auth import (
    badge_to_email,
    get_unit_role,
    require_authenticated_unit,
    sanitize_unit_profile,
    supabase_password_login,
    supabase_refresh_session,
)
from ..dependencies import get_runtime
from ..runtime import TacticalRuntime

router = APIRouter(prefix="/api/v1/auth", tags=["Authentication"])


class LoginIn(BaseModel):
    badge_no: str = Field(..., min_length=2, max_length=64, description="Police badge/callsign e.g. KCH-FK-01")
    password: str = Field(..., min_length=4, max_length=256)
    client: Literal["mobile", "web"] = Field(
        "mobile",
        description="'mobile' for officer app, 'web' for Control Room PC console",
    )


class RefreshIn(BaseModel):
    refresh_token: str = Field(..., min_length=10)
    client: Literal["mobile", "web"] = "mobile"


def _enforce_portal_access(unit: dict, client: str) -> None:
    role = get_unit_role(unit)
    if client == "mobile" and role == "ADMIN":
        raise HTTPException(
            status_code=403,
            detail="Control Room accounts must sign in from the PC Web Console.",
        )
    if client == "web" and role == "OFFICER":
        raise HTTPException(
            status_code=403,
            detail="Field Officer accounts must use the mobile app. Only Control Room Admin and Supervisory officers (SI/CI/ACP/DCP) may access the PC Web Portal.",
        )


@router.post("/login", summary="Sign in with Badge No + Password (enforces mobile vs web portal role)")
async def login(body: LoginIn, runtime: TacticalRuntime = Depends(get_runtime)):
    unit = await runtime.repo.get_unit_by_badge(body.badge_no)
    if not unit:
        raise HTTPException(status_code=401, detail="Invalid Badge No or password")

    email = str(unit.get("auth_email") or badge_to_email(body.badge_no))
    session = await supabase_password_login(email, body.password)
    _enforce_portal_access(unit, body.client)

    return {
        "access_token": session.get("access_token"),
        "refresh_token": session.get("refresh_token"),
        "expires_in": session.get("expires_in"),
        "token_type": session.get("token_type", "bearer"),
        "unit": sanitize_unit_profile(unit),
    }


@router.post("/refresh", summary="Refresh Supabase Auth session token")
async def refresh(body: RefreshIn, runtime: TacticalRuntime = Depends(get_runtime)):
    session = await supabase_refresh_session(body.refresh_token)
    user = session.get("user") or {}
    unit = await runtime.repo.get_unit_by_auth_user(
        auth_user_id=user.get("id"),
        email=user.get("email"),
    )
    if not unit:
        raise HTTPException(status_code=403, detail="Account is not linked to any Kochi Police unit")

    _enforce_portal_access(unit, body.client)

    return {
        "access_token": session.get("access_token"),
        "refresh_token": session.get("refresh_token"),
        "expires_in": session.get("expires_in"),
        "token_type": session.get("token_type", "bearer"),
        "unit": sanitize_unit_profile(unit),
    }


@router.get("/me", summary="Get currently authenticated unit profile")
async def me(current_unit: dict = Depends(require_authenticated_unit)):
    return {"unit": sanitize_unit_profile(current_unit)}
