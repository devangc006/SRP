import math
from dataclasses import dataclass
from typing import Any, Optional

from shapely.geometry import LineString, Point

from .config import get_settings
from .isochrone_builder import haversine_m
from .osrm_client import OsrmClient
from .traffic_poller import TrafficPoller
from .valhalla_client import ValhallaClient


@dataclass
class EtaResult:
    eta_s: float
    distance_m: float
    route_geojson: dict[str, Any]
    congestion_factor: float
    intersected_corridors: list[str]
    engine: str


@dataclass
class HysteresisDecision:
    off_route_distance_m: float
    deviation_count: int
    should_suggest_reroute: bool
    suggested_eta_s: Optional[float] = None
    suggested_route_geojson: Optional[dict[str, Any]] = None
    time_saved_s: Optional[float] = None


class EtaEngine:
    """
    Computes graph-weighted ETAs using Valhalla/OSRM routes combined with
    Python corridor congestion multipliers, emergency siren factor, and
    rerouting hysteresis (>50m deviation for 3 fixes AND >120s or >10% savings).
    """

    def __init__(
        self,
        traffic_poller: TrafficPoller,
        valhalla_client: Optional[ValhallaClient] = None,
        osrm_client: Optional[OsrmClient] = None,
    ) -> None:
        self.traffic_poller = traffic_poller
        self.valhalla = valhalla_client or ValhallaClient()
        self.osrm = osrm_client or OsrmClient()

    async def compute_route_and_eta(
        self,
        origin_lat: float,
        origin_lon: float,
        dest_lat: float,
        dest_lon: float,
        profile: str = "car",
        siren_active: bool = True,
    ) -> EtaResult:
        """Fetch optimal route from Valhalla/OSRM (with fallback) and apply traffic + siren weights."""
        settings = get_settings()
        raw: Optional[dict[str, Any]] = None

        if settings.routing_engine == "valhalla":
            raw = await self.valhalla.route(origin_lat, origin_lon, dest_lat, dest_lon, profile=profile)
            if raw is None:
                raw = await self.osrm.route(origin_lat, origin_lon, dest_lat, dest_lon, profile=profile)
        else:
            raw = await self.osrm.route(origin_lat, origin_lon, dest_lat, dest_lon, profile=profile)
            if raw is None:
                raw = await self.valhalla.route(origin_lat, origin_lon, dest_lat, dest_lon, profile=profile)

        if raw is None or not raw.get("geojson", {}).get("coordinates"):
            raw = self._fallback_kochi_route(origin_lat, origin_lon, dest_lat, dest_lon, profile)

        geojson = raw["geojson"]
        base_duration_s = float(raw["duration_s"])
        distance_m = float(raw["distance_m"])

        if profile == "foot":
            return EtaResult(
                eta_s=round(base_duration_s, 1),
                distance_m=round(distance_m, 1),
                route_geojson=geojson,
                congestion_factor=1.0,
                intersected_corridors=[],
                engine=raw.get("engine", "fallback"),
            )

        cong_factor, corridors = self.traffic_poller.route_congestion_factor(geojson)
        eff_mult = TrafficPoller.effective_siren_factor(cong_factor, siren_active)
        weighted_eta_s = max(5.0, base_duration_s * eff_mult)

        return EtaResult(
            eta_s=round(weighted_eta_s, 1),
            distance_m=round(distance_m, 1),
            route_geojson=geojson,
            congestion_factor=cong_factor,
            intersected_corridors=corridors,
            engine=raw.get("engine", "fallback"),
        )

    @staticmethod
    def _fallback_kochi_route(
        origin_lat: float,
        origin_lon: float,
        dest_lat: float,
        dest_lon: float,
        profile: str,
    ) -> dict[str, Any]:
        """Generate a multi-waypoint arterial path when routing engine containers are offline."""
        straight_m = haversine_m(origin_lat, origin_lon, dest_lat, dest_lon)
        # Road tortuosity in Kochi coastal network
        road_m = straight_m * 1.28
        base_speed_ms = (5.0 if profile == "foot" else 34.0) * 1000.0 / 3600.0
        duration_s = road_m / max(0.5, base_speed_ms)

        # Build 12 intermediate points with slight road-grid dogleg
        steps = 12
        coords: list[list[float]] = []
        for i in range(steps + 1):
            t = i / steps
            # Subtle arc perpendicular to chord to look like road network alignment
            offset = math.sin(math.pi * t) * 0.0012 * (1.0 if straight_m > 400 else 0.0)
            lat = origin_lat + (dest_lat - origin_lat) * t + offset
            lon = origin_lon + (dest_lon - origin_lon) * t - offset * 0.5
            coords.append([round(lon, 6), round(lat, 6)])

        return {
            "duration_s": duration_s,
            "distance_m": road_m,
            "geojson": {"type": "LineString", "coordinates": coords},
            "engine": "kochi-fallback",
        }

    @staticmethod
    def distance_from_route_m(lat: float, lon: float, route_geojson: Optional[dict[str, Any]]) -> float:
        """Compute approximate perpendicular distance in meters from `(lat, lon)` to assigned polyline."""
        if not route_geojson or not route_geojson.get("coordinates"):
            return 0.0
        coords = route_geojson["coordinates"]
        if len(coords) < 2:
            return 0.0

        line = LineString([(c[0], c[1]) for c in coords])
        pt = Point(lon, lat)
        nearest = line.interpolate(line.project(pt))
        return haversine_m(lat, lon, nearest.y, nearest.x)

    async def evaluate_reroute_hysteresis(
        self,
        unit_lat: float,
        unit_lon: float,
        dest_lat: float,
        dest_lon: float,
        current_route_geojson: Optional[dict[str, Any]],
        current_eta_s: Optional[float],
        prev_deviation_count: int,
        profile: str = "car",
        siren_active: bool = True,
    ) -> HysteresisDecision:
        """
        Rerouting hysteresis rule:
        Trigger reroute suggestion ONLY if:
        1. Unit deviated > 50m from active route for >= 3 consecutive fixes, AND
        2. Newly computed route saves > 120s (2 min) OR > 10% over current ETA.
        """
        settings = get_settings()
        off_dist = self.distance_from_route_m(unit_lat, unit_lon, current_route_geojson)

        if off_dist > settings.reroute_deviation_m:
            new_count = prev_deviation_count + 1
        else:
            new_count = 0

        if new_count < settings.reroute_consecutive_fixes:
            return HysteresisDecision(
                off_route_distance_m=round(off_dist, 1),
                deviation_count=new_count,
                should_suggest_reroute=False,
            )

        candidate = await self.compute_route_and_eta(
            unit_lat, unit_lon, dest_lat, dest_lon, profile=profile, siren_active=siren_active
        )
        baseline_eta = current_eta_s if current_eta_s and current_eta_s > 0 else candidate.eta_s
        saved_s = baseline_eta - candidate.eta_s
        saved_pct = saved_s / max(1.0, baseline_eta)

        significant = (
            saved_s >= settings.reroute_min_savings_s
            or saved_pct >= settings.reroute_min_savings_pct
        )
        return HysteresisDecision(
            off_route_distance_m=round(off_dist, 1),
            deviation_count=new_count,
            should_suggest_reroute=significant,
            suggested_eta_s=candidate.eta_s if significant else None,
            suggested_route_geojson=candidate.route_geojson if significant else None,
            time_saved_s=round(saved_s, 1) if significant else None,
        )
