from __future__ import annotations

import math
from datetime import datetime, timezone
from typing import Any, Optional

from .config import get_settings
from .isochrone_builder import haversine_m
from .schemas import BeatCoverageOut, CoverageSnapshotOut, ReserveCandidateOut, ZoneCoverageOut

OFFLINE_THRESHOLD_S = 60.0
COVERING_STATUSES = {"PATROLLING", "RESERVE"}


def _polygon_centroid(geojson: dict[str, Any]) -> tuple[float, float]:
    """Return (lat, lon) centroid estimate of a Polygon GeoJSON."""
    coords = geojson.get("coordinates") or []
    ring = coords[0] if coords and isinstance(coords[0], list) and coords[0] and isinstance(coords[0][0], list) else []
    if not ring:
        return (9.974, 76.282)
    pts = ring[:-1] if len(ring) > 1 and ring[0] == ring[-1] else ring
    if not pts:
        return (9.974, 76.282)
    avg_lon = sum(float(p[0]) for p in pts) / len(pts)
    avg_lat = sum(float(p[1]) for p in pts) / len(pts)
    return (round(avg_lat, 6), round(avg_lon, 6))


def _estimate_area_km2(geojson: dict[str, Any]) -> float:
    """Fast equirectangular polygon area approximation (used in memory mode)."""
    coords = geojson.get("coordinates") or []
    ring = coords[0] if coords and isinstance(coords[0], list) and coords[0] and isinstance(coords[0][0], list) else []
    if len(ring) < 3:
        return 0.0
    lat0 = sum(float(p[1]) for p in ring) / len(ring)
    cos_lat = math.cos(math.radians(lat0))
    m_per_deg = 111_320.0
    area = 0.0
    for i in range(len(ring) - 1):
        x1, y1 = float(ring[i][0]) * m_per_deg * cos_lat, float(ring[i][1]) * m_per_deg
        x2, y2 = float(ring[i + 1][0]) * m_per_deg * cos_lat, float(ring[i + 1][1]) * m_per_deg
        area += x1 * y2 - x2 * y1
    return round(abs(area) / 2.0 / 1_000_000.0, 2)


def _is_unit_offline(unit: dict[str, Any], now: datetime, timeout_s: float) -> bool:
    source = str(unit.get("source") or "").upper()
    if source == "SEED":
        # Freshly seeded units have not yet reported field heartbeats; treat as online standby
        return False
    ts = unit.get("ts")
    if ts is None:
        return False
    if isinstance(ts, str):
        try:
            ts = datetime.fromisoformat(ts.replace("Z", "+00:00"))
        except ValueError:
            return False
    return (now - ts).total_seconds() > timeout_s


class CoverageEngine:
    """
    Computes beat-level coverage holes ("Coverage Vacuum") after units are pulled
    to convergence operations, rolls up zone coverage ratios, and ranks available
    reserve units using Valhalla travel times (with straight-line fallback).
    """

    def __init__(self, valhalla_client=None) -> None:
        self.valhalla = valhalla_client

    async def _batch_valhalla_matrix(
        self,
        candidates: list[dict[str, Any]],
        uncovered_beats: list[dict[str, Any]],
    ) -> dict[tuple[str, str], tuple[float, float]]:
        """Single Valhalla /sources_to_targets call across all candidates x all uncovered beats."""
        out: dict[tuple[str, str], tuple[float, float]] = {}
        settings = get_settings()
        if self.valhalla is None or settings.routing_engine.lower() != "valhalla":
            return out
        valid_cands = [c for c in candidates if c.get("lat") is not None and c.get("lon") is not None]
        if not valid_cands or not uncovered_beats:
            return out
        try:
            sources = [(float(c["lat"]), float(c["lon"])) for c in valid_cands]
            targets = [(float(b["centroid_lat"]), float(b["centroid_lon"])) for b in uncovered_beats]
            rows = None
            if hasattr(self.valhalla, "sources_to_targets_matrix"):
                rows = await self.valhalla.sources_to_targets_matrix(sources, targets, profile="car")
                if rows is not None:
                    for s_idx, row in enumerate(rows):
                        if not row:
                            continue
                        uid = valid_cands[s_idx]["unit_id"]
                        for t_idx, cell in enumerate(row):
                            if cell is not None and t_idx < len(uncovered_beats):
                                t_s, d_m = cell
                                out[(uid, uncovered_beats[t_idx]["id"])] = (round(t_s, 1), round(d_m, 1))
                    return out
            mat = await self.valhalla.sources_to_targets(sources, targets, profile="car")
            if mat:
                for s_idx, row in enumerate(mat):
                    if not row:
                        continue
                    uid = valid_cands[s_idx]["unit_id"]
                    for t_idx, t_s in enumerate(row):
                        if t_s is not None and t_idx < len(uncovered_beats):
                            d_m = haversine_m(
                                float(valid_cands[s_idx]["lat"]),
                                float(valid_cands[s_idx]["lon"]),
                                float(uncovered_beats[t_idx]["centroid_lat"]),
                                float(uncovered_beats[t_idx]["centroid_lon"]),
                            )
                            out[(uid, uncovered_beats[t_idx]["id"])] = (round(float(t_s), 1), round(d_m, 1))
        except Exception:
            pass
        return out

    async def _rank_candidates(
        self,
        beat_id: str,
        beat_lat: float,
        beat_lon: float,
        candidates: list[dict[str, Any]],
        beat_available_counts: dict[str, int],
        active_covered_beats: set[str],
        matrix_etas: dict[tuple[str, str], tuple[float, float]],
    ) -> list[ReserveCandidateOut]:
        if not candidates:
            return []

        ranked: list[ReserveCandidateOut] = []
        for c in candidates:
            uid = c["unit_id"]
            if (uid, beat_id) in matrix_etas:
                eta_s, dist_m = matrix_etas[(uid, beat_id)]
                src = "valhalla"
            elif c.get("lat") is not None and c.get("lon") is not None:
                dist_m = round(haversine_m(float(c["lat"]), float(c["lon"]), beat_lat, beat_lon), 1)
                eta_s = round(dist_m * 1.3 / (30.0 * 1000.0 / 3600.0), 1)
                src = "straight_line"
            else:
                dist_m = 0.0
                eta_s = 9999.0
                src = "unknown"

            home_beat = c.get("beat_id")
            would_empty = False
            if home_beat and home_beat not in active_covered_beats:
                would_empty = beat_available_counts.get(home_beat, 0) <= 1

            ranked.append(
                ReserveCandidateOut(
                    unit_id=uid,
                    callsign=c["callsign"],
                    rank=c["rank"],
                    zone_id=c["zone_id"],
                    station_id=c["station_id"],
                    beat_id=home_beat,
                    duty_status=c.get("duty_status", "PATROLLING"),
                    eta_s=eta_s,
                    distance_m=dist_m,
                    source=src,
                    would_leave_beat_empty=would_empty,
                )
            )

        # Prefer: (1) won't empty another beat, (2) RESERVE over PATROLLING, (3) lowest ETA
        ranked.sort(
            key=lambda r: (
                1 if r.would_leave_beat_empty else 0,
                0 if r.duty_status == "RESERVE" else 1,
                r.eta_s,
            )
        )
        return ranked[:3]

    async def build_snapshot(
        self,
        *,
        zones: list[dict[str, Any]],
        beats: list[dict[str, Any]],
        units: list[dict[str, Any]],
        active_op_unit_ids: set[str],
        active_covers: list[dict[str, Any]],
        vacuum_geojson: Optional[dict[str, Any]] = None,
        zone_filter: Optional[str] = None,
        include_recommendations: bool = True,
    ) -> CoverageSnapshotOut:
        settings = get_settings()
        now = datetime.now(timezone.utc)
        timeout_s = float(settings.offline_heartbeat_timeout_s or OFFLINE_THRESHOLD_S)

        units_by_id = {u["unit_id"]: u for u in units}
        cover_by_beat: dict[str, dict[str, Any]] = {}
        covering_unit_ids: set[str] = set()
        for cov in active_covers:
            cover_by_beat[cov["beat_id"]] = cov
            covering_unit_ids.add(cov["unit_id"])

        # Operational units (exclude Admin headquarters node from patrol coverage math)
        op_fleet = [u for u in units if str(u.get("rank", "")).upper() != "ADMIN"]

        beat_available: dict[str, list[dict[str, Any]]] = {b["id"]: [] for b in beats}
        beat_pulled: dict[str, list[str]] = {b["id"]: [] for b in beats}
        beat_available_counts: dict[str, int] = {b["id"]: 0 for b in beats}
        active_covered_beats = set(cover_by_beat.keys())

        offline_ids: set[str] = set()
        effective_status: dict[str, str] = {}

        for u in op_fleet:
            uid = u["unit_id"]
            offline = _is_unit_offline(u, now, timeout_s)
            if offline:
                offline_ids.add(uid)
            status = str(u.get("duty_status") or "PATROLLING").upper()
            if uid in active_op_unit_ids:
                status = "ON_OPERATION"
            effective_status[uid] = status

            bid = u.get("beat_id")
            if not bid or bid not in beat_available:
                continue
            if uid in active_op_unit_ids:
                beat_pulled[bid].append(u["callsign"])
            elif status in COVERING_STATUSES and not offline:
                beat_available[bid].append(u)
                beat_available_counts[bid] += 1

        # Pool of units eligible to shift to cover a vacuum beat
        candidate_pool = [
            u
            for u in op_fleet
            if u["unit_id"] not in active_op_unit_ids
            and u["unit_id"] not in covering_unit_ids
            and u["unit_id"] not in offline_ids
            and effective_status.get(u["unit_id"]) in COVERING_STATUSES
        ]

        visible_beats = [b for b in beats if not zone_filter or b["zone_id"] == zone_filter]
        beat_outs: list[BeatCoverageOut] = []
        uncovered_polygons: list[dict[str, Any]] = []
        all_features: list[dict[str, Any]] = []

        # Pre-pass: determine coverage status & centroids so we issue ONE batched Valhalla matrix call
        beat_meta: list[tuple[dict[str, Any], bool, float, float, float, list[dict[str, Any]], Optional[dict[str, Any]], Optional[dict[str, Any]], bool]] = []
        uncovered_for_matrix: list[dict[str, Any]] = []
        for b in visible_beats:
            bid = b["id"]
            boundary = b["boundary"]
            avail_units = beat_available.get(bid, [])
            cov = cover_by_beat.get(bid)
            cov_unit = units_by_id.get(cov["unit_id"]) if cov else None
            cov_alive = bool(cov_unit and cov_unit["unit_id"] not in offline_ids and cov_unit["unit_id"] not in active_op_unit_ids)
            is_covered = len(avail_units) > 0 or cov_alive
            c_lat = float(b["centroid_lat"]) if b.get("centroid_lat") is not None else _polygon_centroid(boundary)[0]
            c_lon = float(b["centroid_lon"]) if b.get("centroid_lon") is not None else _polygon_centroid(boundary)[1]
            area_km2 = float(b["area_km2"]) if b.get("area_km2") is not None else _estimate_area_km2(boundary)
            beat_meta.append((b, is_covered, c_lat, c_lon, area_km2, avail_units, cov, cov_unit, cov_alive))
            if not is_covered:
                uncovered_for_matrix.append({"id": bid, "centroid_lat": c_lat, "centroid_lon": c_lon})

        matrix_etas: dict[tuple[str, str], tuple[float, float]] = {}
        if include_recommendations and uncovered_for_matrix and candidate_pool:
            matrix_etas = await self._batch_valhalla_matrix(candidate_pool, uncovered_for_matrix)

        for b, is_covered, c_lat, c_lon, area_km2, avail_units, cov, cov_unit, cov_alive in beat_meta:
            bid = b["id"]
            boundary = b["boundary"]
            recs: list[ReserveCandidateOut] = []
            if not is_covered and include_recommendations:
                recs = await self._rank_candidates(
                    bid,
                    c_lat,
                    c_lon,
                    candidate_pool,
                    beat_available_counts,
                    active_covered_beats,
                    matrix_etas,
                )

            if not is_covered:
                uncovered_polygons.append(boundary)

            all_features.append(
                {
                    "type": "Feature",
                    "properties": {
                        "id": bid,
                        "name": b["name"],
                        "zone_id": b["zone_id"],
                        "station_id": b["station_id"],
                        "priority": int(b.get("priority", 1)),
                        "covered": is_covered,
                    },
                    "geometry": boundary,
                }
            )

            beat_outs.append(
                BeatCoverageOut(
                    id=bid,
                    name=b["name"],
                    zone_id=b["zone_id"],
                    station_id=b["station_id"],
                    priority=int(b.get("priority", 1)),
                    covered=is_covered,
                    area_km2=round(area_km2, 2),
                    centroid_lat=round(c_lat, 6),
                    centroid_lon=round(c_lon, 6),
                    boundary=boundary,
                    available_unit_ids=[u["unit_id"] for u in avail_units],
                    pulled_unit_callsigns=beat_pulled.get(bid, []),
                    covering_unit_id=cov["unit_id"] if cov_alive and cov else None,
                    covering_unit_callsign=cov_unit["callsign"] if cov_alive and cov_unit else None,
                    cover_assignment_id=cov.get("id") if cov_alive and cov else None,
                    recommendations=recs,
                )
            )

        # If PostGIS did not supply pre-merged ST_Difference vacuum geometry, build FeatureCollection fallback
        final_vacuum = vacuum_geojson
        if final_vacuum is None:
            if uncovered_polygons:
                final_vacuum = {
                    "type": "FeatureCollection",
                    "features": [
                        {"type": "Feature", "properties": {}, "geometry": g}
                        for g in uncovered_polygons
                    ],
                }
            else:
                final_vacuum = None

        # Roll up zone-level KPIs
        visible_zones = [z for z in zones if not zone_filter or z["id"] == zone_filter]
        zone_outs: list[ZoneCoverageOut] = []
        for z in visible_zones:
            zid = z["id"]
            zb = [bo for bo in beat_outs if bo.zone_id == zid]
            zu = [u for u in op_fleet if u["zone_id"] == zid]
            z_total_beats = len(zb)
            z_cov_beats = sum(1 for bo in zb if bo.covered)
            z_uncov_beats = z_total_beats - z_cov_beats
            z_pct = round((z_cov_beats / z_total_beats) * 100.0, 1) if z_total_beats else 100.0

            zone_outs.append(
                ZoneCoverageOut(
                    zone_id=zid,
                    zone_name=z["name"],
                    total_beats=z_total_beats,
                    covered_beats=z_cov_beats,
                    uncovered_beats=z_uncov_beats,
                    coverage_pct=z_pct,
                    total_units=len(zu),
                    patrolling_units=sum(1 for u in zu if effective_status.get(u["unit_id"]) == "PATROLLING"),
                    on_operation_units=sum(1 for u in zu if effective_status.get(u["unit_id"]) == "ON_OPERATION"),
                    reserve_units=sum(1 for u in zu if effective_status.get(u["unit_id"]) == "RESERVE"),
                    off_duty_units=sum(1 for u in zu if effective_status.get(u["unit_id"]) == "OFF_DUTY"),
                    offline_units=sum(1 for u in zu if u["unit_id"] in offline_ids),
                )
            )

        total_b = len(beat_outs)
        covered_b = sum(1 for bo in beat_outs if bo.covered)
        uncovered_b = total_b - covered_b
        pct = round((covered_b / total_b) * 100.0, 1) if total_b else 100.0

        return CoverageSnapshotOut(
            total_beats=total_b,
            covered_beats=covered_b,
            uncovered_beats=uncovered_b,
            coverage_pct=pct,
            vacuum_geojson=final_vacuum,
            beats_geojson={"type": "FeatureCollection", "features": all_features},
            beats=beat_outs,
            zones=zone_outs,
            updated_at=now,
        )
