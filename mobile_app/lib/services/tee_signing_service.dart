import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

import 'isochrone_api_client.dart';

class TeeSigningException implements Exception {
  TeeSigningException(this.message);

  final String message;

  @override
  String toString() => message;
}

class SignedNonceResult {
  const SignedNonceResult({
    required this.signatureB64,
    required this.modeLabel,
  });

  final String signatureB64;
  final String modeLabel;
}

/// Hardware-backed arrival nonce signer.
///
/// On Android: prompts officer via `local_auth` (biometric or device PIN/pattern),
/// then signs the server-issued nonce with an ECDSA P-256 (`secp256r1`) keypair
/// generated inside `AndroidKeyStore`. Registers the SPKI PEM public key with
/// `/api/v1/units/{unitId}/register-key`.
class TeeSigningService {
  TeeSigningService({LocalAuthentication? localAuth})
      : _localAuth = localAuth ?? LocalAuthentication();

  static const MethodChannel _channel = MethodChannel('com.example.mobile_app/tee');

  final LocalAuthentication _localAuth;
  final Set<String> _registeredUnits = <String>{};

  String _aliasForUnit(String unitId) => 'kcp_arrival_p256_$unitId';

  Future<SignedNonceResult> signArrivalNonce({
    required IsochroneApiClient api,
    required String opId,
    required String unitId,
    required String nonce,
  }) async {
    final isAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    if (!isAndroid) {
      final sig = await api.mockTeeSign(opId, unitId, nonce);
      return SignedNonceResult(signatureB64: sig, modeLabel: 'Mock TEE (non-Android)');
    }

    // 1. Prompt officer with biometric / device credential if available.
    try {
      final canAuth = await _localAuth.canCheckBiometrics || await _localAuth.isDeviceSupported();
      if (canAuth) {
        final ok = await _localAuth.authenticate(
          localizedReason: 'Verify identity to confirm arrival inside 50m geofence',
          options: const AuthenticationOptions(
            biometricOnly: false,
            stickyAuth: true,
          ),
        );
        if (!ok) {
          throw TeeSigningException('Biometric/PIN verification cancelled.');
        }
      }
    } on TeeSigningException {
      rethrow;
    } on PlatformException catch (e) {
      throw TeeSigningException(e.message ?? 'Device authentication failed.');
    }

    // 2. Ensure Android Keystore P-256 key exists & register public key once per session.
    final alias = _aliasForUnit(unitId);
    if (!_registeredUnits.contains(unitId)) {
      final pem = await _channel.invokeMethod<String>(
        'getOrCreatePublicKeyPem',
        {'alias': alias},
      );
      if (pem == null || !pem.contains('BEGIN PUBLIC KEY')) {
        throw TeeSigningException('Failed to export Android Keystore public key.');
      }
      await api.registerUnitKey(unitId, pem);
      _registeredUnits.add(unitId);
    }

    // 3. Sign nonce inside Android Keystore (ASN.1 DER ECDSA P-256 SHA-256).
    final sigB64 = await _channel.invokeMethod<String>(
      'signNonce',
      {'alias': alias, 'nonce': nonce},
    );
    if (sigB64 == null || sigB64.isEmpty) {
      throw TeeSigningException('Android Keystore returned empty signature.');
    }
    return SignedNonceResult(
      signatureB64: sigB64,
      modeLabel: 'Android Keystore ECDSA P-256',
    );
  }
}
