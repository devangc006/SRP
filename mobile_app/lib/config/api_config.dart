import 'package:flutter/foundation.dart';

/// Backend connection settings for the FastAPI Isochrone Engine.
///
/// Override at build/run time using `--dart-define`:
/// - Physical Android device on LAN:
///   `flutter run --dart-define=API_BASE_URL=http://192.168.x.x:8000 --dart-define=WS_BASE_URL=ws://192.168.x.x:8000`
/// - Production HTTPS deployment:
///   `flutter run --dart-define=API_BASE_URL=https://api.example.com --dart-define=WS_BASE_URL=wss://api.example.com`
class ApiConfig {
  ApiConfig._();

  static const String _envApiBase = String.fromEnvironment('API_BASE_URL');
  static const String _envWsBase = String.fromEnvironment('WS_BASE_URL');

  static String get _defaultHost {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      // Android emulator alias for host machine localhost.
      return '10.0.2.2:8000';
    }
    return 'localhost:8000';
  }

  static String get apiBaseUrl {
    final raw = _envApiBase.isNotEmpty ? _envApiBase : 'http://$_defaultHost';
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  static String get wsBaseUrl {
    if (_envWsBase.isNotEmpty) {
      return _envWsBase.endsWith('/')
          ? _envWsBase.substring(0, _envWsBase.length - 1)
          : _envWsBase;
    }
    final api = apiBaseUrl;
    if (api.startsWith('https://')) {
      return 'wss://${api.substring('https://'.length)}';
    }
    if (api.startsWith('http://')) {
      return 'ws://${api.substring('http://'.length)}';
    }
    return 'ws://$_defaultHost';
  }
}
