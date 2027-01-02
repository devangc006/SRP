import asyncio
from collections import defaultdict
from datetime import datetime, timezone
from typing import Any, Optional

from fastapi import WebSocket


class WsManager:
    """
    In-memory FastAPI pub/sub WebSocket manager supporting topic subscriptions:
    - `op:{operation_id}` for command dashboard & operation subscribers
    - `zone:{zone_id}` for zone supervisors
    - `unit:{unit_id}` for individual officer clients (with live connected unit tracking)
    """

    def __init__(self) -> None:
        self._topics: dict[str, set[WebSocket]] = defaultdict(set)
        self._unit_sockets: dict[str, set[WebSocket]] = defaultdict(set)

    async def connect(self, websocket: WebSocket, topic: str, unit_id: Optional[str] = None) -> None:
        await websocket.accept()
        self._topics[topic].add(websocket)
        if unit_id:
            self._unit_sockets[unit_id].add(websocket)

    def disconnect(self, websocket: WebSocket, topic: str, unit_id: Optional[str] = None) -> None:
        self._topics[topic].discard(websocket)
        if not self._topics[topic]:
            self._topics.pop(topic, None)
        if unit_id:
            self._unit_sockets[unit_id].discard(websocket)
            if not self._unit_sockets[unit_id]:
                self._unit_sockets.pop(unit_id, None)

    def connected_unit_count(self) -> int:
        """Count distinct units currently maintaining an active WebSocket connection."""
        return len(self._unit_sockets)

    async def broadcast(self, topic: str, event: str, payload: dict[str, Any]) -> None:
        sockets = list(self._topics.get(topic, ()))
        if not sockets:
            return
        message = {
            "version": "1.0",
            "event": event,
            "topic": topic,
            "ts": datetime.now(timezone.utc).isoformat(),
            "payload": payload,
        }
        results = await asyncio.gather(
            *(ws.send_json(message) for ws in sockets),
            return_exceptions=True,
        )
        stale = [ws for ws, res in zip(sockets, results) if isinstance(res, Exception)]
        if not stale:
            return
        topic_set = self._topics.get(topic)
        for ws in stale:
            if topic_set is not None:
                topic_set.discard(ws)
            for uid, u_sockets in list(self._unit_sockets.items()):
                u_sockets.discard(ws)
                if not u_sockets:
                    self._unit_sockets.pop(uid, None)
        if topic_set is not None and not topic_set:
            self._topics.pop(topic, None)
