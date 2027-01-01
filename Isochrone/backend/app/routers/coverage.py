from typing import Optional

from fastapi import APIRouter, Depends, HTTPException

from ..auth import can_view_zone, get_current_unit, is_city_wide_viewer, require_admin, require_supervisor_or_admin
from ..dependencies import get_runtime
from ..runtime import TacticalRuntime
from ..schemas import CoverageSnapshotOut, ReserveAssignIn

router = APIRouter(prefix="/api/v1", tags=["Coverage & Beats"])


@router.get("/beats", summary="List seeded patrol beats (scoped by supervisor zone)")
async def list_beats(
    zone_id: Optional[str] = None,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(get_current_unit),
):
    effective_zone = zone_id
    if current_unit is not None and not is_city_wide_viewer(current_unit):
        if zone_id and not can_view_zone(current_unit, zone_id):
            raise HTTPException(status_code=403, detail="Forbidden: cannot access another zone's beats")
        effective_zone = str(current_unit["zone_id"])
    beats = await runtime.repo.list_beats(zone_id=effective_zone)
    return {"beats": beats}


@router.get("/coverage", response_model=CoverageSnapshotOut, summary="Compute live beat Coverage Vacuum & reserve recommendations")
async def get_coverage(
    zone_id: Optional[str] = None,
    include_recommendations: bool = True,
    runtime: TacticalRuntime = Depends(get_runtime),
    current_unit: Optional[dict] = Depends(require_supervisor_or_admin),
):
    effective_zone = zone_id
    if current_unit is not None and not is_city_wide_viewer(current_unit):
        if zone_id and not can_view_zone(current_unit, zone_id):
            raise HTTPException(status_code=403, detail="Forbidden: cannot access another zone's coverage")
        effective_zone = str(current_unit["zone_id"])
    return await runtime.build_coverage_snapshot(
        zone_filter=effective_zone,
        include_recommendations=include_recommendations,
    )


@router.post("/coverage/beats/{beat_id}/assign-reserve", summary="Shift a reserve/surplus unit to cover an unpatrolled beat")
async def assign_reserve_to_beat(
    beat_id: str,
    body: ReserveAssignIn,
    runtime: TacticalRuntime = Depends(get_runtime),
    admin: Optional[dict] = Depends(require_admin),
):
    beats = await runtime.repo.list_beats()
    beat = next((b for b in beats if b["id"] == beat_id), None)
    if not beat:
        raise HTTPException(status_code=404, detail="Beat not found")

    unit = await runtime.repo.get_unit(body.unit_id)
    if not unit:
        raise HTTPException(status_code=404, detail="Unit not found")
    if str(unit.get("rank", "")).upper() == "ADMIN":
        raise HTTPException(status_code=400, detail="Admin headquarters node cannot be assigned to patrol cover")

    active_map = await runtime.repo.list_active_op_unit_map()
    if body.unit_id in active_map:
        raise HTTPException(status_code=409, detail="Unit is currently assigned to an active convergence operation")

    record = await runtime.repo.assign_reserve_to_beat(
        beat_id,
        body.unit_id,
        operation_id=body.operation_id,
        assigned_by=admin["unit_id"] if admin else "ADMIN",
    )
    snap = await runtime.broadcast_coverage_update(op_id=body.operation_id, highlight_new=False)
    return {"assignment": record, "coverage": snap.model_dump(mode="json")}


@router.post("/coverage/beats/{beat_id}/release-cover", summary="Release temporary reserve cover from a beat")
async def release_beat_cover(
    beat_id: str,
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    released = await runtime.repo.release_beat_cover(beat_id)
    snap = await runtime.broadcast_coverage_update(highlight_new=False)
    return {"released": released, "coverage": snap.model_dump(mode="json")}


@router.get("/dashboard/overview", summary="Aggregated Control Room dashboard KPIs, ongoing ops & tasks queue")
async def get_dashboard_overview(
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    return await runtime.build_dashboard_overview()
