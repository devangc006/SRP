from datetime import datetime, timedelta, timezone
from typing import Any, Optional

from .config import get_settings
from .eta_engine import EtaEngine
from .fcm_notifier import FcmNotifier
from .isochrone_builder import IsochroneBuilder
from .osrm_client import OsrmClient
from .schemas import (
    ConvergenceSummaryOut,
    OperationStateOut,
    RerouteSuggestionOut,
    TelemetryIn,
    UnitSnapshotOut,
    UnitState,
)
from .simulator import FleetSimulator
from .state_machine import ConvergenceStateMachine
from .storage import SpatialRepository
from .traffic_poller import TrafficPoller
from .valhalla_client import ValhallaClient
from .ws_manager import WsManager


class TacticalRuntime:
    """Central runtime wiring all modular Pillar 2 engines and repository."""

    def __init__(self, use_memory_repo: bool = False) -> None:
        self.repo = SpatialRepository(use_memory=use_memory_repo)
        self.traffic_poller = TrafficPoller()
        self.valhalla = ValhallaClient()
        self.osrm = OsrmClient()
        self.isochrone_builder = IsochroneBuilder(self.traffic_poller, self.valhalla, self.osrm)
        self.eta_engine = EtaEngine(self.traffic_poller, self.valhalla, self.osrm)
        self.state_machine = ConvergenceStateMachine()
        self.ws_manager = WsManager()
        self.simulator = FleetSimulator()
        self.fcm_notifier = FcmNotifier()

    async def _notify_units_dispatch(
        self,
        *,
        op_id: str,
        unit_ids: list[str],
        title: str,
        body: str,
        event_type: str = "OPERATION_DISPATCH",
    ) -> None:
        if not unit_ids or not self.fcm_notifier.is_configured():
            return
        all_units = await self.repo.list_units_with_positions()
        wanted = set(unit_ids)
        tokens = [
            str(u["fcm_token"])
            for u in all_units
            if u["unit_id"] in wanted and u.get("fcm_token")
        ]
        if tokens:
            await self.fcm_notifier.send_dispatch_alert(
                tokens=tokens,
                operation_id=op_id,
                title=title,
                body=body,
                event_type=event_type,
            )

    async def bootstrap_simulator_positions(self) -> None:
        units = await self.repo.list_units_with_positions()
        for u in units:
            if u.get("lat") is not None and u.get("lon") is not None:
                self.simulator.ensure_unit(u["unit_id"], float(u["lat"]), float(u["lon"]))

    async def create_operation(
        self,
        title: str,
        dest_lat: float,
        dest_lon: float,
        deadline_minutes: float,
        unit_ids: list[str],
        routing_profile: str = "car",
    ) -> OperationStateOut:
        now = datetime.now(timezone.utc)
        deadline = now + timedelta(minutes=deadline_minutes)
        remaining_s = deadline_minutes * 60.0

        iso_geojson = await self.isochrone_builder.build_isochrone(
            dest_lat, dest_lon, remaining_s, profile=routing_profile, siren_active=True
        )
        if not unit_ids:
            all_units = await self.repo.list_units_with_positions()
            unit_ids = [u["unit_id"] for u in all_units if u["rank"].upper() != "ADMIN"]

        op_id = await self.repo.create_operation(
            title=title,
            dest_lat=dest_lat,
            dest_lon=dest_lon,
            deadline=deadline,
            routing_profile=routing_profile,
            traffic_mode=self.traffic_poller.mode,
            isochrone_geojson=iso_geojson,
            unit_ids=unit_ids,
        )
        await self.recompute_operation(op_id)
        state = await self.build_operation_state(op_id)
        assert state is not None
        await self.ws_manager.broadcast(f"op:{op_id}", "operation_created", state.model_dump(mode="json"))
        await self._notify_units_dispatch(
            op_id=op_id,
            unit_ids=unit_ids,
            title=f"Dispatch: {title}",
            body=f"Report to rendezvous point within {int(deadline_minutes)} min.",
            event_type="OPERATION_CREATED",
        )
        return state

    async def relocate_operation(
        self,
        op_id: str,
        dest_lat: float,
        dest_lon: float,
        deadline_minutes: Optional[float] = None,
        unit_ids: Optional[list[str]] = None,
    ) -> Optional[OperationStateOut]:
        op = await self.repo.get_operation(op_id)
        if not op:
            return None
        now = datetime.now(timezone.utc)
        new_deadline = now + timedelta(minutes=deadline_minutes) if deadline_minutes else op["deadline"]
        remaining_s = max(60.0, (new_deadline - now).total_seconds())
        iso_geojson = await self.isochrone_builder.build_isochrone(
            dest_lat, dest_lon, remaining_s, profile=op["routing_profile"], siren_active=True
        )
        await self.repo.update_operation_destination_and_isochrone(
            op_id,
            dest_lat=dest_lat,
            dest_lon=dest_lon,
            deadline=new_deadline,
            isochrone_geojson=iso_geojson,
            traffic_mode=self.traffic_poller.mode,
            unit_ids=unit_ids,
        )
        # Reset routes/deviation counters on destination move
        op_units = await self.repo.get_operation_units(op_id)
        for ou in op_units:
            if ou["state"] != UnitState.ARRIVED.value:
                await self.repo.upsert_operation_unit_state(
                    op_id,
                    ou["unit_id"],
                    route_geojson=None,
                    suggested_route_geojson=None,
                    suggested_eta_s=None,
                    deviation_count=0,
                )
        await self.recompute_operation(op_id)
        state = await self.build_operation_state(op_id)
        if state:
            await self.ws_manager.broadcast(f"op:{op_id}", "operation_updated", state.model_dump(mode="json"))
            await self._notify_units_dispatch(
                op_id=op_id,
                unit_ids=[ou["unit_id"] for ou in op_units if ou["state"] != UnitState.ARRIVED.value],
                title=f"Target Updated: {op['title']}",
                body="Rendezvous point or deadline has changed. Open tactical map.",
                event_type="OPERATION_RELOCATED",
            )
        return state

    async def recompute_operation(self, op_id: str) -> None:
        """Recompute dynamic isochrone, ETAs, ST_Within status, and straggler/offline flags."""
        op = await self.repo.get_operation(op_id)
        if not op or op["status"] != "ACTIVE":
            return

        settings = get_settings()
        now = datetime.now(timezone.utc)
        remaining_s = max(30.0, (op["deadline"] - now).total_seconds())
        dest_lat, dest_lon = float(op["dest_lat"]), float(op["dest_lon"])

        iso_geojson = await self.isochrone_builder.build_isochrone(
            dest_lat, dest_lon, remaining_s, profile=op["routing_profile"], siren_active=True
        )
        await self.repo.update_operation_destination_and_isochrone(
            op_id, isochrone_geojson=iso_geojson, traffic_mode=self.traffic_poller.mode
        )
        op["isochrone_geojson"] = iso_geojson

        op_units = await self.repo.get_operation_units(op_id)
        for ou in op_units:
            uid = ou["unit_id"]
            lat, lon = ou.get("lat"), ou.get("lon")
            if lat is None or lon is None:
                continue

            cur_state = UnitState(ou["state"])
            inside, _, dist_m = await self.repo.check_unit_spatial_status(
                op, float(lat), float(lon), geofence_radius_m=settings.arrival_geofence_radius_m
            )

            eta_val = ou.get("eta_s")
            route_geojson = ou.get("route_geojson")
            if cur_state != UnitState.ARRIVED:
                sim_u = self.simulator.units.get(uid)
                if sim_u and sim_u.straggler_injected:
                    # Reflect stalled/crawl speed (~4.5 km/h) so ETA > deadline triggers STRAGGLER
                    eta_res = await self.eta_engine.compute_route_and_eta(
                        float(lat), float(lon), dest_lat, dest_lon, profile=ou.get("profile_type", "car"), siren_active=False
                    )
                    eta_val = round((eta_res.distance_m / (4.5 * 1000.0 / 3600.0)), 1)
                    route_geojson = eta_res.route_geojson
                else:
                    eta_res = await self.eta_engine.compute_route_and_eta(
                        float(lat), float(lon), dest_lat, dest_lon, profile=ou.get("profile_type", "car"), siren_active=True
                    )
                    eta_val = eta_res.eta_s
                    if not route_geojson:
                        route_geojson = eta_res.route_geojson

            new_state = self.state_machine.transition_on_telemetry(
                cur_state, float(ou.get("speed_kmh") or 0.0), inside
            )
            is_straggler, is_offline = self.state_machine.compute_flags(
                new_state, eta_val, remaining_s, ou.get("ts"), now=now
            )

            await self.repo.upsert_operation_unit_state(
                op_id,
                uid,
                state=new_state.value,
                eta_s=eta_val,
                route_geojson=route_geojson,
                inside_isochrone=inside,
                is_straggler=is_straggler,
                is_offline=is_offline,
                distance_to_dest_m=dist_m,
            )

    async def ingest_telemetry(self, telemetry: TelemetryIn) -> dict[str, Any]:
        """Process a 5-10s telemetry frame from Flutter or Web Officer Simulator."""
        settings = get_settings()
        stamp = await self.repo.insert_position(
            telemetry.unit_id,
            telemetry.lat,
            telemetry.lon,
            telemetry.speed_kmh,
            telemetry.source,
            telemetry.ts,
        )
        if telemetry.source != "SIMULATOR":
            self.simulator.set_manual_position(
                telemetry.unit_id, telemetry.lat, telemetry.lon, telemetry.speed_kmh
            )
        else:
            self.simulator.ensure_unit(telemetry.unit_id, telemetry.lat, telemetry.lon)

        op_id = await self.repo.get_active_operation_for_unit(telemetry.unit_id)
        if not op_id:
            return {"unit_id": telemetry.unit_id, "operation_id": None, "ts": stamp.isoformat()}

        op = await self.repo.get_operation(op_id)
        op_units = await self.repo.get_operation_units(op_id)
        ou = next((x for x in op_units if x["unit_id"] == telemetry.unit_id), None)
        if not op or not ou:
            return {"unit_id": telemetry.unit_id, "operation_id": op_id, "ts": stamp.isoformat()}

        now = datetime.now(timezone.utc)
        remaining_s = max(0.0, (op["deadline"] - now).total_seconds())
        dest_lat, dest_lon = float(op["dest_lat"]), float(op["dest_lon"])
        inside, within_geofence, dist_m = await self.repo.check_unit_spatial_status(
            op, telemetry.lat, telemetry.lon, geofence_radius_m=settings.arrival_geofence_radius_m
        )

        cur_state = UnitState(ou["state"])
        new_state = self.state_machine.transition_on_telemetry(cur_state, telemetry.speed_kmh, inside)

        route_geojson = ou.get("route_geojson")
        eta_val = ou.get("eta_s")
        profile = ou.get("profile_type", "car")

        if not route_geojson and new_state != UnitState.ARRIVED:
            eta_res = await self.eta_engine.compute_route_and_eta(
                telemetry.lat, telemetry.lon, dest_lat, dest_lon, profile=profile, siren_active=telemetry.siren_active
            )
            route_geojson = eta_res.route_geojson
            eta_val = eta_res.eta_s
        elif new_state != UnitState.ARRIVED:
            # Update live ETA proportionally if moving or stalled
            sim_u = self.simulator.units.get(telemetry.unit_id)
            if sim_u and sim_u.straggler_injected:
                eta_val = round(dist_m * 1.28 / (4.5 * 1000.0 / 3600.0), 1)
            else:
                speed_ms = max(4.5 if profile == "foot" else 18.0, telemetry.speed_kmh) * 1000.0 / 3600.0
                cong, _ = self.traffic_poller.route_congestion_factor(route_geojson)
                eff = 1.0 if profile == "foot" else TrafficPoller.effective_siren_factor(cong, telemetry.siren_active)
                eta_val = round((dist_m * 1.25 / max(1.0, speed_ms)) * eff, 1)

        # Hysteresis check for route deviation
        hyst = await self.eta_engine.evaluate_reroute_hysteresis(
            telemetry.lat,
            telemetry.lon,
            dest_lat,
            dest_lon,
            route_geojson,
            eta_val,
            int(ou.get("deviation_count") or 0),
            profile=profile,
            siren_active=telemetry.siren_active,
        )

        is_straggler, is_offline = self.state_machine.compute_flags(
            new_state, eta_val, remaining_s, stamp, now=now
        )

        update_payload: dict[str, Any] = {
            "state": new_state.value,
            "eta_s": eta_val,
            "route_geojson": route_geojson,
            "inside_isochrone": inside,
            "is_straggler": is_straggler,
            "is_offline": is_offline,
            "distance_to_dest_m": dist_m,
            "deviation_count": hyst.deviation_count,
        }
        if hyst.should_suggest_reroute:
            update_payload["suggested_route_geojson"] = hyst.suggested_route_geojson
            update_payload["suggested_eta_s"] = hyst.suggested_eta_s

        await self.repo.upsert_operation_unit_state(op_id, telemetry.unit_id, **update_payload)

        ws_payload = {
            "unit_id": telemetry.unit_id,
            "lat": telemetry.lat,
            "lon": telemetry.lon,
            "speed_kmh": telemetry.speed_kmh,
            "state": new_state.value,
            "eta_s": eta_val,
            "inside_isochrone": inside,
            "within_arrival_geofence": within_geofence,
            "distance_to_dest_m": dist_m,
            "is_straggler": is_straggler,
            "is_offline": is_offline,
            "reroute_suggested": hyst.should_suggest_reroute,
        }
        await self.ws_manager.broadcast(f"op:{op_id}", "telemetry_update", ws_payload)
        await self.ws_manager.broadcast(f"zone:{ou['zone_id']}", "telemetry_update", ws_payload)
        await self.ws_manager.broadcast(f"unit:{telemetry.unit_id}", "unit_telemetry_ack", ws_payload)

        return {"operation_id": op_id, **ws_payload}

    async def build_operation_state(self, op_id: str) -> Optional[OperationStateOut]:
        op = await self.repo.get_operation(op_id)
        if not op:
            return None
        now = datetime.now(timezone.utc)
        remaining_s = max(0.0, (op["deadline"] - now).total_seconds())
        op_units = await self.repo.get_operation_units(op_id)

        unit_snapshots: list[UnitSnapshotOut] = []
        counts = {
            "arrived": 0,
            "inside": 0,
            "en_route": 0,
            "ack": 0,
            "assigned": 0,
            "stragglers": 0,
            "offline": 0,
        }

        for row in op_units:
            state = UnitState(row["state"])
            last_seen = row.get("ts")
            age_s = round((now - last_seen).total_seconds(), 1) if last_seen else None
            is_straggler, is_offline = self.state_machine.compute_flags(
                state, row.get("eta_s"), remaining_s, last_seen, now=now
            )

            if state == UnitState.ARRIVED:
                counts["arrived"] += 1
            elif state == UnitState.INSIDE_ISOCHRONE:
                counts["inside"] += 1
            elif state == UnitState.EN_ROUTE:
                counts["en_route"] += 1
            elif state == UnitState.ACKNOWLEDGED:
                counts["ack"] += 1
            else:
                counts["assigned"] += 1

            if is_straggler:
                counts["stragglers"] += 1
            if is_offline:
                counts["offline"] += 1

            reroute_sug = None
            if row.get("suggested_route_geojson") and row.get("suggested_eta_s") is not None:
                cur_eta = row.get("eta_s") or row["suggested_eta_s"]
                reroute_sug = RerouteSuggestionOut(
                    available=True,
                    current_eta_s=cur_eta,
                    suggested_eta_s=row["suggested_eta_s"],
                    time_saved_s=round(max(0.0, cur_eta - row["suggested_eta_s"]), 1),
                    suggested_route_geojson=row["suggested_route_geojson"],
                )

            unit_snapshots.append(
                UnitSnapshotOut(
                    unit_id=row["unit_id"],
                    callsign=row["callsign"],
                    rank=row["rank"],
                    station_id=row["station_id"],
                    zone_id=row["zone_id"],
                    profile_type=row["profile_type"],
                    lat=row.get("lat"),
                    lon=row.get("lon"),
                    speed_kmh=float(row.get("speed_kmh") or 0.0),
                    last_seen=last_seen,
                    last_seen_age_s=age_s,
                    state=state,
                    eta_s=row.get("eta_s"),
                    inside_isochrone=bool(row.get("inside_isochrone")),
                    is_straggler=is_straggler,
                    is_offline=is_offline,
                    distance_to_dest_m=row.get("distance_to_dest_m"),
                    route_geojson=row.get("route_geojson"),
                    reroute_suggestion=reroute_sug,
                    arrived_at=row.get("arrived_at"),
                )
            )

        total = len(unit_snapshots)
        en_route_total = counts["en_route"] + counts["inside"] + counts["ack"]
        summary_text = (
            f"{counts['arrived']}/{total} Arrived | "
            f"{en_route_total} En Route | "
            f"{counts['stragglers']} Straggler | "
            f"{counts['offline']} Offline"
        )
        connected = max(self.ws_manager.connected_unit_count(), 0)
        euclidean = self.isochrone_builder.build_euclidean_circle(
            float(op["dest_lat"]),
            float(op["dest_lon"]),
            max(60.0, remaining_s),
            profile=op["routing_profile"],
            siren_active=True,
        )

        return OperationStateOut(
            id=op["id"],
            title=op["title"],
            dest_lat=float(op["dest_lat"]),
            dest_lon=float(op["dest_lon"]),
            deadline=op["deadline"],
            remaining_s=round(remaining_s, 1),
            status=op["status"],
            routing_profile=op["routing_profile"],
            traffic_mode=self.traffic_poller.mode,
            traffic_source_label=self.traffic_poller.snapshot()["source_label"],
            isochrone_geojson=op.get("isochrone_geojson"),
            euclidean_circle_geojson=euclidean,
            summary=ConvergenceSummaryOut(
                total_assigned=total,
                arrived=counts["arrived"],
                inside_isochrone=counts["inside"],
                en_route=counts["en_route"],
                acknowledged=counts["ack"],
                assigned=counts["assigned"],
                stragglers=counts["stragglers"],
                offline=counts["offline"],
                connected_ws_units=connected,
                summary_text=summary_text,
            ),
            units=unit_snapshots,
        )

    async def step_simulator_tick(self, dt_seconds: float = 5.0) -> None:
        if not self.simulator.running:
            return
        active_ops = await self.repo.list_operations(active_only=True)
        for op in active_ops:
            op_units = await self.repo.get_operation_units(op["id"])
            for ou in op_units:
                uid = ou["unit_id"]
                if ou["state"] == UnitState.ARRIVED.value:
                    continue
                if ou["state"] == UnitState.ASSIGNED.value:
                    # Auto-acknowledge in simulation so units immediately mobilize
                    await self.repo.upsert_operation_unit_state(
                        op["id"],
                        uid,
                        state=UnitState.ACKNOWLEDGED.value,
                        acknowledged_at=datetime.now(timezone.utc),
                    )
                route = ou.get("route_geojson") or {}
                coords = route.get("coordinates") or []
                if not coords:
                    continue
                cong, _ = self.traffic_poller.route_congestion_factor(route)
                moved = self.simulator.step_unit_along_route(
                    uid,
                    coords,
                    float(op["dest_lat"]),
                    float(op["dest_lon"]),
                    dt_seconds=dt_seconds,
                    congestion_factor=cong,
                    profile=ou.get("profile_type", "car"),
                )
                if moved:
                    lat, lon, spd = moved
                    await self.ingest_telemetry(
                        TelemetryIn(
                            unit_id=uid,
                            lat=lat,
                            lon=lon,
                            speed_kmh=spd,
                            source="SIMULATOR",
                            siren_active=True,
                        )
                    )
