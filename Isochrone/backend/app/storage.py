import json
import uuid
from datetime import datetime, timezone
from typing import Any, Optional

from sqlalchemy import text

from .db import check_point_within_polygon_postgis, check_within_geofence_postgis, get_session_factory
from .isochrone_builder import haversine_m, point_in_geojson_polygon, polygon_to_wkt
from .schemas import UnitState
from .seed_beats import SEED_BEATS


SEED_ZONES = [
    {"id": "ZONE-WEST", "name": "West Kochi (Fort Kochi / Mattancherry / Harbour / Thoppumpady)"},
    {"id": "ZONE-CENTRAL", "name": "Ernakulam Central (MG Road / Marine Drive / High Court / Panampilly / Kadavanthra)"},
    {"id": "ZONE-ISLANDS", "name": "Goshree & Vypin Islands (Vypin / Vallarpadam / Mulavukad)"},
    {"id": "ZONE-EAST", "name": "East Ernakulam (Vyttila / Palarivattom / Thrikkakara / Kakkanad)"},
    {"id": "ZONE-NORTH", "name": "North Kochi Corridor (Edappally / Kalamassery)"},
]

SEED_UNITS = [
    ("unit-fk-01",    "KCH-FK-01",  "ASI",   "STN-FORT-KOCHI",      "ZONE-WEST",    "BEAT-FK-01", "car",  "PATROLLING",  9.9658, 76.2421),
    ("unit-mt-02",    "KCH-MT-02",  "CPO",   "STN-MATTANCHERRY",    "ZONE-WEST",    "BEAT-MT-01", "car",  "PATROLLING",  9.9585, 76.2562),
    ("unit-tp-03",    "KCH-TP-03",  "SCPO",  "STN-THOPPUMPADY",     "ZONE-WEST",    "BEAT-TP-01", "car",  "PATROLLING",  9.9369, 76.2597),
    ("unit-hb-04",    "KCH-HB-04",  "CPO",   "STN-HARBOUR",         "ZONE-WEST",    "BEAT-HB-01", "car",  "PATROLLING",  9.9502, 76.2698),
    ("unit-vy-05",    "KCH-VY-05",  "CPO",   "STN-VYPIN",           "ZONE-ISLANDS", "BEAT-VY-01", "car",  "PATROLLING",  9.9985, 76.2335),
    ("unit-ec-06",    "KCH-EC-06",  "SI",    "STN-EKM-CENTRAL",     "ZONE-CENTRAL", "BEAT-EC-01", "car",  "PATROLLING",  9.9765, 76.2836),
    ("unit-md-07",    "KCH-MD-07",  "CPO",   "STN-MARINE-DRIVE",    "ZONE-CENTRAL", "BEAT-MD-01", "foot", "PATROLLING",  9.9822, 76.2747),
    ("unit-pn-08",    "KCH-PN-08",  "SCPO",  "STN-PANAMPILLY",      "ZONE-CENTRAL", "BEAT-PN-01", "car",  "PATROLLING",  9.9655, 76.2981),
    ("unit-vt-09",    "KCH-VT-09",  "CI",    "STN-VYTTILA",         "ZONE-EAST",    "BEAT-VT-01", "car",  "PATROLLING",  9.9672, 76.3186),
    ("unit-pl-10",    "KCH-PL-10",  "ASI",   "STN-PALARIVATTOM",    "ZONE-EAST",    "BEAT-PL-01", "car",  "PATROLLING", 10.0014, 76.3061),
    ("unit-kk-11",    "KCH-KK-11",  "CPO",   "STN-KAKKANAD",        "ZONE-EAST",    "BEAT-KK-01", "car",  "PATROLLING", 10.0089, 76.3419),
    ("unit-ed-12",    "KCH-ED-12",  "ACP",   "STN-EDAPPALLY",       "ZONE-NORTH",   "BEAT-ED-01", "car",  "PATROLLING", 10.0251, 76.3073),
    ("unit-kl-13",    "KCH-KL-13",  "SCPO",  "STN-KALAMASSERY",     "ZONE-NORTH",   "BEAT-KL-01", "car",  "PATROLLING", 10.0553, 76.3219),
    ("unit-cmd-00",   "KCH-CMD-00", "Admin", "STN-COMMISSIONERATE", "ZONE-CENTRAL", "BEAT-MD-01", "car",  "PATROLLING",  9.9798, 76.2764),
    ("unit-res-west", "KCH-RES-W1", "CPO",   "STN-FORT-KOCHI",      "ZONE-WEST",    "BEAT-FK-01", "car",  "RESERVE",     9.9610, 76.2455),
    ("unit-res-cent", "KCH-RES-C1", "SCPO",  "STN-EKM-CENTRAL",     "ZONE-CENTRAL", "BEAT-EC-01", "car",  "RESERVE",     9.9830, 76.2905),
    ("unit-res-isl",  "KCH-RES-I1", "CPO",   "STN-VYPIN",           "ZONE-ISLANDS", "BEAT-VY-01", "car",  "RESERVE",    10.0120, 76.2410),
    ("unit-res-east", "KCH-RES-E1", "CPO",   "STN-VYTTILA",         "ZONE-EAST",    "BEAT-VT-01", "car",  "RESERVE",     9.9696, 76.3211),
    ("unit-res-nort", "KCH-RES-N1", "CPO",   "STN-EDAPPALLY",       "ZONE-NORTH",   "BEAT-ED-01", "car",  "RESERVE",    10.0365, 76.2980),
    ("unit-ec-14",    "KCH-EC-14",  "ASI",   "STN-EKM-CENTRAL",     "ZONE-CENTRAL", "BEAT-PN-01", "car",  "PATROLLING",  9.9640, 76.2840),
]


class SpatialRepository:
    """
    Persistence repository backed by PostgreSQL + PostGIS in production,
    with an optional in-memory mode for isolated unit/API tests.
    """

    def __init__(self, use_memory: bool = False) -> None:
        self.use_memory = use_memory
        self._mem_zones: dict[str, dict[str, Any]] = {}
        self._mem_beats: dict[str, dict[str, Any]] = {}
        self._mem_units: dict[str, dict[str, Any]] = {}
        self._mem_positions: dict[str, dict[str, Any]] = {}
        self._mem_operations: dict[str, dict[str, Any]] = {}
        self._mem_op_units: dict[tuple[str, str], dict[str, Any]] = {}
        self._mem_beat_covers: list[dict[str, Any]] = []
        self._mem_cover_seq: int = 1
        if use_memory:
            self._seed_memory()

    def _seed_memory(self) -> None:
        now = datetime.now(timezone.utc)
        for z in SEED_ZONES:
            self._mem_zones[z["id"]] = dict(z)
        for b in SEED_BEATS:
            self._mem_beats[b["id"]] = dict(b)
        for uid, callsign, rank, stn, zid, bid, prof, duty_status, lat, lon in SEED_UNITS:
            self._mem_units[uid] = {
                "unit_id": uid,
                "callsign": callsign,
                "badge_no": callsign.upper(),
                "auth_email": f"{callsign.lower()}@kochi.police",
                "auth_user_id": None,
                "rank": rank,
                "station_id": stn,
                "zone_id": zid,
                "beat_id": bid,
                "profile_type": prof,
                "duty_status": duty_status,
                "shift_label": "DAY",
                "public_key_pem": None,
                "fcm_token": None,
            }
            self._mem_positions[uid] = {
                "unit_id": uid,
                "lat": lat,
                "lon": lon,
                "speed_kmh": 0.0,
                "source": "SEED",
                "ts": now,
            }

    async def list_zones(self) -> list[dict[str, Any]]:
        if self.use_memory:
            return list(self._mem_zones.values())
        async with get_session_factory()() as session:
            res = await session.execute(
                text("SELECT id, name, ST_AsGeoJSON(boundary::geometry)::json AS boundary FROM zones ORDER BY id")
            )
            return [dict(r._mapping) for r in res]

    async def list_beats(self, zone_id: Optional[str] = None) -> list[dict[str, Any]]:
        if self.use_memory:
            beats = list(self._mem_beats.values())
            if zone_id:
                beats = [b for b in beats if b["zone_id"] == zone_id]
            return sorted(beats, key=lambda x: x["id"])

        where = "WHERE zone_id = :zone_id" if zone_id else ""
        params = {"zone_id": zone_id} if zone_id else {}
        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    f"""
                    SELECT
                        id, name, zone_id, station_id, priority,
                        ST_AsGeoJSON(boundary::geometry)::json AS boundary,
                        ST_Y(ST_Centroid(boundary::geometry)) AS centroid_lat,
                        ST_X(ST_Centroid(boundary::geometry)) AS centroid_lon,
                        ROUND((ST_Area(boundary) / 1000000.0)::numeric, 2)::double precision AS area_km2
                    FROM beats
                    {where}
                    ORDER BY id
                    """
                ),
                params,
            )
            return [dict(r._mapping) for r in res]

    async def compute_vacuum_geojson_postgis(self, covered_beat_ids: list[str], zone_id: Optional[str] = None) -> Optional[dict[str, Any]]:
        """Run PostGIS ST_Difference(ST_Union(all_beats), ST_Union(covered_beats))."""
        if self.use_memory:
            return None

        params: dict[str, Any] = {}
        zone_clause = ""
        if zone_id:
            zone_clause = "WHERE zone_id = :zone_id"
            params["zone_id"] = zone_id

        async with get_session_factory()() as session:
            if covered_beat_ids:
                params["covered_ids"] = covered_beat_ids
                sql = f"""
                    WITH all_area AS (
                        SELECT ST_Union(boundary::geometry) AS geom
                        FROM beats
                        {zone_clause}
                    ),
                    covered_area AS (
                        SELECT ST_Union(boundary::geometry) AS geom
                        FROM beats
                        WHERE id = ANY(:covered_ids)
                        {"AND zone_id = :zone_id" if zone_id else ""}
                    ),
                    vacuum AS (
                        SELECT CASE
                            WHEN c.geom IS NULL THEN a.geom
                            ELSE ST_Difference(a.geom, c.geom)
                        END AS geom
                        FROM all_area a, covered_area c
                    )
                    SELECT ST_AsGeoJSON(geom)::json AS geojson
                    FROM vacuum
                    WHERE geom IS NOT NULL AND NOT ST_IsEmpty(geom)
                """
            else:
                sql = f"""
                    SELECT ST_AsGeoJSON(ST_Union(boundary::geometry))::json AS geojson
                    FROM beats
                    {zone_clause}
                """
            res = await session.execute(text(sql), params)
            row = res.first()
            return row[0] if row and row[0] else None

    async def list_active_op_unit_map(self) -> dict[str, str]:
        """Map unit_id -> active operation_id for all units currently assigned to ACTIVE ops."""
        if self.use_memory:
            mapping: dict[str, str] = {}
            for (oid, uid), _ in self._mem_op_units.items():
                op = self._mem_operations.get(oid)
                if op and op["status"] == "ACTIVE":
                    mapping[uid] = oid
            return mapping

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    SELECT ou.unit_id, ou.operation_id
                    FROM operation_units ou
                    JOIN operations o ON o.id = ou.operation_id
                    WHERE o.status = 'ACTIVE'
                    """
                )
            )
            return {r[0]: r[1] for r in res}

    async def list_active_beat_covers(self) -> list[dict[str, Any]]:
        if self.use_memory:
            return [dict(c) for c in self._mem_beat_covers if c.get("released_at") is None]

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    SELECT id, beat_id, unit_id, operation_id, assigned_by, assigned_at, released_at
                    FROM beat_cover_assignments
                    WHERE released_at IS NULL
                    ORDER BY assigned_at DESC
                    """
                )
            )
            return [dict(r._mapping) for r in res]

    async def assign_reserve_to_beat(
        self,
        beat_id: str,
        unit_id: str,
        *,
        operation_id: Optional[str] = None,
        assigned_by: Optional[str] = None,
    ) -> dict[str, Any]:
        now = datetime.now(timezone.utc)
        if self.use_memory:
            # Release any existing active cover on this beat or by this unit
            for cov in self._mem_beat_covers:
                if cov.get("released_at") is None and (cov["beat_id"] == beat_id or cov["unit_id"] == unit_id):
                    cov["released_at"] = now
            record = {
                "id": self._mem_cover_seq,
                "beat_id": beat_id,
                "unit_id": unit_id,
                "operation_id": operation_id,
                "assigned_by": assigned_by,
                "assigned_at": now,
                "released_at": None,
            }
            self._mem_cover_seq += 1
            self._mem_beat_covers.append(record)
            return dict(record)

        async with get_session_factory()() as session:
            await session.execute(
                text(
                    """
                    UPDATE beat_cover_assignments
                    SET released_at = NOW()
                    WHERE released_at IS NULL AND (beat_id = :beat_id OR unit_id = :unit_id)
                    """
                ),
                {"beat_id": beat_id, "unit_id": unit_id},
            )
            res = await session.execute(
                text(
                    """
                    INSERT INTO beat_cover_assignments (beat_id, unit_id, operation_id, assigned_by)
                    VALUES (:beat_id, :unit_id, :operation_id, :assigned_by)
                    RETURNING id, beat_id, unit_id, operation_id, assigned_by, assigned_at, released_at
                    """
                ),
                {
                    "beat_id": beat_id,
                    "unit_id": unit_id,
                    "operation_id": operation_id,
                    "assigned_by": assigned_by,
                },
            )
            await session.commit()
            return dict(res.first()._mapping)

    async def release_beat_cover(self, beat_id: str) -> int:
        now = datetime.now(timezone.utc)
        if self.use_memory:
            count = 0
            for cov in self._mem_beat_covers:
                if cov.get("released_at") is None and cov["beat_id"] == beat_id:
                    cov["released_at"] = now
                    count += 1
            return count

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    UPDATE beat_cover_assignments
                    SET released_at = NOW()
                    WHERE released_at IS NULL AND beat_id = :beat_id
                    """
                ),
                {"beat_id": beat_id},
            )
            await session.commit()
            return int(res.rowcount or 0)

    async def release_covers_for_operation(self, op_id: str) -> int:
        now = datetime.now(timezone.utc)
        if self.use_memory:
            count = 0
            for cov in self._mem_beat_covers:
                if cov.get("released_at") is None and cov.get("operation_id") == op_id:
                    cov["released_at"] = now
                    count += 1
            return count

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    UPDATE beat_cover_assignments
                    SET released_at = NOW()
                    WHERE released_at IS NULL AND operation_id = :op_id
                    """
                ),
                {"op_id": op_id},
            )
            await session.commit()
            return int(res.rowcount or 0)

    async def update_unit_duty_status(self, unit_id: str, duty_status: str) -> bool:
        if self.use_memory:
            u = self._mem_units.get(unit_id)
            if not u:
                return False
            u["duty_status"] = duty_status
            return True

        async with get_session_factory()() as session:
            res = await session.execute(
                text("UPDATE units SET duty_status = :ds WHERE id = :uid"),
                {"ds": duty_status, "uid": unit_id},
            )
            await session.commit()
            return (res.rowcount or 0) > 0

    async def update_operation_status(self, op_id: str, status: str) -> Optional[dict[str, Any]]:
        if self.use_memory:
            op = self._mem_operations.get(op_id)
            if not op:
                return None
            op["status"] = status
            return dict(op)

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    UPDATE operations
                    SET status = :status, updated_at = NOW()
                    WHERE id = :op_id
                    RETURNING
                        id, title,
                        ST_Y(destination::geometry) AS dest_lat,
                        ST_X(destination::geometry) AS dest_lon,
                        deadline, status, routing_profile, traffic_mode,
                        ST_AsGeoJSON(isochrone::geometry)::json AS isochrone_geojson
                    """
                ),
                {"status": status, "op_id": op_id},
            )
            await session.commit()
            row = res.first()
            return dict(row._mapping) if row else None

    async def list_units_with_positions(self, zone_id: Optional[str] = None) -> list[dict[str, Any]]:
        if self.use_memory:
            op_map = await self.list_active_op_unit_map()
            rows = []
            for uid, u in sorted(self._mem_units.items(), key=lambda x: x[1]["callsign"]):
                if zone_id and u["zone_id"] != zone_id:
                    continue
                pos = self._mem_positions.get(uid, {})
                z = self._mem_zones.get(u["zone_id"], {})
                b = self._mem_beats.get(u.get("beat_id") or "", {})
                rows.append({
                    **u,
                    **pos,
                    "zone_name": z.get("name"),
                    "beat_name": b.get("name"),
                    "active_operation_id": op_map.get(uid),
                })
            return rows

        where = "WHERE u.zone_id = :zone_id" if zone_id else ""
        params = {"zone_id": zone_id} if zone_id else {}
        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    f"""
                    SELECT
                        u.id AS unit_id, u.callsign, u.rank, u.station_id,
                        u.zone_id, z.name AS zone_name,
                        u.beat_id, b.name AS beat_name,
                        u.profile_type, u.duty_status, u.shift_label,
                        u.public_key_pem, u.fcm_token,
                        COALESCE(u.badge_no, UPPER(u.callsign)) AS badge_no,
                        COALESCE(u.auth_email, LOWER(u.callsign) || '@kochi.police') AS auth_email,
                        u.auth_user_id::text AS auth_user_id,
                        ST_Y(lp.geom::geometry) AS lat,
                        ST_X(lp.geom::geometry) AS lon,
                        lp.speed_kmh, lp.source, lp.ts,
                        aop.operation_id AS active_operation_id
                    FROM units u
                    LEFT JOIN zones z ON z.id = u.zone_id
                    LEFT JOIN beats b ON b.id = u.beat_id
                    LEFT JOIN LATERAL (
                        SELECT p.geom, p.speed_kmh, p.source, p.ts
                        FROM positions p
                        WHERE p.unit_id = u.id
                        ORDER BY p.ts DESC
                        LIMIT 1
                    ) lp ON TRUE
                    LEFT JOIN LATERAL (
                        SELECT ou.operation_id
                        FROM operation_units ou
                        JOIN operations o ON o.id = ou.operation_id
                        WHERE ou.unit_id = u.id AND o.status = 'ACTIVE'
                        ORDER BY o.created_at DESC
                        LIMIT 1
                    ) aop ON TRUE
                    {where}
                    ORDER BY u.callsign
                    """
                ),
                params,
            )
            return [dict(r._mapping) for r in res]

    async def get_unit(self, unit_id: str) -> Optional[dict[str, Any]]:
        if self.use_memory:
            u = self._mem_units.get(unit_id)
            if not u:
                return None
            op_map = await self.list_active_op_unit_map()
            z = self._mem_zones.get(u["zone_id"], {})
            b = self._mem_beats.get(u.get("beat_id") or "", {})
            return {
                **u,
                **self._mem_positions.get(unit_id, {}),
                "zone_name": z.get("name"),
                "beat_name": b.get("name"),
                "active_operation_id": op_map.get(unit_id),
            }

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    SELECT
                        u.id AS unit_id, u.callsign, u.rank, u.station_id,
                        u.zone_id, z.name AS zone_name,
                        u.beat_id, b.name AS beat_name,
                        u.profile_type, u.duty_status, u.shift_label,
                        u.public_key_pem, u.fcm_token,
                        COALESCE(u.badge_no, UPPER(u.callsign)) AS badge_no,
                        COALESCE(u.auth_email, LOWER(u.callsign) || '@kochi.police') AS auth_email,
                        u.auth_user_id::text AS auth_user_id,
                        ST_Y(lp.geom::geometry) AS lat,
                        ST_X(lp.geom::geometry) AS lon,
                        lp.speed_kmh, lp.source, lp.ts,
                        aop.operation_id AS active_operation_id
                    FROM units u
                    LEFT JOIN zones z ON z.id = u.zone_id
                    LEFT JOIN beats b ON b.id = u.beat_id
                    LEFT JOIN LATERAL (
                        SELECT p.geom, p.speed_kmh, p.source, p.ts
                        FROM positions p
                        WHERE p.unit_id = u.id
                        ORDER BY p.ts DESC
                        LIMIT 1
                    ) lp ON TRUE
                    LEFT JOIN LATERAL (
                        SELECT ou.operation_id
                        FROM operation_units ou
                        JOIN operations o ON o.id = ou.operation_id
                        WHERE ou.unit_id = u.id AND o.status = 'ACTIVE'
                        ORDER BY o.created_at DESC
                        LIMIT 1
                    ) aop ON TRUE
                    WHERE u.id = :uid
                    LIMIT 1
                    """
                ),
                {"uid": unit_id},
            )
            row = res.first()
            return dict(row._mapping) if row else None

    async def get_unit_by_badge(self, badge_no: str) -> Optional[dict[str, Any]]:
        target = badge_no.strip().upper()
        if not target:
            return None
        if self.use_memory:
            for u in self._mem_units.values():
                if str(u.get("badge_no") or u.get("callsign") or "").upper() == target:
                    return await self.get_unit(u["unit_id"])
            return None

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    SELECT u.id
                    FROM units u
                    WHERE UPPER(COALESCE(u.badge_no, u.callsign)) = :badge
                    LIMIT 1
                    """
                ),
                {"badge": target},
            )
            row = res.first()
            return await self.get_unit(row[0]) if row else None

    async def get_unit_by_auth_user(
        self,
        auth_user_id: Optional[str] = None,
        email: Optional[str] = None,
    ) -> Optional[dict[str, Any]]:
        if self.use_memory:
            if auth_user_id:
                for u in self._mem_units.values():
                    if u.get("auth_user_id") and str(u["auth_user_id"]) == str(auth_user_id):
                        return await self.get_unit(u["unit_id"])
            if email:
                target_email = email.strip().lower()
                for u in self._mem_units.values():
                    if str(u.get("auth_email") or "").lower() == target_email:
                        return await self.get_unit(u["unit_id"])
            return None

        async with get_session_factory()() as session:
            if auth_user_id:
                parsed_uuid: Optional[uuid.UUID] = None
                try:
                    parsed_uuid = uuid.UUID(str(auth_user_id))
                except ValueError:
                    parsed_uuid = None
                if parsed_uuid is not None:
                    res = await session.execute(
                        text("SELECT id FROM units WHERE auth_user_id = CAST(:auth_id AS UUID) LIMIT 1"),
                        {"auth_id": str(parsed_uuid)},
                    )
                    row = res.first()
                    if row:
                        return await self.get_unit(row[0])
            if email:
                res = await session.execute(
                    text(
                        """
                        SELECT id
                        FROM units
                        WHERE LOWER(COALESCE(auth_email, LOWER(callsign) || '@kochi.police')) = :email
                        LIMIT 1
                        """
                    ),
                    {"email": email.strip().lower()},
                )
                row = res.first()
                return await self.get_unit(row[0]) if row else None
        return None

    async def link_unit_auth_user(self, unit_id: str, auth_user_id: str, auth_email: str) -> bool:
        if self.use_memory:
            if unit_id not in self._mem_units:
                return False
            self._mem_units[unit_id]["auth_user_id"] = auth_user_id
            self._mem_units[unit_id]["auth_email"] = auth_email.lower()
            return True

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    UPDATE units
                    SET auth_user_id = CAST(:auth_id AS UUID),
                        auth_email = :email
                    WHERE id = :uid
                    """
                ),
                {"auth_id": auth_user_id, "email": auth_email.lower(), "uid": unit_id},
            )
            await session.commit()
            return (res.rowcount or 0) > 0

    async def register_unit_key(self, unit_id: str, public_key_pem: str) -> bool:
        if self.use_memory:
            if unit_id not in self._mem_units:
                return False
            self._mem_units[unit_id]["public_key_pem"] = public_key_pem
            return True

        async with get_session_factory()() as session:
            res = await session.execute(
                text("UPDATE units SET public_key_pem = :pem WHERE id = :uid"),
                {"pem": public_key_pem, "uid": unit_id},
            )
            await session.commit()
            return (res.rowcount or 0) > 0

    async def set_unit_fcm_token(self, unit_id: str, fcm_token: str) -> bool:
        if self.use_memory:
            if unit_id not in self._mem_units:
                return False
            self._mem_units[unit_id]["fcm_token"] = fcm_token
            return True

        async with get_session_factory()() as session:
            res = await session.execute(
                text("UPDATE units SET fcm_token = :tok WHERE id = :uid"),
                {"tok": fcm_token, "uid": unit_id},
            )
            await session.commit()
            return (res.rowcount or 0) > 0

    async def insert_position(
        self,
        unit_id: str,
        lat: float,
        lon: float,
        speed_kmh: float,
        source: str,
        ts: Optional[datetime] = None,
    ) -> datetime:
        stamp = ts or datetime.now(timezone.utc)
        if self.use_memory:
            self._mem_positions[unit_id] = {
                "unit_id": unit_id,
                "lat": lat,
                "lon": lon,
                "speed_kmh": speed_kmh,
                "source": source,
                "ts": stamp,
            }
            return stamp

        async with get_session_factory()() as session:
            await session.execute(
                text(
                    """
                    INSERT INTO positions (unit_id, ts, geom, speed_kmh, source)
                    VALUES (:uid, :ts, ST_SetSRID(ST_MakePoint(:lon, :lat), 4326)::geography, :spd, :src)
                    """
                ),
                {"uid": unit_id, "ts": stamp, "lon": lon, "lat": lat, "spd": speed_kmh, "src": source},
            )
            await session.commit()
        return stamp

    async def create_operation(
        self,
        title: str,
        dest_lat: float,
        dest_lon: float,
        deadline: datetime,
        routing_profile: str,
        traffic_mode: str,
        isochrone_geojson: Optional[dict[str, Any]],
        unit_ids: list[str],
    ) -> str:
        op_id = f"op-{uuid.uuid4().hex[:8]}"
        if self.use_memory:
            self._mem_operations[op_id] = {
                "id": op_id,
                "title": title,
                "dest_lat": dest_lat,
                "dest_lon": dest_lon,
                "deadline": deadline,
                "status": "ACTIVE",
                "routing_profile": routing_profile,
                "traffic_mode": traffic_mode,
                "isochrone_geojson": isochrone_geojson,
            }
            for uid in unit_ids:
                if uid in self._mem_units:
                    self._mem_op_units[(op_id, uid)] = {
                        "operation_id": op_id,
                        "unit_id": uid,
                        "state": UnitState.ASSIGNED.value,
                        "eta_s": None,
                        "arrived_at": None,
                        "acknowledged_at": None,
                        "route_geojson": None,
                        "suggested_route_geojson": None,
                        "suggested_eta_s": None,
                        "deviation_count": 0,
                        "is_straggler": False,
                        "is_offline": False,
                        "inside_isochrone": False,
                        "distance_to_dest_m": None,
                    }
            return op_id

        ewkt = f"SRID=4326;{polygon_to_wkt(isochrone_geojson)}" if isochrone_geojson else None
        iso_expr = "ST_GeogFromText(:ewkt)" if ewkt else "NULL"
        params: dict[str, Any] = {
            "id": op_id,
            "title": title,
            "lon": dest_lon,
            "lat": dest_lat,
            "deadline": deadline,
            "profile": routing_profile,
            "tmode": traffic_mode,
        }
        if ewkt:
            params["ewkt"] = ewkt
        async with get_session_factory()() as session:
            await session.execute(
                text(
                    f"""
                    INSERT INTO operations (id, title, destination, deadline, isochrone, status, routing_profile, traffic_mode)
                    VALUES (
                        :id, :title,
                        ST_SetSRID(ST_MakePoint(:lon, :lat), 4326)::geography,
                        :deadline,
                        {iso_expr},
                        'ACTIVE', :profile, :tmode
                    )
                    """
                ),
                params,
            )
            for uid in unit_ids:
                await session.execute(
                    text(
                        """
                        INSERT INTO operation_units (operation_id, unit_id, state)
                        VALUES (:op_id, :uid, 'ASSIGNED')
                        ON CONFLICT (operation_id, unit_id) DO NOTHING
                        """
                    ),
                    {"op_id": op_id, "uid": uid},
                )
            await session.commit()
        return op_id

    async def get_operation(self, op_id: str) -> Optional[dict[str, Any]]:
        if self.use_memory:
            return self._mem_operations.get(op_id)

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    SELECT
                        id, title,
                        ST_Y(destination::geometry) AS dest_lat,
                        ST_X(destination::geometry) AS dest_lon,
                        deadline, status, routing_profile, traffic_mode,
                        ST_AsGeoJSON(isochrone::geometry)::json AS isochrone_geojson
                    FROM operations
                    WHERE id = :op_id
                    """
                ),
                {"op_id": op_id},
            )
            row = res.first()
            return dict(row._mapping) if row else None

    async def list_operations(self, active_only: bool = False) -> list[dict[str, Any]]:
        if self.use_memory:
            ops = list(self._mem_operations.values())
            if active_only:
                ops = [o for o in ops if o["status"] == "ACTIVE"]
            return ops

        where = "WHERE status = 'ACTIVE'" if active_only else ""
        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    f"""
                    SELECT
                        id, title,
                        ST_Y(destination::geometry) AS dest_lat,
                        ST_X(destination::geometry) AS dest_lon,
                        deadline, status, routing_profile, traffic_mode,
                        ST_AsGeoJSON(isochrone::geometry)::json AS isochrone_geojson
                    FROM operations
                    {where}
                    ORDER BY created_at DESC
                    """
                )
            )
            return [dict(r._mapping) for r in res]

    async def get_dashboard_ops_and_units(self, recent_limit: int = 10) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
        """
        Batch-fetch ongoing operations + latest closed operations and their
        unit assignments in 2 SQL queries (avoids N+1 roundtrips over WAN Postgres).
        """
        if self.use_memory:
            ops = list(self._mem_operations.values())
            active = [o for o in ops if o["status"] in {"ACTIVE", "PAUSED"}]
            recent = [o for o in ops if o["status"] not in {"ACTIVE", "PAUSED"}][:recent_limit]
            selected = active + recent
            selected_ids = {o["id"] for o in selected}
            ou_rows: list[dict[str, Any]] = []
            for (oid, uid), ou in self._mem_op_units.items():
                if oid in selected_ids:
                    u = self._mem_units.get(uid, {})
                    pos = self._mem_positions.get(uid, {})
                    ou_rows.append({**u, **pos, **ou})
            return selected, ou_rows

        async with get_session_factory()() as session:
            ops_res = await session.execute(
                text(
                    """
                    (
                        SELECT
                            id, title,
                            ST_Y(destination::geometry) AS dest_lat,
                            ST_X(destination::geometry) AS dest_lon,
                            deadline, status, routing_profile, traffic_mode, created_at
                        FROM operations
                        WHERE status IN ('ACTIVE', 'PAUSED')
                        ORDER BY created_at DESC
                    )
                    UNION ALL
                    (
                        SELECT
                            id, title,
                            ST_Y(destination::geometry) AS dest_lat,
                            ST_X(destination::geometry) AS dest_lon,
                            deadline, status, routing_profile, traffic_mode, created_at
                        FROM operations
                        WHERE status NOT IN ('ACTIVE', 'PAUSED')
                        ORDER BY created_at DESC
                        LIMIT :recent_limit
                    )
                    """
                ),
                {"recent_limit": recent_limit},
            )
            op_rows = [dict(r._mapping) for r in ops_res]
            if not op_rows:
                return [], []

            op_ids = [o["id"] for o in op_rows]
            ou_res = await session.execute(
                text(
                    """
                    SELECT
                        ou.operation_id, ou.unit_id, ou.state, ou.eta_s,
                        ou.is_straggler, ou.is_offline, ou.inside_isochrone,
                        (ou.suggested_route_geojson IS NOT NULL AND ou.suggested_eta_s IS NOT NULL) AS has_reroute,
                        ou.suggested_eta_s,
                        u.callsign, u.zone_id,
                        lp.ts
                    FROM operation_units ou
                    JOIN units u ON u.id = ou.unit_id
                    LEFT JOIN latest_positions lp ON lp.unit_id = ou.unit_id
                    WHERE ou.operation_id = ANY(:op_ids)
                    """
                ),
                {"op_ids": op_ids},
            )
            ou_rows = [dict(r._mapping) for r in ou_res]
            return op_rows, ou_rows

    async def update_operation_destination_and_isochrone(
        self,
        op_id: str,
        dest_lat: Optional[float] = None,
        dest_lon: Optional[float] = None,
        deadline: Optional[datetime] = None,
        isochrone_geojson: Optional[dict[str, Any]] = None,
        traffic_mode: Optional[str] = None,
        unit_ids: Optional[list[str]] = None,
    ) -> None:
        if self.use_memory:
            op = self._mem_operations.get(op_id)
            if not op:
                return
            if dest_lat is not None:
                op["dest_lat"] = dest_lat
            if dest_lon is not None:
                op["dest_lon"] = dest_lon
            if deadline is not None:
                op["deadline"] = deadline
            if isochrone_geojson is not None:
                op["isochrone_geojson"] = isochrone_geojson
            if traffic_mode is not None:
                op["traffic_mode"] = traffic_mode
            if unit_ids is not None:
                for uid in unit_ids:
                    if uid in self._mem_units and (op_id, uid) not in self._mem_op_units:
                        self._mem_op_units[(op_id, uid)] = {
                            "operation_id": op_id,
                            "unit_id": uid,
                            "state": UnitState.ASSIGNED.value,
                            "eta_s": None,
                            "arrived_at": None,
                            "acknowledged_at": None,
                            "route_geojson": None,
                            "suggested_route_geojson": None,
                            "suggested_eta_s": None,
                            "deviation_count": 0,
                            "is_straggler": False,
                            "is_offline": False,
                            "inside_isochrone": False,
                            "distance_to_dest_m": None,
                        }
            return

        set_clauses: list[str] = ["updated_at = NOW()"]
        params: dict[str, Any] = {"op_id": op_id}
        if dest_lat is not None and dest_lon is not None:
            set_clauses.append("destination = ST_SetSRID(ST_MakePoint(:lon, :lat), 4326)::geography")
            params["lat"] = dest_lat
            params["lon"] = dest_lon
        if deadline is not None:
            set_clauses.append("deadline = :deadline")
            params["deadline"] = deadline
        if isochrone_geojson is not None:
            set_clauses.append("isochrone = ST_GeogFromText(:ewkt)")
            params["ewkt"] = f"SRID=4326;{polygon_to_wkt(isochrone_geojson)}"
        if traffic_mode is not None:
            set_clauses.append("traffic_mode = :tmode")
            params["tmode"] = traffic_mode

        async with get_session_factory()() as session:
            await session.execute(
                text(f"UPDATE operations SET {', '.join(set_clauses)} WHERE id = :op_id"),
                params,
            )
            if unit_ids is not None:
                for uid in unit_ids:
                    await session.execute(
                        text(
                            """
                            INSERT INTO operation_units (operation_id, unit_id, state)
                            VALUES (:op_id, :uid, 'ASSIGNED')
                            ON CONFLICT (operation_id, unit_id) DO NOTHING
                            """
                        ),
                        {"op_id": op_id, "uid": uid},
                    )
            await session.commit()

    async def get_operation_units(self, op_id: str) -> list[dict[str, Any]]:
        if self.use_memory:
            out = []
            for (oid, uid), ou in self._mem_op_units.items():
                if oid == op_id:
                    u = self._mem_units.get(uid, {})
                    pos = self._mem_positions.get(uid, {})
                    out.append({**u, **pos, **ou})
            return sorted(out, key=lambda x: x.get("callsign", ""))

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    SELECT
                        ou.operation_id, ou.unit_id, ou.state, ou.eta_s, ou.arrived_at,
                        ou.acknowledged_at, ou.route_geojson, ou.suggested_route_geojson,
                        ou.suggested_eta_s, ou.deviation_count, ou.is_straggler, ou.is_offline,
                        ou.inside_isochrone, ou.distance_to_dest_m,
                        u.callsign, u.rank, u.station_id, u.zone_id, u.profile_type, u.public_key_pem,
                        lp.lat, lp.lon, lp.speed_kmh, lp.source, lp.ts
                    FROM operation_units ou
                    JOIN units u ON ou.unit_id = u.id
                    LEFT JOIN latest_positions lp ON u.id = lp.unit_id
                    WHERE ou.operation_id = :op_id
                    ORDER BY u.callsign
                    """
                ),
                {"op_id": op_id},
            )
            return [dict(r._mapping) for r in res]

    async def get_active_operation_for_unit(self, unit_id: str) -> Optional[str]:
        if self.use_memory:
            for (oid, uid), _ in self._mem_op_units.items():
                op = self._mem_operations.get(oid)
                if uid == unit_id and op and op["status"] == "ACTIVE":
                    return oid
            return None

        async with get_session_factory()() as session:
            res = await session.execute(
                text(
                    """
                    SELECT ou.operation_id
                    FROM operation_units ou
                    JOIN operations o ON o.id = ou.operation_id
                    WHERE ou.unit_id = :uid AND o.status = 'ACTIVE'
                    ORDER BY o.created_at DESC
                    LIMIT 1
                    """
                ),
                {"uid": unit_id},
            )
            row = res.first()
            return row[0] if row else None

    async def upsert_operation_unit_state(
        self,
        op_id: str,
        unit_id: str,
        **fields: Any,
    ) -> None:
        if self.use_memory:
            row = self._mem_op_units.get((op_id, unit_id))
            if row:
                row.update({k: v for k, v in fields.items()})
            return

        allowed = {
            "state",
            "eta_s",
            "arrived_at",
            "acknowledged_at",
            "route_geojson",
            "suggested_route_geojson",
            "suggested_eta_s",
            "deviation_count",
            "is_straggler",
            "is_offline",
            "inside_isochrone",
            "distance_to_dest_m",
        }
        updates = {k: v for k, v in fields.items() if k in allowed}
        if not updates:
            return

        set_clauses = []
        params: dict[str, Any] = {"op_id": op_id, "uid": unit_id}
        for k, v in updates.items():
            if k in ("route_geojson", "suggested_route_geojson"):
                set_clauses.append(f"{k} = CAST(:{k} AS jsonb)")
                params[k] = json.dumps(v) if v is not None else None
            else:
                set_clauses.append(f"{k} = :{k}")
                params[k] = v
        set_clauses.append("updated_at = NOW()")
        sql = f"UPDATE operation_units SET {', '.join(set_clauses)} WHERE operation_id = :op_id AND unit_id = :uid"
        async with get_session_factory()() as session:
            await session.execute(text(sql), params)
            await session.commit()

    async def check_unit_spatial_status(
        self,
        op: dict[str, Any],
        unit_lat: float,
        unit_lon: float,
        geofence_radius_m: float = 50.0,
    ) -> tuple[bool, bool, float]:
        """
        Evaluate `(inside_isochrone, within_arrival_geofence, distance_to_dest_m)`
        using PostGIS `ST_Within` & `ST_DWithin` when connected to PostgreSQL,
        or Shapely `within` + haversine in memory-test mode.
        """
        dest_lat = float(op["dest_lat"])
        dest_lon = float(op["dest_lon"])
        iso_geojson = op.get("isochrone_geojson")

        if self.use_memory:
            inside = point_in_geojson_polygon(unit_lat, unit_lon, iso_geojson)
            dist_m = haversine_m(unit_lat, unit_lon, dest_lat, dest_lon)
            return inside, dist_m <= geofence_radius_m, round(dist_m, 2)

        async with get_session_factory()() as session:
            inside = False
            if iso_geojson:
                poly_wkt = polygon_to_wkt(iso_geojson)
                inside = await check_point_within_polygon_postgis(session, unit_lat, unit_lon, poly_wkt)
            within_geo, dist_m = await check_within_geofence_postgis(
                session, unit_lat, unit_lon, dest_lat, dest_lon, radius_m=geofence_radius_m
            )
            return inside, within_geo, round(dist_m, 2)
