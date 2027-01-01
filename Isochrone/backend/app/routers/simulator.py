from typing import Optional

from fastapi import APIRouter, Depends, HTTPException

from ..auth import require_admin
from ..dependencies import get_runtime
from ..runtime import TacticalRuntime
from ..schemas import SimulatorControlIn, TelemetryIn

router = APIRouter(prefix="/api/v1/simulator", tags=["Fleet Simulator"])


@router.get("", summary="Get simulator status")
async def get_simulator_status(
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    return {
        "running": runtime.simulator.running,
        "units": {
            uid: {
                "lat": st.lat,
                "lon": st.lon,
                "speed_kmh": st.speed_kmh,
                "auto_drive": st.auto_drive,
                "straggler_injected": st.straggler_injected,
            }
            for uid, st in runtime.simulator.units.items()
        },
    }


@router.post("/control", summary="Control multi-unit simulator (start, stop, move_unit, inject_straggler)")
async def control_simulator(
    body: SimulatorControlIn,
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    action = body.action.lower()
    if action == "start":
        await runtime.bootstrap_simulator_positions()
        runtime.simulator.running = True
        return {"running": True}

    if action == "stop":
        runtime.simulator.running = False
        return {"running": False}

    if action == "move_unit":
        if not body.unit_id or body.lat is None or body.lon is None:
            raise HTTPException(status_code=400, detail="unit_id, lat, and lon required for move_unit")
        runtime.simulator.set_manual_position(body.unit_id, body.lat, body.lon, body.speed_kmh or 25.0)
        res = await runtime.ingest_telemetry(
            TelemetryIn(
                unit_id=body.unit_id,
                lat=body.lat,
                lon=body.lon,
                speed_kmh=body.speed_kmh or 25.0,
                source="MANUAL_OVERRIDE",
                siren_active=True,
            )
        )
        return {"moved": res}

    if action == "set_auto_drive":
        if not body.unit_id:
            raise HTTPException(status_code=400, detail="unit_id required")
        enabled = bool(body.speed_kmh is None or body.speed_kmh > 0)
        runtime.simulator.set_auto_drive(body.unit_id, enabled)
        return {"unit_id": body.unit_id, "auto_drive": enabled}

    if action == "inject_straggler":
        if not body.unit_id:
            raise HTTPException(status_code=400, detail="unit_id required")
        await runtime.bootstrap_simulator_positions()
        runtime.simulator.inject_straggler(body.unit_id)
        for op in await runtime.repo.list_operations(active_only=True):
            await runtime.recompute_operation(op["id"])
            state = await runtime.build_operation_state(op["id"])
            if state:
                await runtime.ws_manager.broadcast(f"op:{op['id']}", "operation_updated", state.model_dump(mode="json"))
        return {"unit_id": body.unit_id, "straggler_injected": True}

    if action == "clear_straggler":
        if not body.unit_id:
            raise HTTPException(status_code=400, detail="unit_id required")
        runtime.simulator.clear_straggler(body.unit_id)
        for op in await runtime.repo.list_operations(active_only=True):
            await runtime.recompute_operation(op["id"])
            state = await runtime.build_operation_state(op["id"])
            if state:
                await runtime.ws_manager.broadcast(f"op:{op['id']}", "operation_updated", state.model_dump(mode="json"))
        return {"unit_id": body.unit_id, "straggler_injected": False}

    raise HTTPException(status_code=400, detail=f"Unsupported simulator action: {body.action}")
