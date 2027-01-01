import math
from typing import Any, Optional

from shapely import concave_hull, prepare
from shapely.geometry import LineString, MultiPoint, MultiPolygon, Point, Polygon, mapping, shape
from shapely.ops import unary_union

from .config import get_settings
from .osrm_client import OsrmClient
from .traffic_poller import TrafficPoller
from .valhalla_client import ValhallaClient

# Approximate Kochi backwater / shipping channel polygons that block direct road travel
# except along explicit bridge corridors (Goshree, Venduruthy, Mattancherry, Thoppumpady).
KOCHI_WATER_BARRIERS: list[Polygon] = [
    # Ernakulam Channel (separates Ernakulam mainland from Willingdon Island & Vypin south)
    Polygon([
        (76.256, 9.955),
        (76.276, 9.955),
        (76.278, 9.992),
        (76.264, 9.995),
        (76.252, 9.972),
        (76.256, 9.955),
    ]),
    # Mattancherry Channel (separates Fort Kochi / Mattancherry peninsula from Willingdon Island)
    Polygon([
        (76.253, 9.932),
        (76.263, 9.932),
        (76.263, 9.968),
        (76.253, 9.968),
        (76.253, 9.932),
    ]),
    # Vembanad / Bolgatty North Backwater
    Polygon([
        (76.245, 9.992),
        (76.272, 9.992),
        (76.272, 10.025),
        (76.245, 10.025),
        (76.245, 9.992),
    ]),
]

# Narrow bridge decks crossing those channels
KOCHI_BRIDGE_CORRIDORS: list[Polygon] = [
    # Goshree Bridges (High Court -> Bolgatty -> Vallarpadam -> Vypin)
    LineString([(76.275, 9.985), (76.265, 9.988), (76.254, 9.991), (76.240, 9.995)]).buffer(0.0022),
    # Venduruthy Bridge (Thevara/Ernakulam -> Willingdon Island)
    LineString([(76.286, 9.955), (76.274, 9.955), (76.266, 9.955)]).buffer(0.0018),
    # Mattancherry / BOT Bridge (Willingdon Island -> Mattancherry/Thoppumpady)
    LineString([(76.266, 9.946), (76.258, 9.944), (76.250, 9.944)]).buffer(0.0018),
]

_WATER_UNION = unary_union(KOCHI_WATER_BARRIERS)
_BRIDGE_UNION = unary_union(KOCHI_BRIDGE_CORRIDORS)
_EFFECTIVE_WATER = _WATER_UNION.difference(_BRIDGE_UNION)
prepare(_BRIDGE_UNION)
prepare(_EFFECTIVE_WATER)


def haversine_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    """Great-circle distance in meters."""
    r = 6371000.0
    phi1, phi2 = math.radians(lat1), math.radians(lat2)
    dphi = math.radians(lat2 - lat1)
    dlmb = math.radians(lon2 - lon1)
    a = math.sin(dphi / 2.0) ** 2 + math.cos(phi1) * math.cos(phi2) * math.sin(dlmb / 2.0) ** 2
    return 2.0 * r * math.atan2(math.sqrt(a), math.sqrt(1.0 - a))


def _meters_to_deg_lat(meters: float) -> float:
    return meters / 111320.0


def _meters_to_deg_lon(meters: float, lat: float) -> float:
    return meters / (111320.0 * max(0.2, math.cos(math.radians(lat))))


def _ensure_single_polygon(geom: Any) -> Polygon:
    """Normalize Polygon or MultiPolygon into the largest valid Polygon."""
    if isinstance(geom, Polygon):
        poly = geom
    elif isinstance(geom, MultiPolygon):
        poly = max(geom.geoms, key=lambda g: g.area)
    else:
        poly = geom.convex_hull
    if not poly.is_valid:
        poly = poly.buffer(0)
        if isinstance(poly, MultiPolygon):
            poly = max(poly.geoms, key=lambda g: g.area)
    return poly


def polygon_to_wkt(geojson_poly: dict[str, Any]) -> str:
    """Convert GeoJSON Polygon dict into WKT string for PostGIS ST_GeomFromText."""
    poly = _ensure_single_polygon(shape(geojson_poly))
    return poly.wkt


def point_in_geojson_polygon(lat: float, lon: float, geojson_poly: Optional[dict[str, Any]]) -> bool:
    """Pure-Shapely equivalent of PostGIS ST_Within for fast checks and unit tests."""
    if not geojson_poly:
        return False
    poly = shape(geojson_poly)
    return bool(Point(lon, lat).within(poly))


class IsochroneBuilder:
    """
    Generates reverse-direction road-network travel-time polygons toward the
    rendezvous destination, accounting for Kochi backwaters/bridges, traffic
    corridor congestion, and emergency siren speed factors.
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

    def _effective_speed_kmh(self, profile: str, siren_active: bool) -> float:
        base_kmh = 5.2 if profile == "foot" else 34.0
        if profile == "foot":
            return base_kmh
        siren_mult = TrafficPoller.effective_siren_factor(1.0, siren_active)
        # siren_mult < 1.0 means faster travel
        return base_kmh / max(0.55, siren_mult)

    def _apply_corridor_contraction(
        self,
        poly: Polygon,
        dest_lat: float,
        dest_lon: float,
        siren_active: bool,
    ) -> Polygon:
        """
        Contract vertices of a Valhalla/OSRM polygon along directions intersecting
        congested Kochi corridors (e.g., Goshree / Venduruthy / MG Road).
        """
        exterior = list(poly.exterior.coords)
        adjusted: list[tuple[float, float]] = []
        for lon, lat in exterior:
            factor, _ = self.traffic_poller.route_congestion_factor(
                {"type": "LineString", "coordinates": [[lon, lat], [dest_lon, dest_lat]]}
            )
            eff = TrafficPoller.effective_siren_factor(factor, siren_active)
            # Contract toward destination when eff > 1.0 (congestion slows approach)
            scale = min(1.15, max(0.28, 1.0 / eff))
            new_lon = dest_lon + (lon - dest_lon) * scale
            new_lat = dest_lat + (lat - dest_lat) * scale
            adjusted.append((round(new_lon, 6), round(new_lat, 6)))
        if len(adjusted) >= 4:
            if adjusted[0] != adjusted[-1]:
                adjusted.append(adjusted[0])
            rebuilt = Polygon(adjusted).buffer(0)
            return _ensure_single_polygon(rebuilt)
        return poly

    async def build_isochrone(
        self,
        dest_lat: float,
        dest_lon: float,
        remaining_s: float,
        profile: str = "car",
        siren_active: bool = True,
    ) -> dict[str, Any]:
        """
        Build a network-constrained reverse isochrone polygon for units trying to
        reach `(dest_lat, dest_lon)` within `remaining_s` seconds.
        """
        minutes = max(1.0, min(90.0, remaining_s / 60.0))
        settings = get_settings()

        # 1. Primary: Valhalla reverse isochrone
        if settings.routing_engine == "valhalla":
            geom = await self.valhalla.reverse_isochrone(dest_lat, dest_lon, minutes, profile=profile)
            if geom and geom.get("type") in ("Polygon", "MultiPolygon"):
                poly = _ensure_single_polygon(shape(geom))
                poly = self._apply_corridor_contraction(poly, dest_lat, dest_lon, siren_active)
                return mapping(poly)

        # 2. Secondary: OSRM table reverse-reachability + Shapely concave hull
        if settings.routing_engine == "osrm":
            osrm_poly = await self._build_from_osrm_table(dest_lat, dest_lon, remaining_s, profile, siren_active)
            if osrm_poly is not None:
                return mapping(osrm_poly)

        # 3. Deterministic Kochi bridge/waterway-aware analytical fallback
        fallback_poly = self._build_kochi_network_fallback(dest_lat, dest_lon, remaining_s, profile, siren_active)
        return mapping(fallback_poly)

    async def _build_from_osrm_table(
        self,
        dest_lat: float,
        dest_lon: float,
        remaining_s: float,
        profile: str,
        siren_active: bool,
    ) -> Optional[Polygon]:
        """Sample radial grid around destination and query OSRM /table in reverse (samples -> dest)."""
        max_kmh = self._effective_speed_kmh(profile, siren_active) * 1.25
        max_radius_m = min(22000.0, max(300.0, (max_kmh * 1000.0 / 3600.0) * remaining_s))

        sample_points: list[tuple[float, float]] = []
        rings = 4
        spokes = 16
        for r_idx in range(1, rings + 1):
            r_m = max_radius_m * (r_idx / rings)
            for s_idx in range(spokes):
                angle = (2.0 * math.pi * s_idx) / spokes
                lat = dest_lat + _meters_to_deg_lat(r_m * math.sin(angle))
                lon = dest_lon + _meters_to_deg_lon(r_m * math.cos(angle), dest_lat)
                sample_points.append((lat, lon))

        durations = await self.osrm.table(sample_points, [(dest_lat, dest_lon)], profile=profile)
        if not durations:
            return None

        reachable: list[Point] = [Point(dest_lon, dest_lat)]
        for (lat, lon), row in zip(sample_points, durations):
            raw_dur = row[0] if row else None
            if raw_dur is None:
                continue
            factor, _ = self.traffic_poller.route_congestion_factor(
                {"type": "LineString", "coordinates": [[lon, lat], [dest_lon, dest_lat]]}
            )
            eff = TrafficPoller.effective_siren_factor(factor, siren_active) if profile == "car" else 1.0
            if raw_dur * eff <= remaining_s:
                reachable.append(Point(lon, lat))

        if len(reachable) < 4:
            return None

        hull = concave_hull(MultiPoint(reachable), ratio=0.35)
        if hull.geom_type == "Point":
            hull = hull.buffer(0.002)
        elif hull.geom_type == "LineString":
            hull = hull.buffer(0.0015)
        return _ensure_single_polygon(hull)

    def _build_kochi_network_fallback(
        self,
        dest_lat: float,
        dest_lon: float,
        remaining_s: float,
        profile: str,
        siren_active: bool,
    ) -> Polygon:
        """
        Analytical Kochi road-network polygon: models arterial travel speeds,
        corridor congestion penalties, and backwater barriers except across bridges.
        """
        base_kmh = self._effective_speed_kmh(profile, siren_active)
        # Road tortuosity factor (~1.32 in island/coastal Kochi road layout)
        tortuosity = 1.32
        reachable_pts: list[tuple[float, float]] = []
        spokes = 48
        dest_pt = Point(dest_lon, dest_lat)
        dest_in_water = dest_pt.within(_EFFECTIVE_WATER)

        for i in range(spokes):
            angle = (2.0 * math.pi * i) / spokes
            # Base directional reach along road grid
            dir_factor = 0.88 + 0.14 * abs(math.cos(2 * angle))
            nominal_dist_m = (base_kmh * 1000.0 / 3600.0) * remaining_s / tortuosity * dir_factor
            nominal_dist_m = min(20000.0, max(120.0, nominal_dist_m))

            # Ray-march outward in 12 steps, checking water barriers & corridor congestion
            best_lat, best_lon = dest_lat, dest_lon
            steps = 12
            cum_time_s = 0.0
            prev_lat, prev_lon = dest_lat, dest_lon

            for step in range(1, steps + 1):
                frac = step / steps
                cand_r = nominal_dist_m * frac
                cand_lat = dest_lat + _meters_to_deg_lat(cand_r * math.sin(angle))
                cand_lon = dest_lon + _meters_to_deg_lon(cand_r * math.cos(angle), dest_lat)
                seg_line = LineString([(prev_lon, prev_lat), (cand_lon, cand_lat)])

                # Stop if crossing open backwater without a bridge deck
                if not dest_in_water and seg_line.intersects(_EFFECTIVE_WATER):
                    break

                seg_dist = haversine_m(prev_lat, prev_lon, cand_lat, cand_lon)
                factor, _ = self.traffic_poller.route_congestion_factor(
                    {"type": "LineString", "coordinates": [[prev_lon, prev_lat], [cand_lon, cand_lat]]}
                )
                eff = TrafficPoller.effective_siren_factor(factor, siren_active) if profile == "car" else 1.0
                # Extra bridge bottleneck penalty when crossing a bridge corridor
                if seg_line.intersects(_BRIDGE_UNION):
                    eff *= 1.12

                seg_speed_ms = (base_kmh * 1000.0 / 3600.0) / max(0.5, eff)
                cum_time_s += (seg_dist * tortuosity) / max(0.5, seg_speed_ms)
                if cum_time_s > remaining_s:
                    break

                best_lat, best_lon = cand_lat, cand_lon
                prev_lat, prev_lon = cand_lat, cand_lon

            reachable_pts.append((round(best_lon, 6), round(best_lat, 6)))

        if reachable_pts[0] != reachable_pts[-1]:
            reachable_pts.append(reachable_pts[0])
        poly = Polygon(reachable_pts).buffer(0)
        return _ensure_single_polygon(poly)

    def build_euclidean_circle(
        self,
        dest_lat: float,
        dest_lon: float,
        remaining_s: float,
        profile: str = "car",
        siren_active: bool = True,
    ) -> dict[str, Any]:
        """Generate a naive static Euclidean circle for evaluator comparison."""
        speed_kmh = self._effective_speed_kmh(profile, siren_active)
        radius_m = min(24000.0, max(100.0, (speed_kmh * 1000.0 / 3600.0) * remaining_s))
        coords: list[list[float]] = []
        for i in range(49):
            angle = (2.0 * math.pi * i) / 48.0
            lat = dest_lat + _meters_to_deg_lat(radius_m * math.sin(angle))
            lon = dest_lon + _meters_to_deg_lon(radius_m * math.cos(angle), dest_lat)
            coords.append([round(lon, 6), round(lat, 6)])
        return {"type": "Polygon", "coordinates": [coords]}
