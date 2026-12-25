from dataclasses import dataclass
from typing import Optional

from .isochrone_builder import haversine_m


@dataclass
class UnitSimState:
    unit_id: str
    lat: float
    lon: float
    speed_kmh: float = 36.0
    auto_drive: bool = True
    straggler_injected: bool = False
    route_index: int = 0


class FleetSimulator:
    """
    Real-time multi-unit GPS movement simulator along OSRM/Valhalla routes.
    Advances units along their assigned `route_geojson` polylines each tick
    while leaving final arrival confirmation (~30m-50m) to the cryptographic nonce flow.
    """

    def __init__(self) -> None:
        self.running: bool = False
        self.units: dict[str, UnitSimState] = {}

    def ensure_unit(self, unit_id: str, lat: float, lon: float) -> UnitSimState:
        if unit_id not in self.units:
            self.units[unit_id] = UnitSimState(unit_id=unit_id, lat=lat, lon=lon)
        return self.units[unit_id]

    def set_manual_position(self, unit_id: str, lat: float, lon: float, speed_kmh: float = 0.0) -> UnitSimState:
        state = self.ensure_unit(unit_id, lat, lon)
        state.lat = lat
        state.lon = lon
        state.speed_kmh = speed_kmh
        state.auto_drive = False
        return state

    def set_auto_drive(self, unit_id: str, enabled: bool) -> None:
        if unit_id in self.units:
            self.units[unit_id].auto_drive = enabled

    def inject_straggler(self, unit_id: str) -> None:
        if unit_id in self.units:
            self.units[unit_id].straggler_injected = True
            self.units[unit_id].speed_kmh = 5.0

    def clear_straggler(self, unit_id: str) -> None:
        if unit_id in self.units:
            self.units[unit_id].straggler_injected = False
            self.units[unit_id].speed_kmh = 38.0

    def step_unit_along_route(
        self,
        unit_id: str,
        route_coords: list[list[float]],  # [[lon, lat], ...]
        dest_lat: float,
        dest_lon: float,
        dt_seconds: float,
        congestion_factor: float = 1.0,
        profile: str = "car",
    ) -> Optional[tuple[float, float, float]]:
        """
        Advance unit along route coordinates by `dt_seconds`.
        Returns `(new_lat, new_lon, effective_speed_kmh)` or None if paused/arrived.
        """
        state = self.units.get(unit_id)
        if not state or not state.auto_drive or not route_coords:
            return None

        dist_to_dest = haversine_m(state.lat, state.lon, dest_lat, dest_lon)
        if dist_to_dest <= 25.0:
            # Hold inside the 50m arrival geofence awaiting biometric nonce
            state.speed_kmh = 0.0
            return state.lat, state.lon, 0.0

        if state.straggler_injected:
            eff_speed_kmh = 4.5
        elif profile == "foot":
            eff_speed_kmh = 5.2
        else:
            eff_speed_kmh = max(10.0, 42.0 / max(1.0, congestion_factor))

        step_dist_m = (eff_speed_kmh * 1000.0 / 3600.0) * dt_seconds
        remaining_step = step_dist_m

        cur_lat, cur_lon = state.lat, state.lon
        idx = min(state.route_index, len(route_coords) - 1)

        while remaining_step > 0 and idx < len(route_coords):
            tgt_lon, tgt_lat = route_coords[idx]
            seg_m = haversine_m(cur_lat, cur_lon, tgt_lat, tgt_lon)
            if seg_m <= 1.0:
                idx += 1
                continue
            if remaining_step >= seg_m:
                cur_lat, cur_lon = tgt_lat, tgt_lon
                remaining_step -= seg_m
                idx += 1
            else:
                frac = remaining_step / seg_m
                cur_lat = cur_lat + (tgt_lat - cur_lat) * frac
                cur_lon = cur_lon + (tgt_lon - cur_lon) * frac
                remaining_step = 0.0

        state.lat = round(cur_lat, 6)
        state.lon = round(cur_lon, 6)
        state.route_index = idx
        state.speed_kmh = round(eff_speed_kmh, 1)
        return state.lat, state.lon, state.speed_kmh
