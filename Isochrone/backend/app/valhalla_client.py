from typing import Any, Optional

import httpx

from .config import get_settings


def decode_polyline6(encoded: str) -> list[list[float]]:
    """Decode Valhalla polyline6 string into GeoJSON [lon, lat] coordinates."""
    coords: list[list[float]] = []
    index = 0
    lat = 0
    lon = 0
    length = len(encoded)

    while index < length:
        for is_lon in (False, True):
            shift = 0
            result = 0
            while True:
                b = ord(encoded[index]) - 63
                index += 1
                result |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20:
                    break
            delta = ~(result >> 1) if (result & 1) else (result >> 1)
            if is_lon:
                lon += delta
            else:
                lat += delta
        coords.append([round(lon / 1e6, 6), round(lat / 1e6, 6)])
    return coords


class ValhallaClient:
    """Async HTTP client for Valhalla /route, /sources_to_targets, and /isochrone APIs."""

    def __init__(self, base_url: Optional[str] = None, timeout_s: float = 5.0) -> None:
        settings = get_settings()
        self.base_url = (base_url or settings.valhalla_url).rstrip("/")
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

    @staticmethod
    def _costing(profile: str) -> str:
        return "pedestrian" if profile == "foot" else "auto"

    async def route(
        self,
        origin_lat: float,
        origin_lon: float,
        dest_lat: float,
        dest_lon: float,
        profile: str = "car",
    ) -> Optional[dict[str, Any]]:
        """Compute a road-network route via Valhalla /route."""
        payload = {
            "locations": [
                {"lat": origin_lat, "lon": origin_lon},
                {"lat": dest_lat, "lon": dest_lon},
            ],
            "costing": self._costing(profile),
            "units": "kilometers",
        }
        try:
            resp = await self._get_client().post(f"{self.base_url}/route", json=payload)
            resp.raise_for_status()
            data = resp.json()
        except Exception:
            return None

        trip = data.get("trip")
        if not trip or not trip.get("legs"):
            return None

        coords: list[list[float]] = []
        for leg in trip["legs"]:
            leg_coords = decode_polyline6(leg.get("shape", ""))
            if coords and leg_coords:
                coords.extend(leg_coords[1:])
            else:
                coords.extend(leg_coords)

        summary = trip.get("summary", {})
        return {
            "duration_s": float(summary.get("time", 0.0)),
            "distance_m": float(summary.get("length", 0.0)) * 1000.0,
            "geojson": {
                "type": "LineString",
                "coordinates": coords,
            },
            "engine": "valhalla",
        }

    async def sources_to_targets(
        self,
        sources: list[tuple[float, float]],
        targets: list[tuple[float, float]],
        profile: str = "car",
    ) -> Optional[list[list[Optional[float]]]]:
        """Compute travel-time matrix (seconds) using Valhalla /sources_to_targets."""
        if not sources or not targets:
            return []
        payload = {
            "sources": [{"lat": lat, "lon": lon} for lat, lon in sources],
            "targets": [{"lat": lat, "lon": lon} for lat, lon in targets],
            "costing": self._costing(profile),
        }
        try:
            resp = await self._get_client().post(f"{self.base_url}/sources_to_targets", json=payload)
            resp.raise_for_status()
            data = resp.json()
        except Exception:
            return None

        matrix: list[list[Optional[float]]] = []
        for row in data.get("sources_to_targets", []):
            matrix.append([cell.get("time") if cell else None for cell in row])
        return matrix

    async def sources_to_targets_matrix(
        self,
        sources: list[tuple[float, float]],
        targets: list[tuple[float, float]],
        profile: str = "car",
    ) -> Optional[list[list[Optional[tuple[float, float]]]]]:
        """Compute (time_s, distance_m) matrix using Valhalla /sources_to_targets."""
        if not sources or not targets:
            return []
        payload = {
            "sources": [{"lat": lat, "lon": lon} for lat, lon in sources],
            "targets": [{"lat": lat, "lon": lon} for lat, lon in targets],
            "costing": self._costing(profile),
            "units": "kilometers",
        }
        try:
            resp = await self._get_client().post(f"{self.base_url}/sources_to_targets", json=payload)
            resp.raise_for_status()
            data = resp.json()
        except Exception:
            return None

        matrix: list[list[Optional[tuple[float, float]]]] = []
        for row in data.get("sources_to_targets", []):
            out_row: list[Optional[tuple[float, float]]] = []
            for cell in row:
                if cell and cell.get("time") is not None:
                    out_row.append((float(cell["time"]), float(cell.get("distance", 0.0)) * 1000.0))
                else:
                    out_row.append(None)
            matrix.append(out_row)
        return matrix

    async def reverse_isochrone(
        self,
        dest_lat: float,
        dest_lon: float,
        minutes: float,
        profile: str = "car",
    ) -> Optional[dict[str, Any]]:
        """Compute reverse-direction travel-time polygon reaching destination within `minutes`."""
        payload = {
            "locations": [{"lat": dest_lat, "lon": dest_lon}],
            "costing": self._costing(profile),
            "contours": [{"time": max(1.0, min(120.0, minutes))}],
            "polygons": True,
            "reverse": True,
            "denoise": 0.4,
            "generalize": 25,
        }
        try:
            resp = await self._get_client().post(f"{self.base_url}/isochrone", json=payload)
            resp.raise_for_status()
            data = resp.json()
        except Exception:
            return None

        features = data.get("features", [])
        if not features:
            return None
        geom = features[0].get("geometry")
        if not geom:
            return None
        return geom
