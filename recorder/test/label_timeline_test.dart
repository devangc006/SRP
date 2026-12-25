import 'package:flutter_test/flutter_test.dart';
import 'package:beat_recorder/domain/label_timeline.dart';
import 'package:beat_recorder/domain/labels.dart';

void main() {
  group('LabelTimeline', () {
    test('applies countdown, tail trim, and gap-to-null', () {
      final gridTimes = List<int>.generate(60, (i) => 10000 + i * 1000); // 10s..69s
      final isGap = List<bool>.filled(60, false);
      isGap[30] = true; // gap at 40000 ms

      final timeline = LabelTimeline.build(
        events: const [
          LabelEvent(tMs: 10000, event: 'label', coarse: 5, fine: 10, road: RoadType.city),
        ],
        gridStartMs: 10000,
        gridEndMs: 69000,
        countdownMs: 15000, // active from 25000
        tailTrimMs: 10000, // active until 59000
      );

      final out = timeline.evaluateGrid(gridTimes, isGap);
      expect(out[0].coarse, 0); // inside countdown
      expect(out[14].coarse, 0); // 24000 < 25000
      expect(out[15].coarse, 5); // 25000 active
      expect(out[15].fine, 10);
      expect(out[30].coarse, 0); // gap override
      expect(out[30].fine, 0);
      expect(out[49].coarse, 5); // 59000 active
      expect(out[50].coarse, 0); // 60000 > 59000 tail trim
    });

    test('reverts label change on undo within 10 s, ignores undo after 10 s', () {
      final gridTimes = [1000, 5000, 12000, 20000, 35000];
      final isGap = List<bool>.filled(gridTimes.length, false);

      final timeline = LabelTimeline.build(
        events: const [
          LabelEvent(tMs: 1000, event: 'label', coarse: 1, fine: 1),
          LabelEvent(tMs: 5000, event: 'label', coarse: 2, fine: 5),
          LabelEvent(tMs: 12000, event: 'undo', coarse: 0, fine: 0), // 7s <= 10s -> reverts (2,5)
          LabelEvent(tMs: 20000, event: 'label', coarse: 9, fine: 20),
          LabelEvent(tMs: 35000, event: 'undo', coarse: 0, fine: 0), // 15s > 10s -> ignored
        ],
        gridStartMs: 1000,
        gridEndMs: 35000,
      );

      final out = timeline.evaluateGrid(gridTimes, isGap);
      expect(out[0].fine, 1);
      expect(out[1].fine, 1); // (2,5) was undone!
      expect(out[2].fine, 1);
      expect(out[3].fine, 20);
      expect(out[4].fine, 20); // undo after 15s was ignored
    });
  });
}
