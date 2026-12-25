import 'dart:convert';
import 'labels.dart';

class ScriptSegment {
  final int fineCode;
  final int durationSec;

  const ScriptSegment({
    required this.fineCode,
    required this.durationSec,
  });

  ActivityLabel get activity => ActivityLabel.findByFine(fineCode);

  Map<String, dynamic> toJson() => {
        'fineCode': fineCode,
        'durationSec': durationSec,
      };

  factory ScriptSegment.fromJson(Map<String, dynamic> json) => ScriptSegment(
        fineCode: (json['fineCode'] as num).toInt(),
        durationSec: (json['durationSec'] as num).toInt(),
      );
}

class RecordingScript {
  final String id;
  final String name;
  final List<ScriptSegment> segments;
  final int gapSec;

  const RecordingScript({
    required this.id,
    required this.name,
    required this.segments,
    this.gapSec = 5,
  });

  int get totalDurationSec {
    if (segments.isEmpty) return 0;
    final segSum = segments.fold<int>(0, (sum, s) => sum + s.durationSec);
    return segSum + (segments.length * gapSec);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'gapSec': gapSec,
        'segments': segments.map((s) => s.toJson()).toList(),
      };

  factory RecordingScript.fromJson(Map<String, dynamic> json) => RecordingScript(
        id: json['id'] as String,
        name: json['name'] as String,
        gapSec: (json['gapSec'] as num?)?.toInt() ?? 5,
        segments: (json['segments'] as List<dynamic>)
            .map((e) => ScriptSegment.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  static String encodeList(List<RecordingScript> scripts) =>
      jsonEncode(scripts.map((s) => s.toJson()).toList());

  static List<RecordingScript> decodeList(String raw) {
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .map((e) => RecordingScript.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  static List<RecordingScript> defaultPresets() => const [
        RecordingScript(
          id: 'walk_stand',
          name: 'Walking and standing circuit',
          gapSec: 5,
          segments: [
            ScriptSegment(fineCode: 1, durationSec: 30), // Stand Outside
            ScriptSegment(fineCode: 5, durationSec: 90), // Walk Outside
            ScriptSegment(fineCode: 1, durationSec: 30), // Stand Outside
            ScriptSegment(fineCode: 6, durationSec: 60), // Walk Inside
          ],
        ),
        RecordingScript(
          id: 'full_circuit',
          name: 'Full circuit',
          gapSec: 5,
          segments: [
            ScriptSegment(fineCode: 4, durationSec: 60), // Still Sit Inside 60s
            ScriptSegment(fineCode: 5, durationSec: 120), // Walk Outside 120s
            ScriptSegment(fineCode: 1, durationSec: 30), // Stand Outside 30s
            ScriptSegment(fineCode: 6, durationSec: 60), // Walk Inside 60s
            ScriptSegment(fineCode: 4, durationSec: 30), // Still Sit Inside 30s
          ],
        ),
        RecordingScript(
          id: 'custom',
          name: 'Custom',
          gapSec: 5,
          segments: [
            ScriptSegment(fineCode: 3, durationSec: 30), // Sit Outside
            ScriptSegment(fineCode: 5, durationSec: 60), // Walk Outside
          ],
        ),
      ];
}
