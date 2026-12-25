import 'package:flutter_test/flutter_test.dart';
import 'package:beat_recorder/domain/label_timeline.dart';
import 'package:beat_recorder/export/resampler.dart';
import 'package:beat_recorder/export/shl_writer.dart';

void main() {
  group('ShlWriter', () {
    test('formats Motion row with 23 space-separated columns and exact decimals', () {
      const row = MotionRow(
        timeMs: 1796117400010,
        acc: [-1.460, 3.361, 9.047],
        gyro: [-0.0118, 0.0046, 0.0037],
        mag: [17.7, 0.0, -37.8],
        rot: [-0.923, -0.191, -0.014, 0.333],
        gravity: [-1.506, 3.374, 9.087],
        linearAcc: [0.046, -0.013, -0.040],
        pressure: 1008.00,
        isGap: false,
      );
      final formatted = ShlWriter.formatMotionRow(row);
      final cols = formatted.split(' ');
      expect(cols.length, 23);
      expect(cols[0], '1796117400010');
      expect(cols[1], '-1.460');
      expect(cols[4], '-0.0118');
      expect(cols[20], '1008.00');
      expect(cols[21], '0');
      expect(cols[22], '0');
    });

    test('formats Label, Location, Battery, API, and 00inf.txt', () {
      final lbl = ShlWriter.formatLabelRow(
        1796117400010,
        const ResolvedLabel(coarse: 1, fine: 4, road: 1, traffic: 0),
      );
      expect(lbl.split(' ').length, 8);
      expect(lbl, '1796117400010 1 4 1 0 0 0 4');

      final loc = ShlWriter.formatLocationRow(const GpsFixRow(
        timeMs: 1796117401951,
        accuracyM: 30.8,
        latitude: 9.9161967,
        longitude: 76.2750146,
        altitudeM: 1.3,
      ));
      expect(loc.split(' ').length, 7);
      expect(loc, '1796117401951 0 0 30.8 9.9161967 76.2750146 1.3');

      final bat = ShlWriter.formatBatteryRow(
        const BatteryRow(timeMs: 1796117400000, percent: 85, tempC: 32.4),
      );
      expect(bat.split(' ').length, 5);
      expect(bat, '1796117400000 0 0 85 32.4');

      final api = ShlWriter.formatApiRow(
        const ApiActivityRow(timeMs: 1796117405000, confidences: [80, 10, 5, 0, 0, 0, 0, 5]),
      );
      expect(api.split(' ').length, 11);

      final inf = ShlWriter.format00Inf(
        userId: 'User10',
        firstSampleMs: 1796117400000,
        lastSampleMs: 1796117460000,
        recordId: '071226_1530_Hips',
      );
      final lines = inf.trim().split('\n');
      expect(lines.length, 6);
      expect(lines[0], 'User10');
      expect(lines[4], '60000');
      expect(lines[5], '071226_1530_Hips');
    });
  });
}
