from functools import lru_cache
from pathlib import Path

from pydantic_settings import BaseSettings, SettingsConfigDict

_BACKEND_DIR = Path(__file__).resolve().parent.parent
_ENV_FILES = (
    str(_BACKEND_DIR.parent / ".env"),
    str(_BACKEND_DIR / ".env"),
    ".env",
)


class Settings(BaseSettings):
    """Application configuration loaded from environment variables or .env."""

    model_config = SettingsConfigDict(env_file=_ENV_FILES, env_file_encoding="utf-8", extra="ignore")

    app_name: str = "Kochi City Police - Pillar 2 Tactical Isochrone Engine"
    api_prefix: str = "/api/v1"

    database_url: str = "postgresql+asyncpg://kochi_police:kochi_tactical_secret@postgis:5432/kochi_isochrone"
    db_pool_size: int = 5
    db_max_overflow: int = 5
    db_ssl_require: bool = False
    db_disable_prepared_statements: bool = False

    # Routing engine: "valhalla" (default) or "osrm"
    routing_engine: str = "valhalla"
    valhalla_url: str = "http://valhalla:8002"
    osrm_car_url: str = "http://osrm-car:5000"
    osrm_foot_url: str = "http://osrm-foot:5000"

    # Traffic mode: "SIMULATED" (offline fallback), "LIVE_TOMTOM", or "LIVE_HERE"
    traffic_mode: str = "SIMULATED"
    tomtom_api_key: str = ""
    here_api_key: str = ""
    traffic_poll_interval_s: int = 60
    here_poll_interval_s: int = 60
    traffic_bbox: str = "76.22,9.90,76.36,10.05"

    # Cadences & thresholds
    telemetry_interval_s: int = 5
    isochrone_recompute_interval_s: int = 30
    offline_heartbeat_timeout_s: int = 60
    arrival_geofence_radius_m: float = 50.0
    nonce_ttl_seconds: int = 120

    # Rerouting hysteresis
    reroute_deviation_m: float = 50.0
    reroute_consecutive_fixes: int = 3
    reroute_min_savings_s: float = 120.0
    reroute_min_savings_pct: float = 0.10

    # Emergency siren speed factor
    emergency_siren_factor: float = 1.25

    # Auth Gateway (Supabase Auth -> FastAPI JWT verification)
    # Set AUTH_REQUIRED=true after running scripts/seed_auth_users.py
    auth_required: bool = False
    supabase_url: str = ""
    supabase_anon_key: str = ""
    supabase_jwt_secret: str = ""
    auth_email_domain: str = "kochi.police"

    # Optional FCM HTTP v1 Dispatch Push Notifications
    fcm_enabled: bool = False
    fcm_project_id: str = ""
    fcm_service_account_json: str = ""


@lru_cache
def get_settings() -> Settings:
    """Return cached Settings instance."""
    return Settings()
