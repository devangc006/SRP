// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../domain/labels.dart';
import '../domain/protocol_models.dart';
import '../domain/session_models.dart';
import '../export/exporter.dart';
import '../l10n/strings.dart';
import '../providers/app_providers.dart';
import '../services/recorder_channel.dart';

class ProtocolLaunchRequest {
  final ProtocolItem item;
  final EnvironmentTag environment;
  final RecordingPurpose purpose;
  final bool autoStart;

  const ProtocolLaunchRequest({
    required this.item,
    required this.environment,
    required this.purpose,
    required this.autoStart,
  });
}

class ProtocolScreen extends StatefulWidget {
  final int currentParticipantId;
  final RecordingPurpose initialPurpose;

  const ProtocolScreen({
    super.key,
    required this.currentParticipantId,
    this.initialPurpose = RecordingPurpose.training,
  });

  @override
  State<ProtocolScreen> createState() => _ProtocolScreenState();
}

class _ProtocolScreenState extends State<ProtocolScreen> {
  RecordingProtocol? _protocol;
  List<SessionSummary> _sessions = [];
  bool _loading = true;
  bool _teamWide = false;
  String? _purposeFilter; // null = All, 'training', 'final_test'

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final protocol = await ProtocolRepository.loadProtocol();
    final basePath = await RecorderChannel.getRecordingsBasePath();
    final sessions = await SessionExporter.listSessions(basePath);
    if (mounted) {
      setState(() {
        _protocol = protocol;
        _sessions = sessions;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final protocol = _protocol;
    final summary = protocol == null
        ? null
        : ProtocolProgressCalculator.compute(
            protocol: protocol,
            sessions: _sessions,
            participantIdFilter: _teamWide ? null : widget.currentParticipantId,
            purposeFilter: _purposeFilter,
          );
    final nextSlot = summary?.nextUnfinishedSlot();

    return Scaffold(
      appBar: AppBar(
        title: const Text(AppStrings.protocolTitle),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
        ],
      ),
      body: _loading || summary == null || protocol == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(14),
              children: [
                // Team reminder
                Card(
                  color: Colors.amber.shade900.withValues(alpha: 0.35),
                  child: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Icon(Icons.info_outline, color: Colors.amberAccent),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            AppStrings.protocolTeamReminder,
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),

                // Scope & purpose filters
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    ChoiceChip(
                      label: Text('User${widget.currentParticipantId}'),
                      selected: !_teamWide,
                      onSelected: (_) => setState(() => _teamWide = false),
                    ),
                    ChoiceChip(
                      label: const Text('Team-Wide'),
                      selected: _teamWide,
                      onSelected: (_) => setState(() => _teamWide = true),
                    ),
                    ChoiceChip(
                      label: const Text('All Purposes'),
                      selected: _purposeFilter == null,
                      onSelected: (_) => setState(() => _purposeFilter = null),
                    ),
                    ChoiceChip(
                      label: const Text('Training'),
                      selected: _purposeFilter == RecordingPurpose.training.id,
                      onSelected: (_) => setState(
                          () => _purposeFilter = RecordingPurpose.training.id),
                    ),
                    ChoiceChip(
                      label: const Text('Final test'),
                      selected: _purposeFilter == RecordingPurpose.finalTest.id,
                      onSelected: (_) => setState(
                          () => _purposeFilter = RecordingPurpose.finalTest.id),
                    ),
                  ],
                ),
                const SizedBox(height: 10),

                // Overall progress card
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _teamWide
                              ? 'Team-Wide Progress'
                              : 'Participant User${widget.currentParticipantId} Progress',
                          style: const TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${summary.requiredDone} / ${summary.requiredTotal} required targets done • '
                          '${summary.totalUsableSeconds.toStringAsFixed(0)} s usable',
                          style: const TextStyle(color: Colors.white70),
                        ),
                        const SizedBox(height: 8),
                        LinearProgressIndicator(
                          value: summary.requiredTotal > 0
                              ? summary.requiredDone / summary.requiredTotal
                              : 0.0,
                          minHeight: 8,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),

                // Record next condition
                ElevatedButton.icon(
                  onPressed: nextSlot == null
                      ? null
                      : () {
                          final purpose = _purposeFilter != null
                              ? RecordingPurpose.fromId(_purposeFilter)
                              : widget.initialPurpose;
                          Navigator.pop(
                            context,
                            ProtocolLaunchRequest(
                              item: nextSlot.item,
                              environment: nextSlot.environment,
                              purpose: purpose,
                              autoStart: true,
                            ),
                          );
                        },
                  icon: const Icon(Icons.play_arrow),
                  label: Text(
                    nextSlot == null
                        ? 'All Required Conditions Complete!'
                        : '${AppStrings.recordNextCondition}: #${nextSlot.item.order} ${nextSlot.environment.label}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.tealAccent.shade700,
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                  ),
                ),
                const SizedBox(height: 12),

                // Protocol items
                ...protocol.items.map((item) {
                  final itemSlots = summary.slots
                      .where((s) => s.item.id == item.id)
                      .toList();
                  return Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${item.order}. ${item.title}',
                            style: const TextStyle(
                                fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Countdown ${item.countdownSec} s • Tail trim ${item.tailTrimSec} s • Target ${item.targetUsableSec} s',
                            style: const TextStyle(
                                fontSize: 12, color: Colors.white60),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: itemSlots.map((slot) {
                              final Color color;
                              final String statusText;
                              switch (slot.status) {
                                case ProtocolSlotStatus.done:
                                  color = Colors.greenAccent.shade700;
                                  statusText = 'Done';
                                case ProtocolSlotStatus.partlyDone:
                                  color = Colors.amber.shade800;
                                  statusText = 'Partly done';
                                case ProtocolSlotStatus.missing:
                                  color = Colors.grey.shade800;
                                  statusText = 'Missing';
                              }
                              final optLabel =
                                  slot.isOptional ? ' (optional)' : '';
                              return ActionChip(
                                backgroundColor: color,
                                label: Text(
                                  '${slot.environment.label}$optLabel: '
                                  '${slot.usableSeconds.toStringAsFixed(0)}/${item.targetUsableSec}s • $statusText',
                                  style: const TextStyle(color: Colors.white),
                                ),
                                onPressed: () {
                                  final purpose = _purposeFilter != null
                                      ? RecordingPurpose.fromId(_purposeFilter)
                                      : widget.initialPurpose;
                                  Navigator.pop(
                                    context,
                                    ProtocolLaunchRequest(
                                      item: item,
                                      environment: slot.environment,
                                      purpose: purpose,
                                      autoStart: false,
                                    ),
                                  );
                                },
                              );
                            }).toList(),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ],
            ),
    );
  }
}
