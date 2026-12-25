from typing import Optional

from .schemas import PeerSnapshotOut, UnitSnapshotOut

SUPERVISORY_RANKS = {"SI", "CI", "ACP", "DCP", "ADMIN", "Admin"}

# ~75 meters quantization step at Kochi latitude (~10 deg N):
# 0.00068 deg * 111,320 m/deg ~= 75.7 m
QUANTIZE_STEP_DEG = 0.00068


def quantize_coord(value: Optional[float], step: float = QUANTIZE_STEP_DEG) -> Optional[float]:
    """Snap coordinate to a ~75m tactical grid for field-level peer privacy."""
    if value is None:
        return None
    return round(round(value / step) * step, 5)


def filter_units_for_supervisor(
    viewer_rank: str,
    viewer_zone_id: Optional[str],
    units: list[UnitSnapshotOut],
) -> list[UnitSnapshotOut]:
    """
    Supervisory visibility filter:
    - ACP / DCP / Admin: see exact positions, ETAs, states across all Kochi zones.
    - SI / CI: see exact positions, ETAs, states for units within their jurisdiction zone
      (or participating in the operation).
    """
    rank_up = viewer_rank.upper()
    if rank_up in {"ACP", "DCP", "ADMIN"} or not viewer_zone_id:
        return units
    if rank_up in {"SI", "CI"}:
        return [u for u in units if u.zone_id == viewer_zone_id or u.state is not None]
    return []


def filter_peers_for_officer(
    viewer_unit_id: str,
    viewer_zone_id: str,
    viewer_has_active_op: bool,
    operation_units: list[UnitSnapshotOut],
) -> list[PeerSnapshotOut]:
    """
    Strict server-side peer scoping for field officers (CPO, SCPO, ASI):
    - Zero visibility outside an active operation.
    - Only peers in the same active operation (or same zone within that operation).
    - Coordinates quantized to ~75m grid.
    - Zero historical telemetry, zero ETA/speed analytics, zero peer route polylines.
    """
    if not viewer_has_active_op:
        return []

    peers: list[PeerSnapshotOut] = []
    for unit in operation_units:
        if unit.unit_id == viewer_unit_id:
            continue
        if unit.state is None:
            continue
        # Must belong to the active operation (already scoped) and optionally same zone/op
        _ = viewer_zone_id  # same active operation grants tactical peer awareness
        peers.append(
            PeerSnapshotOut(
                unit_id=unit.unit_id,
                callsign=unit.callsign,
                rank=unit.rank,
                zone_id=unit.zone_id,
                status=unit.state.value,
                approx_lat=quantize_coord(unit.lat),
                approx_lon=quantize_coord(unit.lon),
                is_straggler=unit.is_straggler,
                is_offline=unit.is_offline,
            )
        )
    return peers
