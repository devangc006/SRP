from typing import Any, Optional
import httpx

from .config import get_settings


class OsrmClient:
    """Async HTTP client for OSRM /route and /table APIs (car and foot profiles)."""

    def __init__(
        self,
        car_url: Optional[str] = None,
        foot_url: Optional[str] = None,
        timeout_s: float = 5.0,
    ) -> None:
        settings = get_settings()
        self.car_url = (car_url or settings.osrm_car_url).rstrip("/")
        self.foot_url = (foot_url or settings.osrm_foot_url).rstrip("/")
        self.timeout_s = timeout_s
        self._client: Optional[httpx.AsyncClient] = None

    def _get_client(self) -> httpx.AsyncClient:
        if self._client is None or self._client.is_closed:
            self._client = httpx.AsyncClient(
                timeout=self.timeout_s,
                limits=httpx.Limits(max_connections=32, max_keepalive_connections=16),
            )
        return self._client

    async def aclose(self) -> None:
        if self._client is not None and not self._client.is_closed:
            await self._client.aclose()
            self._client = None

    def _base(self, profile: str) -> str:
        return self.foot_url if profile == "foot" else self.car_url

    async def route(
        self,
        origin_lat: float,
        origin_lon: float,
        dest_lat: float,
        dest_lon: float,
        profile: str = "car",
    ) -> Optional[dict[str, Any]]:
        """Compute road-network route via OSRM /route/v1."""
        coords_str = f"{origin_lon},{origin_lat};{dest_lon},{dest_lat}"
        url = f"{self._base(profile)}/route/v1/{profile}/{coords_str}"
        params = {"overview": "full", "geometries": "geojson"}
        try:
            resp = await self._get_client().get(url, params=params)
            resp.raise_for_status()
            data = resp.json()
        except Exception:
            return None

        routes = data.get("routes", [])
        if not routes:
            return None

        best = routes[0]
        return {
            "duration_s": float(best.get("duration", 0.0)),
            "distance_m": float(best.get("distance", 0.0)),
            "geojson": best.get("geometry"),
            "engine": "osrm",
        }

    async def table(
        self,
        sources: list[tuple[float, float]],
        destinations: list[tuple[float, float]],
        profile: str = "car",
    ) -> Optional[list[list[Optional[float]]]]:
        """Compute duration matrix (seconds) via OSRM /table/v1."""
        if not sources or not destinations:
            return []

        all_pts = sources + destinations
        coords_str = ";".join(f"{lon},{lat}" for lat, lon in all_pts)
        src_idx = ";".join(str(i) for i in range(len(sources)))
        dst_idx = ";".join(str(len(sources) + j) for j in range(len(destinations)))
        url = f"{self._base(profile)}/table/v1/{profile}/{coords_str}"
        params = {"sources": src_idx, "destinations": dst_idx, "annotations": "duration"}

        try:
            resp = await self._get_client().get(url, params=params)
            resp.raise_for_status()
            data = resp.json()
        except Exception:
            return None

        return data.get("durations")
