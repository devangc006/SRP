from datetime import datetime, timezone
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, Query

from ..auth import assert_unit_access, get_current_unit, is_admin_unit, require_admin
from ..config import get_settings
from ..dependencies import get_runtime
from ..runtime import TacticalRuntime
from ..schemas import (
    ArrivalChallengeOut,
    ArrivalVerifyIn,
    MockTeeSignIn,
    MockTeeSignOut,
    OperationCreate,
    OperationRelocate,
    OperationStateOut,
    OperationStatusUpdateIn,
    UnitState,
)
from ..visibility_filter import filter_units_for_supervisor

router = APIRouter(prefix="/api/v1/operations", tags=["Operations & Convergence"])


@router.get("", summary="List operations")
async def list_operations(
    active_only: bool = False,
    runtime: TacticalRuntime = Depends(get_runtime),
):
    ops = await runtime.repo.list_operations(active_only=active_only)
    return {"operations": ops}


@router.post("", response_model=OperationStateOut, summary="Create convergence operation & compute dynamic isochrone")
async def create_operation(
    body: OperationCreate,
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    return await runtime.create_operation(
        title=body.title,
        dest_lat=body.dest_lat,
        dest_lon=body.dest_lon,
        deadline_minutes=body.deadline_minutes,
        unit_ids=body.unit_ids,
        routing_profile=body.routing_profile.value,
    )


@router.get("/{op_id}", response_model=OperationStateOut, summary="Get operation convergence state")
async def get_operation(
    op_id: str,
    viewer_rank: str = Query("Admin", description="Viewer rank for chain-of-command filtering"),
    viewer_zone_id: Optional[str] = Query(None, description="Viewer jurisdiction zone ID"),
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    state = await runtime.build_operation_state(op_id)
    if not state:
        raise HTTPException(status_code=404, detail="Operation not found")
    # Never let authenticated non-Admin officers spoof viewer_rank=Admin.
    effective_rank = viewer_rank
    effective_zone = viewer_zone_id
    if current_unit is not None and not is_admin_unit(current_unit):
        effective_rank = str(current_unit["rank"])
        effective_zone = str(current_unit["zone_id"])
    state.units = filter_units_for_supervisor(effective_rank, effective_zone, state.units)
    return state


@router.patch("/{op_id}/status", summary="Update operation status (ACTIVE/PAUSED/COMPLETED/CANCELLED)")
async def update_operation_status(
    op_id: str,
    body: OperationStatusUpdateIn,
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    updated = await runtime.update_operation_status(op_id, body.status)
    if not updated:
        raise HTTPException(status_code=404, detail="Operation not found")
    return {"id": op_id, "status": updated["status"]}


@router.put("/{op_id}/relocate", response_model=OperationStateOut, summary="Relocate rendezvous destination or deadline")
async def relocate_operation(
    op_id: str,
    body: OperationRelocate,
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    state = await runtime.relocate_operation(
        op_id,
        dest_lat=body.dest_lat,
        dest_lon=body.dest_lon,
        deadline_minutes=body.deadline_minutes,
        unit_ids=body.unit_ids,
    )
    if not state:
        raise HTTPException(status_code=404, detail="Operation not found")
    return state


@router.post("/{op_id}/recalculate", response_model=OperationStateOut, summary="Force live recalculation of isochrone and ETAs")
async def recalculate_operation(
    op_id: str,
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    op = await runtime.repo.get_operation(op_id)
    if not op:
        raise HTTPException(status_code=404, detail="Operation not found")
    await runtime.recompute_operation(op_id)
    state = await runtime.build_operation_state(op_id)
    assert state is not None
    await runtime.ws_manager.broadcast(f"op:{op_id}", "operation_updated", state.model_dump(mode="json"))
    return state


@router.post("/{op_id}/units/{unit_id}/acknowledge", summary="Officer acknowledges assignment (ASSIGNED -> ACKNOWLEDGED)")
async def acknowledge_unit(
    op_id: str,
    unit_id: str,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    assert_unit_access(current_unit, unit_id)
    op_units = await runtime.repo.get_operation_units(op_id)
    ou = next((x for x in op_units if x["unit_id"] == unit_id), None)
    if not ou:
        raise HTTPException(status_code=404, detail="Unit not assigned to this operation")

    new_state = runtime.state_machine.transition_on_acknowledge(UnitState(ou["state"]))
    await runtime.repo.upsert_operation_unit_state(
        op_id,
        unit_id,
        state=new_state.value,
        acknowledged_at=datetime.now(timezone.utc),
    )
    await runtime.ws_manager.broadcast(
        f"op:{op_id}", "unit_acknowledged", {"operation_id": op_id, "unit_id": unit_id, "state": new_state.value}
    )
    return {"operation_id": op_id, "unit_id": unit_id, "state": new_state.value}


@router.post("/{op_id}/units/{unit_id}/accept-reroute", summary="Accept hysteresis-validated reroute suggestion")
async def accept_reroute(
    op_id: str,
    unit_id: str,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    assert_unit_access(current_unit, unit_id)
    op_units = await runtime.repo.get_operation_units(op_id)
    ou = next((x for x in op_units if x["unit_id"] == unit_id), None)
    if not ou:
        raise HTTPException(status_code=404, detail="Unit not assigned to this operation")
    if not ou.get("suggested_route_geojson"):
        raise HTTPException(status_code=400, detail="No active reroute suggestion for this unit")

    await runtime.repo.upsert_operation_unit_state(
        op_id,
        unit_id,
        route_geojson=ou["suggested_route_geojson"],
        eta_s=ou.get("suggested_eta_s") or ou.get("eta_s"),
        suggested_route_geojson=None,
        suggested_eta_s=None,
        deviation_count=0,
    )
    sim_u = runtime.simulator.units.get(unit_id)
    if sim_u:
        sim_u.route_index = 0
    await runtime.ws_manager.broadcast(
        f"op:{op_id}", "reroute_accepted", {"operation_id": op_id, "unit_id": unit_id}
    )
    return {"operation_id": op_id, "unit_id": unit_id, "reroute_accepted": True}


@router.post("/{op_id}/units/{unit_id}/arrival-challenge", response_model=ArrivalChallengeOut, summary="Issue single-use arrival nonce")
async def request_arrival_challenge(
    op_id: str,
    unit_id: str,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    assert_unit_access(current_unit, unit_id)
    op = await runtime.repo.get_operation(op_id)
    if not op:
        raise HTTPException(status_code=404, detail="Operation not found")
    op_units = await runtime.repo.get_operation_units(op_id)
    ou = next((x for x in op_units if x["unit_id"] == unit_id), None)
    if not ou or ou.get("lat") is None or ou.get("lon") is None:
        raise HTTPException(status_code=404, detail="Assigned unit position unavailable")

    settings = get_settings()
    _, within_geofence, dist_m = await runtime.repo.check_unit_spatial_status(
        op, float(ou["lat"]), float(ou["lon"]), geofence_radius_m=settings.arrival_geofence_radius_m
    )
    challenge = runtime.state_machine.issue_arrival_nonce(op_id, unit_id)
    return ArrivalChallengeOut(
        nonce=challenge.nonce,
        operation_id=op_id,
        unit_id=unit_id,
        expires_at=challenge.expires_at,
        geofence_radius_m=settings.arrival_geofence_radius_m,
        within_geofence=within_geofence,
        distance_to_dest_m=dist_m,
    )


@router.post("/{op_id}/units/{unit_id}/mock-tee-sign", response_model=MockTeeSignOut, summary="Mock TEE ECDSA P-256 signer for web testing")
async def mock_tee_sign(
    op_id: str,
    unit_id: str,
    body: MockTeeSignIn,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    assert_unit_access(current_unit, unit_id)
    sig_b64, pub_pem = runtime.state_machine.mock_tee.sign_nonce(unit_id, body.nonce)
    await runtime.repo.register_unit_key(unit_id, pub_pem)
    return MockTeeSignOut(nonce=body.nonce, signature_b64=sig_b64, public_key_pem=pub_pem)


@router.post("/{op_id}/units/{unit_id}/arrive", summary="Verify 50m geofence + ECC P-256 nonce signature to confirm arrival")
async def verify_arrival(
    op_id: str,
    unit_id: str,
    body: ArrivalVerifyIn,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    assert_unit_access(current_unit, unit_id)
    op = await runtime.repo.get_operation(op_id)
    if not op:
        raise HTTPException(status_code=404, detail="Operation not found")
    op_units = await runtime.repo.get_operation_units(op_id)
    ou = next((x for x in op_units if x["unit_id"] == unit_id), None)
    if not ou or ou.get("lat") is None or ou.get("lon") is None:
        raise HTTPException(status_code=404, detail="Assigned unit not found")

    settings = get_settings()
    _, within_geofence, dist_m = await runtime.repo.check_unit_spatial_status(
        op, float(ou["lat"]), float(ou["lon"]), geofence_radius_m=settings.arrival_geofence_radius_m
    )

    ok, reason = runtime.state_machine.verify_arrival(
        operation_id=op_id,
        unit_id=unit_id,
        nonce=body.nonce,
        signature_b64=body.signature_b64,
        public_key_pem=ou.get("public_key_pem"),
        within_geofence=within_geofence,
    )
    if not ok:
        raise HTTPException(status_code=403, detail=f"{reason} (distance={dist_m:.1f}m)")

    arrived_at = datetime.now(timezone.utc)
    await runtime.repo.upsert_operation_unit_state(
        op_id,
        unit_id,
        state=UnitState.ARRIVED.value,
        arrived_at=arrived_at,
        eta_s=0.0,
        is_straggler=False,
        inside_isochrone=True,
        distance_to_dest_m=dist_m,
    )
    await runtime.ws_manager.broadcast(
        f"op:{op_id}",
        "unit_arrived",
        {"operation_id": op_id, "unit_id": unit_id, "arrived_at": arrived_at.isoformat(), "distance_m": dist_m},
    )
    return {"operation_id": op_id, "unit_id": unit_id, "state": UnitState.ARRIVED.value, "arrived_at": arrived_at}
