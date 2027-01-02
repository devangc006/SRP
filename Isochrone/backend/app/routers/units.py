from datetime import datetime, timezone
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from ..auth import (
    assert_unit_access,
    can_view_zone,
    get_current_unit,
    is_city_wide_viewer,
    is_supervisor_unit,
)
from ..config import get_settings
from ..dependencies import get_runtime
from ..runtime import TacticalRuntime
from ..schemas import DutyStatusUpdateIn, TelemetryIn, UnitRegisterKeyIn
from ..visibility_filter import filter_peers_for_officer

router = APIRouter(prefix="/api/v1", tags=["Units & Telemetry"])


class FcmTokenIn(BaseModel):
    fcm_token: str = Field(..., min_length=10, max_length=4096)


@router.get("/zones", summary="List Kochi Police jurisdiction zones")
async def list_zones(runtime: TacticalRuntime = Depends(get_runtime)):
    return {"zones": await runtime.repo.list_zones()}


@router.get("/units", summary="List Kochi units with latest positions (scoped by role/zone)")
async def list_units(
    zone_id: Optional[str] = None,
    station_id: Optional[str] = None,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    effective_zone = zone_id
    if current_unit is not None:
        if is_city_wide_viewer(current_unit):
            effective_zone = zone_id
        elif is_supervisor_unit(current_unit):
            if zone_id and not can_view_zone(current_unit, zone_id):
                raise HTTPException(status_code=403, detail="Forbidden: cannot access another zone's units")
            effective_zone = str(current_unit["zone_id"])
        else:
            # Field officers only see themselves via /units
            self_unit = await runtime.repo.get_unit(current_unit["unit_id"])
            return {"units": [self_unit] if self_unit else []}

    units = await runtime.repo.list_units_with_positions(zone_id=effective_zone)
    if station_id:
        units = [u for u in units if str(u.get("station_id")) == station_id]
    return {"units": units}


@router.patch("/units/{unit_id}/duty-status", summary="Update unit patrol/reserve/off-duty status")
async def update_duty_status(
    unit_id: str,
    body: DutyStatusUpdateIn,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    target = await runtime.repo.get_unit(unit_id)
    if not target:
        raise HTTPException(status_code=404, detail="Unit not found")
    if current_unit is not None:
        allowed = (
            is_city_wide_viewer(current_unit)
            or current_unit["unit_id"] == unit_id
            or (is_supervisor_unit(current_unit) and str(current_unit["zone_id"]) == str(target["zone_id"]))
        )
        if not allowed:
            raise HTTPException(status_code=403, detail="Forbidden: cannot update this unit's duty status")

    active_op = await runtime.repo.get_active_operation_for_unit(unit_id)
    if active_op and body.duty_status.value != "ON_OPERATION":
        raise HTTPException(
            status_code=409,
            detail="Unit is assigned to an active operation. Complete/cancel the operation before changing duty status.",
        )

    await runtime.repo.update_unit_duty_status(unit_id, body.duty_status.value)
    await runtime.broadcast_coverage_update(highlight_new=False)
    await runtime.ws_manager.broadcast(
        f"zone:{target['zone_id']}",
        "unit_duty_updated",
        {"unit_id": unit_id, "duty_status": body.duty_status.value, "zone_id": target["zone_id"]},
    )
    return {"unit_id": unit_id, "duty_status": body.duty_status.value}


@router.post("/units/telemetry", summary="Ingest unit GPS telemetry frame (5-10s cadence)")
async def post_telemetry(
    body: TelemetryIn,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    assert_unit_access(current_unit, body.unit_id)
    unit = await runtime.repo.get_unit(body.unit_id)
    if not unit:
        raise HTTPException(status_code=404, detail="Unknown unit_id")
    return await runtime.ingest_telemetry(body)


@router.post("/units/{unit_id}/register-key", summary="Register ECC P-256 public key (SPKI PEM) for unit")
async def register_unit_key(
    unit_id: str,
    body: UnitRegisterKeyIn,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    assert_unit_access(current_unit, unit_id)
    if "BEGIN PUBLIC KEY" not in body.public_key_pem:
        raise HTTPException(status_code=400, detail="Expected PEM-encoded SubjectPublicKeyInfo public key")
    updated = await runtime.repo.register_unit_key(unit_id, body.public_key_pem)
    if not updated:
        raise HTTPException(status_code=404, detail="Unit not found")
    return {"unit_id": unit_id, "registered": True}


@router.post("/units/{unit_id}/fcm-token", summary="Register device FCM token for dispatch push alerts")
async def register_unit_fcm_token(
    unit_id: str,
    body: FcmTokenIn,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    assert_unit_access(current_unit, unit_id)
    updated = await runtime.repo.set_unit_fcm_token(unit_id, body.fcm_token.strip())
    if not updated:
        raise HTTPException(status_code=404, detail="Unit not found")
    return {"unit_id": unit_id, "fcm_registered": True}


@router.get("/units/{unit_id}/tactical-view", summary="Minimal Officer tactical payload with server-filtered peers")
async def get_officer_tactical_view(
    unit_id: str,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    assert_unit_access(current_unit, unit_id)
    unit = await runtime.repo.get_unit(unit_id)
    if not unit:
        raise HTTPException(status_code=404, detail="Unit not found")

    op_id = await runtime.repo.get_active_operation_for_unit(unit_id)
    if not op_id:
        return {
            "unit": unit,
            "active_operation": None,
            "peers": filter_peers_for_officer(unit_id, unit["zone_id"], False, []),
        }

    op_state = await runtime.build_operation_state(op_id)
    if not op_state:
        return {"unit": unit, "active_operation": None, "peers": []}

    self_snap = next((u for u in op_state.units if u.unit_id == unit_id), None)
    settings = get_settings()
    within_geofence = (
        self_snap is not None
        and self_snap.distance_to_dest_m is not None
        and self_snap.distance_to_dest_m <= settings.arrival_geofence_radius_m
    )

    peers = filter_peers_for_officer(
        viewer_unit_id=unit_id,
        viewer_zone_id=unit["zone_id"],
        viewer_has_active_op=True,
        operation_units=op_state.units,
    )

    sim_state = runtime.simulator.units.get(unit_id)
    return {
        "unit": {
            "unit_id": unit["unit_id"],
            "callsign": unit["callsign"],
            "rank": unit["rank"],
            "station_id": unit["station_id"],
            "zone_id": unit["zone_id"],
            "profile_type": unit["profile_type"],
            "lat": self_snap.lat if self_snap else unit.get("lat"),
            "lon": self_snap.lon if self_snap else unit.get("lon"),
            "speed_kmh": self_snap.speed_kmh if self_snap else 0.0,
            "state": self_snap.state.value if self_snap and self_snap.state else "ASSIGNED",
            "eta_s": self_snap.eta_s if self_snap else None,
            "inside_isochrone": self_snap.inside_isochrone if self_snap else False,
            "within_arrival_geofence": within_geofence,
            "distance_to_dest_m": self_snap.distance_to_dest_m if self_snap else None,
            "is_straggler": self_snap.is_straggler if self_snap else False,
            "route_geojson": self_snap.route_geojson if self_snap else None,
            "reroute_suggestion": (
                self_snap.reroute_suggestion.model_dump() if self_snap and self_snap.reroute_suggestion else None
            ),
            "auto_drive": sim_state.auto_drive if sim_state else True,
        },
        "active_operation": {
            "id": op_state.id,
            "title": op_state.title,
            "dest_lat": op_state.dest_lat,
            "dest_lon": op_state.dest_lon,
            "deadline": op_state.deadline.isoformat(),
            "remaining_s": op_state.remaining_s,
            "geofence_radius_m": settings.arrival_geofence_radius_m,
            "isochrone_geojson": op_state.isochrone_geojson,
        },
        "peers": [p.model_dump() for p in peers],
        "server_ts": datetime.now(timezone.utc).isoformat(),
    }
