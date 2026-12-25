import 'dart:convert';
import 'dart:io';

import 'package:beat_recorder/export/exporter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('SHL Export v1.0 compatibility', () {
    test('unedited v1.1 recording produces identical SHL files to v1.0 raw input', () async {
      final tmp = await Directory.systemTemp.createTemp('beat_recorder_compat_');
      try {
        Future<String> buildRawSession(String name, bool v11Labels) async {
          final sessionDir = Directory(p.join(tmp.path, 'User10', name));
          final rawDir = Directory(p.join(sessionDir.path, 'raw'));
          await rawDir.create(recursive: true);

          const startWallMs = 1796117400000;
          const startElapsedNs = 1000000000;

          final meta = {
            'participantId': 10,
            'position': 'Hand',
            'mode': 'A',
            'countdownSec': 0,
            'tailTrimSec': 0,
            'roadType': 1,
            'startWallMs': startWallMs,
            'startElapsedNs': startElapsedNs,
            if (v11Labels) ...{
              'environment': 'indoor',
              'posture': 'standing',
              'hand': 'right',
              'handCondition': 'held_stable',
              'purpose': 'training',
              'protocolItemId': 'p1_hand_still_stable',
            },
          };
          await File(p.join(rawDir.path, 'meta.json')).writeAsString(jsonEncode(meta));

          final accelBuf = StringBuffer();
          final gyroBuf = StringBuffer();
          for (int ms = 0; ms <= 5000; ms += 10) {
            final ns = startElapsedNs + ms * 1000000;
            accelBuf.writeln('$ns,0.100000,-0.200000,9.800000');
            gyroBuf.writeln('$ns,0.001000,-0.002000,0.003000');
          }
          await File(p.join(rawDir.path, 'accel.csv')).writeAsString(accelBuf.toString());
          await File(p.join(rawDir.path, 'gyro.csv')).writeAsString(gyroBuf.toString());
          await File(p.join(rawDir.path, 'battery.csv'))
              .writeAsString('$startWallMs,85,31.5\n${startWallMs + 5000},84,31.6\n');
          await File(p.join(rawDir.path, 'gps.csv'))
              .writeAsString('${startWallMs + 1000},12.50,9.9161967,76.2750146,1.3,0,0,0,0,0,0\n');

          final labelLine = v11Labels
              ? '$startWallMs,label,1,2,0,1,held_stable,\n'
              : '$startWallMs,label,1,2,0,1,\n';
          await File(p.join(rawDir.path, 'labels_events.csv')).writeAsString(labelLine);
          return sessionDir.path;
        }

        final v10Dir = await buildRawSession('131226_1000_Hand', false);
        final v11Dir = await buildRawSession('131226_1000_Hand_v11', true);

        await SessionExporter.exportSession(v10Dir);
        final report11 = await SessionExporter.exportSession(v11Dir);

        for (final fname in [
          'Label.txt',
          'Hand_Motion.txt',
          'Hand_Location.txt',
          'Hand_Battery.txt',
        ]) {
          final a = await File(p.join(v10Dir, fname)).readAsString();
          final b = await File(p.join(v11Dir, fname)).readAsString();
          expect(b, a, reason: '$fname must be byte-identical for unedited recording');
        }

        expect(report11.batterySampleCount, 2);
        expect(report11.totalUsableSeconds, greaterThan(0));

        final sj = jsonDecode(await File(p.join(v11Dir, 'session.json')).readAsString())
            as Map<String, dynamic>;
        expect(sj['environment'], 'indoor');
        expect(sj['purpose'], 'training');
        expect(sj['usableWindowsPerClass'], isA<Map>());
        expect(sj['gpsQuality'], isA<Map>());
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });
}
