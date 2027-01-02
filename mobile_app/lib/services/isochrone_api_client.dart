import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config/api_config.dart';

class ApiException implements Exception {
  ApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => statusCode != null ? 'HTTP $statusCode: $message' : message;
}

class ArrivalChallenge {
  const ArrivalChallenge({
    required this.nonce,
    required this.withinGeofence,
    required this.distanceToDestM,
    required this.geofenceRadiusM,
  });

  final String nonce;
  final bool withinGeofence;
  final double distanceToDestM;
  final double geofenceRadiusM;

  factory ArrivalChallenge.fromJson(Map<String, dynamic> json) {
    return ArrivalChallenge(
      nonce: (json['nonce'] ?? '').toString(),
      withinGeofence: json['within_geofence'] == true,
      distanceToDestM: ((json['distance_to_dest_m'] as num?) ?? double.infinity).toDouble(),
      geofenceRadiusM: ((json['geofence_radius_m'] as num?) ?? 50.0).toDouble(),
    );
  }
}

/// Officer-scoped REST & WebSocket client for the FastAPI Isochrone Engine.
/// Sends the Supabase Auth JWT issued by `/api/v1/auth/login` as a Bearer token.
class IsochroneApiClient {
  IsochroneApiClient({
    String? apiBaseUrl,
    String? wsBaseUrl,
    this._accessToken,
    http.Client? httpClient,
  })  : apiBaseUrl = apiBaseUrl ?? ApiConfig.apiBaseUrl,
        wsBaseUrl = wsBaseUrl ?? ApiConfig.wsBaseUrl,
        _http = httpClient ?? http.Client();

  final String apiBaseUrl;
  final String wsBaseUrl;
  String? _accessToken;
  final http.Client _http;

  static const Duration _timeout = Duration(seconds: 12);

  void setAccessToken(String? token) {
    _accessToken = token;
  }

  Map<String, String> _headers() {
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (_accessToken != null && _accessToken!.isNotEmpty) {
      headers['Authorization'] = 'Bearer $_accessToken';
    }
    return headers;
  }

  Uri _uri(String path) => Uri.parse('$apiBaseUrl$path');

  Future<Map<String, dynamic>> _requestJson(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final uri = _uri(path);
    final headers = _headers();
    late http.Response resp;

    switch (method) {
      case 'GET':
        resp = await _http.get(uri, headers: headers).timeout(_timeout);
      case 'POST':
        resp = await _http
            .post(uri, headers: headers, body: body != null ? jsonEncode(body) : null)
            .timeout(_timeout);
      default:
        throw ApiException('Unsupported HTTP method: $method');
    }

    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      String detail = resp.body;
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map && decoded['detail'] != null) {
          detail = decoded['detail'].toString();
        }
      } catch (_) {
        // Keep raw body.
      }
      throw ApiException(detail.isNotEmpty ? detail : 'Request failed', statusCode: resp.statusCode);
    }

    if (resp.body.isEmpty) return const {};
    final decoded = jsonDecode(resp.body);
    return decoded is Map<String, dynamic> ? decoded : {'data': decoded};
  }

  Future<Map<String, dynamic>> getOfficerTacticalView(String unitId) {
    return _requestJson('GET', '/api/v1/units/$unitId/tactical-view');
  }

  Future<void> acknowledgeOperation(String opId, String unitId) async {
    await _requestJson('POST', '/api/v1/operations/$opId/units/$unitId/acknowledge');
  }

  Future<void> acceptReroute(String opId, String unitId) async {
    await _requestJson('POST', '/api/v1/operations/$opId/units/$unitId/accept-reroute');
  }

  Future<ArrivalChallenge> requestArrivalChallenge(String opId, String unitId) async {
    final json = await _requestJson(
      'POST',
      '/api/v1/operations/$opId/units/$unitId/arrival-challenge',
    );
    return ArrivalChallenge.fromJson(json);
  }

  Future<String> mockTeeSign(String opId, String unitId, String nonce) async {
    final json = await _requestJson(
      'POST',
      '/api/v1/operations/$opId/units/$unitId/mock-tee-sign',
      body: {'nonce': nonce},
    );
    return (json['signature_b64'] ?? '').toString();
  }

  Future<void> verifyArrival({
    required String opId,
    required String unitId,
    required String nonce,
    required String signatureB64,
  }) async {
    await _requestJson(
      'POST',
      '/api/v1/operations/$opId/units/$unitId/arrive',
      body: {'nonce': nonce, 'signature_b64': signatureB64},
    );
  }

  Future<void> registerUnitKey(String unitId, String publicKeyPem) async {
    await _requestJson(
      'POST',
      '/api/v1/units/$unitId/register-key',
      body: {'public_key_pem': publicKeyPem},
    );
  }

  Future<void> registerFcmToken(String unitId, String fcmToken) async {
    await _requestJson(
      'POST',
      '/api/v1/units/$unitId/fcm-token',
      body: {'fcm_token': fcmToken},
    );
  }

  Future<void> postTelemetry({
    required String unitId,
    required double lat,
    required double lon,
    required double speedKmh,
    String source = 'FLUTTER_GPS',
    bool sirenActive = true,
    String? activity,
    double? activityConfidence,
    double? gpsAccuracyM,
    int? batteryPct,
    String? sensorHealth,
  }) async {
    final payload = <String, dynamic>{
      'unit_id': unitId,
      'lat': lat,
      'lon': lon,
      'speed_kmh': speedKmh,
      'source': source,
      'siren_active': sirenActive,
    };
    if (activity != null && activity.isNotEmpty) {
      payload['activity'] = activity;
    }
    if (activityConfidence != null) {
      payload['activity_confidence'] = activityConfidence;
    }
    if (gpsAccuracyM != null) {
      payload['gps_accuracy_m'] = gpsAccuracyM;
    }
    if (batteryPct != null && batteryPct >= 0) {
      payload['battery_pct'] = batteryPct;
    }
    if (sensorHealth != null && sensorHealth.isNotEmpty) {
      payload['sensor_health'] = sensorHealth;
    }
    await _requestJson(
      'POST',
      '/api/v1/units/telemetry',
      body: payload,
    );
  }

  WebSocketChannel connectUnitWs(String unitId) {
    final base = Uri.parse('$wsBaseUrl/ws/v1/units/$unitId');
    final uri = (_accessToken != null && _accessToken!.isNotEmpty)
        ? base.replace(queryParameters: {'token': _accessToken!})
        : base;
    return WebSocketChannel.connect(uri);
  }

  void dispose() {
    _http.close();
  }
}
