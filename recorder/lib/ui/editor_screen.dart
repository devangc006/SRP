import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../domain/edit_list.dart';
import '../domain/label_timeline.dart';
import '../domain/labels.dart';
import '../export/exporter.dart';
import '../export/usable_data.dart';
import '../l10n/strings.dart';

class EditorScreen extends StatefulWidget {
  final String sessionDir;

  const EditorScreen({super.key, required this.sessionDir});

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  EditorSessionData? _data;
  String? _error;
  late SessionEditList _edits;
  late List<ResolvedLabel> _previewLabels;
  late UsableDataStats _previewStats;
  late List<TimelineSegmentView> _segments;

  double _trimStartSec = 0.0;
  double _trimEndSec = 0.0;
  double _totalSec = 0.0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final data = await SessionExporter.loadEditorData(widget.sessionDir);
      final firstMs = data.gridTimesMs.first;
      final lastMs = data.gridTimesMs.last;
      final totalSec = math.max(0.1, (lastMs - firstMs) / 1000.0);

      final trimStart = data.editList.trimStartMs != null
          ? ((data.editList.trimStartMs! - firstMs) / 1000.0).clamp(0.0, totalSec)
          : 0.0;
      final trimEnd = data.editList.trimEndMs != null
          ? ((data.editList.trimEndMs! - firstMs) / 1000.0).clamp(0.0, totalSec)
          : totalSec;

      if (mounted) {
        setState(() {
          _data = data;
          _edits = data.editList;
          _totalSec = totalSec;
          _trimStartSec = trimStart;
          _trimEndSec = trimEnd;
          _recomputePreview();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  void _recomputePreview() {
    final data = _data;
    if (data == null) return;
    _previewLabels = _edits.applyToGrid(
      gridTimesMs: data.gridTimesMs,
      isGap: data.isGap,
      original: data.originalLabels,
    );
    _previewStats = UsableDataAnalyzer.analyze(
      gridTimesMs: data.gridTimesMs,
      isGap: data.isGap,
      labels: _previewLabels,
    );
    _segments = SessionEditList.extractSegments(data.gridTimesMs, _previewLabels);
  }

  void _applyTrimSliders(double startSec, double endSec) {
    final data = _data!;
    final firstMs = data.gridTimesMs.first;
    final lastMs = data.gridTimesMs.last;
    final newTrimStartMs =
        startSec > 0.05 ? firstMs + (startSec * 1000).round() : null;
    final newTrimEndMs =
        endSec < _totalSec - 0.05 ? firstMs + (endSec * 1000).round() : null;

    setState(() {
      _trimStartSec = startSec;
      _trimEndSec = endSec;
      _edits = _edits.copyWith(
        trimStartMs: () => newTrimStartMs?.clamp(firstMs, lastMs),
        trimEndMs: () => newTrimEndMs?.clamp(firstMs, lastMs),
      );
      _recomputePreview();
    });
  }

  Future<void> _setRangeToNullDialog() async {
    final data = _data;
    if (data == null) return;
    final startCtrl = TextEditingController(text: '0');
    final endCtrl = TextEditingController(text: _totalSec.toStringAsFixed(1));

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Set Time Range to Null'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Total recording: ${_totalSec.toStringAsFixed(1)} s'),
            const SizedBox(height: 10),
            TextField(
              controller: startCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'Start (seconds from 0)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: endCtrl,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: 'End (seconds)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Exclude Range')),
        ],
      ),
    );
    if (ok == true) {
      final s = double.tryParse(startCtrl.text.trim()) ?? 0.0;
      final e = double.tryParse(endCtrl.text.trim()) ?? 0.0;
      if (e > s) {
        final firstMs = data.gridTimesMs.first;
        final op = EditOperation(
          type: EditOperationType.setNull,
          startMs: firstMs + (s * 1000).round(),
          endMs: firstMs + (e * 1000).round(),
        );
        setState(() {
          _edits = _edits.copyWith(operations: [..._edits.operations, op]);
          _recomputePreview();
        });
      }
    }
    startCtrl.dispose();
    endCtrl.dispose();
  }

  Future<void> _editSegmentDialog(TimelineSegmentView seg) async {
    int selectedFine = seg.fine;
    String selectedCond = seg.condition;

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: const Text('Edit Segment'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${((seg.startMs - _data!.gridTimesMs.first) / 1000.0).toStringAsFixed(1)} s '
                '– ${((seg.endMs - _data!.gridTimesMs.first) / 1000.0).toStringAsFixed(1)} s '
                '(${seg.durationSec.toStringAsFixed(1)} s)',
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: selectedFine,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Label',
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem(value: 0, child: Text('Null (0) — Exclude')),
                  ...ActivityLabel.allActivities.map(
                    (a) => DropdownMenuItem(
                      value: a.fine,
                      child: Text('${a.shortName} (${a.fullName})'),
                    ),
                  ),
                ],
                onChanged: (v) {
                  if (v != null) setDlgState(() => selectedFine = v);
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: HandCondition.fromId(selectedCond)?.id ?? '',
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Handling Condition',
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem(value: '', child: Text('Unspecified')),
                  ...HandCondition.values.map(
                    (c) => DropdownMenuItem(value: c.id, child: Text(c.label)),
                  ),
                ],
                onChanged: (v) {
                  if (v != null) setDlgState(() => selectedCond = v);
                },
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(
              onPressed: () {
                selectedFine = 0;
                Navigator.pop(ctx, 'apply');
              },
              child: const Text('Set Null', style: TextStyle(color: Colors.amber)),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, 'apply'),
              child: const Text('Apply'),
            ),
          ],
        ),
      ),
    );

    if (action == 'apply') {
      final ops = List<EditOperation>.from(_edits.operations);
      if (selectedFine == 0) {
        ops.add(EditOperation(
          type: EditOperationType.setNull,
          startMs: seg.startMs,
          endMs: seg.endMs,
        ));
      } else {
        final act = ActivityLabel.findByFine(selectedFine);
        ops.add(EditOperation(
          type: EditOperationType.relabel,
          startMs: seg.startMs,
          endMs: seg.endMs,
          coarse: act.coarse,
          fine: act.fine,
        ));
      }
      if (selectedCond != seg.condition) {
        ops.add(EditOperation(
          type: EditOperationType.setCondition,
          startMs: seg.startMs,
          endMs: seg.endMs,
          condition: selectedCond,
        ));
      }
      setState(() {
        _edits = _edits.copyWith(operations: ops);
        _recomputePreview();
      });
    }
  }

  void _revertToOriginal() {
    setState(() {
      _edits = const SessionEditList();
      _trimStartSec = 0.0;
      _trimEndSec = _totalSec;
      _recomputePreview();
    });
  }

  Future<void> _saveAndReexport() async {
    await SessionExporter.saveEditList(widget.sessionDir, _edits);
    if (mounted) {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: const Text(AppStrings.editorTitle)),
        body: Center(child: Padding(padding: const EdgeInsets.all(20), child: Text(_error!))),
      );
    }
    final data = _data;
    if (data == null) {
      return Scaffold(
        appBar: AppBar(title: const Text(AppStrings.editorTitle)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text(AppStrings.editorTitle),
        actions: [
          TextButton(
            onPressed: _edits.isEmpty ? null : _revertToOriginal,
            child: const Text('Revert'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          // Live Usable Summary
          Card(
            color: Colors.grey.shade900,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Live Usable Data: ${_previewStats.totalUsableSeconds.toStringAsFixed(1)} s '
                    '(${_previewStats.usableSharePct.toStringAsFixed(0)}%)',
                    style: const TextStyle(
                        fontSize: 16, fontWeight: FontWeight.bold, color: Colors.tealAccent),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 12,
                    children: _previewStats.usableSecondsPerClass.entries
                        .map((e) => Text('${e.key}: ${e.value.toStringAsFixed(1)} s'))
                        .toList(),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Timeline + Accel Magnitude Plot
          Card(
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Motion Magnitude & Label Timeline',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 130,
                    width: double.infinity,
                    child: CustomPaint(
                      painter: _TimelinePainter(
                        gridTimesMs: data.gridTimesMs,
                        labels: _previewLabels,
                        accelMag: data.downsampledAccelMag,
                        trimStartMs: _edits.trimStartMs,
                        trimEndMs: _edits.trimEndMs,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      _LegendDot(color: Colors.teal, label: 'Still'),
                      _LegendDot(color: Colors.green, label: 'Walk'),
                      _LegendDot(color: Colors.deepPurple, label: 'Vehicle'),
                      _LegendDot(color: Colors.grey, label: 'Null'),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Trim Start / End Sliders
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Trim Window: ${_trimStartSec.toStringAsFixed(1)} s — ${_trimEndSec.toStringAsFixed(1)} s (of ${_totalSec.toStringAsFixed(1)} s)',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  RangeSlider(
                    values: RangeValues(_trimStartSec, _trimEndSec),
                    min: 0.0,
                    max: _totalSec,
                    onChanged: (rv) {
                      if (rv.end - rv.start >= 1.0) {
                        _applyTrimSliders(rv.start, rv.end);
                      }
                    },
                  ),
                  OutlinedButton.icon(
                    onPressed: _setRangeToNullDialog,
                    icon: const Icon(Icons.block),
                    label: const Text('Set Custom Time Range to Null'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Segments list
          const Text('Segments (tap to relabel, change condition, or set Null)',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          ..._segments.map((seg) {
            final firstMs = data.gridTimesMs.first;
            final sSec = (seg.startMs - firstMs) / 1000.0;
            final eSec = (seg.endMs - firstMs) / 1000.0;
            final act = ActivityLabel.findByFine(seg.fine);
            final condLabel = HandCondition.fromId(seg.condition)?.label;
            return Card(
              child: ListTile(
                title: Text(
                  '${sSec.toStringAsFixed(1)}s – ${eSec.toStringAsFixed(1)}s • ${act.shortName}',
                  style: TextStyle(
                    color: seg.coarse == 0 ? Colors.white54 : Colors.white,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  '${seg.durationSec.toStringAsFixed(1)} s'
                  '${condLabel != null ? ' • $condLabel' : ''}',
                ),
                trailing: const Icon(Icons.edit),
                onTap: () => _editSegmentDialog(seg),
              ),
            );
          }),
          const SizedBox(height: 16),

          ElevatedButton.icon(
            onPressed: _saveAndReexport,
            icon: const Icon(Icons.save),
            label: const Text(
              'Save Edits & Re-export SHL Files',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.tealAccent.shade700,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(54),
            ),
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;
  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(width: 10, height: 10, color: color),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.white70)),
      ],
    );
  }
}

class _TimelinePainter extends CustomPainter {
  final List<int> gridTimesMs;
  final List<ResolvedLabel> labels;
  final List<double> accelMag;
  final int? trimStartMs;
  final int? trimEndMs;

  _TimelinePainter({
    required this.gridTimesMs,
    required this.labels,
    required this.accelMag,
    required this.trimStartMs,
    required this.trimEndMs,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (gridTimesMs.isEmpty) return;
    final n = labels.length;
    const bandHeight = 24.0;

    // 1. Label band along top
    final step = math.max(1, n ~/ 200);
    for (int i = 0; i < n; i += step) {
      final endI = math.min(n, i + step);
      final x0 = (i / n) * size.width;
      final x1 = (endI / n) * size.width;
      final cls = TrainingClass.fromCoarse(labels[i].coarse);
      final Color c;
      switch (cls) {
        case TrainingClass.still:
          c = Colors.teal;
        case TrainingClass.walking:
          c = Colors.green;
        case TrainingClass.vehicle:
          c = Colors.deepPurple;
        case null:
          c = Colors.grey.shade800;
      }
      canvas.drawRect(
        Rect.fromLTRB(x0, 0, x1, bandHeight),
        Paint()..color = c,
      );
    }

    // 2. Motion magnitude line in bottom area
    if (accelMag.length >= 2) {
      double minM = accelMag[0];
      double maxM = accelMag[0];
      for (final m in accelMag) {
        if (m < minM) minM = m;
        if (m > maxM) maxM = m;
      }
      final span = math.max(2.0, maxM - minM);
      final path = Path();
      const plotTop = bandHeight + 8;
      final plotHeight = size.height - plotTop - 4;

      for (int i = 0; i < accelMag.length; i++) {
        final x = (i / (accelMag.length - 1)) * size.width;
        final norm = ((accelMag[i] - minM) / span).clamp(0.0, 1.0);
        final y = plotTop + plotHeight * (1.0 - norm);
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = Colors.amberAccent
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke,
      );
    }

    // 3. Trim overlays
    final firstMs = gridTimesMs.first;
    final totalSpanMs = math.max(1, gridTimesMs.last - firstMs);
    if (trimStartMs != null && trimStartMs! > firstMs) {
      final tx = ((trimStartMs! - firstMs) / totalSpanMs) * size.width;
      canvas.drawRect(
        Rect.fromLTRB(0, 0, tx, size.height),
        Paint()..color = Colors.black.withValues(alpha: 0.55),
      );
    }
    if (trimEndMs != null && trimEndMs! < gridTimesMs.last) {
      final tx = ((trimEndMs! - firstMs) / totalSpanMs) * size.width;
      canvas.drawRect(
        Rect.fromLTRB(tx, 0, size.width, size.height),
        Paint()..color = Colors.black.withValues(alpha: 0.55),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _TimelinePainter oldDelegate) => true;
}
