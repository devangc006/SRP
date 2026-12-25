import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'isochrone_api_client.dart';

@pragma('vm:entry-point')
Future<void> firebaseBackgroundDispatchHandler(RemoteMessage message) async {
  // Android displays notification payloads automatically while backgrounded.
  // Data-only handling can be extended here if needed.
}

/// Optional Firebase Cloud Messaging (FCM) dispatch notification listener.
///
/// Gracefully becomes a no-op if `google-services.json` is not configured yet,
/// so the officer app still boots and runs normally.
class PushNotificationService {
  StreamSubscription<String>? _tokenRefreshSub;
  StreamSubscription<RemoteMessage>? _foregroundSub;
  bool _initialized = false;

  Future<void> start({
    required IsochroneApiClient api,
    required String unitId,
    required void Function(String title, String body) onForegroundDispatch,
  }) async {
    await stop();
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;

    try {
      if (!_initialized) {
        await Firebase.initializeApp();
        FirebaseMessaging.onBackgroundMessage(firebaseBackgroundDispatchHandler);
        _initialized = true;
      }

      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(alert: true, badge: true, sound: true);

      final token = await messaging.getToken();
      if (token != null && token.isNotEmpty) {
        await api.registerFcmToken(unitId, token);
      }

      _tokenRefreshSub = messaging.onTokenRefresh.listen((newToken) async {
        try {
          await api.registerFcmToken(unitId, newToken);
        } catch (_) {
          // Next login/start retries registration.
        }
      });

      _foregroundSub = FirebaseMessaging.onMessage.listen((message) {
        final title = message.notification?.title ?? 'Dispatch Alert';
        final body = message.notification?.body ?? 'Convergence operation updated.';
        onForegroundDispatch(title, body);
      });
    } catch (e) {
      debugPrint('FCM not configured yet (skipping push registration): $e');
    }
  }

  Future<void> stop() async {
    await _tokenRefreshSub?.cancel();
    _tokenRefreshSub = null;
    await _foregroundSub?.cancel();
    _foregroundSub = null;
  }
}
