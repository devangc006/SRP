import 'labels.dart';

class RestCalibration {
  final int durationSec;
  final int sampleCountAccel;
  final int sampleCountGyro;
  final List<double> accelMean;
  final List<double> accelStd;
  final List<double> gyroMean;
  final List<double> gyroStd;

  const RestCalibration({
    required this.durationSec,
    required this.sampleCountAccel,
    required this.sampleCountGyro,
    required this.accelMean,
    required this.accelStd,
    required this.gyroMean,
    required this.gyroStd,
  });

  Map<String, dynamic> toJson() => {
        'durationSec': durationSec,
        'sampleCountAccel': sampleCountAccel,
        'sampleCountGyro': sampleCountGyro,
        'accelMean': accelMean,
        'accelStd': accelStd,
        'gyroMean': gyroMean,
        'gyroStd': gyroStd,
      };

  factory RestCalibration.fromJson(Map<String, dynamic> json) {
    List<double> toDoubles(dynamic list) =>
        (list as List<dynamic>).map((e) => (e as num).toDouble()).toList();
    return RestCalibration(
      durationSec: (json['durationSec'] as num).toInt(),
      sampleCountAccel: (json['sampleCountAccel'] as num).toInt(),
      sampleCountGyro: (json['sampleCountGyro'] as num).toInt(),
      accelMean: toDoubles(json['accelMean']),
      accelStd: toDoubles(json['accelStd']),
      gyroMean: toDoubles(json['gyroMean']),
      gyroStd: toDoubles(json['gyroStd']),
    );
  }
}

class SessionConfig {
  final int participantId;
  final PhonePosition position;
  final RecordingMode mode;
  final ActivityLabel modeAActivity;
  final int countdownSec;
  final int tailTrimSec;
  final String? scriptName;
  final int roadType;
  final String notes;
  final String? ageGroup;
  final String? heightRange;
  final String? shoeType;
  final RestCalibration? restCalibration;
  final bool apiModuleEnabled;
  final bool liveHarEnabled;

  // v1.1 tags & protocol fields
  final HandCondition? handCondition;
  final String handConditionNote;
  final EnvironmentTag environment;
  final PostureTag posture;
  final WhichHand hand;
  final RecordingPurpose purpose;
  final String? protocolItemId;
  final int? autoStopUsableSec;

  const SessionConfig({
    required this.participantId,
    required this.position,
    required this.mode,
    this.modeAActivity = const ActivityLabel(
      coarse: 5,
      fine: 10,
      shortName: 'Car Passenger',
      fullName: 'Car;Passenger',
    ),
    this.countdownSec = 15,
    this.tailTrimSec = 10,
    this.scriptName,
    this.roadType = RoadType.city,
    this.notes = '',
    this.ageGroup,
    this.heightRange,
    this.shoeType,
    this.restCalibration,
    this.apiModuleEnabled = true,
    this.liveHarEnabled = true,
    this.handCondition,
    this.handConditionNote = '',
    this.environment = EnvironmentTag.outdoor,
    this.posture = PostureTag.standing,
    this.hand = WhichHand.notApplicable,
    this.purpose = RecordingPurpose.training,
    this.protocolItemId,
    this.autoStopUsableSec,
  });
}

class HarPredictionEntry {
  final int windowIndex;
  final int tMidMs;
  final String rawActivity;
  final String smoothedActivity;
  final double confidence;
  final double probaStill;
  final double probaWalk;
  final double probaVehicle;
  final double inferenceMs;
  final int smoothedHistorySize;
  final bool gpsAvailable;

  const HarPredictionEntry({
    required this.windowIndex,
    required this.tMidMs,
    required this.rawActivity,
    required this.smoothedActivity,
    required this.confidence,
    required this.probaStill,
    required this.probaWalk,
    required this.probaVehicle,
    required this.inferenceMs,
    required this.smoothedHistorySize,
    this.gpsAvailable = false,
  });

  factory HarPredictionEntry.fromMap(Map<dynamic, dynamic> map) {
    return HarPredictionEntry(
      windowIndex: (map['windowIndex'] as num?)?.toInt() ?? 0,
      tMidMs: (map['tMidMs'] as num?)?.toInt() ?? 0,
      rawActivity: (map['rawActivity'] as String?) ?? '',
      smoothedActivity: (map['smoothedActivity'] as String?) ?? '',
      confidence: (map['confidence'] as num?)?.toDouble() ?? 0.0,
      probaStill: (map['probaStill'] as num?)?.toDouble() ?? 0.0,
      probaWalk: (map['probaWalk'] as num?)?.toDouble() ?? 0.0,
      probaVehicle: (map['probaVehicle'] as num?)?.toDouble() ?? 0.0,
      inferenceMs: (map['inferenceMs'] as num?)?.toDouble() ?? 0.0,
      smoothedHistorySize: (map['smoothedHistorySize'] as num?)?.toInt() ?? 0,
      gpsAvailable: map['gpsAvailable'] == true,
    );
  }
}

class HarLiveState {
  final bool enabled;
  final String status;
  final int bufferedSamples;
  final int predictionCount;
  final HarPredictionEntry? latest;
  final List<HarPredictionEntry> recent;

  const HarLiveState({
    this.enabled = false,
    this.status = 'disabled',
    this.bufferedSamples = 0,
    this.predictionCount = 0,
    this.latest,
    this.recent = const [],
  });

  factory HarLiveState.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return const HarLiveState();
    final latestRaw = map['latest'];
    final recentRaw = map['recent'];
    return HarLiveState(
      enabled: map['enabled'] == true,
      status: (map['status'] as String?) ?? 'disabled',
      bufferedSamples: (map['bufferedSamples'] as num?)?.toInt() ?? 0,
      predictionCount: (map['predictionCount'] as num?)?.toInt() ?? 0,
      latest: latestRaw is Map ? HarPredictionEntry.fromMap(latestRaw) : null,
      recent: recentRaw is List
          ? recentRaw
              .whereType<Map>()
              .map((e) => HarPredictionEntry.fromMap(e))
              .toList()
          : const [],
    );
  }
}

class LiveHarStatus {
  final bool running;
  final int elapsedMs;
  final int accelHz;
  final int gyroHz;
  final HarLiveState har;

  const LiveHarStatus({
    this.running = false,
    this.elapsedMs = 0,
    this.accelHz = 0,
    this.gyroHz = 0,
    this.har = const HarLiveState(),
  });

  factory LiveHarStatus.fromMap(Map<dynamic, dynamic> map) {
    return LiveHarStatus(
      running: map['running'] == true,
      elapsedMs: (map['elapsedMs'] as num?)?.toInt() ?? 0,
      accelHz: (map['accelHz'] as num?)?.toInt() ?? 0,
      gyroHz: (map['gyroHz'] as num?)?.toInt() ?? 0,
      har: HarLiveState.fromMap(map['har'] as Map<dynamic, dynamic>?),
    );
  }
}

class RecordingStatus {
  final bool isRecording;
  final bool stoppedFromNotification;
  final bool batteryCriticalStop;
  final String? sessionDir;
  final int elapsedMs;
  final int accelHz;
  final int gyroHz;
  final bool hasGpsFix;
  final double gpsAccuracyM;
  final int gpsFixCount;
  final int batteryPercent;
  final double batteryTempC;
  final int freeStorageBytes;
  final List<String> warnings;
  final HarLiveState har;

  const RecordingStatus({
    this.isRecording = false,
    this.stoppedFromNotification = false,
    this.batteryCriticalStop = false,
    this.sessionDir,
    this.elapsedMs = 0,
    this.accelHz = 0,
    this.gyroHz = 0,
    this.hasGpsFix = false,
    this.gpsAccuracyM = -1.0,
    this.gpsFixCount = 0,
    this.batteryPercent = -1,
    this.batteryTempC = 0.0,
    this.freeStorageBytes = -1,
    this.warnings = const [],
    this.har = const HarLiveState(),
  });

  factory RecordingStatus.fromMap(Map<dynamic, dynamic> map) {
    return RecordingStatus(
      isRecording: map['isRecording'] == true,
      stoppedFromNotification: map['stoppedFromNotification'] == true,
      batteryCriticalStop: map['batteryCriticalStop'] == true,
      sessionDir: map['sessionDir'] as String?,
      elapsedMs: (map['elapsedMs'] as num?)?.toInt() ?? 0,
      accelHz: (map['accelHz'] as num?)?.toInt() ?? 0,
      gyroHz: (map['gyroHz'] as num?)?.toInt() ?? 0,
      hasGpsFix: map['hasGpsFix'] == true,
      gpsAccuracyM: (map['gpsAccuracyM'] as num?)?.toDouble() ?? -1.0,
      gpsFixCount: (map['gpsFixCount'] as num?)?.toInt() ?? 0,
      batteryPercent: (map['batteryPercent'] as num?)?.toInt() ?? -1,
      batteryTempC: (map['batteryTempC'] as num?)?.toDouble() ?? 0.0,
      freeStorageBytes: (map['freeStorageBytes'] as num?)?.toInt() ?? -1,
      warnings: (map['warnings'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      har: HarLiveState.fromMap(map['har'] as Map<dynamic, dynamic>?),
    );
  }
}

class QualityReport {
  final String sessionDir;
  final String recordId;
  final double durationSec;
  final int totalRows;
  final double accelMedianIntervalMs;
  final double accelWorstIntervalMs;
  final double gyroMedianIntervalMs;
  final double gyroWorstIntervalMs;
  final int gapCount;
  final double totalGapMs;
  final double gpsCoveragePct;
  final double gpsMedianAccuracyM;
  final int gpsFixCount;
  final String gpsRating;
  final Map<String, double> labelSeconds;
  final Map<String, int> usableWindowsPerClass;
  final Map<String, double> usableSecondsPerClass;
  final double totalUsableSeconds;
  final double usableSharePct;
  final int labelChangesCount;
  final double labelChangesPerMin;
  final double shortestSegmentSec;
  final double longestSegmentSec;
  final int batterySampleCount;
  final int activitySampleCount;
  final bool apiModuleEnabled;
  final String? protocolItemId;
  final String purpose;
  final String? environment;
  final String? handCondition;
  final bool hasEdits;
  final List<String> warnings;
  final int livePredictionCount;
  final int livePredictionCompared;
  final int livePredictionMatchedRaw;
  final int livePredictionMatchedSmoothed;

  const QualityReport({
    required this.sessionDir,
    required this.recordId,
    required this.durationSec,
    required this.totalRows,
    required this.accelMedianIntervalMs,
    required this.accelWorstIntervalMs,
    required this.gyroMedianIntervalMs,
    required this.gyroWorstIntervalMs,
    required this.gapCount,
    required this.totalGapMs,
    required this.gpsCoveragePct,
    required this.gpsMedianAccuracyM,
    required this.gpsFixCount,
    required this.gpsRating,
    required this.labelSeconds,
    required this.usableWindowsPerClass,
    required this.usableSecondsPerClass,
    required this.totalUsableSeconds,
    required this.usableSharePct,
    required this.labelChangesCount,
    required this.labelChangesPerMin,
    required this.shortestSegmentSec,
    required this.longestSegmentSec,
    required this.batterySampleCount,
    required this.activitySampleCount,
    required this.apiModuleEnabled,
    this.protocolItemId,
    this.purpose = 'training',
    this.environment,
    this.handCondition,
    this.hasEdits = false,
    required this.warnings,
    this.livePredictionCount = 0,
    this.livePredictionCompared = 0,
    this.livePredictionMatchedRaw = 0,
    this.livePredictionMatchedSmoothed = 0,
  });
}

class SessionSummary {
  final String sessionDir;
  final String recordId;
  final String participantFolder;
  final int participantId;
  final String position;
  final DateTime? startTime;
  final double durationSec;
  final int totalBytes;
  final bool isExported;
  final String purpose;
  final String? protocolItemId;
  final String? environment;
  final String? handCondition;
  final double usableSecondsTotal;
  final Map<String, double> usableSecondsPerClass;
  final bool hasEdits;

  const SessionSummary({
    required this.sessionDir,
    required this.recordId,
    required this.participantFolder,
    required this.participantId,
    required this.position,
    required this.startTime,
    required this.durationSec,
    required this.totalBytes,
    required this.isExported,
    this.purpose = 'training',
    this.protocolItemId,
    this.environment,
    this.handCondition,
    this.usableSecondsTotal = 0.0,
    this.usableSecondsPerClass = const {},
    this.hasEdits = false,
  });
}
