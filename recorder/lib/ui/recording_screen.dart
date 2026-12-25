import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tts/flutter_tts.dart';

import '../domain/labels.dart';
import '../domain/script_models.dart';
import '../domain/session_models.dart';
import '../l10n/strings.dart';
import '../providers/app_providers.dart';
import '../services/recorder_channel.dart';
import 'live_prediction_panel.dart';
import 'report_screen.dart';

class RecordingScreen extends ConsumerStatefulWidget {
  final SessionConfig config;
  final String sessionDir;
  final RecordingScript? script;

  const RecordingScreen({
    super.key,
    required this.config,
    required this.sessionDir,
    this.script,
  });

  @override
  ConsumerState<RecordingScreen> createState() => _RecordingScreenState();
}

class _RecordingScreenState extends ConsumerState<RecordingScreen> {
  ActivityLabel _currentLabel = ActivityLabel.nullLabel;
  late HandCondition? _currentCondition;
  bool _heavyTraffic = false;
  DateTime _segmentStart = DateTime.now();
  DateTime? _lastChangeTime;
  bool _canUndo = false;
  bool _stopping = false;
  bool _showFirstTimeHint = false;

  // Mode A countdown & usable target tracking
  int _modeACountdownRemaining = 0;
  int _activeLabelSeconds = 0;
  bool _reached150CueFired = false;
  bool _autoStopWarnFired = false;
  Timer? _uiTimer;

  // Mode B guided circuit state
  FlutterTts? _tts;
  int _modeBElapsedSec = 0;
  late List<_GuidedStep> _guidedSteps;
  int _currentGuidedIdx = -1;
  bool _spokenCueForNext = false;

  @override
  void initState() {
    super.initState();
    _currentCondition = widget.config.handCondition;
    _checkFirstTimeHint();
    _initMode();
  }

  void _checkFirstTimeHint() {
    final settings = ref.read(settingsProvider);
    final seen = settings.seenModeHints[widget.config.mode.code] ?? false;
    if (!seen) {
      _showFirstTimeHint = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.read(settingsProvider.notifier).markModeHintSeen(widget.config.mode.code);
      });
    }
  }

  void _initMode() {
    if (widget.config.mode == RecordingMode.modeA) {
      _modeACountdownRemaining = widget.config.countdownSec;
      if (_modeACountdownRemaining == 0) {
        _setLabel(widget.config.modeAActivity, logEvent: true);
      } else {
        RecorderChannel.logLabelEvent(
          event: 'label',
          coarse: 0,
          fine: 0,
          road: widget.config.roadType,
          condition: _currentCondition?.id ?? '',
          note: 'countdown_start',
        );
      }
      _uiTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _stopping) return;
        setState(() {
          if (_modeACountdownRemaining > 0) {
            _modeACountdownRemaining--;
            if (_modeACountdownRemaining == 0) {
              HapticFeedback.heavyImpact();
              RecorderChannel.vibrateCue(type: 'countdown_end');
              _setLabel(widget.config.modeAActivity, logEvent: true);
            }
          } else {
            _activeLabelSeconds++;
            final estUsable = _estimatedUsableSec();
            if (!_reached150CueFired && estUsable >= 150.0) {
              _reached150CueFired = true;
              RecorderChannel.vibrateCue(type: 'target_reached');
            }
            final autoStopTarget = widget.config.autoStopUsableSec;
            if (autoStopTarget != null) {
              final neededActiveSec = _neededActiveSecondsForUsable(autoStopTarget);
              final remaining = neededActiveSec - _activeLabelSeconds;
              if (remaining <= 5 && remaining > 0 && !_autoStopWarnFired) {
                _autoStopWarnFired = true;
                RecorderChannel.vibrateCue(type: 'warning');
              }
              if (remaining <= 0) {
                _performStop();
              }
            }
          }
        });
      });
    } else if (widget.config.mode == RecordingMode.modeB) {
      _tts = FlutterTts()
        ..setLanguage('en-US')
        ..setSpeechRate(0.5);
      _guidedSteps = _buildGuidedSteps(widget.script ?? RecordingScript.defaultPresets()[0]);
      _uiTimer = Timer.periodic(const Duration(seconds: 1), (_) => _tickModeB());
    } else {
      RecorderChannel.logLabelEvent(
        event: 'label',
        coarse: 0,
        fine: 0,
        road: widget.config.roadType,
        condition: _currentCondition?.id ?? '',
        note: 'mode_c_start',
      );
      _uiTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _stopping) return;
        setState(() {
          if (_canUndo && _lastChangeTime != null) {
            if (DateTime.now().difference(_lastChangeTime!).inSeconds >= 10) {
              _canUndo = false;
            }
          }
        });
      });
    }
  }

  /// Conservative estimate of usable seconds after tail trim and 1.28 s windowing.
  double _estimatedUsableSec() {
    final effectiveSec = _activeLabelSeconds - widget.config.tailTrimSec - 1.28;
    if (effectiveSec <= 0) return 0.0;
    final windows = (effectiveSec / 1.28).floor();
    return windows * 1.28;
  }

  int _neededActiveSecondsForUsable(int targetUsableSec) {
    final neededWindows = (targetUsableSec / 1.28).ceil();
    final neededLabelledSec = (neededWindows + 1) * 1.28;
    return (neededLabelledSec + widget.config.tailTrimSec).ceil();
  }

  List<_GuidedStep> _buildGuidedSteps(RecordingScript script) {
    final steps = <_GuidedStep>[];
    int cursor = 0;
    for (final seg in script.segments) {
      steps.add(_GuidedStep(
        startSec: cursor,
        endSec: cursor + script.gapSec,
        label: ActivityLabel.nullLabel,
        isGap: true,
        nextLabel: seg.activity,
      ));
      cursor += script.gapSec;
      steps.add(_GuidedStep(
        startSec: cursor,
        endSec: cursor + seg.durationSec,
        label: seg.activity,
        isGap: false,
      ));
      cursor += seg.durationSec;
    }
    return steps;
  }

  void _tickModeB() {
    if (!mounted || _stopping) return;
    setState(() {
      _modeBElapsedSec++;
      final idx = _guidedSteps.indexWhere(
        (s) => _modeBElapsedSec >= s.startSec && _modeBElapsedSec < s.endSec,
      );

      if (idx == -1) {
        if (_currentGuidedIdx != -2) {
          _currentGuidedIdx = -2;
          _setLabel(ActivityLabel.nullLabel, logEvent: true);
          _tts?.speak('Circuit complete. You may stop recording.');
          RecorderChannel.vibrateCue(type: 'target_reached');
        }
        return;
      }

      final step = _guidedSteps[idx];
      if (idx != _currentGuidedIdx) {
        _currentGuidedIdx = idx;
        _spokenCueForNext = false;
        _setLabel(step.label, logEvent: true);
        if (!step.isGap) {
          RecorderChannel.vibrateCue(type: 'countdown_end');
          _tts?.speak('Start: ${step.label.shortName}');
        }
      }

      if (step.isGap && !_spokenCueForNext && step.nextLabel != null) {
        final remaining = step.endSec - _modeBElapsedSec;
        if (remaining <= 5) {
          _spokenCueForNext = true;
          _tts?.speak('In five seconds: ${step.nextLabel!.shortName}');
        }
      }
    });
  }

  void _setLabel(ActivityLabel label, {bool logEvent = true}) {
    HapticFeedback.mediumImpact();
    _currentLabel = label;
    _segmentStart = DateTime.now();
    _lastChangeTime = _segmentStart;
    _canUndo = widget.config.mode == RecordingMode.modeC;
    if (logEvent) {
      RecorderChannel.logLabelEvent(
        event: 'label',
        coarse: label.coarse,
        fine: label.fine,
        traffic: _heavyTraffic ? 1 : 0,
        road: widget.config.roadType,
        condition: _currentCondition?.id ?? '',
      );
    }
  }

  void _setCondition(HandCondition? cond) {
    HapticFeedback.selectionClick();
    setState(() => _currentCondition = cond);
    RecorderChannel.logLabelEvent(
      event: 'condition',
      coarse: _currentLabel.coarse,
      fine: _currentLabel.fine,
      traffic: _heavyTraffic ? 1 : 0,
      road: widget.config.roadType,
      condition: cond?.id ?? '',
    );
  }

  void _toggleTraffic() {
    HapticFeedback.selectionClick();
    setState(() => _heavyTraffic = !_heavyTraffic);
    RecorderChannel.logLabelEvent(
      event: 'traffic',
      coarse: _currentLabel.coarse,
      fine: _currentLabel.fine,
      traffic: _heavyTraffic ? 1 : 0,
      road: widget.config.roadType,
      condition: _currentCondition?.id ?? '',
    );
  }

  void _undoLast() {
    if (!_canUndo) return;
    HapticFeedback.heavyImpact();
    setState(() {
      _canUndo = false;
      _currentLabel = ActivityLabel.nullLabel;
    });
    RecorderChannel.logLabelEvent(
      event: 'undo',
      coarse: 0,
      fine: 0,
      traffic: _heavyTraffic ? 1 : 0,
      road: widget.config.roadType,
      condition: _currentCondition?.id ?? '',
    );
  }

  Future<void> _confirmAndStop() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(AppStrings.confirmStopTitle),
        content: const Text(AppStrings.confirmStopBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(AppStrings.cancel),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text(AppStrings.stop),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _performStop();
    }
  }

  Future<void> _performStop({bool batteryCritical = false}) async {
    if (_stopping) return;
    _stopping = true;
    _uiTimer?.cancel();
    _tts?.stop();
    await RecorderChannel.stopRecording();
    if (!mounted) return;
    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => ReportScreen(
          sessionDir: widget.sessionDir,
          batteryCriticalStopped: batteryCritical,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _uiTimer?.cancel();
    _tts?.stop();
    super.dispose();
  }

  String _formatDuration(int ms) {
    final totalSec = ms ~/ 1000;
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  @override
  Widget build(BuildContext context) {
    final statusAsync = ref.watch(recordingStatusProvider);
    final status = statusAsync.valueOrNull ?? const RecordingStatus(isRecording: true);

    if ((status.stoppedFromNotification || status.batteryCriticalStop) && !_stopping) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _performStop(batteryCritical: status.batteryCriticalStop),
      );
    }

    final segSec = DateTime.now().difference(_segmentStart).inSeconds;
    final freeMb = status.freeStorageBytes >= 0
        ? (status.freeStorageBytes / (1024 * 1024)).toStringAsFixed(0)
        : '?';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _confirmAndStop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          title: Text('Recording • ${widget.config.position.folderPrefix} • Mode ${widget.config.mode.code}'),
        ),
        body: SafeArea(
          child: Column(
            children: [
              // Warnings banner
              if (status.warnings.isNotEmpty)
                Container(
                  width: double.infinity,
                  color: status.warnings.contains('low_battery')
                      ? Colors.red.shade900
                      : Colors.amber.shade900,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    children: [
                      const Icon(Icons.warning_amber, color: Colors.white),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          status.warnings.contains('low_battery')
                              ? 'Low battery (${status.batteryPercent}%). Auto-stop at 3%.'
                              : status.warnings.join(' • '),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      if (status.warnings.contains('low_sensor_rate'))
                        TextButton(
                          onPressed: () => RecorderChannel.openBatterySettings(),
                          child: const Text('Battery', style: TextStyle(color: Colors.white)),
                        ),
                    ],
                  ),
                ),

              // First-time mode label explanation
              if (_showFirstTimeHint)
                Container(
                  width: double.infinity,
                  color: Colors.teal.shade900.withValues(alpha: 0.6),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '${AppStrings.stillMeaning}\n${AppStrings.walkingMeaning}',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() => _showFirstTimeHint = false),
                      ),
                    ],
                  ),
                ),

              // Top Status Card
              Padding(
                padding: const EdgeInsets.all(12),
                child: Card(
                  color: Colors.grey.shade900,
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      children: [
                        Text(
                          _modeACountdownRemaining > 0
                              ? 'COUNTDOWN: $_modeACountdownRemaining s'
                              : _currentLabel.shortName.toUpperCase(),
                          style: TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.bold,
                            color: _currentLabel.coarse == 0
                                ? Colors.amberAccent
                                : Colors.tealAccent,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        if (_currentCondition != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Condition: ${_currentCondition!.label}',
                            style: const TextStyle(fontSize: 13, color: Colors.white70),
                          ),
                        ],
                        const SizedBox(height: 6),
                        Text(
                          'Total: ${_formatDuration(status.elapsedMs)}   |   Segment: ${_formatDuration(segSec * 1000)}',
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                        ),
                        const Divider(height: 20),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            _metricChip('Accel', '${status.accelHz} Hz',
                                status.accelHz >= 90 ? Colors.greenAccent : Colors.amber),
                            _metricChip('Gyro', '${status.gyroHz} Hz',
                                status.gyroHz >= 90 ? Colors.greenAccent : Colors.amber),
                            _metricChip(
                              'GPS',
                              status.hasGpsFix
                                  ? '${status.gpsAccuracyM.toStringAsFixed(0)}m'
                                  : 'Searching',
                              status.hasGpsFix ? Colors.greenAccent : Colors.orangeAccent,
                            ),
                            _metricChip('Bat', '${status.batteryPercent}%',
                                status.batteryPercent >= 15 ? Colors.white : Colors.redAccent),
                            _metricChip('Free', '$freeMb MB', Colors.white70),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // Live On-Device Prediction Card
              LivePredictionCard(har: status.har),

              // Mode-specific body
              Expanded(
                child: _buildModeBody(),
              ),

              // Stop button (long press or tap for confirmation)
              Padding(
                padding: const EdgeInsets.all(12),
                child: GestureDetector(
                  onLongPress: () => _performStop(),
                  child: ElevatedButton.icon(
                    onPressed: _confirmAndStop,
                    icon: const Icon(Icons.stop, size: 28),
                    label: const Text(
                      'STOP RECORDING (Tap or Long Press)',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red.shade800,
                      foregroundColor: Colors.white,
                      minimumSize: const Size.fromHeight(60),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildModeBody() {
    if (widget.config.mode == RecordingMode.modeA) {
      final estUsable = _estimatedUsableSec();
      final target = widget.config.autoStopUsableSec ?? 150;
      final isStill = widget.config.modeAActivity.coarse == 1;
      final isHand = widget.config.position == PhonePosition.hand;
      final autoStopTarget = widget.config.autoStopUsableSec;
      final remainingToAutoStop = autoStopTarget != null
          ? (_neededActiveSecondsForUsable(autoStopTarget) - _activeLabelSeconds)
          : null;

      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                _modeACountdownRemaining > 0
                    ? '$_modeACountdownRemaining'
                    : '${estUsable.toStringAsFixed(0)} s',
                style: TextStyle(
                  fontSize: 64,
                  fontWeight: FontWeight.bold,
                  color: _modeACountdownRemaining > 0
                      ? Colors.amberAccent
                      : (estUsable >= target ? Colors.greenAccent : Colors.tealAccent),
                ),
              ),
              Text(
                _modeACountdownRemaining > 0
                    ? 'Get ready (${widget.config.position.folderPrefix})'
                    : 'Estimated usable / $target s target',
                style: const TextStyle(fontSize: 16, color: Colors.white70),
              ),
              const SizedBox(height: 16),
              Text(
                isHand && isStill
                    ? 'Hold the phone as described. Do not walk.'
                    : (isStill
                        ? AppStrings.stillMeaning
                        : (widget.config.modeAActivity.coarse == 2
                            ? AppStrings.walkingMeaning
                            : 'Recording ${widget.config.modeAActivity.fullName}.')),
                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w500),
                textAlign: TextAlign.center,
              ),
              if (remainingToAutoStop != null &&
                  remainingToAutoStop <= 5 &&
                  remainingToAutoStop > 0 &&
                  _modeACountdownRemaining == 0) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade900,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Auto-stopping in $remainingToAutoStop s...',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (widget.config.mode == RecordingMode.modeB) {
      final currentStep = (_currentGuidedIdx >= 0 && _currentGuidedIdx < _guidedSteps.length)
          ? _guidedSteps[_currentGuidedIdx]
          : null;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text('Guided Circuit Active', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              if (currentStep != null)
                Text(
                  currentStep.isGap
                      ? 'Transition Gap — Next: ${currentStep.nextLabel?.shortName ?? ""}'
                      : 'Current: ${currentStep.label.fullName}',
                  style: const TextStyle(fontSize: 18, color: Colors.tealAccent),
                  textAlign: TextAlign.center,
                )
              else
                const Text('Circuit Complete', style: TextStyle(fontSize: 18, color: Colors.amber)),
            ],
          ),
        ),
      );
    }

    // Mode C: Manual labelling with condition selector + explanations + >= 64 dp buttons
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: DropdownButtonFormField<HandCondition?>(
            initialValue: _currentCondition,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Handling Condition (logged on change)',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            items: [
              const DropdownMenuItem<HandCondition?>(
                value: null,
                child: Text('None / Not specified'),
              ),
              ...HandCondition.values.map(
                (c) => DropdownMenuItem<HandCondition?>(
                  value: c,
                  child: Text(c.label),
                ),
              ),
            ],
            onChanged: _setCondition,
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 64,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _currentLabel.coarse == 0
                          ? Colors.amber.shade800
                          : Colors.grey.shade800,
                    ),
                    onPressed: () => setState(() => _setLabel(ActivityLabel.nullLabel)),
                    child: const Text('Transition (0)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: 64,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _heavyTraffic ? Colors.deepOrange : Colors.grey.shade800,
                    ),
                    onPressed: _toggleTraffic,
                    child: Text(
                      _heavyTraffic ? 'Heavy Traffic: ON' : 'Heavy Traffic: OFF',
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 64,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _canUndo ? Colors.blueAccent : Colors.grey.shade900,
                  ),
                  onPressed: _canUndo ? _undoLast : null,
                  child: const Text('Undo', style: TextStyle(fontSize: 16)),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              mainAxisExtent: 74, // >= 64 dp with optional one-line meaning
            ),
            itemCount: ActivityLabel.allActivities.length,
            itemBuilder: (ctx, i) {
              final act = ActivityLabel.allActivities[i];
              final selected = _currentLabel.fine == act.fine;
              final hint = act.coarse == 1
                  ? 'Body still, even if phone moves'
                  : (act.coarse == 2 ? 'Person taking steps' : null);
              return ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: selected ? Colors.tealAccent.shade700 : Colors.grey.shade800,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                ),
                onPressed: () => setState(() => _setLabel(act)),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      act.shortName,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                      textAlign: TextAlign.center,
                    ),
                    if (hint != null)
                      Text(
                        hint,
                        style: const TextStyle(fontSize: 10, color: Colors.white70),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _metricChip(String title, String val, Color color) {
    return Column(
      children: [
        Text(title, style: const TextStyle(fontSize: 12, color: Colors.white60)),
        Text(val, style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: color)),
      ],
    );
  }
}

class _GuidedStep {
  final int startSec;
  final int endSec;
  final ActivityLabel label;
  final bool isGap;
  final ActivityLabel? nextLabel;

  const _GuidedStep({
    required this.startSec,
    required this.endSec,
    required this.label,
    required this.isGap,
    this.nextLabel,
  });
}
