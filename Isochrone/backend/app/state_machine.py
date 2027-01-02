import base64
import secrets
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import Optional

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.asymmetric.utils import encode_dss_signature

from .config import get_settings
from .schemas import UnitState


@dataclass
class NonceChallenge:
    nonce: str
    operation_id: str
    unit_id: str
    expires_at: datetime
    used: bool = False


class MockTeeKeystore:
    """
    In-memory mock TEE keystore generating ECC P-256 keypairs for web browser
    testing when Android Keystore hardware attestation is unavailable.
    """

    def __init__(self) -> None:
        self._private_keys: dict[str, ec.EllipticCurvePrivateKey] = {}

    def get_or_create_keypair(self, unit_id: str) -> tuple[ec.EllipticCurvePrivateKey, str]:
        if unit_id not in self._private_keys:
            self._private_keys[unit_id] = ec.generate_private_key(ec.SECP256R1())
        priv = self._private_keys[unit_id]
        pub_pem = priv.public_key().public_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PublicFormat.SubjectPublicKeyInfo,
        ).decode("utf-8")
        return priv, pub_pem

    def sign_nonce(self, unit_id: str, nonce: str) -> tuple[str, str]:
        priv, pub_pem = self.get_or_create_keypair(unit_id)
        sig_der = priv.sign(nonce.encode("utf-8"), ec.ECDSA(hashes.SHA256()))
        return base64.b64encode(sig_der).decode("ascii"), pub_pem


def verify_p256_signature(public_key_pem: str, nonce: str, signature_b64: str) -> bool:
    """
    Verify an ECDSA P-256 SHA-256 signature over `nonce`.
    Supports both ASN.1 DER signatures (Android Keystore / Python cryptography)
    and 64-byte IEEE P1363 raw (r || s) signatures (Browser WebCrypto subtle.sign).
    """
    if not public_key_pem or not nonce or not signature_b64:
        return False

    try:
        public_key = serialization.load_pem_public_key(public_key_pem.encode("utf-8"))
        if not isinstance(public_key, ec.EllipticCurvePublicKey):
            return False
        raw_sig = base64.b64decode(signature_b64, validate=True)
    except Exception:
        return False

    payload = nonce.encode("utf-8")

    # Convert WebCrypto 64-byte IEEE P1363 (r || s) to ASN.1 DER if needed
    candidate_sigs = [raw_sig]
    if len(raw_sig) == 64:
        r = int.from_bytes(raw_sig[:32], "big")
        s = int.from_bytes(raw_sig[32:], "big")
        candidate_sigs.append(encode_dss_signature(r, s))

    for sig in candidate_sigs:
        try:
            public_key.verify(sig, payload, ec.ECDSA(hashes.SHA256()))
            return True
        except InvalidSignature:
            continue
        except Exception:
            continue
    return False


class ConvergenceStateMachine:
    """
    Manages unit state transitions:
    ASSIGNED -> ACKNOWLEDGED -> EN_ROUTE -> INSIDE_ISOCHRONE -> ARRIVED
    plus dynamic STRAGGLER and OFFLINE evaluation and single-use nonce tracking.
    """

    def __init__(self) -> None:
        self._nonces: dict[str, NonceChallenge] = {}
        self.mock_tee = MockTeeKeystore()

    @staticmethod
    def compute_flags(
        state: UnitState,
        eta_s: Optional[float],
        remaining_s: float,
        last_seen: Optional[datetime],
        now: Optional[datetime] = None,
    ) -> tuple[bool, bool]:
        """Compute dynamic (is_straggler, is_offline) flags."""
        settings = get_settings()
        ref_now = now or datetime.now(timezone.utc)

        is_offline = False
        if last_seen is not None:
            age_s = (ref_now - last_seen).total_seconds()
            is_offline = age_s > settings.offline_heartbeat_timeout_s

        is_straggler = False
        if state != UnitState.ARRIVED and eta_s is not None:
            is_straggler = eta_s > max(0.0, remaining_s)

        return is_straggler, is_offline

    @staticmethod
    def transition_on_acknowledge(current_state: UnitState) -> UnitState:
        if current_state == UnitState.ASSIGNED:
            return UnitState.ACKNOWLEDGED
        return current_state

    @staticmethod
    def transition_on_telemetry(
        current_state: UnitState,
        speed_kmh: float,
        inside_isochrone: bool,
    ) -> UnitState:
        """
        Advance unit state on telemetry update.
        Never transitions to ARRIVED automatically (requires geofence + P-256 nonce).
        """
        if current_state == UnitState.ARRIVED:
            return UnitState.ARRIVED

        if current_state == UnitState.ASSIGNED:
            # Stay ASSIGNED until explicitly acknowledged, unless already inside or moving fast
            if inside_isochrone and speed_kmh > 1.0:
                return UnitState.INSIDE_ISOCHRONE
            return UnitState.ASSIGNED

        if inside_isochrone:
            return UnitState.INSIDE_ISOCHRONE

        if current_state in (UnitState.ACKNOWLEDGED, UnitState.INSIDE_ISOCHRONE):
            if speed_kmh > 1.0 or current_state == UnitState.INSIDE_ISOCHRONE:
                return UnitState.EN_ROUTE
            return current_state

        return UnitState.EN_ROUTE

    def issue_arrival_nonce(self, operation_id: str, unit_id: str) -> NonceChallenge:
        settings = get_settings()
        now = datetime.now(timezone.utc)
        # Prune expired or consumed nonces to prevent unbounded memory growth.
        stale = [k for k, v in self._nonces.items() if v.used or now > v.expires_at]
        for k in stale:
            self._nonces.pop(k, None)
        nonce = secrets.token_urlsafe(32)
        challenge = NonceChallenge(
            nonce=nonce,
            operation_id=operation_id,
            unit_id=unit_id,
            expires_at=now + timedelta(seconds=settings.nonce_ttl_seconds),
            used=False,
        )
        self._nonces[nonce] = challenge
        return challenge

    def verify_arrival(
        self,
        operation_id: str,
        unit_id: str,
        nonce: str,
        signature_b64: str,
        public_key_pem: Optional[str],
        within_geofence: bool,
        now: Optional[datetime] = None,
    ) -> tuple[bool, str]:
        """
        Verify arrival prerequisites:
        1. Unit must be within 50m arrival geofence (`ST_Within` / `ST_DWithin`).
        2. Single-use nonce must exist, match (operation_id, unit_id), be unexpired & unused.
        3. Signature must validate against unit's ECC P-256 public key.
        """
        if not within_geofence:
            return False, "Unit is outside the 50m arrival geofence"

        challenge = self._nonces.get(nonce)
        if challenge is None:
            return False, "Invalid or unknown arrival nonce"

        if challenge.operation_id != operation_id or challenge.unit_id != unit_id:
            return False, "Nonce does not match operation or unit"

        if challenge.used:
            return False, "Arrival nonce has already been consumed"

        ref_now = now or datetime.now(timezone.utc)
        if ref_now > challenge.expires_at:
            return False, "Arrival nonce has expired"

        if not public_key_pem:
            return False, "Unit has no registered ECC P-256 public key"

        if not verify_p256_signature(public_key_pem, nonce, signature_b64):
            return False, "Invalid ECC P-256 signature"

        challenge.used = True
        return True, "Arrival cryptographically verified within geofence"
