import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:beat_recorder/export/resampler.dart';

void main() {
  group('Resampler', () {
    test('resamples 3 Hz sine with 30-70 Hz jitter to exact 100 Hz grid', () {
      final rng = math.Random(42);
      final accel = <RawSample>[];
      final gyro = <RawSample>[];

      double t = 1000.0;
      const double endT = 5000.0;
      const double freq = 3.0; // 3 Hz

      while (t <= endT) {
        final val = math.sin(2.0 * math.pi * freq * (t / 1000.0));
        accel.add(RawSample(t, [val, 0.0, 9.81]));
        gyro.add(RawSample(t, [0.0, val * 0.5, 0.0]));
        // Random interval between ~14.3 ms (70 Hz) and ~33.3 ms (30 Hz)
        final dt = 14.3 + rng.nextDouble() * (33.3 - 14.3);
        t += dt;
      }

      final res = Resampler.resample(accel: accel, gyro: gyro);
      expect(res.rows.isNotEmpty, isTrue);
      expect(res.gapCount, 0);

      // Verify exact 10 ms grid spacing
      for (int i = 1; i < res.rows.length; i++) {
        expect(res.rows[i].timeMs - res.rows[i - 1].timeMs, 10);
      }

      // Check 3 Hz sine accuracy in interior
      double maxErr = 0.0;
      for (final row in res.rows) {
        final expected = math.sin(2.0 * math.pi * freq * (row.timeMs / 1000.0));
        final err = (row.acc[0] - expected).abs();
        if (err > maxErr) maxErr = err;
        expect(row.acc[0].isNaN, isFalse);
      }
      // Linear interpolation of 3 Hz sine at >= 30 Hz has max error < 0.05
      expect(maxErr, lessThan(0.06));
    });

    test('flags 300 ms gap and preserves exact row count', () {
      final accel = <RawSample>[];
      final gyro = <RawSample>[];

      for (int ms = 1000; ms <= 2000; ms += 10) {
        if (ms > 1300 && ms < 1600) continue; // 300 ms gap (1300 -> 1600)
        accel.add(RawSample(ms.toDouble(), [0.0, 0.0, 9.81]));
        gyro.add(RawSample(ms.toDouble(), [0.0, 0.0, 0.0]));
      }

      final res = Resampler.resample(accel: accel, gyro: gyro);
      expect(res.rows.length, 101); // 1000..2000 inclusive at 10 ms
      expect(res.gapCount, 1);
      expect(res.totalGapMs, greaterThanOrEqualTo(290.0));

      for (int i = 0; i < res.rows.length; i++) {
        final t = res.rows[i].timeMs;
        if (t > 1300 && t < 1600) {
          expect(res.isGap[i], isTrue);
        } else {
          expect(res.isGap[i], isFalse);
        }
      }
    });
  });
}
