from pathlib import Path
from typing import Any, Optional
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit

from sqlalchemy import text
from sqlalchemy.ext.asyncio import AsyncEngine, AsyncSession, async_sessionmaker, create_async_engine

from .config import get_settings

_engine: Optional[AsyncEngine] = None
_session_factory: Optional[async_sessionmaker[AsyncSession]] = None


def prepare_asyncpg_url_and_args(
    raw_url: str,
    *,
    ssl_require: bool = False,
    disable_prepared_statements: bool = False,
) -> tuple[str, dict[str, Any]]:
    """
    Normalize PostgreSQL URLs (including pasted Neon / Supabase URIs) for SQLAlchemy + asyncpg.

    - Converts `postgres://` or `postgresql://` to `postgresql+asyncpg://`.
    - Strips libpq-only query params (`sslmode`, `channel_binding`, `ssl`) that asyncpg rejects
      and translates SSL intent into `connect_args["ssl"] = "require"`.
    - Auto-disables asyncpg prepared statement caching when using pooled endpoints
      (`-pooler` host or port 6543) or when explicitly requested.
    """
    parts = urlsplit(raw_url.strip())
    scheme = parts.scheme
    if scheme in ("postgres", "postgresql"):
        scheme = "postgresql+asyncpg"

    query_pairs = parse_qsl(parts.query, keep_blank_values=True)
    kept_pairs: list[tuple[str, str]] = []
    use_ssl = ssl_require

    for key, val in query_pairs:
        lower_key = key.lower()
        lower_val = val.lower()
        if lower_key == "sslmode":
            if lower_val in ("require", "verify-ca", "verify-full"):
                use_ssl = True
            continue
        if lower_key == "ssl":
            if lower_val in ("require", "true", "1", "verify-ca", "verify-full"):
                use_ssl = True
            continue
        if lower_key == "channel_binding":
            continue
        kept_pairs.append((key, val))

    host = (parts.hostname or "").lower()
    if host.endswith(".neon.tech") or host.endswith(".supabase.co") or host.endswith(".pooler.supabase.com"):
        use_ssl = True

    connect_args: dict[str, Any] = {}
    if use_ssl:
        connect_args["ssl"] = "require"

    is_pooled_endpoint = "-pooler." in host or parts.port == 6543
    if disable_prepared_statements or is_pooled_endpoint:
        connect_args["statement_cache_size"] = 0

    normalized_url = urlunsplit(
        (scheme, parts.netloc, parts.path, urlencode(kept_pairs), parts.fragment)
    )
    return normalized_url, connect_args


def get_engine() -> AsyncEngine:
    """Create or return the singleton AsyncPG SQLAlchemy engine."""
    global _engine, _session_factory
    if _engine is None:
        settings = get_settings()
        db_url, connect_args = prepare_asyncpg_url_and_args(
            settings.database_url,
            ssl_require=settings.db_ssl_require,
            disable_prepared_statements=settings.db_disable_prepared_statements,
        )
        _engine = create_async_engine(
            db_url,
            echo=False,
            pool_pre_ping=True,
            pool_recycle=300,
            pool_size=settings.db_pool_size,
            max_overflow=settings.db_max_overflow,
            connect_args=connect_args,
        )
        _session_factory = async_sessionmaker(_engine, expire_on_commit=False, class_=AsyncSession)
    return _engine


def get_session_factory() -> async_sessionmaker[AsyncSession]:
    """Return the async session factory."""
    if _session_factory is None:
        get_engine()
    assert _session_factory is not None
    return _session_factory


async def run_migrations() -> None:
    """Execute SQL migrations idempotently at backend startup."""
    migrations_dir = Path(__file__).resolve().parent.parent / "migrations"
    if not migrations_dir.exists():
        return
    engine = get_engine()
    async with engine.begin() as conn:
        for sql_file in sorted(migrations_dir.glob("*.sql")):
            sql_text = sql_file.read_text(encoding="utf-8")
            for stmt in _split_sql_statements(sql_text):
                if stmt.strip():
                    await conn.execute(text(stmt))


def _split_sql_statements(sql_text: str) -> list[str]:
    """Split SQL script into executable statements outside single-quoted and $$ dollar-quoted blocks."""
    lines = [line for line in sql_text.splitlines() if not line.strip().startswith("--")]
    cleaned = "\n".join(lines)
    statements: list[str] = []
    buf: list[str] = []
    in_quote = False
    in_dollar = False
    i = 0
    while i < len(cleaned):
        ch = cleaned[i]
        if not in_quote and cleaned[i : i + 2] == "$$":
            buf.append("$$")
            in_dollar = not in_dollar
            i += 2
            continue
        if ch == "'" and not in_dollar:
            buf.append(ch)
            if in_quote and i + 1 < len(cleaned) and cleaned[i + 1] == "'":
                buf.append("'")
                i += 2
                continue
            in_quote = not in_quote
        elif ch == ";" and not in_quote and not in_dollar:
            stmt = "".join(buf).strip()
            if stmt:
                statements.append(stmt)
            buf = []
        else:
            buf.append(ch)
        i += 1
    tail = "".join(buf).strip()
    if tail:
        statements.append(tail)
    return statements


async def check_point_within_polygon_postgis(
    session: AsyncSession,
    lat: float,
    lon: float,
    polygon_wkt: str,
) -> bool:
    """Evaluate PostGIS ST_Within(point::geometry, polygon::geometry)."""
    query = text(
        """
        SELECT ST_Within(
            ST_SetSRID(ST_MakePoint(:lon, :lat), 4326),
            ST_GeomFromText(:polygon_wkt, 4326)
        ) AS inside
        """
    )
    res = await session.execute(query, {"lon": lon, "lat": lat, "polygon_wkt": polygon_wkt})
    row = res.first()
    return bool(row and row[0])


async def check_within_geofence_postgis(
    session: AsyncSession,
    unit_lat: float,
    unit_lon: float,
    dest_lat: float,
    dest_lon: float,
    radius_m: float = 50.0,
) -> tuple[bool, float]:
    """Evaluate PostGIS ST_DWithin and ST_Distance on EPSG:4326 geography."""
    query = text(
        """
        SELECT
            ST_DWithin(
                ST_SetSRID(ST_MakePoint(:u_lon, :u_lat), 4326)::geography,
                ST_SetSRID(ST_MakePoint(:d_lon, :d_lat), 4326)::geography,
                :radius_m
            ) AS within_geofence,
            ST_Distance(
                ST_SetSRID(ST_MakePoint(:u_lon, :u_lat), 4326)::geography,
                ST_SetSRID(ST_MakePoint(:d_lon, :d_lat), 4326)::geography
            ) AS dist_m
        """
    )
    res = await session.execute(
        query,
        {
            "u_lon": unit_lon,
            "u_lat": unit_lat,
            "d_lon": dest_lon,
            "d_lat": dest_lat,
            "radius_m": radius_m,
        },
    )
    row = res.first()
    if not row:
        return False, float("inf")
    return bool(row[0]), float(row[1])
