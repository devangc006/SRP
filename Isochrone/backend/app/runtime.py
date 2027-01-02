import asyncio
from datetime import datetime, timedelta, timezone
from typing import Any, Optional

from .config import get_settings
from .coverage_engine import CoverageEngine
from .eta_engine import EtaEngine
from .fcm_notifier import FcmNotifier
from .isochrone_builder import IsochroneBuilder
from .osrm_client import OsrmClient
from .schemas import (
    ConvergenceSummaryOut,
    CoverageSnapshotOut,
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
        self.coverage_engine = CoverageEngine(valhalla_client=self.valhalla)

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
        await self.recompute_operation(op_id, skip_isochrone=True)
        for uid in unit_ids:
            u = await self.repo.get_unit(uid)
            if u and str(u.get("rank", "")).upper() != "ADMIN":
                await self.repo.update_unit_duty_status(uid, "ON_OPERATION")
        state = await self.build_operation_state(op_id)
        assert state is not None
        await self.ws_manager.broadcast(f"op:{op_id}", "operation_created", state.model_dump(mode="json"))
        await self.broadcast_coverage_update(op_id=op_id, highlight_new=True)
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
                sim_u = self.simulator.units.get(ou["unit_id"])
                if sim_u:
                    sim_u.route_index = 0
                await self.repo.upsert_operation_unit_state(
                    op_id,
                    ou["unit_id"],
                    route_geojson=None,
                    suggested_route_geojson=None,
                    suggested_eta_s=None,
                    deviation_count=0,
                )
        await self.recompute_operation(op_id, skip_isochrone=True)
        if unit_ids:
            for uid in unit_ids:
                u = await self.repo.get_unit(uid)
                if u and str(u.get("rank", "")).upper() != "ADMIN":
                    await self.repo.update_unit_duty_status(uid, "ON_OPERATION")
        state = await self.build_operation_state(op_id)
        if state:
            await self.ws_manager.broadcast(f"op:{op_id}", "operation_updated", state.model_dump(mode="json"))
            await self.broadcast_coverage_update(op_id=op_id, highlight_new=bool(unit_ids))
            await self._notify_units_dispatch(
                op_id=op_id,
                unit_ids=[ou["unit_id"] for ou in op_units if ou["state"] != UnitState.ARRIVED.value],
                title=f"Target Updated: {op['title']}",
                body="Rendezvous point or deadline has changed. Open tactical map.",
                event_type="OPERATION_RELOCATED",
            )
        return state

    async def build_coverage_snapshot(
        self,
        zone_filter: Optional[str] = None,
        include_recommendations: bool = True,
        *,
        prefetched_units: Optional[list[dict[str, Any]]] = None,
        prefetched_active_map: Optional[dict[str, str]] = None,
    ) -> CoverageSnapshotOut:
        coros = [
            self.repo.list_zones(),
            self.repo.list_beats(),
            self.repo.list_active_beat_covers(),
        ]
        if prefetched_units is None:
            coros.append(self.repo.list_units_with_positions())
        if prefetched_active_map is None:
            coros.append(self.repo.list_active_op_unit_map())

        results = await asyncio.gather(*coros)
        zones, beats, active_covers = results[0], results[1], results[2]
        idx = 3
        if prefetched_units is None:
            units = results[idx]
            idx += 1
        else:
            units = prefetched_units
        active_map = results[idx] if prefetched_active_map is None else prefetched_active_map
        active_op_unit_ids = set(active_map.keys())

        # Precompute covered beat IDs for PostGIS ST_Difference
        draft = await self.coverage_engine.build_snapshot(
            zones=zones,
            beats=beats,
            units=units,
            active_op_unit_ids=active_op_unit_ids,
            active_covers=active_covers,
            vacuum_geojson=None,
            zone_filter=zone_filter,
            include_recommendations=include_recommendations,
        )
        covered_ids = [b.id for b in draft.beats if b.covered]
        if not self.repo.use_memory:
            pg_vacuum = await self.repo.compute_vacuum_geojson_postgis(covered_ids, zone_id=zone_filter)
            draft.vacuum_geojson = pg_vacuum
        return draft

    async def broadcast_coverage_update(
        self,
        *,
        op_id: Optional[str] = None,
        highlight_new: bool = False,
    ) -> CoverageSnapshotOut:
        snap = await self.build_coverage_snapshot(include_recommendations=True)
        payload = {**snap.model_dump(mode="json"), "highlight_new": highlight_new}
        await self.ws_manager.broadcast("coverage", "coverage_updated", payload)
        if op_id:
            await self.ws_manager.broadcast(f"op:{op_id}", "coverage_updated", payload)
        # Also notify zone-scoped Supervisor streams
        for z in snap.zones:
            z_snap = {
                "zone_id": z.zone_id,
                "coverage_pct": z.coverage_pct,
                "uncovered_beats": z.uncovered_beats,
                "covered_beats": z.covered_beats,
                "total_beats": z.total_beats,
                "highlight_new": highlight_new,
            }
            await self.ws_manager.broadcast(f"zone:{z.zone_id}", "coverage_updated", z_snap)
        return snap

    async def update_operation_status(self, op_id: str, new_status: str) -> Optional[dict[str, Any]]:
        updated = await self.repo.update_operation_status(op_id, new_status)
        if not updated:
            return None
        op_units = await self.repo.get_operation_units(op_id)
        if new_status in {"COMPLETED", "CANCELLED"}:
            active_map = await self.repo.list_active_op_unit_map()
            for ou in op_units:
                uid = ou["unit_id"]
                if uid not in active_map:
                    restore = "RESERVE" if str(uid).startswith("unit-res-") else "PATROLLING"
                    await self.repo.update_unit_duty_status(uid, restore)
            await self.repo.release_covers_for_operation(op_id)
        elif new_status == "ACTIVE":
            for ou in op_units:
                if str(ou.get("rank", "")).upper() != "ADMIN":
                    await self.repo.update_unit_duty_status(ou["unit_id"], "ON_OPERATION")
        state = await self.build_operation_state(op_id)
        if state:
            await self.ws_manager.broadcast(f"op:{op_id}", "operation_updated", state.model_dump(mode="json"))
        await self.broadcast_coverage_update(op_id=op_id, highlight_new=False)
        return updated

    async def build_dashboard_overview(self) -> dict[str, Any]:
        now = datetime.now(timezone.utc)
        (ops, all_ou_rows), units, active_map = await asyncio.gather(
            self.repo.get_dashboard_ops_and_units(recent_limit=10),
            self.repo.list_units_with_positions(),
            self.repo.list_active_op_unit_map(),
        )
        coverage = await self.build_coverage_snapshot(
            include_recommendations=True,
            prefetched_units=units,
            prefetched_active_map=active_map,
        )
        op_fleet = [u for u in units if str(u.get("rank", "")).upper() != "ADMIN"]

        ou_by_op: dict[str, list[dict[str, Any]]] = {}
        for row in all_ou_rows:
            ou_by_op.setdefault(row["operation_id"], []).append(row)

        active_ops_summary: list[dict[str, Any]] = []
        recent_ops: list[dict[str, Any]] = []
        vacuum_tasks: list[dict[str, Any]] = []
        op_tasks: list[dict[str, Any]] = []

        # Coverage vacuum tasks (highest priority)
        for b in coverage.beats:
            if not b.covered:
                top_rec = b.recommendations[0] if b.recommendations else None
                vacuum_tasks.append(
                    {
                        "id": f"vac-{b.id}",
                        "type": "COVERAGE_VACUUM",
                        "severity": "HIGH" if b.priority >= 3 else "MEDIUM",
                        "title": f"Uncovered beat: {b.name}",
                        "detail": (
                            f"Pulled: {', '.join(b.pulled_unit_callsigns)}"
                            if b.pulled_unit_callsigns
                            else "No available patrolling unit"
                        ),
                        "zone_id": b.zone_id,
                        "beat_id": b.id,
                        "recommended_unit_id": top_rec.unit_id if top_rec else None,
                        "recommended_callsign": top_rec.callsign if top_rec else None,
                        "recommended_eta_s": top_rec.eta_s if top_rec else None,
                    }
                )

        connected = max(self.ws_manager.connected_unit_count(), 0)
        for op in ops:
            op_id = op["id"]
            op_status = op["status"]
            remaining_s = max(0.0, (op["deadline"] - now).total_seconds())
            ou_rows = ou_by_op.get(op_id, [])

            counts = {
                "arrived": 0,
                "inside": 0,
                "en_route": 0,
                "ack": 0,
                "assigned": 0,
                "stragglers": 0,
                "offline": 0,
            }

            for row in ou_rows:
                state = UnitState(row["state"])
                is_straggler, is_offline = self.state_machine.compute_flags(
                    state, row.get("eta_s"), remaining_s, row.get("ts"), now=now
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

                if op_status == "ACTIVE":
                    if state == UnitState.ASSIGNED:
                        op_tasks.append(
                            {
                                "id": f"ack-{op_id}-{row['unit_id']}",
                                "type": "UNACKNOWLEDGED",
                                "severity": "MEDIUM",
                                "title": f"{row['callsign']} unacknowledged dispatch",
                                "detail": f"Operation: {op['title']}",
                                "operation_id": op_id,
                                "unit_id": row["unit_id"],
                                "zone_id": row["zone_id"],
                            }
                        )
                    if is_straggler:
                        op_tasks.append(
                            {
                                "id": f"str-{op_id}-{row['unit_id']}",
                                "type": "STRAGGLER",
                                "severity": "HIGH",
                                "title": f"Straggler alert: {row['callsign']}",
                                "detail": f"ETA exceeds deadline on {op['title']}",
                                "operation_id": op_id,
                                "unit_id": row["unit_id"],
                                "zone_id": row["zone_id"],
                            }
                        )
                    if is_offline:
                        op_tasks.append(
                            {
                                "id": f"off-{op_id}-{row['unit_id']}",
                                "type": "OFFLINE",
                                "severity": "HIGH",
                                "title": f"Unit offline: {row['callsign']}",
                                "detail": f"No heartbeat during {op['title']}",
                                "operation_id": op_id,
                                "unit_id": row["unit_id"],
                                "zone_id": row["zone_id"],
                            }
                        )
                    has_rr = bool(row.get("has_reroute")) or bool(
                        row.get("suggested_route_geojson") and row.get("suggested_eta_s") is not None
                    )
                    if has_rr:
                        cur_eta = float(row.get("eta_s") or 0.0)
                        sug_eta = float(row.get("suggested_eta_s") or cur_eta)
                        saved_min = max(0, int((cur_eta - sug_eta) / 60))
                        op_tasks.append(
                            {
                                "id": f"rr-{op_id}-{row['unit_id']}",
                                "type": "REROUTE_PENDING",
                                "severity": "LOW",
                                "title": f"Reroute available for {row['callsign']}",
                                "detail": f"Saves ~{saved_min} min on {op['title']}",
                                "operation_id": op_id,
                                "unit_id": row["unit_id"],
                                "zone_id": row["zone_id"],
                            }
                        )

            total = len(ou_rows)
            en_route_total = counts["en_route"] + counts["inside"] + counts["ack"]
            summary_text = (
                f"{counts['arrived']}/{total} Arrived | "
                f"{en_route_total} En Route | "
                f"{counts['stragglers']} Straggler | "
                f"{counts['offline']} Offline"
            )
            item = {
                "id": op_id,
                "title": op["title"],
                "status": op_status,
                "dest_lat": float(op["dest_lat"]),
                "dest_lon": float(op["dest_lon"]),
                "deadline": op["deadline"].isoformat(),
                "remaining_s": round(remaining_s, 1),
                "routing_profile": op["routing_profile"],
                "traffic_mode": op["traffic_mode"],
                "summary": {
                    "total_assigned": total,
                    "arrived": counts["arrived"],
                    "inside_isochrone": counts["inside"],
                    "en_route": counts["en_route"],
                    "acknowledged": counts["ack"],
                    "assigned": counts["assigned"],
                    "stragglers": counts["stragglers"],
                    "offline": counts["offline"],
                    "connected_ws_units": connected,
                    "summary_text": summary_text,
                },
            }
            if op_status in {"ACTIVE", "PAUSED"}:
                active_ops_summary.append(item)
            else:
                recent_ops.append(item)

        fleet_counts = {
            "total": len(op_fleet),
            "patrolling": 0,
            "on_operation": 0,
            "reserve": 0,
            "off_duty": 0,
            "offline": sum(z.offline_units for z in coverage.zones),
        }
        for u in op_fleet:
            uid = u["unit_id"]
            ds = "ON_OPERATION" if uid in active_map else str(u.get("duty_status") or "PATROLLING").upper()
            if ds == "ON_OPERATION":
                fleet_counts["on_operation"] += 1
            elif ds == "RESERVE":
                fleet_counts["reserve"] += 1
            elif ds == "OFF_DUTY":
                fleet_counts["off_duty"] += 1
            else:
                fleet_counts["patrolling"] += 1

        severity_order = {"HIGH": 0, "MEDIUM": 1, "LOW": 2}
        vacuum_tasks.sort(key=lambda t: severity_order.get(t["severity"], 9))
        op_tasks.sort(key=lambda t: severity_order.get(t["severity"], 9))
        tasks = vacuum_tasks + op_tasks[:50]

        return {
            "active_operations": active_ops_summary,
            "recent_operations": recent_ops[:10],
            "fleet": fleet_counts,
            "coverage": {
                "total_beats": coverage.total_beats,
                "covered_beats": coverage.covered_beats,
                "uncovered_beats": coverage.uncovered_beats,
                "coverage_pct": coverage.coverage_pct,
                "zones": [z.model_dump(mode="json") for z in coverage.zones],
            },
            "tasks": tasks,
            "total_tasks_count": len(vacuum_tasks) + len(op_tasks),
            "connected_ws_units": connected,
            "traffic_mode": self.traffic_poller.mode,
            "traffic_source_label": self.traffic_poller.snapshot()["source_label"],
            "simulator_running": self.simulator.running,
            "updated_at": now.isoformat(),
        }

    async def recompute_operation(self, op_id: str, *, skip_isochrone: bool = False) -> None:
        """Recompute dynamic isochrone, ETAs, ST_Within status, and straggler/offline flags."""
        op = await self.repo.get_operation(op_id)
        if not op or op["status"] != "ACTIVE":
            return

        settings = get_settings()
        now = datetime.now(timezone.utc)
        remaining_s = max(30.0, (op["deadline"] - now).total_seconds())
        dest_lat, dest_lon = float(op["dest_lat"]), float(op["dest_lon"])

        if not skip_isochrone or not op.get("isochrone_geojson"):
            iso_geojson = await self.isochrone_builder.build_isochrone(
                dest_lat, dest_lon, remaining_s, profile=op["routing_profile"], siren_active=True
            )
            await self.repo.update_operation_destination_and_isochrone(
                op_id, isochrone_geojson=iso_geojson, traffic_mode=self.traffic_poller.mode
            )
            op["isochrone_geojson"] = iso_geojson

        op_units = await self.repo.get_operation_units(op_id)

        async def _compute_one(ou: dict[str, Any]) -> Optional[tuple[str, dict[str, Any]]]:
            uid = ou["unit_id"]
            lat, lon = ou.get("lat"), ou.get("lon")
            if lat is None or lon is None:
                return None

            cur_state = UnitState(ou["state"])
            eta_val = ou.get("eta_s")
            route_geojson = ou.get("route_geojson")

            spatial_coro = self.repo.check_unit_spatial_status(
                op, float(lat), float(lon), geofence_radius_m=settings.arrival_geofence_radius_m
            )
            if cur_state != UnitState.ARRIVED:
                sim_u = self.simulator.units.get(uid)
                is_stalled = bool(sim_u and sim_u.straggler_injected)
                (inside, _, dist_m), eta_res = await asyncio.gather(
                    spatial_coro,
                    self.eta_engine.compute_route_and_eta(
                        float(lat),
                        float(lon),
                        dest_lat,
                        dest_lon,
                        profile=ou.get("profile_type", "car"),
                        siren_active=not is_stalled,
                    ),
                )
                if is_stalled:
                    eta_val = round((eta_res.distance_m / (4.5 * 1000.0 / 3600.0)), 1)
                    route_geojson = eta_res.route_geojson
                else:
                    eta_val = eta_res.eta_s
                    if not route_geojson:
                        route_geojson = eta_res.route_geojson
            else:
                inside, _, dist_m = await spatial_coro

            new_state = self.state_machine.transition_on_telemetry(
                cur_state, float(ou.get("speed_kmh") or 0.0), inside
            )
            is_straggler, is_offline = self.state_machine.compute_flags(
                new_state, eta_val, remaining_s, ou.get("ts"), now=now
            )
            return uid, {
                "state": new_state.value,
                "eta_s": eta_val,
                "route_geojson": route_geojson,
                "inside_isochrone": inside,
                "is_straggler": is_straggler,
                "is_offline": is_offline,
                "distance_to_dest_m": dist_m,
            }

        computed = await asyncio.gather(*(_compute_one(ou) for ou in op_units))
        for item in computed:
            if item is not None:
                uid, payload = item
                await self.repo.upsert_operation_unit_state(op_id, uid, **payload)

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
