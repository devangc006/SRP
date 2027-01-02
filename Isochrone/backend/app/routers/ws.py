from fastapi import APIRouter, WebSocket, WebSocketDisconnect
from fastapi.encoders import jsonable_encoder

from ..auth import is_city_wide_viewer, verify_ws_token
from ..schemas import TelemetryIn

router = APIRouter(tags=["WebSockets"])


@router.websocket("/ws/v1/operations/{op_id}")
async def ws_operation(websocket: WebSocket, op_id: str):
    try:
        await verify_ws_token(websocket, allowed_roles={"ADMIN", "SUPERVISOR"})
    except PermissionError:
        return
    runtime = websocket.app.state.runtime
    topic = f"op:{op_id}"
    await runtime.ws_manager.connect(websocket, topic)
    try:
        state = await runtime.build_operation_state(op_id)
        if state:
            await websocket.send_json(
                {
                    "version": "1.0",
                    "event": "operation_snapshot",
                    "topic": topic,
                    "payload": state.model_dump(mode="json"),
                }
            )
        while True:
            await websocket.receive_text()
    except WebSocketDisconnect:
        runtime.ws_manager.disconnect(websocket, topic)


@router.websocket("/ws/v1/zones/{zone_id}")
async def ws_zone(websocket: WebSocket, zone_id: str):
    try:
        await verify_ws_token(
            websocket,
            allowed_roles={"ADMIN", "SUPERVISOR"},
            expected_zone_id=zone_id,
        )
    except PermissionError:
        return
    runtime = websocket.app.state.runtime
    topic = f"zone:{zone_id}"
    await runtime.ws_manager.connect(websocket, topic)
    try:
        cov = await runtime.build_coverage_snapshot(zone_filter=zone_id, include_recommendations=False)
        units = await runtime.repo.list_units_with_positions(zone_id=zone_id)
        await websocket.send_json(
            {
                "version": "1.0",
                "event": "zone_snapshot",
                "topic": topic,
                "payload": jsonable_encoder({
                    "zone_id": zone_id,
                    "units": units,
                    "coverage": cov.model_dump(mode="json"),
                }),
            }
        )
        while True:
            await websocket.receive_text()
    except WebSocketDisconnect:
        runtime.ws_manager.disconnect(websocket, topic)


@router.websocket("/ws/v1/coverage")
async def ws_coverage(websocket: WebSocket):
    try:
        unit = await verify_ws_token(websocket, allowed_roles={"ADMIN", "SUPERVISOR"})
        if unit is not None and not is_city_wide_viewer(unit):
            await websocket.close(code=1008, reason="City-wide coverage access required")
            return
    except PermissionError:
        return
    runtime = websocket.app.state.runtime
    topic = "coverage"
    await runtime.ws_manager.connect(websocket, topic)
    try:
        cov = await runtime.build_coverage_snapshot(include_recommendations=True)
        await websocket.send_json(
            {
                "version": "1.0",
                "event": "coverage_snapshot",
                "topic": topic,
                "payload": cov.model_dump(mode="json"),
            }
        )
        while True:
            await websocket.receive_text()
    except WebSocketDisconnect:
        runtime.ws_manager.disconnect(websocket, topic)


@router.websocket("/ws/v1/units/{unit_id}")
async def ws_unit(websocket: WebSocket, unit_id: str):
    """
    Officer WebSocket stream.
    Tracks live connected units (`connected_ws_units`) and accepts incoming
    JSON telemetry frames directly over the socket in addition to REST POST.
    """
    try:
        await verify_ws_token(websocket, expected_unit_id=unit_id)
    except PermissionError:
        return
    runtime = websocket.app.state.runtime
    topic = f"unit:{unit_id}"
    await runtime.ws_manager.connect(websocket, topic, unit_id=unit_id)
    try:
        while True:
            data = await websocket.receive_json()
            if data.get("type") == "telemetry" and "lat" in data and "lon" in data:
                await runtime.ingest_telemetry(
                    TelemetryIn(
                        unit_id=unit_id,
                        lat=float(data["lat"]),
                        lon=float(data["lon"]),
                        speed_kmh=float(data.get("speed_kmh", 0.0)),
                        source=str(data.get("source", "WS_CLIENT")),
                        siren_active=bool(data.get("siren_active", True)),
                    )
                )
    except WebSocketDisconnect:
        runtime.ws_manager.disconnect(websocket, topic, unit_id=unit_id)
