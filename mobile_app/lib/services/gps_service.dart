import 'dart:async';

import 'package:geolocator/geolocator.dart';

enum GpsStatus {
  initializing,
  tracking,
  permissionDenied,
  serviceDisabled,
  error,
}

class GpsFix {
  const GpsFix({
    required this.lat,
    required this.lon,
    required this.speedKmh,
    required this.accuracyM,
    required this.timestamp,
  });

  final double lat;
  final double lon;
  final double speedKmh;
  final double accuracyM;
  final DateTime timestamp;
}

/// Device GPS stream service using real hardware location only (no mock D-Pad).
class GpsService {
  StreamSubscription<Position>? _sub;

  Future<GpsStatus> start({
    required void Function(GpsFix fix) onFix,
    required void Function(GpsStatus status, String? detail) onStatus,
  }) async {
    await stop();
    onStatus(GpsStatus.initializing, null);

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        onStatus(GpsStatus.serviceDisabled, 'Enable GPS / Location Services on this device.');
        return GpsStatus.serviceDisabled;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        final msg = permission == LocationPermission.deniedForever
            ? 'Location permission permanently denied. Enable in Android Settings.'
            : 'Location permission denied. GPS is required for field officers.';
        onStatus(GpsStatus.permissionDenied, msg);
        return GpsStatus.permissionDenied;
      }

      // Emit an initial quick fix if available.
      try {
        final current = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            timeLimit: Duration(seconds: 10),
          ),
        );
        onFix(_toFix(current));
        onStatus(GpsStatus.tracking, null);
      } catch (_) {
        // Stream below will emit once lock is acquired.
      }

      _sub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 5,
        ),
      ).listen(
        (pos) {
          onStatus(GpsStatus.tracking, null);
          onFix(_toFix(pos));
        },
        onError: (Object err) {
          onStatus(GpsStatus.error, 'GPS error: $err');
        },
      );
      return GpsStatus.tracking;
    } catch (e) {
      onStatus(GpsStatus.error, 'GPS unavailable: $e');
      return GpsStatus.error;
    }
  }

  GpsFix _toFix(Position pos) {
    final rawSpeedMs = pos.speed.isFinite && pos.speed > 0 ? pos.speed : 0.0;
    return GpsFix(
      lat: pos.latitude,
      lon: pos.longitude,
      speedKmh: rawSpeedMs * 3.6,
      accuracyM: pos.accuracy.isFinite ? pos.accuracy : 0.0,
      timestamp: pos.timestamp,
    );
  }

  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
  }
}
