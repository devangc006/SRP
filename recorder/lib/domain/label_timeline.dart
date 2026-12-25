import 'labels.dart';

class LabelEvent {
  final int tMs;
  final String event; // 'label', 'traffic', 'condition', 'undo', 'stop'
  final int coarse;
  final int fine;
  final int traffic;
  final int road;
  final String condition;
  final String note;

  const LabelEvent({
    required this.tMs,
    required this.event,
    required this.coarse,
    required this.fine,
    this.traffic = 0,
    this.road = RoadType.city,
    this.condition = '',
    this.note = '',
  });

  factory LabelEvent.fromCsvLine(String line) {
    final parts = line.split(',');
    // v1.0 had 7 columns: t_ms,event,coarse,fine,traffic,road,note
    // v1.1 has 8 columns: t_ms,event,coarse,fine,traffic,road,condition,note
    final bool hasConditionCol = parts.length >= 8;
    return LabelEvent(
      tMs: int.parse(parts[0].trim()),
      event: parts.length > 1 ? parts[1].trim() : 'label',
      coarse: parts.length > 2 ? int.parse(parts[2].trim()) : 0,
      fine: parts.length > 3 ? int.parse(parts[3].trim()) : 0,
      traffic: parts.length > 4 ? int.parse(parts[4].trim()) : 0,
      road: parts.length > 5 ? int.parse(parts[5].trim()) : RoadType.city,
      condition: hasConditionCol ? parts[6].trim() : '',
      note: hasConditionCol
          ? parts.sublist(7).join(',').trim()
          : (parts.length > 6 ? parts[6].trim() : ''),
    );
  }
}

class ResolvedLabel {
  final int coarse;
  final int fine;
  final int road;
  final int traffic;
  final String condition;

  const ResolvedLabel({
    required this.coarse,
    required this.fine,
    required this.road,
    required this.traffic,
    this.condition = '',
  });

  ResolvedLabel copyWith({
    int? coarse,
    int? fine,
    int? road,
    int? traffic,
    String? condition,
  }) {
    return ResolvedLabel(
      coarse: coarse ?? this.coarse,
      fine: fine ?? this.fine,
      road: road ?? this.road,
      traffic: traffic ?? this.traffic,
      condition: condition ?? this.condition,
    );
  }

  static const ResolvedLabel empty = ResolvedLabel(
    coarse: 0,
    fine: 0,
    road: RoadType.city,
    traffic: 0,
    condition: '',
  );
}

class _TimelineSegment {
  final int startMs;
  final int coarse;
  final int fine;
  final int traffic;
  final int road;
  final String condition;

  const _TimelineSegment({
    required this.startMs,
    required this.coarse,
    required this.fine,
    required this.traffic,
    required this.road,
    required this.condition,
  });
}

class LabelTimeline {
  static const int undoWindowMs = 10000;

  final List<_TimelineSegment> _segments;
  final int gridStartMs;
  final int gridEndMs;
  final int countdownMs;
  final int tailTrimMs;
  final int defaultRoad;
  final String defaultCondition;

  LabelTimeline._({
    required List<_TimelineSegment> segments,
    required this.gridStartMs,
    required this.gridEndMs,
    required this.countdownMs,
    required this.tailTrimMs,
    required this.defaultRoad,
    required this.defaultCondition,
  }) : _segments = segments;

  factory LabelTimeline.build({
    required List<LabelEvent> events,
    required int gridStartMs,
    required int gridEndMs,
    int countdownMs = 0,
    int tailTrimMs = 0,
    int defaultRoad = RoadType.city,
    String defaultCondition = '',
  }) {
    final sorted = List<LabelEvent>.from(events)
      ..sort((a, b) => a.tMs.compareTo(b.tMs));

    final segments = <_TimelineSegment>[];
    for (final ev in sorted) {
      if (ev.event == 'undo') {
        if (segments.isNotEmpty) {
          final last = segments.last;
          if (ev.tMs - last.startMs <= undoWindowMs) {
            segments.removeLast();
          }
        }
        continue;
      }

      if (ev.event == 'traffic') {
        final prev = segments.isNotEmpty
            ? segments.last
            : _TimelineSegment(
                startMs: ev.tMs,
                coarse: 0,
                fine: 0,
                traffic: 0,
                road: defaultRoad,
                condition: defaultCondition,
              );
        segments.add(_TimelineSegment(
          startMs: ev.tMs,
          coarse: prev.coarse,
          fine: prev.fine,
          traffic: ev.traffic,
          road: ev.road,
          condition: ev.condition.isNotEmpty ? ev.condition : prev.condition,
        ));
        continue;
      }

      if (ev.event == 'condition') {
        final prev = segments.isNotEmpty
            ? segments.last
            : _TimelineSegment(
                startMs: ev.tMs,
                coarse: 0,
                fine: 0,
                traffic: 0,
                road: defaultRoad,
                condition: defaultCondition,
              );
        segments.add(_TimelineSegment(
          startMs: ev.tMs,
          coarse: prev.coarse,
          fine: prev.fine,
          traffic: prev.traffic,
          road: prev.road,
          condition: ev.condition,
        ));
        continue;
      }

      if (ev.event == 'stop') {
        final prev = segments.isNotEmpty ? segments.last : null;
        segments.add(_TimelineSegment(
          startMs: ev.tMs,
          coarse: 0,
          fine: 0,
          traffic: prev?.traffic ?? 0,
          road: prev?.road ?? defaultRoad,
          condition: prev?.condition ?? defaultCondition,
        ));
        continue;
      }

      final prevCond = segments.isNotEmpty ? segments.last.condition : defaultCondition;
      segments.add(_TimelineSegment(
        startMs: ev.tMs,
        coarse: ev.coarse,
        fine: ev.fine,
        traffic: ev.traffic,
        road: ev.road,
        condition: ev.condition.isNotEmpty ? ev.condition : prevCond,
      ));
    }

    return LabelTimeline._(
      segments: segments,
      gridStartMs: gridStartMs,
      gridEndMs: gridEndMs,
      countdownMs: countdownMs,
      tailTrimMs: tailTrimMs,
      defaultRoad: defaultRoad,
      defaultCondition: defaultCondition,
    );
  }

  /// Evaluates labels for every grid timestamp in [gridTimesMs] (must be sorted ascending).
  /// Any index where [isGap[i]] is true gets coarse=0, fine=0.
  List<ResolvedLabel> evaluateGrid(List<int> gridTimesMs, List<bool> isGap) {
    final result = List<ResolvedLabel>.filled(
      gridTimesMs.length,
      ResolvedLabel.empty,
      growable: false,
    );

    int segIdx = -1;
    final nSeg = _segments.length;
    final activeStart = gridStartMs + countdownMs;
    final activeEnd = gridEndMs - tailTrimMs;

    for (int i = 0; i < gridTimesMs.length; i++) {
      final t = gridTimesMs[i];
      while (segIdx + 1 < nSeg && _segments[segIdx + 1].startMs <= t) {
        segIdx++;
      }

      final seg = segIdx >= 0 ? _segments[segIdx] : null;
      final road = seg?.road ?? defaultRoad;
      final traffic = seg?.traffic ?? 0;
      final cond = seg?.condition ?? defaultCondition;

      if (isGap[i] || t < activeStart || t > activeEnd || seg == null) {
        result[i] = ResolvedLabel(
          coarse: 0,
          fine: 0,
          road: road,
          traffic: traffic,
          condition: cond,
        );
      } else {
        result[i] = ResolvedLabel(
          coarse: seg.coarse,
          fine: seg.fine,
          road: road,
          traffic: traffic,
          condition: cond,
        );
      }
    }

    return result;
  }
}
