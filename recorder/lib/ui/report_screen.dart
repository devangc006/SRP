import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../domain/labels.dart';
import '../domain/session_models.dart';
import '../export/exporter.dart';
import '../l10n/strings.dart';
import 'editor_screen.dart';

class ReportScreen extends StatefulWidget {
  final String sessionDir;
  final bool popToRootOnDone;
  final bool batteryCriticalStopped;

  const ReportScreen({
    super.key,
    required this.sessionDir,
    this.popToRootOnDone = true,
    this.batteryCriticalStopped = false,
  });

  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  double _progress = 0.0;
  String _stage = 'Starting export...';
  QualityReport? _report;
  String? _error;
  bool _zipping = false;

  @override
  void initState() {
    super.initState();
    _runExport();
  }

  Future<void> _runExport() async {
    setState(() {
      _report = null;
      _error = null;
      _progress = 0.0;
      _stage = 'Starting export...';
    });
    try {
      final report = await SessionExporter.exportSession(
        widget.sessionDir,
        onProgress: (p, stage) {
          if (mounted) {
            setState(() {
              _progress = p;
              _stage = stage;
            });
          }
        },
      );
      if (mounted) {
        setState(() => _report = report);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString());
      }
    }
  }

  Future<void> _openEditor() async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => EditorScreen(sessionDir: widget.sessionDir),
      ),
    );
    if (changed == true && mounted) {
      await _runExport();
    }
  }

  Future<void> _shareZip() async {
    setState(() => _zipping = true);
    try {
      final zipPath = await SessionExporter.zipSession(widget.sessionDir);
      await Share.shareXFiles([XFile(zipPath)], text: 'BeatRecorder session ${_report?.recordId ?? ''}');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to share zip: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _zipping = false);
    }
  }

  Future<void> _deleteSession() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Session?'),
        content: Text('Permanently delete ${widget.sessionDir}?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      final dir = Directory(widget.sessionDir);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      final zipFile = File('${widget.sessionDir}.zip');
      if (await zipFile.exists()) {
        await zipFile.delete();
      }
      if (mounted) {
        Navigator.popUntil(context, (r) => r.isFirst);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Export Error')),
        body: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.error_outline, color: Colors.redAccent, size: 56),
              const SizedBox(height: 16),
              Text(_error!, style: const TextStyle(fontSize: 16)),
              const Spacer(),
              ElevatedButton(
                onPressed: () => Navigator.popUntil(context, (r) => r.isFirst),
                child: const Text('Back to Setup'),
              ),
            ],
          ),
        ),
      );
    }

    if (_report == null) {
      return Scaffold(
        appBar: AppBar(title: const Text(AppStrings.exportingTitle)),
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              LinearProgressIndicator(value: _progress, minHeight: 12),
              const SizedBox(height: 20),
              Text(
                '${(_progress * 100).toStringAsFixed(0)}% — $_stage',
                style: const TextStyle(fontSize: 18),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    final r = _report!;
    final purposeLabel = RecordingPurpose.fromId(r.purpose).label;
    final condLabel = HandCondition.fromId(r.handCondition)?.label;

    return Scaffold(
      appBar: AppBar(title: const Text(AppStrings.qualityReportTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.batteryCriticalStopped)
            Card(
              color: Colors.red.shade900.withValues(alpha: 0.7),
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Row(
                  children: [
                    Icon(Icons.battery_alert, color: Colors.white),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Battery reached 3% or lower. Recording was safely stopped and exported.',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ),
            ),

          if (r.warnings.isNotEmpty)
            Card(
              color: Colors.amber.shade900.withValues(alpha: 0.4),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.warning_amber, color: Colors.amber),
                        SizedBox(width: 8),
                        Text('Warnings', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    ...r.warnings.map((w) => Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text('• $w'),
                        )),
                  ],
                ),
              ),
            ),

          // Usable-Data Card (Section 3.5)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Usable Training Data (50 Hz / 2.56 s windows)',
                          style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
                      if (r.hasEdits)
                        const Chip(
                          label: Text('Edited', style: TextStyle(fontSize: 11)),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _statRow(
                    'Total Usable',
                    '${r.totalUsableSeconds.toStringAsFixed(1)} s (${r.usableSharePct.toStringAsFixed(1)}%)',
                  ),
                  ...TrainingClass.values.map((cls) {
                    final win = r.usableWindowsPerClass[cls.id] ?? 0;
                    final sec = r.usableSecondsPerClass[cls.id] ?? 0.0;
                    return _statRow(
                      '  ${cls.label}',
                      '$win win (${sec.toStringAsFixed(1)} s)',
                    );
                  }),
                  const Divider(height: 16),
                  _statRow('Label Changes',
                      '${r.labelChangesCount} (${r.labelChangesPerMin.toStringAsFixed(1)}/min)'),
                  _statRow('Shortest / Longest Segment',
                      '${r.shortestSegmentSec.toStringAsFixed(1)} s / ${r.longestSegmentSec.toStringAsFixed(1)} s'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),

          if (r.livePredictionCount > 0) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'On-Device Live Predictions (HAR v3 Motion+GPS)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.tealAccent),
                    ),
                    const SizedBox(height: 8),
                    _statRow('Predicted Windows', '${r.livePredictionCount}'),
                    if (r.livePredictionCompared > 0) ...[
                      _statRow(
                        'Raw Agreement vs Labels',
                        '${(r.livePredictionMatchedRaw * 100 / r.livePredictionCompared).toStringAsFixed(1)}% '
                            '(${r.livePredictionMatchedRaw}/${r.livePredictionCompared})',
                      ),
                      _statRow(
                        'Smoothed (K=10) Agreement',
                        '${(r.livePredictionMatchedSmoothed * 100 / r.livePredictionCompared).toStringAsFixed(1)}% '
                            '(${r.livePredictionMatchedSmoothed}/${r.livePredictionCompared})',
                      ),
                    ] else
                      const Text(
                        'No comparable Still/Walk/Car/Bus labels overlapped predicted windows.',
                        style: TextStyle(fontSize: 12, color: Colors.white60),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],

          // GPS Quality Card (Section 3.6)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'GPS Quality: ${r.gpsRating.toUpperCase()}',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: r.gpsRating == 'good'
                          ? Colors.greenAccent
                          : (r.gpsRating == 'poor' ? Colors.amberAccent : Colors.white70),
                    ),
                  ),
                  const SizedBox(height: 4),
                  _statRow('Coverage / Fixes',
                      '${r.gpsCoveragePct.toStringAsFixed(1)}% (${r.gpsFixCount} fixes)'),
                  _statRow('Median Accuracy', '${r.gpsMedianAccuracyM.toStringAsFixed(1)} m'),
                  const SizedBox(height: 6),
                  const Text(
                    AppStrings.gpsExplanation,
                    style: TextStyle(fontSize: 12, color: Colors.white60),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),

          // Sensor & Context Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Session: ${r.recordId}',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  _statRow('Purpose', purposeLabel),
                  if (r.environment != null) _statRow('Environment', r.environment!),
                  if (condLabel != null) _statRow('Handling', condLabel),
                  if (r.protocolItemId != null) _statRow('Protocol Item', r.protocolItemId!),
                  _statRow('Duration', '${r.durationSec.toStringAsFixed(1)} s (${r.totalRows} rows @ 100 Hz)'),
                  _statRow('Accel Interval (med / worst)',
                      '${r.accelMedianIntervalMs.toStringAsFixed(2)} ms / ${r.accelWorstIntervalMs.toStringAsFixed(1)} ms'),
                  _statRow('Gyro Interval (med / worst)',
                      '${r.gyroMedianIntervalMs.toStringAsFixed(2)} ms / ${r.gyroWorstIntervalMs.toStringAsFixed(1)} ms'),
                  _statRow('Gaps > 200 ms', '${r.gapCount} (${r.totalGapMs.toStringAsFixed(0)} ms)'),
                  _statRow('Battery / API Samples',
                      '${r.batterySampleCount} bat / ${r.activitySampleCount} API'),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),

          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Raw Label Seconds (100 Hz)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  ...r.labelSeconds.entries.map(
                    (e) => _statRow(e.key, '${e.value.toStringAsFixed(2)} s'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          ElevatedButton.icon(
            onPressed: _openEditor,
            icon: const Icon(Icons.tune),
            label: const Text('Trim / Relabel Editor'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.amber.shade800,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(52),
            ),
          ),
          const SizedBox(height: 10),
          ElevatedButton.icon(
            onPressed: _zipping ? null : _shareZip,
            icon: const Icon(Icons.share),
            label: Text(_zipping ? 'Creating ZIP...' : AppStrings.shareZip),
            style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: r.sessionDir));
              showDialog(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Session Folder Path'),
                  content: SelectableText(r.sessionDir),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('OK'),
                    ),
                  ],
                ),
              );
            },
            icon: const Icon(Icons.folder_open),
            label: const Text(AppStrings.openFolderPath),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _deleteSession,
            icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
            label: const Text(AppStrings.deleteSession, style: TextStyle(color: Colors.redAccent)),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          ),
          const SizedBox(height: 10),
          ElevatedButton.icon(
            onPressed: () {
              if (widget.popToRootOnDone) {
                Navigator.popUntil(context, (route) => route.isFirst);
              } else {
                Navigator.pop(context);
              }
            },
            icon: const Icon(Icons.fiber_manual_record),
            label: const Text(AppStrings.recordAnother),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.tealAccent.shade700,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(52),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text(label, style: const TextStyle(color: Colors.white70))),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}
