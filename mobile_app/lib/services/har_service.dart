import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'gps_service.dart';

enum HarDutyMode {
  off('OFF'),
  patrolBurst('PATROL_BURST'),
  operationContinuous('OPERATION_CONTINUOUS');

  const HarDutyMode(this.wire);
  final String wire;
}

/// Maps backend duty status + active-operation state to the appropriate power tier.
/// - ON_OPERATION (or active operation) -> continuous 100 Hz HAR
/// - PATROLLING -> 15 s burst every 60 s (auto-upgrades while charging on device)
/// - OFF_DUTY / RESERVE -> HAR off
HarDutyMode resolveHarDutyMode({
  required bool hasActiveOperation,
  String? dutyStatus,
}) {
  if (hasActiveOperation) {
    return HarDutyMode.operationContinuous;
  }
  switch ((dutyStatus ?? '').toUpperCase()) {
    case 'OFF_DUTY':
    case 'RESERVE':
      return HarDutyMode.off;
    case 'ON_OPERATION':
      return HarDutyMode.operationContinuous;
    case 'PATROLLING':
    default:
      return HarDutyMode.patrolBurst;
  }
}

class HarSnapshot {
  const HarSnapshot({
    this.running = false,
    this.mode = 'OFF',
    this.effectiveMode = 'OFF',
    this.activity = 'UNKNOWN',
    this.confidence = 0.0,
    this.gpsAvailable = false,
    this.burstActive = false,
    this.nextBurstInS = 0,
    this.bufferedSamples = 0,
    this.predictionCount = 0,
    this.inferenceMs = 0.0,
    this.batteryPct = -1,
    this.isCharging = false,
    this.sensorHealth = 'OFF',
    this.status = 'idle',
  });

  final bool running;
  final String mode;
  final String effectiveMode;
  final String activity;
  final double confidence;
  final bool gpsAvailable;
  final bool burstActive;
  final int nextBurstInS;
  final int bufferedSamples;
  final int predictionCount;
  final double inferenceMs;
  final int batteryPct;
  final bool isCharging;
  final String sensorHealth;
  final String status;

  bool get hasPrediction =>
      predictionCount > 0 && activity.isNotEmpty && activity != 'UNKNOWN';

  factory HarSnapshot.fromMap(Map<dynamic, dynamic> map) {
    return HarSnapshot(
      running: map['running'] == true,
      mode: (map['mode'] ?? 'OFF').toString(),
      effectiveMode: (map['effectiveMode'] ?? map['mode'] ?? 'OFF').toString(),
      activity: (map['activity'] ?? 'UNKNOWN').toString().toUpperCase(),
      confidence: (map['confidence'] as num?)?.toDouble() ?? 0.0,
      gpsAvailable: map['gpsAvailable'] == true,
      burstActive: map['burstActive'] == true,
      nextBurstInS: (map['nextBurstInS'] as num?)?.toInt() ?? 0,
      bufferedSamples: (map['bufferedSamples'] as num?)?.toInt() ?? 0,
      predictionCount: (map['predictionCount'] as num?)?.toInt() ?? 0,
      inferenceMs: (map['inferenceMs'] as num?)?.toDouble() ?? 0.0,
      batteryPct: (map['batteryPct'] as num?)?.toInt() ?? -1,
      isCharging: map['isCharging'] == true,
      sensorHealth: (map['sensorHealth'] ?? 'OFF').toString().toUpperCase(),
      status: (map['status'] ?? 'idle').toString(),
    );
  }
}

/// Safe Flutter wrapper around the Android native duty-aware HAR v3 foreground service.
/// Gracefully no-ops on non-Android platforms or if native sensors/channels are unavailable.
class HarService {
  static const _cmdChannel = MethodChannel('com.example.mobile_app/har_commands');
  static const _eventChannel = EventChannel('com.example.mobile_app/har_status');

  StreamSubscription<dynamic>? _sub;
  HarDutyMode? _activeMode;

  bool get _isAndroidSupported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  void listen(void Function(HarSnapshot snapshot) onSnapshot) {
    if (!_isAndroidSupported) return;
    _sub?.cancel();
    try {
      _sub = _eventChannel.receiveBroadcastStream().listen(
        (event) {
          if (event is Map) {
            onSnapshot(HarSnapshot.fromMap(event));
          }
        },
        onError: (_) {
          // Keep app functional if native HAR channel is unavailable.
        },
      );
    } catch (_) {
      // Ignore channel setup failure on unsupported environments.
    }
  }

  Future<void> setMode(HarDutyMode mode) async {
    if (!_isAndroidSupported) return;
    if (_activeMode == mode) return;
    _activeMode = mode;
    try {
      await _cmdChannel.invokeMethod<bool>('setMode', {'mode': mode.wire});
    } catch (_) {
      // Never block tactical GPS / auth flow if HAR fails to start.
    }
  }

  Future<void> feedGps(GpsFix fix) async {
    if (!_isAndroidSupported) return;
    if (_activeMode == null || _activeMode == HarDutyMode.off) return;
    try {
      await _cmdChannel.invokeMethod<bool>('feedGps', {
        'tMs': fix.timestamp.millisecondsSinceEpoch.toDouble(),
        'accuracyM': fix.accuracyM,
        'lat': fix.lat,
        'lon': fix.lon,
      });
    } catch (_) {
      // Non-fatal: native LocationManager fallback still covers GPS features.
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
    await setMode(HarDutyMode.off);
  }
}
