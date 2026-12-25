import '../domain/label_timeline.dart';
import 'resampler.dart';

class GpsFixRow {
  final int timeMs;
  final double accuracyM;
  final double latitude;
  final double longitude;
  final double altitudeM;
  final double speedMps;
  final double speedAccMps;
  final double bearingDeg;
  final bool hasSpeed;
  final bool hasSpeedAcc;
  final bool hasBearing;

  const GpsFixRow({
    required this.timeMs,
    required this.accuracyM,
    required this.latitude,
    required this.longitude,
    required this.altitudeM,
    this.speedMps = 0,
    this.speedAccMps = 0,
    this.bearingDeg = 0,
    this.hasSpeed = false,
    this.hasSpeedAcc = false,
    this.hasBearing = false,
  });

  factory GpsFixRow.fromCsvLine(String line) {
    final p = line.split(',');
    return GpsFixRow(
      timeMs: int.parse(p[0].trim()),
      accuracyM: double.parse(p[1].trim()),
      latitude: double.parse(p[2].trim()),
      longitude: double.parse(p[3].trim()),
      altitudeM: double.parse(p[4].trim()),
      speedMps: p.length > 5 ? double.parse(p[5].trim()) : 0.0,
      speedAccMps: p.length > 6 ? double.parse(p[6].trim()) : 0.0,
      bearingDeg: p.length > 7 ? double.parse(p[7].trim()) : 0.0,
      hasSpeed: p.length > 8 ? p[8].trim() == '1' : false,
      hasSpeedAcc: p.length > 9 ? p[9].trim() == '1' : false,
      hasBearing: p.length > 10 ? p[10].trim() == '1' : false,
    );
  }
}

class BatteryRow {
  final int timeMs;
  final int percent;
  final double tempC;

  const BatteryRow({
    required this.timeMs,
    required this.percent,
    required this.tempC,
  });

  factory BatteryRow.fromCsvLine(String line) {
    final p = line.split(',');
    return BatteryRow(
      timeMs: int.parse(p[0].trim()),
      percent: int.parse(p[1].trim()),
      tempC: double.parse(p[2].trim()),
    );
  }
}

class ApiActivityRow {
  final int timeMs;
  final List<int> confidences; // 8 ints

  const ApiActivityRow({
    required this.timeMs,
    required this.confidences,
  });

  factory ApiActivityRow.fromCsvLine(String line) {
    final p = line.split(',');
    return ApiActivityRow(
      timeMs: int.parse(p[0].trim()),
      confidences: List<int>.generate(
        8,
        (i) => (i + 1) < p.length ? int.parse(p[i + 1].trim()) : 0,
      ),
    );
  }
}

class ShlWriter {
  static String formatMotionRow(MotionRow r) {
    return '${r.timeMs} '
        '${r.acc[0].toStringAsFixed(3)} ${r.acc[1].toStringAsFixed(3)} ${r.acc[2].toStringAsFixed(3)} '
        '${r.gyro[0].toStringAsFixed(4)} ${r.gyro[1].toStringAsFixed(4)} ${r.gyro[2].toStringAsFixed(4)} '
        '${r.mag[0].toStringAsFixed(1)} ${r.mag[1].toStringAsFixed(1)} ${r.mag[2].toStringAsFixed(1)} '
        '${r.rot[0].toStringAsFixed(3)} ${r.rot[1].toStringAsFixed(3)} ${r.rot[2].toStringAsFixed(3)} ${r.rot[3].toStringAsFixed(3)} '
        '${r.gravity[0].toStringAsFixed(3)} ${r.gravity[1].toStringAsFixed(3)} ${r.gravity[2].toStringAsFixed(3)} '
        '${r.linearAcc[0].toStringAsFixed(3)} ${r.linearAcc[1].toStringAsFixed(3)} ${r.linearAcc[2].toStringAsFixed(3)} '
        '${r.pressure.toStringAsFixed(2)} 0 0';
  }

  static String formatLabelRow(int timeMs, ResolvedLabel l) {
    return '$timeMs ${l.coarse} ${l.fine} ${l.road} ${l.traffic} 0 0 4';
  }

  static String formatLocationRow(GpsFixRow g) {
    return '${g.timeMs} 0 0 '
        '${g.accuracyM.toStringAsFixed(1)} '
        '${g.latitude.toStringAsFixed(7)} '
        '${g.longitude.toStringAsFixed(7)} '
        '${g.altitudeM.toStringAsFixed(1)}';
  }

  static String formatBatteryRow(BatteryRow b) {
    return '${b.timeMs} 0 0 ${b.percent} ${b.tempC.toStringAsFixed(1)}';
  }

  static String formatSpeedRow(GpsFixRow g) {
    return '${g.timeMs} '
        '${g.speedMps.toStringAsFixed(3)} '
        '${g.speedAccMps.toStringAsFixed(3)} '
        '${g.bearingDeg.toStringAsFixed(2)}';
  }

  static String formatApiRow(ApiActivityRow a) {
    return '${a.timeMs} 0 0 ${a.confidences.join(' ')}';
  }

  static String format00Inf({
    required String userId,
    required int firstSampleMs,
    required int lastSampleMs,
    required String recordId,
  }) {
    final dt = DateTime.fromMillisecondsSinceEpoch(firstSampleMs);
    String two(int v) => v.toString().padLeft(2, '0');
    final readableDate =
        '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
    final lengthMs = lastSampleMs - firstSampleMs;
    return '$userId\n'
        '$firstSampleMs\n'
        '$lastSampleMs\n'
        '$readableDate\n'
        '$lengthMs\n'
        '$recordId\n';
  }
}
