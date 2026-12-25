from app.schemas import UnitSnapshotOut, UnitState
from app.visibility_filter import (
    QUANTIZE_STEP_DEG,
    filter_peers_for_officer,
    filter_units_for_supervisor,
    quantize_coord,
)


def _sample_units() -> list[UnitSnapshotOut]:
    return [
        UnitSnapshotOut(
            unit_id="unit-fk-01",
            callsign="KCH-FK-01",
            rank="ASI",
            station_id="STN-FORT-KOCHI",
            zone_id="ZONE-WEST",
            profile_type="car",
            lat=9.96581,
            lon=76.24213,
            speed_kmh=42.5,
            state=UnitState.EN_ROUTE,
            eta_s=310.0,
        ),
        UnitSnapshotOut(
            unit_id="unit-mt-02",
            callsign="KCH-MT-02",
            rank="CPO",
            station_id="STN-MATTANCHERRY",
            zone_id="ZONE-WEST",
            profile_type="car",
            lat=9.95854,
            lon=76.25627,
            speed_kmh=38.0,
            state=UnitState.INSIDE_ISOCHRONE,
            eta_s=140.0,
        ),
        UnitSnapshotOut(
            unit_id="unit-vt-09",
            callsign="KCH-VT-09",
            rank="CI",
            station_id="STN-VYTTILA",
            zone_id="ZONE-EAST",
            profile_type="car",
            lat=9.96721,
            lon=76.31861,
            speed_kmh=51.0,
            state=UnitState.EN_ROUTE,
            eta_s=480.0,
        ),
    ]


def test_field_officer_zero_visibility_outside_active_operation():
    peers = filter_peers_for_officer(
        viewer_unit_id="unit-fk-01",
        viewer_zone_id="ZONE-WEST",
        viewer_has_active_op=False,
        operation_units=_sample_units(),
    )
    assert peers == []


def test_field_officer_peer_quantization_and_no_analytics():
    units = _sample_units()
    peers = filter_peers_for_officer(
        viewer_unit_id="unit-fk-01",
        viewer_zone_id="ZONE-WEST",
        viewer_has_active_op=True,
        operation_units=units,
    )
    # Self is excluded
    assert all(p.unit_id != "unit-fk-01" for p in peers)
    assert len(peers) == 2

    mt = next(p for p in peers if p.unit_id == "unit-mt-02")
    assert mt.approx_lat == quantize_coord(9.95854)
    assert mt.approx_lon == quantize_coord(76.25627)
    # Quantized coordinates must stay within ~75m step of exact position
    assert abs(mt.approx_lat - 9.95854) <= QUANTIZE_STEP_DEG
    assert abs(mt.approx_lon - 76.25627) <= QUANTIZE_STEP_DEG

    # PeerSnapshotOut intentionally omits speed, ETA, and route_geojson
    dumped = mt.model_dump()
    assert "speed_kmh" not in dumped
    assert "eta_s" not in dumped
    assert "route_geojson" not in dumped


def test_supervisory_visibility_exact_coordinates():
    units = _sample_units()
    admin_view = filter_units_for_supervisor("Admin", None, units)
    assert len(admin_view) == 3
    assert admin_view[1].lat == 9.95854
    assert admin_view[1].eta_s == 140.0
