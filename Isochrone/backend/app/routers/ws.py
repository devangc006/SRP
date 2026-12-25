from fastapi import APIRouter, WebSocket, WebSocketDisconnect

from ..auth import verify_ws_token
from ..schemas import TelemetryIn

router = APIRouter(tags=["WebSockets"])


@router.websocket("/ws/v1/operations/{op_id}")
async def ws_operation(websocket: WebSocket, op_id: str):
    try:
        await verify_ws_token(websocket, admin_only=True)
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
        await verify_ws_token(websocket, admin_only=True)
    except PermissionError:
        return
    runtime = websocket.app.state.runtime
    topic = f"zone:{zone_id}"
    await runtime.ws_manager.connect(websocket, topic)
    try:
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
