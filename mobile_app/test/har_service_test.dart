import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:mobile_app/services/har_service.dart';
import 'package:mobile_app/theme/tactical_theme.dart';
import 'package:mobile_app/widgets/movement_health_card.dart';

void main() {
  group('resolveHarDutyMode', () {
    test('uses continuous mode when an operation is active', () {
      expect(
        resolveHarDutyMode(hasActiveOperation: true, dutyStatus: 'PATROLLING'),
        HarDutyMode.operationContinuous,
      );
      expect(
        resolveHarDutyMode(hasActiveOperation: true, dutyStatus: 'RESERVE'),
        HarDutyMode.operationContinuous,
      );
    });

    test('uses patrolBurst when patrolling or dutyStatus is omitted', () {
      expect(
        resolveHarDutyMode(hasActiveOperation: false, dutyStatus: 'PATROLLING'),
        HarDutyMode.patrolBurst,
      );
      expect(
        resolveHarDutyMode(hasActiveOperation: false, dutyStatus: null),
        HarDutyMode.patrolBurst,
      );
    });

    test('turns HAR off for OFF_DUTY and RESERVE without active operation', () {
      expect(
        resolveHarDutyMode(hasActiveOperation: false, dutyStatus: 'OFF_DUTY'),
        HarDutyMode.off,
      );
      expect(
        resolveHarDutyMode(hasActiveOperation: false, dutyStatus: 'RESERVE'),
        HarDutyMode.off,
      );
    });
  });

  group('HarSnapshot', () {
    test('parses native snapshot map safely', () {
      final snap = HarSnapshot.fromMap({
        'running': true,
        'mode': 'PATROL_BURST',
        'effectiveMode': 'PATROL_BURST',
        'activity': 'vehicle',
        'confidence': 0.91,
        'gpsAvailable': true,
        'burstActive': false,
        'nextBurstInS': 37,
        'predictionCount': 10,
        'inferenceMs': 4.2,
        'batteryPct': 78,
        'isCharging': false,
        'sensorHealth': 'OK',
        'status': 'sleeping',
      });

      expect(snap.running, isTrue);
      expect(snap.activity, 'VEHICLE');
      expect(snap.hasPrediction, isTrue);
      expect(snap.nextBurstInS, 37);
      expect(snap.batteryPct, 78);
      expect(snap.sensorHealth, 'OK');
    });
  });

  testWidgets('MovementHealthCard renders patrol burst & battery status', (tester) async {
    const snap = HarSnapshot(
      running: true,
      mode: 'PATROL_BURST',
      effectiveMode: 'PATROL_BURST',
      activity: 'WALK',
      confidence: 0.86,
      gpsAvailable: true,
      burstActive: false,
      nextBurstInS: 42,
      predictionCount: 8,
      batteryPct: 64,
      sensorHealth: 'OK',
      status: 'sleeping',
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTacticalTheme(),
        home: const Scaffold(
          body: MovementHealthCard(snapshot: snap),
        ),
      ),
    );

    expect(find.text('WALKING'), findsOneWidget);
    expect(find.text('PATROL • 15s/60s'), findsOneWidget);
    expect(find.text('64%'), findsOneWidget);
    expect(find.textContaining('Next check in 42s'), findsOneWidget);
  });

  testWidgets('MovementHealthCard renders low-battery pause fallback', (tester) async {
    const snap = HarSnapshot(
      running: true,
      mode: 'OPERATION_CONTINUOUS',
      effectiveMode: 'BATTERY_PAUSED',
      activity: 'UNKNOWN',
      batteryPct: 12,
      sensorHealth: 'BATTERY_LOW_PAUSED',
      status: 'battery_low_paused',
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTacticalTheme(),
        home: const Scaffold(
          body: MovementHealthCard(snapshot: snap),
        ),
      ),
    );

    expect(find.text('PAUSED (LOW BATT)'), findsOneWidget);
    expect(find.text('12%'), findsOneWidget);
    expect(find.textContaining('<=15% battery'), findsOneWidget);
  });
}
