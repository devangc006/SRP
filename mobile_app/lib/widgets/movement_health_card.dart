import 'package:material_ui/material_ui.dart';

import '../services/har_service.dart';
import '../theme/tactical_theme.dart';
import 'status_badge.dart';

/// Compact read-only Movement (HAR v3) & Device Health card styled for the tactical theme.
/// Shown during both PATROLLING (duty-cycled 15s/60s burst) and ON_OPERATION (continuous).
class MovementHealthCard extends StatelessWidget {
  const MovementHealthCard({
    super.key,
    required this.snapshot,
  });

  final HarSnapshot snapshot;

  (String, IconData, Color) _activityVisual() {
    switch (snapshot.activity.toUpperCase()) {
      case 'STILL':
        return ('STILL', Icons.accessibility_new, TacticalColors.sky);
      case 'WALK':
        return ('WALKING', Icons.directions_walk, TacticalColors.emerald);
      case 'VEHICLE':
        return ('VEHICLE', Icons.directions_car, TacticalColors.amber);
      default:
        return ('UNKNOWN', Icons.sensors, TacticalColors.textMuted);
    }
  }

  String _modeLabel() {
    switch (snapshot.effectiveMode) {
      case 'OPERATION_CONTINUOUS':
        return 'OP • LIVE';
      case 'PATROL_CHARGING_CONTINUOUS':
        return 'PATROL • CHG';
      case 'PATROL_BURST':
        return snapshot.burstActive
            ? 'PATROL • BURST'
            : 'PATROL • 15s/60s';
      case 'BATTERY_PAUSED':
        return 'PAUSED (LOW BATT)';
      default:
        return 'OFF';
    }
  }

  Color _healthColor() {
    switch (snapshot.sensorHealth) {
      case 'OK':
        return TacticalColors.emerald;
      case 'BATTERY_LOW_PAUSED':
        return TacticalColors.amber;
      case 'MISSING':
      case 'DEGRADED':
        return TacticalColors.red;
      default:
        return TacticalColors.textMuted;
    }
  }

  String _statusLine() {
    if (snapshot.sensorHealth == 'BATTERY_LOW_PAUSED') {
      return 'IMU paused (<=15% battery) — GPS remains active.';
    }
    if (snapshot.sensorHealth == 'MISSING') {
      return 'Accel/Gyro unavailable — running GPS-only mode.';
    }
    if (snapshot.sensorHealth == 'DEGRADED') {
      return 'Movement model degraded — running GPS-only mode.';
    }
    if (!snapshot.running) {
      return 'Movement detector inactive.';
    }
    if (snapshot.status == 'loading') {
      return 'Loading on-device movement model...';
    }
    if (snapshot.effectiveMode == 'PATROL_BURST' && !snapshot.burstActive) {
      if (snapshot.hasPrediction) {
        return 'Last burst ${(snapshot.confidence * 100).round()}% • '
            'Next check in ${snapshot.nextBurstInS}s';
      }
      return 'Next 15s patrol check in ${snapshot.nextBurstInS}s';
    }
    if (snapshot.hasPrediction) {
      final gpsTag = snapshot.gpsAvailable ? 'IMU+GPS' : 'IMU only';
      return '${(snapshot.confidence * 100).round()}% conf • $gpsTag • '
          '${snapshot.inferenceMs.toStringAsFixed(1)} ms';
    }
    final sec = (snapshot.bufferedSamples / 100.0).clamp(0.0, 2.56);
    return 'Sampling motion (${sec.toStringAsFixed(1)}s / 2.6s)...';
  }

  @override
  Widget build(BuildContext context) {
    final (actLabel, actIcon, actColor) = _activityVisual();
    final hasBattery = snapshot.batteryPct >= 0;
    final battColor = snapshot.batteryPct <= 15
        ? TacticalColors.red
        : snapshot.batteryPct <= 30
            ? TacticalColors.amber
            : TacticalColors.emerald;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: PanelSectionHeader(
                    icon: Icons.directions_run,
                    title: 'Movement & Health (On-Device)',
                  ),
                ),
                TacticalPill(
                  icon: snapshot.effectiveMode == 'BATTERY_PAUSED'
                      ? Icons.battery_alert
                      : Icons.memory,
                  label: _modeLabel(),
                  color: _healthColor(),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(actIcon, size: 22, color: actColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        actLabel,
                        style: TextStyle(
                          color: actColor,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          fontFamily: 'monospace',
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        _statusLine(),
                        style: const TextStyle(
                          color: TacticalColors.textMuted,
                          fontSize: 10.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (hasBattery)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        snapshot.isCharging
                            ? Icons.battery_charging_full
                            : Icons.battery_std,
                        size: 16,
                        color: snapshot.isCharging
                            ? TacticalColors.cyan
                            : battColor,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        '${snapshot.batteryPct}%',
                        style: TextStyle(
                          color: snapshot.isCharging
                              ? TacticalColors.cyan
                              : battColor,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
