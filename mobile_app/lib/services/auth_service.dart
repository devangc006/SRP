import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../config/api_config.dart';

class AuthException implements Exception {
  AuthException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class AuthUser {
  const AuthUser({
    required this.unitId,
    required this.badgeNo,
    required this.callsign,
    required this.rank,
    required this.stationId,
    required this.zoneId,
    required this.profileType,
    required this.role,
  });

  final String unitId;
  final String badgeNo;
  final String callsign;
  final String rank;
  final String stationId;
  final String zoneId;
  final String profileType;
  final String role;

  factory AuthUser.fromJson(Map<String, dynamic> json) {
    return AuthUser(
      unitId: (json['unit_id'] ?? '').toString(),
      badgeNo: (json['badge_no'] ?? json['callsign'] ?? '').toString(),
      callsign: (json['callsign'] ?? '').toString(),
      rank: (json['rank'] ?? '').toString(),
      stationId: (json['station_id'] ?? '').toString(),
      zoneId: (json['zone_id'] ?? '').toString(),
      profileType: (json['profile_type'] ?? 'car').toString(),
      role: (json['role'] ?? 'OFFICER').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'unit_id': unitId,
        'badge_no': badgeNo,
        'callsign': callsign,
        'rank': rank,
        'station_id': stationId,
        'zone_id': zoneId,
        'profile_type': profileType,
        'role': role,
      };
}

class AuthSession {
  const AuthSession({
    required this.accessToken,
    required this.refreshToken,
    required this.user,
  });

  final String accessToken;
  final String refreshToken;
  final AuthUser user;
}

/// Manages officer authentication via the FastAPI Auth Gateway (`/api/v1/auth/*`).
/// Tokens are persisted using platform secure storage (Android Keystore-backed).
class AuthService {
  AuthService({
    String? apiBaseUrl,
    http.Client? httpClient,
    FlutterSecureStorage? storage,
  })  : apiBaseUrl = apiBaseUrl ?? ApiConfig.apiBaseUrl,
        _http = httpClient ?? http.Client(),
        _storage = storage ?? const FlutterSecureStorage();

  final String apiBaseUrl;
  final http.Client _http;
  final FlutterSecureStorage _storage;

  static const _kAccess = 'kcp_access_token';
  static const _kRefresh = 'kcp_refresh_token';
  static const _kUser = 'kcp_auth_user';
  static const Duration _timeout = Duration(seconds: 12);

  String _extractError(http.Response resp, String fallback) {
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map && decoded['detail'] != null) {
        return decoded['detail'].toString();
      }
    } catch (_) {
      // Ignore parse error.
    }
    return fallback;
  }

  Future<void> _saveSession(AuthSession session) async {
    await _storage.write(key: _kAccess, value: session.accessToken);
    await _storage.write(key: _kRefresh, value: session.refreshToken);
    await _storage.write(key: _kUser, value: jsonEncode(session.user.toJson()));
  }

  Future<AuthSession> login({
    required String badgeNo,
    required String password,
  }) async {
    final uri = Uri.parse('$apiBaseUrl/api/v1/auth/login');
    late http.Response resp;
    try {
      resp = await _http
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'badge_no': badgeNo.trim().toUpperCase(),
              'password': password,
              'client': 'mobile',
            }),
          )
          .timeout(_timeout);
    } catch (_) {
      throw AuthException('Cannot reach backend server ($apiBaseUrl).');
    }

    if (resp.statusCode != 200) {
      throw AuthException(
        _extractError(resp, 'Sign in failed (HTTP ${resp.statusCode}).'),
        statusCode: resp.statusCode,
      );
    }

    final json = jsonDecode(resp.body) as Map<String, dynamic>;
    final unitJson = json['unit'] as Map<String, dynamic>;
    final session = AuthSession(
      accessToken: (json['access_token'] ?? '').toString(),
      refreshToken: (json['refresh_token'] ?? '').toString(),
      user: AuthUser.fromJson(unitJson),
    );
    await _saveSession(session);
    return session;
  }

  Future<AuthSession?> refreshSession(String refreshToken) async {
    final uri = Uri.parse('$apiBaseUrl/api/v1/auth/refresh');
    try {
      final resp = await _http
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'refresh_token': refreshToken,
              'client': 'mobile',
            }),
          )
          .timeout(_timeout);
      if (resp.statusCode != 200) return null;
      final json = jsonDecode(resp.body) as Map<String, dynamic>;
      final unitJson = json['unit'] as Map<String, dynamic>;
      final session = AuthSession(
        accessToken: (json['access_token'] ?? '').toString(),
        refreshToken: (json['refresh_token'] ?? refreshToken).toString(),
        user: AuthUser.fromJson(unitJson),
      );
      await _saveSession(session);
      return session;
    } catch (_) {
      return null;
    }
  }

  Future<AuthSession?> restoreSession() async {
    try {
      final access = await _storage.read(key: _kAccess);
      final refresh = await _storage.read(key: _kRefresh);
      final userRaw = await _storage.read(key: _kUser);
      if (access == null || access.isEmpty || userRaw == null) {
        return null;
      }

      final meUri = Uri.parse('$apiBaseUrl/api/v1/auth/me');
      final meResp = await _http
          .get(meUri, headers: {'Authorization': 'Bearer $access'})
          .timeout(_timeout);

      if (meResp.statusCode == 200) {
        final json = jsonDecode(meResp.body) as Map<String, dynamic>;
        final user = AuthUser.fromJson(json['unit'] as Map<String, dynamic>);
        if (user.role.toUpperCase() == 'ADMIN') {
          await logout();
          return null;
        }
        return AuthSession(
          accessToken: access,
          refreshToken: refresh ?? '',
          user: user,
        );
      }

      if (meResp.statusCode == 401 && refresh != null && refresh.isNotEmpty) {
        final refreshed = await refreshSession(refresh);
        if (refreshed != null) return refreshed;
        await logout();
        return null;
      }

      // Network/server issue: keep cached officer identity if valid locally.
      final user = AuthUser.fromJson(jsonDecode(userRaw) as Map<String, dynamic>);
      return AuthSession(
        accessToken: access,
        refreshToken: refresh ?? '',
        user: user,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> logout() async {
    await _storage.delete(key: _kAccess);
    await _storage.delete(key: _kRefresh);
    await _storage.delete(key: _kUser);
  }

  void dispose() {
    _http.close();
  }
}
