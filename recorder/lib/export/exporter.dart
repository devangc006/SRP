import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import '../domain/edit_list.dart';
import '../domain/label_timeline.dart';
import '../domain/labels.dart';
import '../domain/session_models.dart';
import 'resampler.dart';
import 'shl_writer.dart';
import 'usable_data.dart';

class EditorSessionData {
  final String sessionDir;
  final List<int> gridTimesMs;
  final List<bool> isGap;
  final List<ResolvedLabel> originalLabels;
  final SessionEditList editList;
  final List<double> downsampledAccelMag; // 1 point every 25 grid samples (4 Hz)
  final int downsampleStep;
  final String defaultCondition;

  const EditorSessionData({
    required this.sessionDir,
    required this.gridTimesMs,
    required this.isGap,
    required this.originalLabels,
    required this.editList,
    required this.downsampledAccelMag,
    this.downsampleStep = 25,
    this.defaultCondition = '',
  });
}

class SessionExporter {
  static Future<SessionEditList> loadEditList(String sessionDirPath) async {
    final f = File(p.join(sessionDirPath, 'edits.json'));
    if (!await f.exists()) return const SessionEditList();
    try {
      final json = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return SessionEditList.fromJson(json);
    } catch (_) {
      return const SessionEditList();
    }
  }

  static Future<void> saveEditList(
      String sessionDirPath, SessionEditList editList) async {
    final f = File(p.join(sessionDirPath, 'edits.json'));
    if (editList.isEmpty) {
      if (await f.exists()) await f.delete();
      return;
    }
    await f.writeAsString(editList.toPrettyJson());
  }

  static Future<EditorSessionData> loadEditorData(String sessionDirPath) async {
    final rawDir = Directory(p.join(sessionDirPath, 'raw'));
    final metaFile = File(p.join(rawDir.path, 'meta.json'));
    if (!await metaFile.exists()) {
      throw StateError('Missing raw/meta.json in $sessionDirPath');
    }
    final meta = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
    final startWallMs = (meta['startWallMs'] as num?)?.toInt() ?? 0;
    final startElapsedNs = (meta['startElapsedNs'] as num?)?.toInt() ?? 0;
    final mode = (meta['mode'] as String?) ?? 'A';
    final countdownSec = (meta['countdownSec'] as num?)?.toInt() ?? 15;
    final tailTrimSec = (meta['tailTrimSec'] as num?)?.toInt() ?? 10;
    final defaultRoad = (meta['roadType'] as num?)?.toInt() ?? RoadType.city;
    final defaultCond = (meta['handCondition'] as String?) ?? '';

    final accel = await _readVectorCsv(
        File(p.join(rawDir.path, 'accel.csv')), startWallMs, startElapsedNs, 3);
    final gyro = await _readVectorCsv(
        File(p.join(rawDir.path, 'gyro.csv')), startWallMs, startElapsedNs, 3);
    final resampleResult = Resampler.resample(accel: accel, gyro: gyro);
    if (resampleResult.rows.isEmpty) {
      throw StateError('No overlapping accelerometer/gyroscope samples.');
    }

    final labelEvents =
        await _readLabelEvents(File(p.join(rawDir.path, 'labels_events.csv')));
    final timeline = LabelTimeline.build(
      events: labelEvents,
      gridStartMs: resampleResult.gridTimesMs.first,
      gridEndMs: resampleResult.gridTimesMs.last,
      countdownMs: mode == 'A' ? countdownSec * 1000 : 0,
      tailTrimMs: mode == 'A' ? tailTrimSec * 1000 : 0,
      defaultRoad: defaultRoad,
      defaultCondition: defaultCond,
    );
    final originalLabels = timeline.evaluateGrid(
      resampleResult.gridTimesMs,
      resampleResult.isGap,
    );
    final edits = await loadEditList(sessionDirPath);

    const step = 25; // 4 Hz display curve
    final mag = <double>[];
    for (int i = 0; i < resampleResult.rows.length; i += step) {
      final a = resampleResult.rows[i].acc;
      mag.add(math.sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]));
    }

    return EditorSessionData(
      sessionDir: sessionDirPath,
      gridTimesMs: resampleResult.gridTimesMs,
      isGap: resampleResult.isGap,
      originalLabels: originalLabels,
      editList: edits,
      downsampledAccelMag: mag,
      downsampleStep: step,
      defaultCondition: defaultCond,
    );
  }

  static Future<QualityReport> exportSession(
    String sessionDirPath, {
    void Function(double progress, String stage)? onProgress,
  }) async {
    final sessionDir = Directory(sessionDirPath);
    final rawDir = Directory(p.join(sessionDirPath, 'raw'));
    final metaFile = File(p.join(rawDir.path, 'meta.json'));

    if (!await metaFile.exists()) {
      throw StateError('Missing raw/meta.json in $sessionDirPath');
    }

    onProgress?.call(0.05, 'Reading session metadata...');
    final meta = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;

    final startWallMs = (meta['startWallMs'] as num?)?.toInt() ?? 0;
    final startElapsedNs = (meta['startElapsedNs'] as num?)?.toInt() ?? 0;
    final position = (meta['position'] as String?) ?? 'Hips';
    final participantId = (meta['participantId'] as num?)?.toInt() ?? 0;
    final userId = 'User$participantId';
    final recordId = p.basename(sessionDir.path);
    final mode = (meta['mode'] as String?) ?? 'A';
    final countdownSec = (meta['countdownSec'] as num?)?.toInt() ?? 15;
    final tailTrimSec = (meta['tailTrimSec'] as num?)?.toInt() ?? 10;
    final defaultRoad = (meta['roadType'] as num?)?.toInt() ?? RoadType.city;
    final defaultCond = (meta['handCondition'] as String?) ?? '';
    final purpose = (meta['purpose'] as String?) ?? 'training';
    final protocolItemId = meta['protocolItemId'] as String?;
    final environment = meta['environment'] as String?;
    final apiEnabled = meta['apiModuleEnabled'] == true;

    onProgress?.call(0.15, 'Loading raw sensor streams...');
    final accel = await _readVectorCsv(
        File(p.join(rawDir.path, 'accel.csv')), startWallMs, startElapsedNs, 3);
    final gyro = await _readVectorCsv(
        File(p.join(rawDir.path, 'gyro.csv')), startWallMs, startElapsedNs, 3);
    final mag = await _readVectorCsv(
        File(p.join(rawDir.path, 'mag.csv')), startWallMs, startElapsedNs, 3);
    final rot = await _readVectorCsv(
        File(p.join(rawDir.path, 'rot.csv')), startWallMs, startElapsedNs, 4);
    final gravity = await _readVectorCsv(
        File(p.join(rawDir.path, 'gravity.csv')), startWallMs, startElapsedNs, 3);
    final linearAcc = await _readVectorCsv(
        File(p.join(rawDir.path, 'linear_acc.csv')),
        startWallMs,
        startElapsedNs,
        3);
    final pressure = await _readVectorCsv(
        File(p.join(rawDir.path, 'pressure.csv')), startWallMs, startElapsedNs, 1);

    if (accel.length < 2 || gyro.length < 2) {
      throw StateError('Insufficient accelerometer or gyroscope samples to export.');
    }

    onProgress?.call(0.35, 'Resampling to 100 Hz grid...');
    final resampleResult = Resampler.resample(
      accel: accel,
      gyro: gyro,
      mag: mag,
      rot: rot,
      gravity: gravity,
      linearAcc: linearAcc,
      pressure: pressure,
    );

    if (resampleResult.rows.isEmpty) {
      throw StateError('Resampled grid is empty (no overlapping accel/gyro range).');
    }

    onProgress?.call(0.50, 'Evaluating label timeline & edits...');
    final labelEvents = await _readLabelEvents(File(p.join(rawDir.path, 'labels_events.csv')));
    final timeline = LabelTimeline.build(
      events: labelEvents,
      gridStartMs: resampleResult.gridTimesMs.first,
      gridEndMs: resampleResult.gridTimesMs.last,
      countdownMs: mode == 'A' ? countdownSec * 1000 : 0,
      tailTrimMs: mode == 'A' ? tailTrimSec * 1000 : 0,
      defaultRoad: defaultRoad,
      defaultCondition: defaultCond,
    );
    final originalLabels = timeline.evaluateGrid(
      resampleResult.gridTimesMs,
      resampleResult.isGap,
    );

    final editList = await loadEditList(sessionDirPath);
    final resolvedLabels = editList.applyToGrid(
      gridTimesMs: resampleResult.gridTimesMs,
      isGap: resampleResult.isGap,
      original: originalLabels,
    );

    onProgress?.call(0.65, 'Writing ${position}_Motion.txt & Label.txt...');
    final motionFile = File(p.join(sessionDir.path, '${position}_Motion.txt'));
    final labelFile = File(p.join(sessionDir.path, 'Label.txt'));

    final motionSink = motionFile.openWrite();
    final labelSink = labelFile.openWrite();
    final labelCounts = <String, int>{};

    for (int i = 0; i < resampleResult.rows.length; i++) {
      final row = resampleResult.rows[i];
      final lbl = resolvedLabels[i];
      motionSink.write(ShlWriter.formatMotionRow(row));
      motionSink.write('\n');
      labelSink.write(ShlWriter.formatLabelRow(row.timeMs, lbl));
      labelSink.write('\n');

      final lblName = ActivityLabel.findByFine(lbl.fine).shortName;
      labelCounts[lblName] = (labelCounts[lblName] ?? 0) + 1;
    }
    await motionSink.flush();
    await motionSink.close();
    await labelSink.flush();
    await labelSink.close();

    onProgress?.call(0.80, 'Writing Location, Battery, Speed & API files...');
    final gpsRows = await _readGpsRows(File(p.join(rawDir.path, 'gps.csv')));
    gpsRows.sort((a, b) => a.timeMs.compareTo(b.timeMs));

    final locFile = File(p.join(sessionDir.path, '${position}_Location.txt'));
    final locSink = locFile.openWrite();
    final speedFile = File(p.join(sessionDir.path, '${position}_Speed.txt'));
    final speedSink = speedFile.openWrite();
    final accuracies = <double>[];

    for (final g in gpsRows) {
      locSink.write(ShlWriter.formatLocationRow(g));
      locSink.write('\n');
      if (g.hasSpeed) {
        speedSink.write(ShlWriter.formatSpeedRow(g));
        speedSink.write('\n');
      }
      if (g.accuracyM > 0) {
        accuracies.add(g.accuracyM);
      }
    }
    await locSink.flush();
    await locSink.close();
    await speedSink.flush();
    await speedSink.close();

    final batteryRows = await _readBatteryRows(File(p.join(rawDir.path, 'battery.csv')));
    final batFile = File(p.join(sessionDir.path, '${position}_Battery.txt'));
    final batSink = batFile.openWrite();
    for (final b in batteryRows) {
      batSink.write(ShlWriter.formatBatteryRow(b));
      batSink.write('\n');
    }
    await batSink.flush();
    await batSink.close();

    int activityCount = 0;
    final activityFile = File(p.join(rawDir.path, 'activity.csv'));
    if (await activityFile.exists()) {
      final apiRows = await _readApiRows(activityFile);
      activityCount = apiRows.length;
      if (apiRows.isNotEmpty || apiEnabled) {
        final apiOut = File(p.join(sessionDir.path, '${position}_API.txt'));
        final apiSink = apiOut.openWrite();
        for (final a in apiRows) {
          apiSink.write(ShlWriter.formatApiRow(a));
          apiSink.write('\n');
        }
        await apiSink.flush();
        await apiSink.close();
      }
    }

    // Export optional on-device HAR predictions (extra file; SHL files remain unchanged)
    int livePredCount = 0;
    int livePredCompared = 0;
    int livePredMatchedRaw = 0;
    int livePredMatchedSmoothed = 0;
    final rawPredFile = File(p.join(rawDir.path, 'predictions.csv'));
    if (await rawPredFile.exists()) {
      final predLines = (await rawPredFile.readAsLines())
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      if (predLines.isNotEmpty) {
        final predOut = File(p.join(sessionDir.path, '${position}_Predictions.txt'));
        final predSink = predOut.openWrite();
        predSink.writeln(
          'window_index t_mid_ms raw_activity smoothed_activity confidence '
          'proba_still proba_walk proba_vehicle inference_ms',
        );
        final firstGrid = resampleResult.gridTimesMs.first;
        for (final line in predLines) {
          final parts = line.split(',');
          if (parts.length < 9) continue;
          livePredCount++;
          predSink.writeln(parts.sublist(0, 9).join(' '));
          final tMid = int.tryParse(parts[1]);
          if (tMid != null) {
            final idx = ((tMid - firstGrid) / 10.0).round();
            if (idx >= 0 && idx < resolvedLabels.length) {
              final coarse = resolvedLabels[idx].coarse;
              final expected = _coarseToHarClass(coarse);
              if (expected != null) {
                livePredCompared++;
                if (parts[2] == expected) livePredMatchedRaw++;
                if (parts[3] == expected) livePredMatchedSmoothed++;
              }
            }
          }
        }
        await predSink.flush();
        await predSink.close();
      }
    }

    onProgress?.call(0.90, 'Computing usable-data quality & writing session.json...');
    final firstMs = resampleResult.gridTimesMs.first;
    final lastMs = resampleResult.gridTimesMs.last;
    final infFile = File(p.join(sessionDir.path, '00inf.txt'));
    await infFile.writeAsString(ShlWriter.format00Inf(
      userId: userId,
      firstSampleMs: firstMs,
      lastSampleMs: lastMs,
      recordId: recordId,
    ));

    final durationSec = (lastMs - firstMs) / 1000.0;
    final labelSeconds = labelCounts.map((k, v) => MapEntry(k, v * 0.01));

    // GPS coverage & rating
    final durationSecsInt = durationSec.ceil().clamp(1, 1000000);
    final gpsSecondBuckets = <int>{};
    for (final g in gpsRows) {
      if (g.timeMs >= firstMs && g.timeMs <= lastMs) {
        gpsSecondBuckets.add((g.timeMs - firstMs) ~/ 1000);
      }
    }
    final gpsCoveragePct =
        ((gpsSecondBuckets.length / durationSecsInt) * 100.0).clamp(0.0, 100.0);

    double gpsMedianAcc = 0.0;
    if (accuracies.isNotEmpty) {
      accuracies.sort();
      final mid = accuracies.length ~/ 2;
      gpsMedianAcc = accuracies.length.isOdd
          ? accuracies[mid]
          : (accuracies[mid - 1] + accuracies[mid]) / 2.0;
    }

    final gpsRating = UsableDataAnalyzer.computeGpsRating(
      gpsFixCount: gpsRows.length,
      gpsCoveragePct: gpsCoveragePct,
      gpsMedianAccuracyM: gpsMedianAcc,
    );

    final usableStats = UsableDataAnalyzer.analyze(
      gridTimesMs: resampleResult.gridTimesMs,
      isGap: resampleResult.isGap,
      labels: resolvedLabels,
    );

    final warnings = UsableDataAnalyzer.buildActionableWarnings(
      stats: usableStats,
      accelMedianIntervalMs: resampleResult.accelMedianIntervalMs,
      gyroMedianIntervalMs: resampleResult.gyroMedianIntervalMs,
      gapCount: resampleResult.gapCount,
      totalGapMs: resampleResult.totalGapMs,
      gpsFixCount: gpsRows.length,
      apiModuleEnabled: apiEnabled,
      activitySampleCount: activityCount,
      protocolItemId: protocolItemId,
      protocolTargetSec: (meta['protocolTargetSec'] as num?)?.toInt() ?? 150,
    );

    final sessionJson = <String, dynamic>{
      ...meta,
      'appVersion': '1.1.0+2',
      'recordId': recordId,
      'userId': userId,
      'environment': environment,
      'posture': meta['posture'],
      'hand': meta['hand'],
      'handCondition': meta['handCondition'],
      'handConditionNote': meta['handConditionNote'],
      'purpose': purpose,
      'protocolItemId': protocolItemId,
      'gridStartMs': firstMs,
      'gridEndMs': lastMs,
      'durationSec': durationSec,
      'totalRows': resampleResult.rows.length,
      'requestedIntervalMs': 10.0,
      'achievedAccelMedianIntervalMs': resampleResult.accelMedianIntervalMs,
      'achievedAccelWorstIntervalMs': resampleResult.accelWorstIntervalMs,
      'achievedGyroMedianIntervalMs': resampleResult.gyroMedianIntervalMs,
      'achievedGyroWorstIntervalMs': resampleResult.gyroWorstIntervalMs,
      'gapCount': resampleResult.gapCount,
      'totalGapMs': resampleResult.totalGapMs,
      'gpsFixCount': gpsRows.length,
      'gpsCoveragePct': gpsCoveragePct,
      'gpsMedianAccuracyM': gpsMedianAcc,
      'gpsQuality': {
        'coveragePct': double.parse(gpsCoveragePct.toStringAsFixed(1)),
        'medianAccuracyM': double.parse(gpsMedianAcc.toStringAsFixed(2)),
        'fixCount': gpsRows.length,
        'rating': gpsRating,
      },
      'batterySampleCount': batteryRows.length,
      'activitySampleCount': activityCount,
      'livePredictions': {
        'count': livePredCount,
        'compared': livePredCompared,
        'matchedRaw': livePredMatchedRaw,
        'matchedSmoothed': livePredMatchedSmoothed,
      },
      'usableWindowsPerClass': usableStats.usableWindowsPerClass,
      'usableSecondsPerClass': usableStats.usableSecondsPerClass,
      'totalUsableSeconds': usableStats.totalUsableSeconds,
      'usableSharePct': usableStats.usableSharePct,
      'labelChangesCount': usableStats.labelChangesCount,
      'labelChangesPerMin': usableStats.labelChangesPerMin,
      'shortestSegmentSec': usableStats.shortestSegmentSec,
      'longestSegmentSec': usableStats.longestSegmentSec,
      'labelDurationsSec': labelSeconds,
      'edits': editList.toJson(),
      'warnings': warnings,
      'sessionCompleted': true,
    };

    final sessionJsonFile = File(p.join(sessionDir.path, 'session.json'));
    await sessionJsonFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(sessionJson),
    );

    meta['sessionCompleted'] = true;
    await metaFile.writeAsString(
      const JsonEncoder.withIndent('  ').convert(meta),
    );

    onProgress?.call(1.0, 'Export complete!');

    return QualityReport(
      sessionDir: sessionDir.path,
      recordId: recordId,
      durationSec: durationSec,
      totalRows: resampleResult.rows.length,
      accelMedianIntervalMs: resampleResult.accelMedianIntervalMs,
      accelWorstIntervalMs: resampleResult.accelWorstIntervalMs,
      gyroMedianIntervalMs: resampleResult.gyroMedianIntervalMs,
      gyroWorstIntervalMs: resampleResult.gyroWorstIntervalMs,
      gapCount: resampleResult.gapCount,
      totalGapMs: resampleResult.totalGapMs,
      gpsCoveragePct: gpsCoveragePct,
      gpsMedianAccuracyM: gpsMedianAcc,
      gpsFixCount: gpsRows.length,
      gpsRating: gpsRating,
      labelSeconds: labelSeconds,
      usableWindowsPerClass: usableStats.usableWindowsPerClass,
      usableSecondsPerClass: usableStats.usableSecondsPerClass,
      totalUsableSeconds: usableStats.totalUsableSeconds,
      usableSharePct: usableStats.usableSharePct,
      labelChangesCount: usableStats.labelChangesCount,
      labelChangesPerMin: usableStats.labelChangesPerMin,
      shortestSegmentSec: usableStats.shortestSegmentSec,
      longestSegmentSec: usableStats.longestSegmentSec,
      batterySampleCount: batteryRows.length,
      activitySampleCount: activityCount,
      apiModuleEnabled: apiEnabled,
      protocolItemId: protocolItemId,
      purpose: purpose,
      environment: environment,
      handCondition: meta['handCondition'] as String?,
      hasEdits: !editList.isEmpty,
      warnings: warnings,
      livePredictionCount: livePredCount,
      livePredictionCompared: livePredCompared,
      livePredictionMatchedRaw: livePredMatchedRaw,
      livePredictionMatchedSmoothed: livePredMatchedSmoothed,
    );
  }

  static String? _coarseToHarClass(int coarse) {
    if (coarse == 1) return 'still';
    if (coarse == 2) return 'walk';
    if (coarse == 5 || coarse == 6) return 'vehicle';
    return null;
  }

  static Future<String> zipSession(String sessionDirPath) async {
    final dir = Directory(sessionDirPath);
    final zipPath = '${dir.path}.zip';
    final encoder = ZipFileEncoder();
    encoder.create(zipPath);
    await encoder.addDirectory(dir, includeDirName: true);
    encoder.close();
    return zipPath;
  }

  static Future<List<String>> findUnfinishedSessions(String recordingsBasePath) async {
    final base = Directory(recordingsBasePath);
    if (!await base.exists()) return [];
    final unfinished = <String>[];
    await for (final userEntity in base.list()) {
      if (userEntity is! Directory) continue;
      await for (final sessionEntity in userEntity.list()) {
        if (sessionEntity is! Directory) continue;
        final metaFile = File(p.join(sessionEntity.path, 'raw', 'meta.json'));
        final accelFile = File(p.join(sessionEntity.path, 'raw', 'accel.csv'));
        if (await metaFile.exists() && await accelFile.exists()) {
          try {
            final meta = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
            if (meta['sessionCompleted'] != true) {
              unfinished.add(sessionEntity.path);
            }
          } catch (_) {}
        }
      }
    }
    return unfinished;
  }

  static Future<List<SessionSummary>> listSessions(String recordingsBasePath) async {
    final base = Directory(recordingsBasePath);
    if (!await base.exists()) return [];
    final list = <SessionSummary>[];

    await for (final userEntity in base.list()) {
      if (userEntity is! Directory) continue;
      final userName = p.basename(userEntity.path);
      if (!userName.startsWith('User')) continue;
      final parsedId = int.tryParse(userName.substring(4)) ?? 0;

      await for (final sessionEntity in userEntity.list()) {
        if (sessionEntity is! Directory) continue;
        final recordId = p.basename(sessionEntity.path);
        final sessionJsonFile = File(p.join(sessionEntity.path, 'session.json'));
        final metaFile = File(p.join(sessionEntity.path, 'raw', 'meta.json'));

        double durationSec = 0;
        DateTime? startTime;
        String position = recordId.split('_').last;
        bool isExported = await File(p.join(sessionEntity.path, 'Label.txt')).exists();
        int participantId = parsedId;
        String purpose = 'training';
        String? protocolItemId;
        String? environment;
        String? handCondition;
        double usableTotal = 0.0;
        Map<String, double> usableByClass = const {};
        bool hasEdits = await File(p.join(sessionEntity.path, 'edits.json')).exists();

        if (await sessionJsonFile.exists()) {
          try {
            final j = jsonDecode(await sessionJsonFile.readAsString()) as Map<String, dynamic>;
            durationSec = (j['durationSec'] as num?)?.toDouble() ?? 0.0;
            final startMs = (j['startWallMs'] as num?)?.toInt();
            if (startMs != null) {
              startTime = DateTime.fromMillisecondsSinceEpoch(startMs);
            }
            position = (j['position'] as String?) ?? position;
            participantId = (j['participantId'] as num?)?.toInt() ?? participantId;
            purpose = (j['purpose'] as String?) ?? 'training';
            protocolItemId = j['protocolItemId'] as String?;
            environment = j['environment'] as String?;
            handCondition = j['handCondition'] as String?;
            usableTotal = (j['totalUsableSeconds'] as num?)?.toDouble() ?? 0.0;
            final rawUsable = j['usableSecondsPerClass'] as Map<String, dynamic>?;
            if (rawUsable != null) {
              usableByClass = rawUsable.map(
                (k, v) => MapEntry(k, (v as num).toDouble()),
              );
            }
          } catch (_) {}
        } else if (await metaFile.exists()) {
          try {
            final j = jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
            final startMs = (j['startWallMs'] as num?)?.toInt();
            if (startMs != null) {
              startTime = DateTime.fromMillisecondsSinceEpoch(startMs);
            }
            position = (j['position'] as String?) ?? position;
            participantId = (j['participantId'] as num?)?.toInt() ?? participantId;
            purpose = (j['purpose'] as String?) ?? 'training';
            protocolItemId = j['protocolItemId'] as String?;
            environment = j['environment'] as String?;
            handCondition = j['handCondition'] as String?;
          } catch (_) {}
        }

        int totalBytes = 0;
        await for (final f in sessionEntity.list(recursive: true)) {
          if (f is File) {
            totalBytes += await f.length();
          }
        }

        list.add(SessionSummary(
          sessionDir: sessionEntity.path,
          recordId: recordId,
          participantFolder: userName,
          participantId: participantId,
          position: position,
          startTime: startTime,
          durationSec: durationSec,
          totalBytes: totalBytes,
          isExported: isExported,
          purpose: purpose,
          protocolItemId: protocolItemId,
          environment: environment,
          handCondition: handCondition,
          usableSecondsTotal: usableTotal,
          usableSecondsPerClass: usableByClass,
          hasEdits: hasEdits,
        ));
      }
    }

    list.sort((a, b) => (b.startTime ?? DateTime(0)).compareTo(a.startTime ?? DateTime(0)));
    return list;
  }

  static Future<List<RawSample>> _readVectorCsv(
    File file,
    int startWallMs,
    int startElapsedNs,
    int dim,
  ) async {
    if (!await file.exists()) return const [];
    final lines = await file.readAsLines();
    final samples = <RawSample>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      final parts = line.split(',');
      if (parts.length < dim + 1) continue;
      final ns = int.tryParse(parts[0].trim());
      if (ns == null) continue;
      final tMs = Resampler.nsToEpochMs(ns, startWallMs, startElapsedNs);
      final vals = List<double>.generate(
        dim,
        (i) => double.tryParse(parts[i + 1].trim()) ?? 0.0,
      );
      samples.add(RawSample(tMs, vals));
    }
    samples.sort((a, b) => a.tMs.compareTo(b.tMs));
    return samples;
  }

  static Future<List<LabelEvent>> _readLabelEvents(File file) async {
    if (!await file.exists()) return const [];
    final lines = await file.readAsLines();
    final list = <LabelEvent>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      try {
        list.add(LabelEvent.fromCsvLine(line));
      } catch (_) {}
    }
    return list;
  }

  static Future<List<GpsFixRow>> _readGpsRows(File file) async {
    if (!await file.exists()) return const [];
    final lines = await file.readAsLines();
    final list = <GpsFixRow>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      try {
        list.add(GpsFixRow.fromCsvLine(line));
      } catch (_) {}
    }
    return list;
  }

  static Future<List<BatteryRow>> _readBatteryRows(File file) async {
    if (!await file.exists()) return const [];
    final lines = await file.readAsLines();
    final list = <BatteryRow>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      try {
        list.add(BatteryRow.fromCsvLine(line));
      } catch (_) {}
    }
    return list;
  }

  static Future<List<ApiActivityRow>> _readApiRows(File file) async {
    if (!await file.exists()) return const [];
    final lines = await file.readAsLines();
    final list = <ApiActivityRow>[];
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      try {
        list.add(ApiActivityRow.fromCsvLine(line));
      } catch (_) {}
    }
    return list;
  }
}
