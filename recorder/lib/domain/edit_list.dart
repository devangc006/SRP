import 'dart:convert';
import 'label_timeline.dart';

enum EditOperationType {
  setNull('set_null'),
  relabel('relabel'),
  setCondition('set_condition');

  final String id;
  const EditOperationType(this.id);

  static EditOperationType fromId(String id) {
    return EditOperationType.values.firstWhere(
      (e) => e.id == id,
      orElse: () => EditOperationType.setNull,
    );
  }
}

class EditOperation {
  final EditOperationType type;
  final int startMs;
  final int endMs;
  final int coarse;
  final int fine;
  final String condition;

  const EditOperation({
    required this.type,
    required this.startMs,
    required this.endMs,
    this.coarse = 0,
    this.fine = 0,
    this.condition = '',
  });

  Map<String, dynamic> toJson() => {
        'type': type.id,
        'startMs': startMs,
        'endMs': endMs,
        'coarse': coarse,
        'fine': fine,
        'condition': condition,
      };

  factory EditOperation.fromJson(Map<String, dynamic> json) => EditOperation(
        type: EditOperationType.fromId(json['type'] as String? ?? 'set_null'),
        startMs: (json['startMs'] as num).toInt(),
        endMs: (json['endMs'] as num).toInt(),
        coarse: (json['coarse'] as num?)?.toInt() ?? 0,
        fine: (json['fine'] as num?)?.toInt() ?? 0,
        condition: (json['condition'] as String?) ?? '',
      );
}

class TimelineSegmentView {
  final int startMs;
  final int endMs;
  final int coarse;
  final int fine;
  final String condition;

  const TimelineSegmentView({
    required this.startMs,
    required this.endMs,
    required this.coarse,
    required this.fine,
    required this.condition,
  });

  double get durationSec => (endMs - startMs) / 1000.0;
}

class SessionEditList {
  final int? trimStartMs;
  final int? trimEndMs;
  final List<EditOperation> operations;

  const SessionEditList({
    this.trimStartMs,
    this.trimEndMs,
    this.operations = const [],
  });

  bool get isEmpty =>
      trimStartMs == null && trimEndMs == null && operations.isEmpty;

  SessionEditList copyWith({
    int? Function()? trimStartMs,
    int? Function()? trimEndMs,
    List<EditOperation>? operations,
  }) {
    return SessionEditList(
      trimStartMs: trimStartMs != null ? trimStartMs() : this.trimStartMs,
      trimEndMs: trimEndMs != null ? trimEndMs() : this.trimEndMs,
      operations: operations ?? this.operations,
    );
  }

  Map<String, dynamic> toJson() => {
        'trimStartMs': trimStartMs,
        'trimEndMs': trimEndMs,
        'operations': operations.map((o) => o.toJson()).toList(),
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory SessionEditList.fromJson(Map<String, dynamic> json) => SessionEditList(
        trimStartMs: (json['trimStartMs'] as num?)?.toInt(),
        trimEndMs: (json['trimEndMs'] as num?)?.toInt(),
        operations: ((json['operations'] as List<dynamic>?) ?? const [])
            .map((e) => EditOperation.fromJson(e as Map<String, dynamic>))
            .toList(),
      );

  /// Applies trim and edit operations non-destructively over [original].
  /// Any sample marked [isGap[i]] remains (0, 0).
  List<ResolvedLabel> applyToGrid({
    required List<int> gridTimesMs,
    required List<bool> isGap,
    required List<ResolvedLabel> original,
  }) {
    if (isEmpty) return original;

    final out = List<ResolvedLabel>.from(original, growable: false);
    for (int i = 0; i < gridTimesMs.length; i++) {
      final t = gridTimesMs[i];
      var lbl = out[i];

      if (trimStartMs != null && t < trimStartMs!) {
        lbl = lbl.copyWith(coarse: 0, fine: 0);
      } else if (trimEndMs != null && t > trimEndMs!) {
        lbl = lbl.copyWith(coarse: 0, fine: 0);
      }

      for (final op in operations) {
        if (t >= op.startMs && t <= op.endMs) {
          switch (op.type) {
            case EditOperationType.setNull:
              lbl = lbl.copyWith(coarse: 0, fine: 0);
            case EditOperationType.relabel:
              if (!isGap[i]) {
                lbl = lbl.copyWith(coarse: op.coarse, fine: op.fine);
              }
            case EditOperationType.setCondition:
              lbl = lbl.copyWith(condition: op.condition);
          }
        }
      }

      if (isGap[i]) {
        lbl = lbl.copyWith(coarse: 0, fine: 0);
      }
      out[i] = lbl;
    }
    return out;
  }

  static List<TimelineSegmentView> extractSegments(
    List<int> gridTimesMs,
    List<ResolvedLabel> labels,
  ) {
    if (gridTimesMs.isEmpty || labels.isEmpty) return const [];
    final segments = <TimelineSegmentView>[];

    int segStart = gridTimesMs[0];
    var cur = labels[0];
    for (int i = 1; i < gridTimesMs.length; i++) {
      final l = labels[i];
      if (l.coarse != cur.coarse ||
          l.fine != cur.fine ||
          l.condition != cur.condition) {
        segments.add(TimelineSegmentView(
          startMs: segStart,
          endMs: gridTimesMs[i - 1],
          coarse: cur.coarse,
          fine: cur.fine,
          condition: cur.condition,
        ));
        segStart = gridTimesMs[i];
        cur = l;
      }
    }
    segments.add(TimelineSegmentView(
      startMs: segStart,
      endMs: gridTimesMs.last,
      coarse: cur.coarse,
      fine: cur.fine,
      condition: cur.condition,
    ));
    return segments;
  }
}
