from typing import Optional

from fastapi import APIRouter, Depends, HTTPException

from ..auth import require_admin
from ..dependencies import get_runtime
from ..runtime import TacticalRuntime
from ..schemas import CorridorCongestionIn, TrafficModeUpdate

router = APIRouter(prefix="/api/v1/traffic", tags=["Traffic & Corridor Multipliers"])


@router.get("", summary="Get current traffic mode (LIVE_HERE vs SIMULATED) and Kochi corridor speeds")
async def get_traffic(runtime: TacticalRuntime = Depends(get_runtime)):
    return runtime.traffic_poller.snapshot()


@router.post("/mode", summary="Switch traffic mode or Kochi synthetic preset")
async def set_traffic_mode(
    body: TrafficModeUpdate,
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    runtime.traffic_poller.set_mode(body.mode.value, body.preset)
    await runtime.traffic_poller.poll()
    for op in await runtime.repo.list_operations(active_only=True):
        await runtime.recompute_operation(op["id"])
        state = await runtime.build_operation_state(op["id"])
        if state:
            await runtime.ws_manager.broadcast(f"op:{op['id']}", "operation_updated", state.model_dump(mode="json"))
    return runtime.traffic_poller.snapshot()


@router.post("/corridor", summary="Inject corridor congestion factor (e.g. Goshree / Venduruthy bridge)")
async def set_corridor_congestion(
    body: CorridorCongestionIn,
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    try:
        corridor = runtime.traffic_poller.set_corridor_override(body.corridor_id, body.congestion_factor)
    except ValueError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc

    for op in await runtime.repo.list_operations(active_only=True):
        await runtime.recompute_operation(op["id"])
        state = await runtime.build_operation_state(op["id"])
        if state:
            await runtime.ws_manager.broadcast(f"op:{op['id']}", "operation_updated", state.model_dump(mode="json"))
    return {"updated": corridor.corridor_id, "snapshot": runtime.traffic_poller.snapshot()}


@router.post("/reset", summary="Clear manual corridor congestion overrides")
async def reset_traffic(
    runtime: TacticalRuntime = Depends(get_runtime),
    _admin: Optional[dict] = Depends(require_admin),
):
    runtime.traffic_poller.clear_overrides()
    for op in await runtime.repo.list_operations(active_only=True):
        await runtime.recompute_operation(op["id"])
        state = await runtime.build_operation_state(op["id"])
        if state:
            await runtime.ws_manager.broadcast(f"op:{op['id']}", "operation_updated", state.model_dump(mode="json"))
    return runtime.traffic_poller.snapshot()
