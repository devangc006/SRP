import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;

import '../domain/session_models.dart';

class EnvironmentStatus {
  final bool hasAccel;
  final bool hasGyro;
  final bool batteryExempt;
  final bool gpsEnabled;
  final bool playServicesAvailable;
  final int freeStorageBytes;
  final int batteryPercent;
  final String manufacturer;
  final String model;
  final int sdkInt;

  const EnvironmentStatus({
    this.hasAccel = false,
    this.hasGyro = false,
    this.batteryExempt = false,
    this.gpsEnabled = false,
    this.playServicesAvailable = false,
    this.freeStorageBytes = 0,
    this.batteryPercent = -1,
    this.manufacturer = '',
    this.model = '',
    this.sdkInt = 0,
  });

  factory EnvironmentStatus.fromMap(Map<dynamic, dynamic> map) {
    return EnvironmentStatus(
      hasAccel: map['hasAccel'] == true,
      hasGyro: map['hasGyro'] == true,
      batteryExempt: map['batteryExempt'] == true,
      gpsEnabled: map['gpsEnabled'] == true,
      playServicesAvailable: map['playServicesAvailable'] == true,
      freeStorageBytes: (map['freeStorageBytes'] as num?)?.toInt() ?? 0,
      batteryPercent: (map['batteryPercent'] as num?)?.toInt() ?? -1,
      manufacturer: (map['manufacturer'] as String?) ?? '',
      model: (map['model'] as String?) ?? '',
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
    );
  }
}

class RecorderChannel {
  static const _cmd = MethodChannel('com.beatrecorder.app/commands');
  static const _status = EventChannel('com.beatrecorder.app/status');
  static const _liveHar = EventChannel('com.beatrecorder.app/live_har');

  static Stream<RecordingStatus> get statusStream {
    return _status.receiveBroadcastStream().map((event) {
      if (event is Map) {
        return RecordingStatus.fromMap(event);
      }
      return const RecordingStatus();
    });
  }

  static Stream<LiveHarStatus> get liveHarStream {
    return _liveHar.receiveBroadcastStream().map((event) {
      if (event is Map) {
        return LiveHarStatus.fromMap(event);
      }
      return const LiveHarStatus();
    });
  }

  static Future<bool> startLivePrediction() async {
    final ok = await _cmd.invokeMethod<bool>('startLivePrediction');
    return ok == true;
  }

  static Future<void> stopLivePrediction() async {
    await _cmd.invokeMethod<bool>('stopLivePrediction');
  }

  static Future<EnvironmentStatus> checkEnvironment() async {
    final res = await _cmd.invokeMethod<Map<dynamic, dynamic>>('checkEnvironment');
    return EnvironmentStatus.fromMap(res ?? const {});
  }

  static Future<String> getRecordingsBasePath() async {
    final path = await _cmd.invokeMethod<String>('getRecordingsBasePath');
    return path ?? '';
  }

  static Future<String> startRecording(
    SessionConfig config,
    EnvironmentStatus env,
  ) async {
    final basePath = await getRecordingsBasePath();
    final now = DateTime.now();
    final stamp = DateFormat('ddMMyy_HHmm').format(now);
    final userFolder = 'User${config.participantId}';
    final sessionFolderName = '${stamp}_${config.position.folderPrefix}';
    final sessionDir = p.join(basePath, userFolder, sessionFolderName);
    await Directory(p.join(sessionDir, 'raw')).create(recursive: true);

    final effectiveApiEnabled = config.apiModuleEnabled && env.playServicesAvailable;

    final meta = <String, dynamic>{
      'participantId': config.participantId,
      'position': config.position.folderPrefix,
      'mode': config.mode.code,
      'scriptName': config.scriptName,
      'countdownSec': config.mode.code == 'A' ? config.countdownSec : 0,
      'tailTrimSec': config.mode.code == 'A' ? config.tailTrimSec : 0,
      'roadType': config.roadType,
      'notes': config.notes,
      'ageGroup': config.ageGroup,
      'heightRange': config.heightRange,
      'shoeType': config.shoeType,
      'restCalibration': config.restCalibration?.toJson(),
      'apiModuleEnabled': effectiveApiEnabled,
      'liveHarEnabled': config.liveHarEnabled,
      'handCondition': config.handCondition?.id,
      'handConditionNote': config.handConditionNote,
      'environment': config.environment.id,
      'posture': config.posture.id,
      'hand': config.hand.id,
      'purpose': config.purpose.id,
      'protocolItemId': config.protocolItemId,
      'autoStopUsableSec': config.autoStopUsableSec,
      'protocolTargetSec': config.autoStopUsableSec ?? 150,
      'device': {
        'manufacturer': env.manufacturer,
        'model': env.model,
        'sdkInt': env.sdkInt,
      },
    };

    await _cmd.invokeMethod<bool>('startRecording', {
      'sessionDir': sessionDir,
      'metaJson': jsonEncode(meta),
      'apiEnabled': effectiveApiEnabled,
      'liveHarEnabled': config.liveHarEnabled,
    });

    return sessionDir;
  }

  static Future<void> stopRecording() async {
    await _cmd.invokeMethod<bool>('stopRecording');
  }

  static Future<void> logLabelEvent({
    required String event,
    required int coarse,
    required int fine,
    int traffic = 0,
    int road = 1,
    String condition = '',
    String note = '',
  }) async {
    await _cmd.invokeMethod<bool>('logLabelEvent', {
      'event': event,
      'coarse': coarse,
      'fine': fine,
      'traffic': traffic,
      'road': road,
      'condition': condition,
      'note': note,
    });
  }

  static Future<RecordingStatus> getActiveSessionState() async {
    final res = await _cmd.invokeMethod<Map<dynamic, dynamic>>('getActiveSessionState');
    return RecordingStatus.fromMap(res ?? const {});
  }

  static Future<RestCalibration> runRestCalibration({int durationSeconds = 20}) async {
    final res = await _cmd.invokeMethod<Map<dynamic, dynamic>>(
      'runRestCalibration',
      {'durationSeconds': durationSeconds},
    );
    final map = Map<String, dynamic>.from(res ?? const {});
    return RestCalibration.fromJson(map);
  }

  static Future<void> vibrateCue({String type = 'default'}) async {
    await _cmd.invokeMethod<bool>('vibrateCue', {'type': type});
  }

  static Future<void> requestIgnoreBatteryOptimization() async {
    await _cmd.invokeMethod<bool>('requestIgnoreBatteryOptimization');
  }

  static Future<void> openBatterySettings() async {
    await _cmd.invokeMethod<bool>('openBatterySettings');
  }

  static Future<void> openLocationSettings() async {
    await _cmd.invokeMethod<bool>('openLocationSettings');
  }

  static Future<void> openAppSettings() async {
    await _cmd.invokeMethod<bool>('openAppSettings');
  }
}
