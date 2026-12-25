from datetime import datetime, timedelta, timezone
import pytest

from app.eta_engine import EtaEngine
from app.schemas import UnitState
from app.state_machine import ConvergenceStateMachine
from app.traffic_poller import TrafficPoller


def test_traffic_ms_to_kmh_and_siren_factor():
    assert TrafficPoller.ms_to_kmh(10.0) == 36.0
    # Siren reduces effective congestion delay factor
    normal = TrafficPoller.effective_siren_factor(2.5, siren_active=False)
    siren = TrafficPoller.effective_siren_factor(2.5, siren_active=True)
    assert normal == 2.5
    assert siren < normal


def test_straggler_and_offline_flagging():
    now = datetime.now(timezone.utc)
    # ETA (900s) > remaining (600s) -> STRAGGLER
    is_straggler, is_offline = ConvergenceStateMachine.compute_flags(
        UnitState.EN_ROUTE, eta_s=900.0, remaining_s=600.0, last_seen=now - timedelta(seconds=10), now=now
    )
    assert is_straggler is True
    assert is_offline is False

    # Heartbeat age > 60s -> OFFLINE
    is_straggler2, is_offline2 = ConvergenceStateMachine.compute_flags(
        UnitState.EN_ROUTE, eta_s=200.0, remaining_s=600.0, last_seen=now - timedelta(seconds=75), now=now
    )
    assert is_straggler2 is False
    assert is_offline2 is True

    # ARRIVED unit is never flagged STRAGGLER
    is_straggler3, _ = ConvergenceStateMachine.compute_flags(
        UnitState.ARRIVED, eta_s=999.0, remaining_s=100.0, last_seen=now, now=now
    )
    assert is_straggler3 is False


@pytest.mark.asyncio
async def test_reroute_hysteresis_requires_three_fixes_and_savings():
    poller = TrafficPoller()
    engine = EtaEngine(poller)

    assigned_route = {
        "type": "LineString",
        "coordinates": [
            [76.2421, 9.9658],
            [76.2600, 9.9700],
            [76.2815, 9.9742],
        ],
    }
    # Unit deviated ~350m north of route
    off_lat, off_lon = 9.9735, 76.2600

    # Fix 1 & 2: must NOT trigger reroute yet
    d1 = await engine.evaluate_reroute_hysteresis(
        off_lat, off_lon, 9.9742, 76.2815, assigned_route, current_eta_s=1500.0, prev_deviation_count=0
    )
    assert d1.deviation_count == 1
    assert d1.should_suggest_reroute is False

    d2 = await engine.evaluate_reroute_hysteresis(
        off_lat, off_lon, 9.9742, 76.2815, assigned_route, current_eta_s=1500.0, prev_deviation_count=d1.deviation_count
    )
    assert d2.deviation_count == 2
    assert d2.should_suggest_reroute is False

    # Fix 3 with huge ETA savings (> 120s) -> MUST trigger reroute suggestion
    d3 = await engine.evaluate_reroute_hysteresis(
        off_lat, off_lon, 9.9742, 76.2815, assigned_route, current_eta_s=1500.0, prev_deviation_count=d2.deviation_count
    )
    assert d3.deviation_count == 3
    assert d3.should_suggest_reroute is True
    assert d3.time_saved_s is not None and d3.time_saved_s >= 120.0
    assert d3.suggested_route_geojson is not None


def test_tomtom_flow_segment_ingestion_and_fallback(monkeypatch):
    from app.config import get_settings

    monkeypatch.setattr(get_settings(), "tomtom_api_key", "")
    poller = TrafficPoller()
    # Without TOMTOM_API_KEY configured, switching to LIVE_TOMTOM falls back cleanly to SIMULATED
    poller.set_mode("LIVE_TOMTOM")
    assert poller.mode == "SIMULATED"
    assert poller.last_error is not None and "TOMTOM_API_KEY" in poller.last_error

    # Verify TomTom v4 flowSegmentData payload ingestion updates corridor factor
    ok = poller._ingest_tomtom_segment(
        "goshree_bridges",
        {"flowSegmentData": {"currentSpeed": 15, "freeFlowSpeed": 45}},
    )
    assert ok is True
    goshree = poller.corridors["goshree_bridges"]
    assert goshree.current_speed_kmh == 15.0
    assert goshree.free_flow_kmh == 45.0
    assert goshree.congestion_factor == 3.0
    assert goshree.source == "LIVE_TOMTOM_V4"
