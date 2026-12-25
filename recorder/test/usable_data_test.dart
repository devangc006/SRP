import 'package:beat_recorder/domain/label_timeline.dart';
import 'package:beat_recorder/domain/labels.dart';
import 'package:beat_recorder/export/usable_data.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UsableDataAnalyzer', () {
    test('counts exact 50 Hz 128-sample windows with 64-sample stride for steady class', () {
      // 10 s at 100 Hz = 1000 samples -> 500 samples at 50 Hz.
      // Windows of 128 starting every 64: starts at 0, 64, 128, 192, 256, 320 -> 6 windows (end = 448 <= 500)
      final gridTimes = List<int>.generate(1000, (i) => i * 10);
      final isGap = List<bool>.filled(1000, false);
      final labels = List<ResolvedLabel>.filled(
        1000,
        const ResolvedLabel(coarse: 1, fine: 1, road: 1, traffic: 0),
      );

      final stats = UsableDataAnalyzer.analyze(
        gridTimesMs: gridTimes,
        isGap: isGap,
        labels: labels,
      );

      expect(stats.usableWindowsPerClass[TrainingClass.still.id], 6);
      expect(stats.usableWindowsPerClass[TrainingClass.walking.id], 0);
      expect(stats.usableSecondsPerClass[TrainingClass.still.id], closeTo(7.68, 0.01));
      expect(stats.totalUsableSeconds, closeTo(7.68, 0.01));
      expect(stats.labelChangesCount, 0);
    });

    test('excludes windows crossing a label change, null segment, or gap', () {
      // 12 s at 100 Hz = 1200 samples -> 600 samples at 50 Hz.
      // Starts at: 0, 64, 128, 192, 256, 320, 384, 448 -> 8 windows total.
      final gridTimes = List<int>.generate(1200, (i) => i * 10);
      final isGap = List<bool>.filled(1200, false);
      final labels = List<ResolvedLabel>.generate(1200, (i) {
        if (i < 400) {
          // 0..399 (0..199 at 50 Hz): Still
          return const ResolvedLabel(coarse: 1, fine: 1, road: 1, traffic: 0);
        } else if (i < 500) {
          // 400..499 (200..249 at 50 Hz): Null
          return const ResolvedLabel(coarse: 0, fine: 0, road: 1, traffic: 0);
        } else {
          // 500..1199 (250..599 at 50 Hz): Walking
          return const ResolvedLabel(coarse: 2, fine: 5, road: 1, traffic: 0);
        }
      });

      // Inject a gap at 50 Hz index 520 (100 Hz index 1040)
      isGap[1040] = true;

      final stats = UsableDataAnalyzer.analyze(
        gridTimesMs: gridTimes,
        isGap: isGap,
        labels: labels,
      );

      // Still covers 50Hz [0..199]:
      //   win 0 [0..127] -> Still (usable)
      //   win 1 [64..191] -> Still (usable)
      //   win 2 [128..255] -> crosses Null -> excluded
      //   win 3 [192..319] -> crosses Null & Walk -> excluded
      // Walk covers 50Hz [250..599], with gap at 520:
      //   win 4 [256..383] -> Walk (usable)
      //   win 5 [320..447] -> Walk (usable)
      //   win 6 [384..511] -> Walk (usable)
      //   win 7 [448..575] -> hits gap at 520 -> excluded
      expect(stats.usableWindowsPerClass[TrainingClass.still.id], 2);
      expect(stats.usableWindowsPerClass[TrainingClass.walking.id], 3);
      expect(stats.totalUsableSeconds, closeTo(6.40, 0.01));
      expect(stats.labelChangesCount, 2); // Still -> Null -> Walk
    });

    test('groups car, bus, two-wheeler, and auto-rickshaw under vehicle class', () {
      final gridTimes = List<int>.generate(400, (i) => i * 10); // 200 @ 50Hz
      final isGap = List<bool>.filled(400, false);
      final labels = List<ResolvedLabel>.generate(400, (i) {
        final coarse = i < 200 ? 9 : 10; // Two-wheeler -> Auto-rickshaw
        final fine = i < 200 ? 20 : 22;
        return ResolvedLabel(coarse: coarse, fine: fine, road: 1, traffic: 0);
      });

      final stats = UsableDataAnalyzer.analyze(
        gridTimesMs: gridTimes,
        isGap: isGap,
        labels: labels,
      );

      expect(stats.usableWindowsPerClass[TrainingClass.vehicle.id], 2);
    });
  });
}
