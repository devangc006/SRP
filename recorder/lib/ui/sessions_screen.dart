import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../domain/labels.dart';
import '../domain/session_models.dart';
import '../export/exporter.dart';
import '../l10n/strings.dart';
import '../services/recorder_channel.dart';
import 'editor_screen.dart';
import 'report_screen.dart';

class SessionsScreen extends StatefulWidget {
  const SessionsScreen({super.key});

  @override
  State<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionsScreenState extends State<SessionsScreen> {
  List<SessionSummary> _sessions = [];
  bool _loading = true;
  String? _purposeFilter; // null = all, 'training', 'final_test'

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final basePath = await RecorderChannel.getRecordingsBasePath();
    final list = await SessionExporter.listSessions(basePath);
    if (mounted) {
      setState(() {
        _sessions = list;
        _loading = false;
      });
    }
  }

  Future<void> _share(SessionSummary s) async {
    final zipPath = await SessionExporter.zipSession(s.sessionDir);
    await Share.shareXFiles([XFile(zipPath)], text: 'BeatRecorder ${s.recordId}');
  }

  Future<void> _delete(SessionSummary s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Session?'),
        content: Text('Delete ${s.recordId}?'),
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
    if (ok == true) {
      final d = Directory(s.sessionDir);
      if (await d.exists()) await d.delete(recursive: true);
      final z = File('${s.sessionDir}.zip');
      if (await z.exists()) await z.delete();
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final visible = _purposeFilter == null
        ? _sessions
        : _sessions.where((s) => s.purpose == _purposeFilter).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text(AppStrings.sessionsListTitle),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('All'),
                  selected: _purposeFilter == null,
                  onSelected: (_) => setState(() => _purposeFilter = null),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('Training'),
                  selected: _purposeFilter == RecordingPurpose.training.id,
                  onSelected: (_) =>
                      setState(() => _purposeFilter = RecordingPurpose.training.id),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('Final test'),
                  selected: _purposeFilter == RecordingPurpose.finalTest.id,
                  onSelected: (_) =>
                      setState(() => _purposeFilter = RecordingPurpose.finalTest.id),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : visible.isEmpty
                    ? const Center(child: Text('No recorded sessions match filter.'))
                    : ListView.builder(
                        padding: const EdgeInsets.all(12),
                        itemCount: visible.length,
                        itemBuilder: (ctx, i) {
                          final s = visible[i];
                          final sizeMb = (s.totalBytes / (1024 * 1024)).toStringAsFixed(1);
                          final dateStr = s.startTime != null
                              ? DateFormat('dd MMM yyyy HH:mm').format(s.startTime!)
                              : s.recordId;
                          final purposeLabel =
                              RecordingPurpose.fromId(s.purpose).label;
                          final condLabel = HandCondition.fromId(s.handCondition)?.label;

                          return Card(
                            child: ListTile(
                              title: Row(
                                children: [
                                  Expanded(
                                    child: Text('${s.participantFolder} • ${s.position}'),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: s.purpose == RecordingPurpose.finalTest.id
                                          ? Colors.deepPurple.shade700
                                          : Colors.teal.shade800,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Text(
                                      purposeLabel,
                                      style: const TextStyle(fontSize: 11),
                                    ),
                                  ),
                                ],
                              ),
                              subtitle: Text(
                                '$dateStr • ${s.durationSec.toStringAsFixed(0)} s '
                                '(${s.usableSecondsTotal.toStringAsFixed(0)} s usable) • $sizeMb MB'
                                '${condLabel != null ? '\n$condLabel' : ''}'
                                '${s.isExported ? '' : ' • (Needs Export)'}'
                                '${s.hasEdits ? ' • Edited' : ''}',
                              ),
                              trailing: PopupMenuButton<String>(
                                onSelected: (action) async {
                                  final navigator = Navigator.of(context);
                                  if (action == 'export') {
                                    await navigator.push(
                                      MaterialPageRoute(
                                        builder: (_) => ReportScreen(
                                          sessionDir: s.sessionDir,
                                          popToRootOnDone: false,
                                        ),
                                      ),
                                    );
                                    _load();
                                  } else if (action == 'edit') {
                                    final changed = await navigator.push<bool>(
                                      MaterialPageRoute(
                                        builder: (_) => EditorScreen(sessionDir: s.sessionDir),
                                      ),
                                    );
                                    if (changed == true && mounted) {
                                      await navigator.push(
                                        MaterialPageRoute(
                                          builder: (_) => ReportScreen(
                                            sessionDir: s.sessionDir,
                                            popToRootOnDone: false,
                                          ),
                                        ),
                                      );
                                    }
                                    _load();
                                  } else if (action == 'share') {
                                    await _share(s);
                                  } else if (action == 'delete') {
                                    await _delete(s);
                                  }
                                },
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                      value: 'export',
                                      child: Text('Export / View Report')),
                                  PopupMenuItem(
                                      value: 'edit',
                                      child: Text('Trim / Relabel Editor')),
                                  PopupMenuItem(value: 'share', child: Text('Share ZIP')),
                                  PopupMenuItem(value: 'delete', child: Text('Delete')),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}
