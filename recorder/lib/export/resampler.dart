import 'dart:math' as math;

class RawSample {
  final double tMs;
  final List<double> values;

  const RawSample(this.tMs, this.values);
}

class MotionRow {
  final int timeMs;
  final List<double> acc; // 3
  final List<double> gyro; // 3
  final List<double> mag; // 3
  final List<double> rot; // 4 (w, x, y, z)
  final List<double> gravity; // 3
  final List<double> linearAcc; // 3
  final double pressure;
  final bool isGap;

  const MotionRow({
    required this.timeMs,
    required this.acc,
    required this.gyro,
    required this.mag,
    required this.rot,
    required this.gravity,
    required this.linearAcc,
    required this.pressure,
    required this.isGap,
  });
}

class ResampleResult {
  final List<MotionRow> rows;
  final List<int> gridTimesMs;
  final List<bool> isGap;
  final int gapCount;
  final double totalGapMs;
  final double accelMedianIntervalMs;
  final double accelWorstIntervalMs;
  final double gyroMedianIntervalMs;
  final double gyroWorstIntervalMs;

  const ResampleResult({
    required this.rows,
    required this.gridTimesMs,
    required this.isGap,
    required this.gapCount,
    required this.totalGapMs,
    required this.accelMedianIntervalMs,
    required this.accelWorstIntervalMs,
    required this.gyroMedianIntervalMs,
    required this.gyroWorstIntervalMs,
  });
}

class Resampler {
  static const double gapThresholdMs = 200.0;
  static const int stepMs = 10;

  static double nsToEpochMs(int eventNs, int startWallMs, int startElapsedNs) {
    return startWallMs + (eventNs - startElapsedNs) / 1e6;
  }

  static ResampleResult resample({
    required List<RawSample> accel,
    required List<RawSample> gyro,
    List<RawSample> mag = const [],
    List<RawSample> rot = const [],
    List<RawSample> gravity = const [],
    List<RawSample> linearAcc = const [],
    List<RawSample> pressure = const [],
  }) {
    if (accel.length < 2 || gyro.length < 2) {
      return const ResampleResult(
        rows: [],
        gridTimesMs: [],
        isGap: [],
        gapCount: 0,
        totalGapMs: 0,
        accelMedianIntervalMs: 0,
        accelWorstIntervalMs: 0,
        gyroMedianIntervalMs: 0,
        gyroWorstIntervalMs: 0,
      );
    }

    final accelStats = _computeIntervalStats(accel);
    final gyroStats = _computeIntervalStats(gyro);

    final firstCommonMs = math.max(accel.first.tMs, gyro.first.tMs);
    final lastCommonMs = math.min(accel.last.tMs, gyro.last.tMs);

    final gridStartMs = (firstCommonMs / stepMs).ceil() * stepMs;
    final gridEndMs = (lastCommonMs / stepMs).floor() * stepMs;

    if (gridEndMs < gridStartMs) {
      return ResampleResult(
        rows: const [],
        gridTimesMs: const [],
        isGap: const [],
        gapCount: 0,
        totalGapMs: 0,
        accelMedianIntervalMs: accelStats.$1,
        accelWorstIntervalMs: accelStats.$2,
        gyroMedianIntervalMs: gyroStats.$1,
        gyroWorstIntervalMs: gyroStats.$2,
      );
    }

    final nRows = ((gridEndMs - gridStartMs) ~/ stepMs) + 1;
    final gridTimesMs = List<int>.filled(nRows, 0);
    final isGapList = List<bool>.filled(nRows, false);
    final rows = List<MotionRow?>.filled(nRows, null);

    int accIdx = 0;
    int gyroIdx = 0;
    int magIdx = 0;
    int rotIdx = 0;
    int gravIdx = 0;
    int linIdx = 0;
    int pressIdx = 0;

    // Low-pass filter state if gravity sensor is unavailable
    List<double>? lpfGravity;
    const double lpfAlpha = 0.9;

    int gapCount = 0;
    double totalGapMs = 0.0;
    bool inGap = false;

    for (int i = 0; i < nRows; i++) {
      final tInt = gridStartMs + i * stepMs;
      final t = tInt.toDouble();
      gridTimesMs[i] = tInt;

      accIdx = _advanceIndex(accel, accIdx, t);
      gyroIdx = _advanceIndex(gyro, gyroIdx, t);

      final accGap = (accel[accIdx + 1].tMs - accel[accIdx].tMs) > gapThresholdMs &&
          (t - accel[accIdx].tMs) > 1e-6 &&
          (accel[accIdx + 1].tMs - t) > 1e-6;
      final gyroGap = (gyro[gyroIdx + 1].tMs - gyro[gyroIdx].tMs) > gapThresholdMs &&
          (t - gyro[gyroIdx].tMs) > 1e-6 &&
          (gyro[gyroIdx + 1].tMs - t) > 1e-6;
      final rowIsGap = accGap || gyroGap;
      isGapList[i] = rowIsGap;

      if (rowIsGap) {
        if (!inGap) {
          gapCount++;
          inGap = true;
        }
        totalGapMs += stepMs;
      } else {
        inGap = false;
      }

      final accVal = _interpVec(accel, accIdx, t, 3);
      final gyroVal = _interpVec(gyro, gyroIdx, t, 3);

      final magVal = mag.isNotEmpty
          ? _interpOrClamp(mag, () => magIdx, (v) => magIdx = v, t, 3)
          : const [0.0, 0.0, 0.0];

      final rotVal = rot.isNotEmpty
          ? _interpOrClamp(rot, () => rotIdx, (v) => rotIdx = v, t, 4)
          : const [0.0, 0.0, 0.0, 0.0];

      final List<double> gravVal;
      if (gravity.isNotEmpty) {
        gravVal = _interpOrClamp(gravity, () => gravIdx, (v) => gravIdx = v, t, 3);
      } else {
        if (lpfGravity == null) {
          lpfGravity = List<double>.from(accVal);
        } else {
          lpfGravity = [
            lpfAlpha * lpfGravity[0] + (1.0 - lpfAlpha) * accVal[0],
            lpfAlpha * lpfGravity[1] + (1.0 - lpfAlpha) * accVal[1],
            lpfAlpha * lpfGravity[2] + (1.0 - lpfAlpha) * accVal[2],
          ];
        }
        gravVal = lpfGravity;
      }

      final List<double> linVal;
      if (linearAcc.isNotEmpty) {
        linVal = _interpOrClamp(linearAcc, () => linIdx, (v) => linIdx = v, t, 3);
      } else {
        linVal = [
          _finite(accVal[0] - gravVal[0]),
          _finite(accVal[1] - gravVal[1]),
          _finite(accVal[2] - gravVal[2]),
        ];
      }

      final pressVal = pressure.isNotEmpty
          ? _interpOrClamp(pressure, () => pressIdx, (v) => pressIdx = v, t, 1)[0]
          : 0.0;

      rows[i] = MotionRow(
        timeMs: tInt,
        acc: accVal,
        gyro: gyroVal,
        mag: magVal,
        rot: rotVal,
        gravity: gravVal,
        linearAcc: linVal,
        pressure: _finite(pressVal),
        isGap: rowIsGap,
      );
    }

    return ResampleResult(
      rows: rows.cast<MotionRow>(),
      gridTimesMs: gridTimesMs,
      isGap: isGapList,
      gapCount: gapCount,
      totalGapMs: totalGapMs,
      accelMedianIntervalMs: accelStats.$1,
      accelWorstIntervalMs: accelStats.$2,
      gyroMedianIntervalMs: gyroStats.$1,
      gyroWorstIntervalMs: gyroStats.$2,
    );
  }

  static int _advanceIndex(List<RawSample> samples, int idx, double t) {
    while (idx + 2 < samples.length && samples[idx + 1].tMs <= t) {
      idx++;
    }
    return idx;
  }

  static List<double> _interpVec(
      List<RawSample> samples, int idx, double t, int dim) {
    final s0 = samples[idx];
    final s1 = samples[idx + 1];
    final dt = s1.tMs - s0.tMs;
    final alpha = dt > 1e-9 ? ((t - s0.tMs) / dt).clamp(0.0, 1.0) : 0.0;
    return List<double>.generate(dim, (k) {
      final v0 = k < s0.values.length ? s0.values[k] : 0.0;
      final v1 = k < s1.values.length ? s1.values[k] : 0.0;
      return _finite(v0 + alpha * (v1 - v0));
    });
  }

  static List<double> _interpOrClamp(
    List<RawSample> samples,
    int Function() getIdx,
    void Function(int) setIdx,
    double t,
    int dim,
  ) {
    if (samples.length == 1 || t <= samples.first.tMs) {
      return List<double>.generate(
        dim,
        (k) => k < samples.first.values.length
            ? _finite(samples.first.values[k])
            : 0.0,
      );
    }
    if (t >= samples.last.tMs) {
      return List<double>.generate(
        dim,
        (k) => k < samples.last.values.length
            ? _finite(samples.last.values[k])
            : 0.0,
      );
    }
    final idx = _advanceIndex(samples, getIdx(), t);
    setIdx(idx);
    return _interpVec(samples, idx, t, dim);
  }

  static double _finite(double v) => (v.isNaN || v.isInfinite) ? 0.0 : v;

  static (double, double) _computeIntervalStats(List<RawSample> samples) {
    if (samples.length < 2) return (0.0, 0.0);
    final diffs = <double>[];
    double worst = 0.0;
    for (int i = 1; i < samples.length; i++) {
      final d = samples[i].tMs - samples[i - 1].tMs;
      if (d >= 0) {
        diffs.add(d);
        if (d > worst) worst = d;
      }
    }
    if (diffs.isEmpty) return (0.0, 0.0);
    diffs.sort();
    final mid = diffs.length ~/ 2;
    final median = diffs.length.isOdd
        ? diffs[mid]
        : (diffs[mid - 1] + diffs[mid]) / 2.0;
    return (median, worst);
  }
}
