import '../domain/label_timeline.dart';
import '../domain/labels.dart';

class UsableDataStats {
  final Map<String, int> usableWindowsPerClass;
  final Map<String, double> usableSecondsPerClass;
  final double totalUsableSeconds;
  final double totalDurationSec;
  final double labelledDurationSec;
  final double usableSharePct;
  final double usableShareOfLabelledPct;
  final int labelChangesCount;
  final double labelChangesPerMin;
  final double shortestSegmentSec;
  final double longestSegmentSec;

  const UsableDataStats({
    required this.usableWindowsPerClass,
    required this.usableSecondsPerClass,
    required this.totalUsableSeconds,
    required this.totalDurationSec,
    required this.labelledDurationSec,
    required this.usableSharePct,
    required this.usableShareOfLabelledPct,
    required this.labelChangesCount,
    required this.labelChangesPerMin,
    required this.shortestSegmentSec,
    required this.longestSegmentSec,
  });
}

class UsableDataAnalyzer {
  static const int windowSize50Hz = 128; // 2.56 s at 50 Hz
  static const int windowStep50Hz = 64; // 1.28 s at 50 Hz
  static const double secPerUsableWindow = 1.28;

  /// Analyzes 100 Hz grid [labels] and [isGap] flags according to the Section 3.5 rule:
  /// - Reduce 100 Hz to 50 Hz (every 2nd sample)
  /// - Window of 128 samples (2.56 s), stride 64 samples (1.28 s)
  /// - Usable if all 128 samples have the same training class (still, walking, vehicle),
  ///   none are null (0), and none lie inside a gap.
  /// - Each usable window adds 1.28 s of usable data.
  static UsableDataStats analyze({
    required List<int> gridTimesMs,
    required List<bool> isGap,
    required List<ResolvedLabel> labels,
  }) {
    final windows = <String, int>{
      TrainingClass.still.id: 0,
      TrainingClass.walking.id: 0,
      TrainingClass.vehicle.id: 0,
    };

    if (labels.isEmpty) {
      return UsableDataStats(
        usableWindowsPerClass: windows,
        usableSecondsPerClass: {
          TrainingClass.still.id: 0.0,
          TrainingClass.walking.id: 0.0,
          TrainingClass.vehicle.id: 0.0,
        },
        totalUsableSeconds: 0.0,
        totalDurationSec: 0.0,
        labelledDurationSec: 0.0,
        usableSharePct: 0.0,
        usableShareOfLabelledPct: 0.0,
        labelChangesCount: 0,
        labelChangesPerMin: 0.0,
        shortestSegmentSec: 0.0,
        longestSegmentSec: 0.0,
      );
    }

    // 1. Reduce 100 Hz -> 50 Hz (take indices 0, 2, 4, ...)
    final n50 = (labels.length + 1) ~/ 2;
    for (int start = 0; start + windowSize50Hz <= n50; start += windowStep50Hz) {
      final firstIdx = start * 2;
      if (isGap[firstIdx]) continue;
      final firstClass = TrainingClass.fromCoarse(labels[firstIdx].coarse);
      if (firstClass == null) continue;

      bool usable = true;
      for (int k = 1; k < windowSize50Hz; k++) {
        final idx100 = (start + k) * 2;
        if (isGap[idx100]) {
          usable = false;
          break;
        }
        final cls = TrainingClass.fromCoarse(labels[idx100].coarse);
        if (cls != firstClass) {
          usable = false;
          break;
        }
      }

      if (usable) {
        windows[firstClass.id] = (windows[firstClass.id] ?? 0) + 1;
      }
    }

    final seconds = windows.map(
      (k, count) => MapEntry(k, double.parse((count * secPerUsableWindow).toStringAsFixed(2))),
    );
    final totalUsableSec = seconds.values.fold<double>(0.0, (a, b) => a + b);

    // 2. Segment and label-change statistics over the 100 Hz timeline
    int labelledCount = 0;
    int changes = 0;
    int curRunLen = 0;
    double shortestSegSec = double.infinity;
    double longestSegSec = 0.0;

    for (int i = 0; i < labels.length; i++) {
      final l = labels[i];
      if (l.coarse != 0) {
        labelledCount++;
      }

      if (i > 0) {
        final prev = labels[i - 1];
        if (l.coarse != prev.coarse || l.fine != prev.fine) {
          changes++;
          if (prev.coarse != 0) {
            final segSec = curRunLen * 0.01;
            if (segSec < shortestSegSec) shortestSegSec = segSec;
            if (segSec > longestSegSec) longestSegSec = segSec;
          }
          curRunLen = 1;
        } else {
          curRunLen++;
        }
      } else {
        curRunLen = 1;
      }
    }
    if (labels.last.coarse != 0) {
      final segSec = curRunLen * 0.01;
      if (segSec < shortestSegSec) shortestSegSec = segSec;
      if (segSec > longestSegSec) longestSegSec = segSec;
    }

    if (shortestSegSec == double.infinity) shortestSegSec = 0.0;

    final totalDurationSec = labels.length * 0.01;
    final labelledDurationSec = labelledCount * 0.01;
    final sharePct = totalDurationSec > 0
        ? ((totalUsableSec / totalDurationSec) * 100.0).clamp(0.0, 100.0)
        : 0.0;
    final shareLabelledPct = labelledDurationSec > 0
        ? ((totalUsableSec / labelledDurationSec) * 100.0).clamp(0.0, 100.0)
        : 0.0;
    final durationMin = totalDurationSec / 60.0;
    final changesPerMin = durationMin > 0 ? changes / durationMin : 0.0;

    return UsableDataStats(
      usableWindowsPerClass: windows,
      usableSecondsPerClass: seconds,
      totalUsableSeconds: double.parse(totalUsableSec.toStringAsFixed(2)),
      totalDurationSec: totalDurationSec,
      labelledDurationSec: labelledDurationSec,
      usableSharePct: double.parse(sharePct.toStringAsFixed(1)),
      usableShareOfLabelledPct: double.parse(shareLabelledPct.toStringAsFixed(1)),
      labelChangesCount: changes,
      labelChangesPerMin: double.parse(changesPerMin.toStringAsFixed(2)),
      shortestSegmentSec: double.parse(shortestSegSec.toStringAsFixed(2)),
      longestSegmentSec: double.parse(longestSegSec.toStringAsFixed(2)),
    );
  }

  static String computeGpsRating({
    required int gpsFixCount,
    required double gpsCoveragePct,
    required double gpsMedianAccuracyM,
  }) {
    if (gpsFixCount <= 0) return 'none';
    if (gpsCoveragePct >= 50.0 && gpsMedianAccuracyM > 0 && gpsMedianAccuracyM <= 25.0) {
      return 'good';
    }
    return 'poor';
  }

  static List<String> buildActionableWarnings({
    required UsableDataStats stats,
    required double accelMedianIntervalMs,
    required double gyroMedianIntervalMs,
    required int gapCount,
    required double totalGapMs,
    required int gpsFixCount,
    required bool apiModuleEnabled,
    required int activitySampleCount,
    String? protocolItemId,
    int protocolTargetSec = 150,
  }) {
    final warnings = <String>[];

    if (accelMedianIntervalMs > 11.2) {
      warnings.add(
        'Achieved accelerometer rate was ${(1000.0 / accelMedianIntervalMs).toStringAsFixed(1)} Hz (below 90 Hz) — exempt BeatRecorder from battery optimization.',
      );
    }
    if (gyroMedianIntervalMs > 11.2) {
      warnings.add(
        'Achieved gyroscope rate was ${(1000.0 / gyroMedianIntervalMs).toStringAsFixed(1)} Hz (below 90 Hz) — exempt BeatRecorder from battery optimization.',
      );
    }
    if (gapCount > 0) {
      warnings.add(
        'Detected $gapCount sensor gap(s) > 200 ms (${totalGapMs.toStringAsFixed(0)} ms total) — keep phone out of aggressive power-saving mode.',
      );
    }
    if (stats.totalDurationSec < 30.0) {
      warnings.add(
        'Recording is shorter than 30 s (${stats.totalDurationSec.toStringAsFixed(1)} s) — record a longer steady clip.',
      );
    }
    if (stats.labelledDurationSec > 0 &&
        stats.totalUsableSeconds < 0.60 * stats.labelledDurationSec) {
      warnings.add(
        'Usable data is ${stats.usableShareOfLabelledPct.toStringAsFixed(0)}% (< 60% of labelled time) — record again with one steady label or trim transitions in the editor.',
      );
    }
    if (stats.labelChangesPerMin > 6.0) {
      warnings.add(
        'High label-change rate (${stats.labelChangesPerMin.toStringAsFixed(1)}/min > 6/min) — record again with one steady label.',
      );
    }
    if (stats.shortestSegmentSec > 0 && stats.shortestSegmentSec < 10.0) {
      warnings.add(
        'Shortest labelled segment is ${stats.shortestSegmentSec.toStringAsFixed(1)} s (< 10 s) — set brief segments to Null in the editor.',
      );
    }
    if (protocolItemId != null && stats.totalUsableSeconds < protocolTargetSec) {
      warnings.add(
        'Protocol target not met: ${stats.totalUsableSeconds.toStringAsFixed(1)} s usable out of $protocolTargetSec s — record another clip or check transitions.',
      );
    }
    if (gpsFixCount == 0) {
      warnings.add(
        'No GPS fixes recorded (normal indoors; outdoors ensure Location is enabled).',
      );
    }
    if (apiModuleEnabled && stats.totalDurationSec >= 15.0) {
      final expectedMin = (stats.totalDurationSec / 10.0).floor().clamp(1, 10000);
      if (activitySampleCount < expectedMin) {
        warnings.add(
          'Activity recognition received only $activitySampleCount update(s) in ${stats.totalDurationSec.toStringAsFixed(0)} s (expected ~$expectedMin+) — Play Services throttled stationary updates; disable the API module in Settings if not needed.',
        );
      }
    }

    return warnings;
  }
}
