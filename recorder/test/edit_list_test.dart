import 'package:beat_recorder/domain/edit_list.dart';
import 'package:beat_recorder/domain/label_timeline.dart';
import 'package:beat_recorder/export/shl_writer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SessionEditList', () {
    test('trims start/end, nulls range, relabels segment, and preserves gaps', () {
      // 10 samples from 1000..1090 ms
      final gridTimes = List<int>.generate(10, (i) => 1000 + i * 10);
      final isGap = List<bool>.filled(10, false);
      isGap[5] = true; // 1050 ms is a gap

      final original = List<ResolvedLabel>.generate(
        10,
        (i) => ResolvedLabel(
          coarse: isGap[i] ? 0 : 1,
          fine: isGap[i] ? 0 : 1,
          road: 1,
          traffic: 0,
          condition: 'held_stable',
        ),
      );

      const edits = SessionEditList(
        trimStartMs: 1020, // 1000, 1010 -> null
        trimEndMs: 1080, // 1090 -> null
        operations: [
          EditOperation(
            type: EditOperationType.setNull,
            startMs: 1030,
            endMs: 1040,
          ),
          EditOperation(
            type: EditOperationType.relabel,
            startMs: 1050,
            endMs: 1080,
            coarse: 2,
            fine: 5,
          ),
          EditOperation(
            type: EditOperationType.setCondition,
            startMs: 1060,
            endMs: 1080,
            condition: 'normal_arm_swing',
          ),
        ],
      );

      final edited = edits.applyToGrid(
        gridTimesMs: gridTimes,
        isGap: isGap,
        original: original,
      );

      // 1000, 1010 trimmed -> (0,0)
      expect(edited[0].coarse, 0);
      expect(edited[1].coarse, 0);
      // 1020 still original (1,1)
      expect(edited[2].coarse, 1);
      expect(edited[2].fine, 1);
      // 1030, 1040 nulled -> (0,0)
      expect(edited[3].coarse, 0);
      expect(edited[4].coarse, 0);
      // 1050 is gap -> stays (0,0) even after relabel
      expect(edited[5].coarse, 0);
      // 1060..1080 relabelled -> (2,5) with new condition
      expect(edited[6].coarse, 2);
      expect(edited[6].fine, 5);
      expect(edited[6].condition, 'normal_arm_swing');
      expect(ShlWriter.formatLabelRow(gridTimes[6], edited[6]), '1060 2 5 1 0 0 0 4');
      // 1090 trimmed -> (0,0)
      expect(edited[9].coarse, 0);

      // Revert to original produces original labels
      const revertedEdits = SessionEditList();
      final reverted = revertedEdits.applyToGrid(
        gridTimesMs: gridTimes,
        isGap: isGap,
        original: original,
      );
      expect(reverted[0].coarse, 1);
      expect(reverted[6].coarse, 1);
      expect(reverted[9].coarse, 1);
    });
  });
}
