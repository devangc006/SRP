from datetime import datetime
from enum import Enum
from typing import Any, Optional

from pydantic import BaseModel, Field


class UnitState(str, Enum):
    ASSIGNED = "ASSIGNED"
    ACKNOWLEDGED = "ACKNOWLEDGED"
    EN_ROUTE = "EN_ROUTE"
    INSIDE_ISOCHRONE = "INSIDE_ISOCHRONE"
    ARRIVED = "ARRIVED"


class TrafficMode(str, Enum):
    SIMULATED = "SIMULATED"
    LIVE_TOMTOM = "LIVE_TOMTOM"
    LIVE_HERE = "LIVE_HERE"


class RoutingProfile(str, Enum):
    CAR = "car"
    FOOT = "foot"


class TelemetryIn(BaseModel):
    """Telemetry frame pushed by Flutter app or web Officer simulator every 5-10s."""

    unit_id: str
    lat: float = Field(..., ge=-90, le=90)
    lon: float = Field(..., ge=-180, le=180)
    speed_kmh: float = Field(0.0, ge=0.0, le=220.0)
    source: str = Field("FLUTTER_GPS", description="GPS, SIMULATOR, or MANUAL_OVERRIDE")
    siren_active: bool = True
    ts: Optional[datetime] = None


class OperationCreate(BaseModel):
    """Payload to create a convergence operation and compute initial isochrone."""

    title: str = Field(..., min_length=3, max_length=256)
    dest_lat: float = Field(..., ge=8.0, le=13.0)
    dest_lon: float = Field(..., ge=74.0, le=78.0)
    deadline_minutes: float = Field(15.0, gt=1.0, le=180.0)
    unit_ids: list[str] = Field(default_factory=list)
    routing_profile: RoutingProfile = RoutingProfile.CAR


class OperationRelocate(BaseModel):
    """Payload to relocate the rendezvous point or update deadline/assignments."""

    dest_lat: float = Field(..., ge=8.0, le=13.0)
    dest_lon: float = Field(..., ge=74.0, le=78.0)
    deadline_minutes: Optional[float] = Field(None, gt=1.0, le=180.0)
    unit_ids: Optional[list[str]] = None


class UnitRegisterKeyIn(BaseModel):
    """Register or rotate a unit's ECC P-256 public key (SPKI PEM)."""

    public_key_pem: str


class ArrivalChallengeOut(BaseModel):
    """Single-use cryptographic nonce challenge for Android Keystore / WebCrypto P-256."""

    nonce: str
    operation_id: str
    unit_id: str
    expires_at: datetime
    geofence_radius_m: float
    within_geofence: bool
    distance_to_dest_m: float


class ArrivalVerifyIn(BaseModel):
    """Signed arrival confirmation payload."""

    nonce: str
    signature_b64: str = Field(..., description="Base64-encoded ECDSA P-256 SHA-256 signature over the nonce")


class MockTeeSignIn(BaseModel):
    """Web simulator helper payload mirroring Android Keystore ECDSA P-256 signing."""

    nonce: str


class MockTeeSignOut(BaseModel):
    nonce: str
    signature_b64: str
    public_key_pem: str


class TrafficModeUpdate(BaseModel):
    mode: TrafficMode
    preset: Optional[str] = Field(None, description="KOCHI_PEAK, KOCHI_OFF_PEAK, or BRIDGE_LOCKDOWN")


class CorridorCongestionIn(BaseModel):
    corridor_id: str
    congestion_factor: float = Field(..., ge=1.0, le=6.0, description="1.0 = free flow, >2.5 = heavy jam")


class SimulatorControlIn(BaseModel):
    action: str = Field(..., description="start, stop, move_unit, inject_straggler, clear_straggler, reset")
    unit_id: Optional[str] = None
    lat: Optional[float] = None
    lon: Optional[float] = None
    speed_kmh: Optional[float] = None


class RerouteSuggestionOut(BaseModel):
    available: bool
    current_eta_s: Optional[float] = None
    suggested_eta_s: Optional[float] = None
    time_saved_s: Optional[float] = None
    suggested_route_geojson: Optional[dict[str, Any]] = None


class UnitSnapshotOut(BaseModel):
    """Full unit operational snapshot for Supervisory/Admin views."""

    unit_id: str
    callsign: str
    rank: str
    station_id: str
    zone_id: str
    profile_type: str
    lat: Optional[float] = None
    lon: Optional[float] = None
    speed_kmh: float = 0.0
    last_seen: Optional[datetime] = None
    last_seen_age_s: Optional[float] = None
    state: Optional[UnitState] = None
    eta_s: Optional[float] = None
    inside_isochrone: bool = False
    is_straggler: bool = False
    is_offline: bool = False
    distance_to_dest_m: Optional[float] = None
    route_geojson: Optional[dict[str, Any]] = None
    reroute_suggestion: Optional[RerouteSuggestionOut] = None
    arrived_at: Optional[datetime] = None


class PeerSnapshotOut(BaseModel):
    """Strictly filtered peer view for field officers (quantized ~75m position, no history/analytics)."""

    unit_id: str
    callsign: str
    rank: str
    zone_id: str
    status: str
    approx_lat: Optional[float] = None
    approx_lon: Optional[float] = None
    is_straggler: bool = False
    is_offline: bool = False


class ConvergenceSummaryOut(BaseModel):
    total_assigned: int
    arrived: int
    inside_isochrone: int
    en_route: int
    acknowledged: int
    assigned: int
    stragglers: int
    offline: int
    connected_ws_units: int
    summary_text: str


class OperationStateOut(BaseModel):
    id: str
    title: str
    dest_lat: float
    dest_lon: float
    deadline: datetime
    remaining_s: float
    status: str
    routing_profile: str
    traffic_mode: str
    traffic_source_label: str
    isochrone_geojson: Optional[dict[str, Any]] = None
    euclidean_circle_geojson: Optional[dict[str, Any]] = None
    summary: ConvergenceSummaryOut
    units: list[UnitSnapshotOut] = Field(default_factory=list)
