import asyncio
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Optional

import httpx
from shapely import prepare
from shapely.geometry import LineString, box

from .config import get_settings


@dataclass
class CorridorTraffic:
    corridor_id: str
    name: str
    bbox: tuple[float, float, float, float]  # (min_lon, min_lat, max_lon, max_lat)
    free_flow_kmh: float
    current_speed_kmh: float
    congestion_factor: float  # >= 1.0 (ratio free_flow / current_speed)
    source: str


# Key Kochi bridges and arterial bottlenecks with representative TomTom probe coordinates
KOCHI_CORRIDORS: dict[str, dict[str, Any]] = {
    "goshree_bridges": {
        "name": "Goshree Bridges (Marine Drive - Mulavukad - Vypin)",
        "bbox": (76.235, 9.981, 76.276, 10.004),
        "probe_latlon": (9.9910, 76.2580),
        "free_flow_kmh": 45.0,
        "peak_speed_kmh": 16.0,
        "off_peak_speed_kmh": 38.0,
    },
    "venduruthy_bridge": {
        "name": "Venduruthy & Mattancherry Bridges (Willingdon Island - Ernakulam)",
        "bbox": (76.262, 9.946, 76.288, 9.963),
        "probe_latlon": (9.9554, 76.2745),
        "free_flow_kmh": 42.0,
        "peak_speed_kmh": 15.0,
        "off_peak_speed_kmh": 35.0,
    },
    "mg_road": {
        "name": "MG Road Corridor (Menaka - Jos Junction - Ravipuram)",
        "bbox": (76.278, 9.962, 76.292, 9.988),
        "probe_latlon": (9.9742, 76.2835),
        "free_flow_kmh": 38.0,
        "peak_speed_kmh": 14.0,
        "off_peak_speed_kmh": 32.0,
    },
    "vyttila_junction": {
        "name": "Vyttila Mobility Hub & NH66 Bypass",
        "bbox": (76.310, 9.958, 76.328, 9.978),
        "probe_latlon": (9.9672, 76.3186),
        "free_flow_kmh": 50.0,
        "peak_speed_kmh": 18.0,
        "off_peak_speed_kmh": 44.0,
    },
    "edappally_toll": {
        "name": "Edappally Toll Junction (NH66 / NH544)",
        "bbox": (76.302, 10.018, 76.322, 10.036),
        "probe_latlon": (10.0261, 76.3125),
        "free_flow_kmh": 52.0,
        "peak_speed_kmh": 19.0,
        "off_peak_speed_kmh": 45.0,
    },
}

_CORRIDOR_BOXES = {cid: box(*cfg["bbox"]) for cid, cfg in KOCHI_CORRIDORS.items()}
for _geom in _CORRIDOR_BOXES.values():
    prepare(_geom)


class TrafficPoller:
    """
    Polls TomTom Traffic Flow Segment Data v4 (primary live provider) or HERE
    Traffic API v7 across Kochi arterial corridors, with labeled SIMULATED
    fallback profiles and live congestion overrides for demos.
    """

    TOMTOM_FLOW_URL = "https://api.tomtom.com/traffic/services/4/flowSegmentData/absolute/12/json"
    HERE_FLOW_URL = "https://data.traffic.hereapi.com/v7/flow"

    def __init__(self) -> None:
        settings = get_settings()
        self.mode: str = settings.traffic_mode  # "SIMULATED", "LIVE_TOMTOM", or "LIVE_HERE"
        self.preset: str = "KOCHI_PEAK"
        self.last_updated: datetime = datetime.now(timezone.utc)
        self.last_error: Optional[str] = None
        self.manual_overrides: dict[str, float] = {}
        self.corridors: dict[str, CorridorTraffic] = {}
        self._apply_simulated_preset(self.preset)

    def _build_corridor_entry(
        self,
        cid: str,
        cfg: dict[str, Any],
        cur_kmh: float,
        free_kmh: float,
        source: str,
    ) -> CorridorTraffic:
        safe_free = max(10.0, float(free_kmh))
        safe_cur = max(5.0, float(cur_kmh))
        factor = round(max(1.0, safe_free / safe_cur), 2)
        if cid in self.manual_overrides:
            factor = self.manual_overrides[cid]
            safe_cur = round(safe_free / factor, 1)

        return CorridorTraffic(
            corridor_id=cid,
            name=cfg["name"],
            bbox=cfg["bbox"],
            free_flow_kmh=round(safe_free, 1),
            current_speed_kmh=round(safe_cur, 1),
            congestion_factor=factor,
            source=source,
        )

    def _apply_simulated_preset(self, preset: str) -> None:
        self.preset = preset
        now = datetime.now(timezone.utc)
        for cid, cfg in KOCHI_CORRIDORS.items():
            free_kmh = float(cfg["free_flow_kmh"])
            if preset == "KOCHI_OFF_PEAK":
                cur_kmh = float(cfg["off_peak_speed_kmh"])
            elif preset == "BRIDGE_LOCKDOWN" and "bridge" in cid:
                cur_kmh = 8.0
            else:
                cur_kmh = float(cfg["peak_speed_kmh"])
            self.corridors[cid] = self._build_corridor_entry(
                cid, cfg, cur_kmh, free_kmh, f"SIMULATED ({preset})"
            )
        self.last_updated = now

    def set_mode(self, mode: str, preset: Optional[str] = None) -> None:
        settings = get_settings()
        if mode == "LIVE_TOMTOM" and not settings.tomtom_api_key:
            self.mode = "SIMULATED"
            self.last_error = "TOMTOM_API_KEY not configured; falling back to SIMULATED"
        elif mode == "LIVE_HERE" and not settings.here_api_key:
            self.mode = "SIMULATED"
            self.last_error = "HERE_API_KEY not configured; falling back to SIMULATED"
        else:
            self.mode = mode
            self.last_error = None

        if preset:
            self._apply_simulated_preset(preset)
        elif self.mode == "SIMULATED":
            self._apply_simulated_preset(self.preset)

    def set_corridor_override(self, corridor_id: str, congestion_factor: float) -> CorridorTraffic:
        if corridor_id not in KOCHI_CORRIDORS:
            raise ValueError(f"Unknown Kochi corridor: {corridor_id}")
        self.manual_overrides[corridor_id] = round(max(1.0, min(6.0, congestion_factor)), 2)
        self._apply_simulated_preset(self.preset)
        return self.corridors[corridor_id]

    def clear_overrides(self) -> None:
        self.manual_overrides.clear()
        self._apply_simulated_preset(self.preset)

    @staticmethod
    def ms_to_kmh(speed_ms: float) -> float:
        """Convert m/s speed to km/h."""
        return round(max(0.0, speed_ms) * 3.6, 2)

    @staticmethod
    def effective_siren_factor(congestion_factor: float, siren_active: bool, siren_boost: Optional[float] = None) -> float:
        """
        Emergency response vehicles with active sirens cut through a portion of
        signal/queue delay, yielding a net speed improvement capped safely.
        Returns multiplier applied to travel duration (< 1.0 = faster).
        """
        settings = get_settings()
        boost = siren_boost if siren_boost is not None else settings.emergency_siren_factor
        if not siren_active:
            return congestion_factor
        mitigated_congestion = 1.0 + max(0.0, congestion_factor - 1.0) * 0.65
        return round(max(0.65, mitigated_congestion / max(boost, 1.0)), 3)

    async def poll(self) -> dict[str, CorridorTraffic]:
        """Poll configured live traffic provider (TomTom v4 or HERE v7) or refresh SIMULATED."""
        settings = get_settings()
        if self.mode == "LIVE_TOMTOM":
            if not settings.tomtom_api_key:
                self.last_error = "TOMTOM_API_KEY not configured; using SIMULATED fallback"
                self._apply_simulated_preset(self.preset)
                return self.corridors
            return await self._poll_tomtom(settings.tomtom_api_key)

        if self.mode == "LIVE_HERE":
            if not settings.here_api_key:
                self.last_error = "HERE_API_KEY not configured; using SIMULATED fallback"
                self._apply_simulated_preset(self.preset)
                return self.corridors
            return await self._poll_here(settings.here_api_key, settings.traffic_bbox)

        self._apply_simulated_preset(self.preset)
        return self.corridors

    async def _poll_tomtom(self, api_key: str) -> dict[str, CorridorTraffic]:
        """Fetch TomTom Traffic Flow Segment Data v4 (km/h) for all 5 Kochi corridors."""
        async def _fetch_one(client: httpx.AsyncClient, cid: str, cfg: dict[str, Any]):
            lat, lon = cfg["probe_latlon"]
            resp = await client.get(
                self.TOMTOM_FLOW_URL,
                params={"key": api_key, "point": f"{lat},{lon}", "unit": "kmph"},
            )
            resp.raise_for_status()
            return cid, resp.json()

        try:
            async with httpx.AsyncClient(timeout=8.0) as client:
                results = await asyncio.gather(
                    *(_fetch_one(client, cid, cfg) for cid, cfg in KOCHI_CORRIDORS.items()),
                    return_exceptions=True,
                )
            ok_count = 0
            for item in results:
                if isinstance(item, Exception):
                    continue
                cid, payload = item
                if self._ingest_tomtom_segment(cid, payload):
                    ok_count += 1
            if ok_count == 0:
                raise RuntimeError("No valid TomTom flow segments returned")
            self.last_error = None
            self.last_updated = datetime.now(timezone.utc)
        except Exception as exc:
            self.last_error = f"TomTom poll failed ({exc}); using SIMULATED fallback"
            self._apply_simulated_preset(self.preset)
        return self.corridors

    def _ingest_tomtom_segment(self, corridor_id: str, payload: dict[str, Any]) -> bool:
        """Parse TomTom `flowSegmentData` payload (km/h) onto a Kochi corridor."""
        cfg = KOCHI_CORRIDORS.get(corridor_id)
        seg = payload.get("flowSegmentData")
        if not cfg or not seg:
            return False
        cur_kmh = seg.get("currentSpeed")
        free_kmh = seg.get("freeFlowSpeed")
        if cur_kmh is None or free_kmh is None:
            return False
        self.corridors[corridor_id] = self._build_corridor_entry(
            corridor_id, cfg, float(cur_kmh), float(free_kmh), "LIVE_TOMTOM_V4"
        )
        return True

    async def _poll_here(self, api_key: str, bbox: str) -> dict[str, CorridorTraffic]:
        params = {
            "in": f"bbox:{bbox}",
            "locationReferencing": "shape",
            "apiKey": api_key,
        }
        try:
            async with httpx.AsyncClient(timeout=8.0) as client:
                resp = await client.get(self.HERE_FLOW_URL, params=params)
                resp.raise_for_status()
                payload = resp.json()
            self._ingest_here_results(payload.get("results", []))
            self.last_error = None
            self.last_updated = datetime.now(timezone.utc)
        except Exception as exc:
            self.last_error = f"HERE poll failed ({exc}); using SIMULATED fallback"
            self._apply_simulated_preset(self.preset)
        return self.corridors

    def _ingest_here_results(self, results: list[dict[str, Any]]) -> None:
        """Aggregate HERE v7 flow segments (m/s -> km/h) onto Kochi corridors."""
        buckets: dict[str, list[tuple[float, float]]] = {cid: [] for cid in KOCHI_CORRIDORS}

        for item in results:
            flow = item.get("currentFlow", {})
            speed_ms = flow.get("speed")
            free_ms = flow.get("freeFlow")
            if speed_ms is None or free_ms is None:
                continue

            cur_kmh = self.ms_to_kmh(float(speed_ms))
            free_kmh = max(10.0, self.ms_to_kmh(float(free_ms)))
            links = item.get("location", {}).get("shape", {}).get("links", [])
            pts = [
                (pt["lng"], pt["lat"])
                for link in links
                for pt in link.get("points", [])
                if "lng" in pt and "lat" in pt
            ]
            if len(pts) < 2:
                continue
            line = LineString(pts)
            for cid, corridor_box in _CORRIDOR_BOXES.items():
                if line.intersects(corridor_box):
                    buckets[cid].append((cur_kmh, free_kmh))

        for cid, cfg in KOCHI_CORRIDORS.items():
            samples = buckets[cid]
            if samples:
                avg_cur = sum(s[0] for s in samples) / len(samples)
                avg_free = sum(s[1] for s in samples) / len(samples)
                source = "LIVE_HERE_V7"
            else:
                avg_free = float(cfg["free_flow_kmh"])
                avg_cur = float(cfg["off_peak_speed_kmh"])
                source = "LIVE_HERE_V7 (SPARSE_FALLBACK)"
            self.corridors[cid] = self._build_corridor_entry(cid, cfg, avg_cur, avg_free, source)

    def route_congestion_factor(self, route_geojson: Optional[dict[str, Any]]) -> tuple[float, list[str]]:
        """
        Intersect route LineString against Kochi corridor bounding boxes and return
        the weighted congestion factor plus intersected corridor IDs.
        """
        if not route_geojson or not route_geojson.get("coordinates"):
            return 1.0, []

        coords = route_geojson["coordinates"]
        if len(coords) < 2:
            return 1.0, []

        line = LineString([(c[0], c[1]) for c in coords])
        hit_factors: list[float] = []
        hit_ids: list[str] = []
        for cid, corridor in self.corridors.items():
            if line.intersects(_CORRIDOR_BOXES[cid]):
                hit_factors.append(corridor.congestion_factor)
                hit_ids.append(cid)

        if not hit_factors:
            return 1.0, []
        weighted = 0.6 * max(hit_factors) + 0.4 * (sum(hit_factors) / len(hit_factors))
        return round(weighted, 3), hit_ids

    def snapshot(self) -> dict[str, Any]:
        if self.mode == "LIVE_TOMTOM":
            label = "LIVE TRAFFIC (TomTom v4)"
        elif self.mode == "LIVE_HERE":
            label = "LIVE TRAFFIC (HERE v7)"
        else:
            label = f"SIMULATED ({self.preset})"
        return {
            "mode": self.mode,
            "preset": self.preset,
            "source_label": label,
            "last_updated": self.last_updated.isoformat(),
            "last_error": self.last_error,
            "corridors": [
                {
                    "corridor_id": c.corridor_id,
                    "name": c.name,
                    "bbox": list(c.bbox),
                    "free_flow_kmh": c.free_flow_kmh,
                    "current_speed_kmh": c.current_speed_kmh,
                    "congestion_factor": c.congestion_factor,
                    "source": c.source,
                }
                for c in self.corridors.values()
            ],
        }
