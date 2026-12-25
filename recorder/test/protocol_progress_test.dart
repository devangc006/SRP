import 'package:beat_recorder/domain/labels.dart';
import 'package:beat_recorder/domain/protocol_models.dart';
import 'package:beat_recorder/domain/session_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ProtocolProgressCalculator', () {
    test('computes per-participant, team-wide, and purpose-filtered progress', () {
      final protocol = RecordingProtocol.defaultProtocol();

      final sessions = [
        SessionSummary(
          sessionDir: '/rec/User10/s1',
          recordId: 's1',
          participantFolder: 'User10',
          participantId: 10,
          position: 'Hand',
          startTime: DateTime(2026, 12, 13),
          durationSec: 170,
          totalBytes: 1000,
          isExported: true,
          purpose: RecordingPurpose.training.id,
          protocolItemId: 'p1_hand_still_stable',
          environment: EnvironmentTag.indoor.id,
          handCondition: HandCondition.heldStable.id,
          usableSecondsTotal: 151.04,
          usableSecondsPerClass: const {'still': 151.04},
        ),
        SessionSummary(
          sessionDir: '/rec/User10/s2',
          recordId: 's2',
          participantFolder: 'User10',
          participantId: 10,
          position: 'Hand',
          startTime: DateTime(2026, 12, 13),
          durationSec: 80,
          totalBytes: 500,
          isExported: true,
          purpose: RecordingPurpose.training.id,
          protocolItemId: 'p1_hand_still_stable',
          environment: EnvironmentTag.outdoor.id,
          handCondition: HandCondition.heldStable.id,
          usableSecondsTotal: 64.0,
          usableSecondsPerClass: const {'still': 64.0},
        ),
        SessionSummary(
          sessionDir: '/rec/User20/s3',
          recordId: 's3',
          participantFolder: 'User20',
          participantId: 20,
          position: 'Hand',
          startTime: DateTime(2026, 12, 13),
          durationSec: 170,
          totalBytes: 1000,
          isExported: true,
          purpose: RecordingPurpose.finalTest.id,
          protocolItemId: 'p1_hand_still_stable',
          environment: EnvironmentTag.outdoor.id,
          handCondition: HandCondition.heldStable.id,
          usableSecondsTotal: 152.32,
          usableSecondsPerClass: const {'still': 152.32},
        ),
      ];

      final user10Training = ProtocolProgressCalculator.compute(
        protocol: protocol,
        sessions: sessions,
        participantIdFilter: 10,
        purposeFilter: RecordingPurpose.training.id,
      );

      final p1Indoor = user10Training.slots.firstWhere(
        (s) => s.item.id == 'p1_hand_still_stable' && s.environment == EnvironmentTag.indoor,
      );
      final p1Outdoor = user10Training.slots.firstWhere(
        (s) => s.item.id == 'p1_hand_still_stable' && s.environment == EnvironmentTag.outdoor,
      );
      final p2Indoor = user10Training.slots.firstWhere(
        (s) => s.item.id == 'p2_hand_still_shaking' && s.environment == EnvironmentTag.indoor,
      );

      expect(p1Indoor.status, ProtocolSlotStatus.done);
      expect(p1Outdoor.status, ProtocolSlotStatus.partlyDone);
      expect(p2Indoor.status, ProtocolSlotStatus.missing);
      expect(user10Training.requiredDone, 1);
      expect(user10Training.nextUnfinishedSlot()?.item.id, 'p1_hand_still_stable');
      expect(user10Training.nextUnfinishedSlot()?.environment, EnvironmentTag.outdoor);

      final teamAll = ProtocolProgressCalculator.compute(
        protocol: protocol,
        sessions: sessions,
      );
      final teamP1Outdoor = teamAll.slots.firstWhere(
        (s) => s.item.id == 'p1_hand_still_stable' && s.environment == EnvironmentTag.outdoor,
      );
      expect(teamP1Outdoor.usableSeconds, closeTo(216.32, 0.01));
      expect(teamP1Outdoor.status, ProtocolSlotStatus.done);
    });
  });
}
