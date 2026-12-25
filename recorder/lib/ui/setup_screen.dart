import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';

import '../domain/labels.dart';
import '../domain/script_models.dart';
import '../domain/session_models.dart';
import '../export/exporter.dart';
import '../l10n/strings.dart';
import '../providers/app_providers.dart';
import '../services/recorder_channel.dart';
import 'live_prediction_panel.dart';
import 'protocol_screen.dart';
import 'recording_screen.dart';
import 'report_screen.dart';
import 'script_editor_dialog.dart';
import 'sessions_screen.dart';
import 'settings_screen.dart';

class SetupScreen extends ConsumerStatefulWidget {
  const SetupScreen({super.key});

  @override
  ConsumerState<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends ConsumerState<SetupScreen> with WidgetsBindingObserver {
  late TextEditingController _participantController;
  final TextEditingController _notesController = TextEditingController();
  final TextEditingController _conditionNoteController = TextEditingController();
  final TextEditingController _countdownController = TextEditingController(text: '15');
  final TextEditingController _tailTrimController = TextEditingController(text: '10');
  final TextEditingController _autoStopController = TextEditingController(text: '150');

  PhonePosition _position = PhonePosition.hips;
  RecordingMode _mode = RecordingMode.modeA;
  ActivityLabel _modeAActivity = ActivityLabel.allActivities[7]; // Car Passenger
  String _selectedScriptId = 'walk_stand';
  int _roadType = RoadType.city;
  String? _ageGroup;
  String? _heightRange;
  String? _shoeType;
  bool _consentChecked = false;
  RestCalibration? _restCalibration;

  // v1.1 setup tags & protocol state
  HandCondition? _handCondition;
  EnvironmentTag _environment = EnvironmentTag.outdoor;
  PostureTag _posture = PostureTag.standing;
  WhichHand _whichHand = WhichHand.notApplicable;
  RecordingPurpose _purpose = RecordingPurpose.training;
  String? _protocolItemId;
  bool _autoStopEnabled = false;
  bool? _apiOverrideForSession;

  EnvironmentStatus _env = const EnvironmentStatus();
  bool _locationGranted = false;
  bool _notificationGranted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final settings = ref.read(settingsProvider);
    _participantController =
        TextEditingController(text: settings.lastParticipantId.toString());

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _checkPrivacyAndRecovery();
      await _refreshChecklist();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshChecklist();
    }
  }

  Future<void> _checkPrivacyAndRecovery() async {
    final settings = ref.read(settingsProvider);
    if (!settings.privacyAccepted && mounted) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text(AppStrings.privacyTitle),
          content: const Text(AppStrings.privacyBody),
          actions: [
            ElevatedButton(
              onPressed: () {
                ref.read(settingsProvider.notifier).setPrivacyAccepted();
                Navigator.pop(ctx);
              },
              child: const Text(AppStrings.iUnderstand),
            ),
          ],
        ),
      );
    }

    final basePath = await RecorderChannel.getRecordingsBasePath();
    final unfinished = await SessionExporter.findUnfinishedSessions(basePath);
    if (unfinished.isNotEmpty && mounted) {
      final target = unfinished.first;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: const Text(AppStrings.recoveryTitle),
          content: Text('${AppStrings.recoveryBody}\n\nFolder: $target'),
          actions: [
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                final d = Directory(target);
                if (await d.exists()) await d.delete(recursive: true);
              },
              child: const Text(AppStrings.discard, style: TextStyle(color: Colors.redAccent)),
            ),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(ctx);
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => ReportScreen(sessionDir: target)),
                );
              },
              child: const Text(AppStrings.recoverAndExport),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _refreshChecklist() async {
    final env = await RecorderChannel.checkEnvironment();
    final locStatus = await Permission.locationWhenInUse.status;
    final notifStatus = await Permission.notification.status;
    if (mounted) {
      setState(() {
        _env = env;
        _locationGranted = locStatus.isGranted;
        _notificationGranted = notifStatus.isGranted || env.sdkInt < 33;
      });
    }
  }

  Future<void> _requestLocation() async {
    final res = await Permission.locationWhenInUse.request();
    if (res.isPermanentlyDenied) {
      await RecorderChannel.openAppSettings();
    }
    await _refreshChecklist();
  }

  Future<void> _requestNotifications() async {
    final res = await Permission.notification.request();
    if (res.isPermanentlyDenied) {
      await RecorderChannel.openAppSettings();
    }
    await _refreshChecklist();
  }

  Future<void> _openProtocolScreen() async {
    final pid = int.tryParse(_participantController.text.trim()) ??
        ref.read(settingsProvider).lastParticipantId;
    final req = await Navigator.push<ProtocolLaunchRequest>(
      context,
      MaterialPageRoute(
        builder: (_) => ProtocolScreen(
          currentParticipantId: pid,
          initialPurpose: _purpose,
        ),
      ),
    );
    if (req == null || !mounted) return;

    setState(() {
      _protocolItemId = req.item.id;
      _position = req.item.position;
      _mode = RecordingMode.modeA;
      _modeAActivity = ActivityLabel.findByFine(
        req.item.fineCodeForEnvironment(req.environment),
      );
      _handCondition = req.item.condition;
      _environment = req.environment;
      _posture = req.item.defaultPosture;
      _whichHand = req.item.defaultHand;
      _purpose = req.purpose;
      _countdownController.text = req.item.countdownSec.toString();
      _tailTrimController.text = req.item.tailTrimSec.toString();
      _autoStopEnabled = true;
      _autoStopController.text = req.item.autoStopUsableSec.toString();
      // Keep Activity Recognition off by default for protocol recordings
      _apiOverrideForSession = false;
    });

    if (req.autoStart) {
      if (!_consentChecked) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Protocol item selected. Confirm participant consent to start.'),
          ),
        );
        return;
      }
      await _startRecording();
    }
  }

  Future<void> _runRestCalibration() async {
    bool cancelled = false;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text(AppStrings.restCalibration),
        content: const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text(AppStrings.restCalibrationHint),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              cancelled = true;
              Navigator.pop(ctx);
            },
            child: const Text('Cancel'),
          ),
        ],
      ),
    );

    try {
      final cal = await RecorderChannel.runRestCalibration(durationSeconds: 20);
      if (!cancelled && mounted) {
        Navigator.pop(context);
        setState(() => _restCalibration = cal);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Calibration saved (${cal.sampleCountAccel} accel, ${cal.sampleCountGyro} gyro samples).',
            ),
          ),
        );
      }
    } catch (e) {
      if (!cancelled && mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Calibration failed: $e')),
        );
      }
    }
  }

  Future<void> _startRecording() async {
    final participantId = int.tryParse(_participantController.text.trim());
    if (participantId == null || participantId < 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter a valid numeric Participant ID.')),
      );
      return;
    }
    if (_position == PhonePosition.hand && _handCondition == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select "How is the phone being handled?" for Hand recordings.'),
        ),
      );
      return;
    }
    if (_handCondition == HandCondition.other &&
        _conditionNoteController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter a short note for "Other" hand condition.')),
      );
      return;
    }
    if (!_consentChecked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please confirm participant consent.')),
      );
      return;
    }
    if (!_env.hasAccel || !_env.hasGyro) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Cannot start: accelerometer and gyroscope are required.')),
      );
      return;
    }

    // Check low battery (< 20%) before starting
    await _refreshChecklist();
    if (_env.batteryPercent >= 0 && _env.batteryPercent < 20 && mounted) {
      final proceedLowBat = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Low Battery (${_env.batteryPercent}%)'),
          content: Text(
            'Battery is at ${_env.batteryPercent}% (below 20%). '
            'The recording will auto-stop safely if battery drops to 3% or less. '
            'Start anyway?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.amber.shade800),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Start Anyway'),
            ),
          ],
        ),
      );
      if (proceedLowBat != true) return;
    }

    if (!_locationGranted) {
      await _requestLocation();
    }
    if (!_notificationGranted) {
      await _requestNotifications();
    }

    final settings = ref.read(settingsProvider);
    final effectiveApi = _apiOverrideForSession ?? settings.apiModuleEnabled;
    if (effectiveApi && _env.playServicesAvailable && _env.sdkInt >= 29) {
      await Permission.activityRecognition.request();
    }

    if (!_env.gpsEnabled && mounted) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('GPS is Disabled'),
          content: const Text(
              'GPS is currently off. You can record motion without GPS, or enable GPS first.'),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(ctx, false);
                RecorderChannel.openLocationSettings();
              },
              child: const Text('Enable GPS'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Record Anyway'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
    }

    await ref.read(settingsProvider.notifier).setParticipantId(participantId);

    final scripts = ref.read(settingsProvider).scripts;
    final selectedScript = scripts.firstWhere(
      (s) => s.id == _selectedScriptId,
      orElse: () => scripts.first,
    );

    final autoStopSec = _autoStopEnabled
        ? (int.tryParse(_autoStopController.text.trim()) ?? 150)
        : null;

    final config = SessionConfig(
      participantId: participantId,
      position: _position,
      mode: _mode,
      modeAActivity: _modeAActivity,
      countdownSec: int.tryParse(_countdownController.text.trim()) ??
          _position.defaultCountdownSec,
      tailTrimSec: int.tryParse(_tailTrimController.text.trim()) ??
          _position.defaultTailTrimSec,
      scriptName: _mode == RecordingMode.modeB ? selectedScript.name : null,
      roadType: _roadType,
      notes: _notesController.text.trim(),
      ageGroup: _ageGroup,
      heightRange: _heightRange,
      shoeType: _shoeType,
      restCalibration: _restCalibration,
      apiModuleEnabled: effectiveApi,
      liveHarEnabled: settings.liveHarEnabled,
      handCondition: _handCondition,
      handConditionNote: _conditionNoteController.text.trim(),
      environment: _environment,
      posture: _posture,
      hand: _whichHand,
      purpose: _purpose,
      protocolItemId: _protocolItemId,
      autoStopUsableSec: autoStopSec,
    );

    try {
      HapticFeedback.heavyImpact();
      final sessionDir = await RecorderChannel.startRecording(config, _env);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => RecordingScreen(
            config: config,
            sessionDir: sessionDir,
            script: _mode == RecordingMode.modeB ? selectedScript : null,
          ),
        ),
      );
      if (mounted) {
        // Clear protocol item link after completing a recording so user can pick next cleanly
        setState(() {
          _protocolItemId = null;
          _apiOverrideForSession = null;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to start recording: $e')),
        );
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _participantController.dispose();
    _notesController.dispose();
    _conditionNoteController.dispose();
    _countdownController.dispose();
    _tailTrimController.dispose();
    _autoStopController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final freeMb = _env.freeStorageBytes ~/ (1024 * 1024);
    final modeAExplanation = ActivityLabel.explanationForCoarse(_modeAActivity.coarse);
    final effectiveApi = _apiOverrideForSession ?? settings.apiModuleEnabled;

    return Scaffold(
      appBar: AppBar(
        title: const Text(AppStrings.appTitle),
        actions: [
          IconButton(
            icon: const Icon(Icons.psychology),
            tooltip: 'Live Activity Predictor',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LivePredictionScreen()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.checklist),
            tooltip: AppStrings.protocolTitle,
            onPressed: _openProtocolScreen,
          ),
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: AppStrings.sessionsListTitle,
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SessionsScreen()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.settings),
            tooltip: AppStrings.settingsTitle,
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const SettingsScreen()),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Protocol banner / shortcut
          OutlinedButton.icon(
            onPressed: _openProtocolScreen,
            icon: const Icon(Icons.playlist_add_check),
            label: Text(
              _protocolItemId == null
                  ? 'Open Protocol Checklist (150 s targets)'
                  : 'Protocol Item Selected ($_protocolItemId) • Change',
            ),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
              side: BorderSide(
                color: _protocolItemId != null ? Colors.tealAccent : Colors.white38,
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Live On-Device Activity Predictor shortcut
          ElevatedButton.icon(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const LivePredictionScreen()),
            ),
            icon: const Icon(Icons.psychology),
            label: const Text('Open Live Activity Predictor (On-Device)'),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF123338),
              foregroundColor: Colors.tealAccent,
              minimumSize: const Size.fromHeight(48),
              side: const BorderSide(color: Colors.tealAccent, width: 1),
            ),
          ),
          const SizedBox(height: 14),

          // Participant ID
          TextField(
            controller: _participantController,
            keyboardType: TextInputType.number,
            style: const TextStyle(fontSize: 18),
            decoration: const InputDecoration(
              labelText: AppStrings.participantIdLabel,
              hintText: AppStrings.participantIdHint,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 14),

          // Purpose: Training vs Final test (required)
          const Text(AppStrings.purposeLabel,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          SegmentedButton<RecordingPurpose>(
            segments: RecordingPurpose.values
                .map((p) => ButtonSegment(value: p, label: Text(p.label)))
                .toList(),
            selected: {_purpose},
            onSelectionChanged: (s) => setState(() => _purpose = s.first),
          ),
          const SizedBox(height: 14),

          // Phone Position
          const Text(AppStrings.phonePositionLabel,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          RadioGroup<PhonePosition>(
            groupValue: _position,
            onChanged: (v) {
              if (v != null) {
                setState(() {
                  _position = v;
                  _countdownController.text = v.defaultCountdownSec.toString();
                  _tailTrimController.text = v.defaultTailTrimSec.toString();
                  if (v != PhonePosition.hand) {
                    _whichHand = WhichHand.notApplicable;
                  } else if (_whichHand == WhichHand.notApplicable) {
                    _whichHand = WhichHand.right;
                  }
                });
              }
            },
            child: Column(
              children: PhonePosition.values
                  .map((pos) => RadioListTile<PhonePosition>(
                        title: Text(pos.folderPrefix,
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(pos.hint),
                        value: pos,
                      ))
                  .toList(),
            ),
          ),
          const SizedBox(height: 12),

          // Hand Condition Tag (mandatory for Hand, optional otherwise)
          Text(
            _position == PhonePosition.hand
                ? '${AppStrings.handlingConditionLabel} (Required)'
                : '${AppStrings.handlingConditionLabel} (Optional)',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          DropdownButtonFormField<HandCondition?>(
            initialValue: _handCondition,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Handling Condition',
              border: OutlineInputBorder(),
            ),
            items: [
              if (_position != PhonePosition.hand)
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
            onChanged: (val) => setState(() => _handCondition = val),
          ),
          if (_handCondition == HandCondition.other) ...[
            const SizedBox(height: 8),
            TextField(
              controller: _conditionNoteController,
              decoration: const InputDecoration(
                labelText: 'Short note for Other handling condition',
                border: OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 12),

          // Environment, Posture, Which Hand
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<EnvironmentTag>(
                  initialValue: _environment,
                  decoration: const InputDecoration(
                    labelText: AppStrings.environmentLabel,
                    border: OutlineInputBorder(),
                  ),
                  items: EnvironmentTag.values
                      .map((e) => DropdownMenuItem(value: e, child: Text(e.label)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _environment = v);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<PostureTag>(
                  initialValue: _posture,
                  decoration: const InputDecoration(
                    labelText: AppStrings.postureLabel,
                    border: OutlineInputBorder(),
                  ),
                  items: PostureTag.values
                      .map((p) => DropdownMenuItem(value: p, child: Text(p.label)))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _posture = v);
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<WhichHand>(
            initialValue: _whichHand,
            decoration: const InputDecoration(
              labelText: AppStrings.whichHandLabel,
              border: OutlineInputBorder(),
            ),
            items: WhichHand.values
                .map((h) => DropdownMenuItem(value: h, child: Text(h.label)))
                .toList(),
            onChanged: (v) {
              if (v != null) setState(() => _whichHand = v);
            },
          ),
          const SizedBox(height: 14),

          // Recording Mode
          const Text(AppStrings.recordingModeLabel,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          RadioGroup<RecordingMode>(
            groupValue: _mode,
            onChanged: (v) {
              if (v != null) setState(() => _mode = v);
            },
            child: Column(
              children: [
                const RadioListTile<RecordingMode>(
                  title: Text(AppStrings.modeADesc),
                  value: RecordingMode.modeA,
                ),
                if (_mode == RecordingMode.modeA)
                  Padding(
                    padding: const EdgeInsets.only(left: 16, right: 8, bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        DropdownButtonFormField<int>(
                          initialValue: _modeAActivity.fine,
                          decoration: const InputDecoration(
                            labelText: 'Activity',
                            border: OutlineInputBorder(),
                          ),
                          items: ActivityLabel.allActivities
                              .map((a) => DropdownMenuItem(
                                    value: a.fine,
                                    child: Text('${a.shortName} (${a.fullName})'),
                                  ))
                              .toList(),
                          onChanged: (val) {
                            if (val != null) {
                              setState(() => _modeAActivity = ActivityLabel.findByFine(val));
                            }
                          },
                        ),
                        if (modeAExplanation != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Text(
                              modeAExplanation,
                              style: const TextStyle(
                                fontSize: 13,
                                color: Colors.tealAccent,
                              ),
                            ),
                          ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _countdownController,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Countdown (s)',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _tailTrimController,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Tail trim (s)',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                const RadioListTile<RecordingMode>(
                  title: Text(AppStrings.modeBDesc),
                  value: RecordingMode.modeB,
                ),
                if (_mode == RecordingMode.modeB)
                  Padding(
                    padding: const EdgeInsets.only(left: 16, right: 8, bottom: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: _selectedScriptId,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Guided Script',
                              border: OutlineInputBorder(),
                            ),
                            items: settings.scripts
                                .map((s) => DropdownMenuItem(
                                      value: s.id,
                                      child: Text('${s.name} (${s.totalDurationSec}s)'),
                                    ))
                                .toList(),
                            onChanged: (val) {
                              if (val != null) setState(() => _selectedScriptId = val);
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          icon: const Icon(Icons.edit),
                          tooltip: 'Edit Script',
                          onPressed: () async {
                            final current = settings.scripts.firstWhere(
                              (s) => s.id == _selectedScriptId,
                              orElse: () => settings.scripts.first,
                            );
                            final updated = await showDialog<RecordingScript>(
                              context: context,
                              builder: (_) => ScriptEditorDialog(script: current),
                            );
                            if (updated != null) {
                              final newList = settings.scripts
                                  .map((s) => s.id == updated.id ? updated : s)
                                  .toList();
                              await ref.read(settingsProvider.notifier).saveScripts(newList);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                const RadioListTile<RecordingMode>(
                  title: Text(AppStrings.modeCDesc),
                  value: RecordingMode.modeC,
                ),
                if (_mode == RecordingMode.modeC)
                  const Padding(
                    padding: EdgeInsets.only(left: 16, right: 8, bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('• ${AppStrings.stillMeaning}',
                            style: TextStyle(fontSize: 12, color: Colors.tealAccent)),
                        SizedBox(height: 2),
                        Text('• ${AppStrings.walkingMeaning}',
                            style: TextStyle(fontSize: 12, color: Colors.tealAccent)),
                      ],
                    ),
                  ),
              ],
            ),
          ),

          // Auto-stop after N usable seconds & API toggle
          SwitchListTile(
            title: const Text(AppStrings.autoStopLabel),
            subtitle: const Text('Stops automatically with a warning cue once target usable seconds are reached'),
            value: _autoStopEnabled,
            onChanged: (v) => setState(() => _autoStopEnabled = v),
          ),
          if (_autoStopEnabled)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: TextField(
                controller: _autoStopController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Target usable seconds (default 150)',
                  border: OutlineInputBorder(),
                ),
              ),
            ),

          SwitchListTile(
            title: const Text('Record Activity Recognition (API.txt)'),
            subtitle: Text(
              _env.playServicesAvailable
                  ? 'Off by default for protocol recordings'
                  : 'Play Services unavailable on this phone',
            ),
            value: effectiveApi && _env.playServicesAvailable,
            onChanged: _env.playServicesAvailable
                ? (v) => setState(() => _apiOverrideForSession = v)
                : null,
          ),

          const SizedBox(height: 8),

          // Road Type & Optional Details
          ExpansionTile(
            title: const Text(AppStrings.optionalDetails),
            children: [
              Padding(
                padding: const EdgeInsets.all(8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<int>(
                      initialValue: _roadType,
                      decoration: const InputDecoration(
                        labelText: AppStrings.roadTypeLabel,
                        border: OutlineInputBorder(),
                      ),
                      items: RoadType.labels.entries
                          .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                          .toList(),
                      onChanged: (v) => setState(() => _roadType = v ?? RoadType.city),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _notesController,
                      decoration: const InputDecoration(
                        labelText: AppStrings.notesLabel,
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    _chipGroup(AppStrings.ageGroupLabel, ['18-29', '30-45', '46-60', '60+'],
                        _ageGroup, (v) => setState(() => _ageGroup = v)),
                    _chipGroup(AppStrings.heightRangeLabel, ['<160cm', '160-175cm', '>175cm'],
                        _heightRange, (v) => setState(() => _heightRange = v)),
                    _chipGroup(AppStrings.shoeTypeLabel, ['Sneakers', 'Sandals', 'Formal', 'Barefoot'],
                        _shoeType, (v) => setState(() => _shoeType = v)),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          // Readiness Checklist
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(AppStrings.readinessChecklist,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      IconButton(
                        icon: const Icon(Icons.refresh),
                        onPressed: _refreshChecklist,
                      ),
                    ],
                  ),
                  _checkRow('Accel & Gyroscope', _env.hasAccel && _env.hasGyro, null),
                  _checkRow('Location Permission', _locationGranted, _requestLocation),
                  _checkRow('Notification Permission', _notificationGranted, _requestNotifications),
                  _checkRow(
                    'Battery Exemption',
                    _env.batteryExempt,
                    () => RecorderChannel.requestIgnoreBatteryOptimization(),
                  ),
                  _checkRow(
                    'GPS Enabled',
                    _env.gpsEnabled,
                    () => RecorderChannel.openLocationSettings(),
                  ),
                  _checkRow(
                    'Battery Level (${_env.batteryPercent >= 0 ? "${_env.batteryPercent}%" : "?"})',
                    _env.batteryPercent < 0 || _env.batteryPercent >= 20,
                    null,
                  ),
                  _checkRow('Free Storage ($freeMb MB)', freeMb >= 500, null),
                ],
              ),
            ),
          ),

          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _runRestCalibration,
            icon: Icon(_restCalibration == null ? Icons.balance : Icons.check_circle,
                color: _restCalibration == null ? null : Colors.greenAccent),
            label: Text(
              _restCalibration == null
                  ? AppStrings.restCalibration
                  : 'Rest Calibration Done (${_restCalibration!.sampleCountAccel} samples)',
            ),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          ),

          const SizedBox(height: 12),
          CheckboxListTile(
            value: _consentChecked,
            onChanged: (v) => setState(() => _consentChecked = v ?? false),
            title: const Text(AppStrings.consentText),
            controlAffinity: ListTileControlAffinity.leading,
          ),

          const SizedBox(height: 12),
          ElevatedButton.icon(
            onPressed: _startRecording,
            icon: const Icon(Icons.fiber_manual_record, size: 28),
            label: const Text(
              AppStrings.startRecording,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.tealAccent.shade700,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(60),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _checkRow(String label, bool ok, VoidCallback? onFix) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            ok ? Icons.check_circle : Icons.warning_amber,
            color: ok ? Colors.greenAccent : Colors.amber,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(label)),
          if (!ok && onFix != null)
            TextButton(onPressed: onFix, child: const Text('Fix')),
        ],
      ),
    );
  }

  Widget _chipGroup(
    String title,
    List<String> options,
    String? selected,
    ValueChanged<String?> onSelect,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontSize: 13, color: Colors.white70)),
        Wrap(
          spacing: 8,
          children: options
              .map((opt) => ChoiceChip(
                    label: Text(opt),
                    selected: selected == opt,
                    onSelected: (s) => onSelect(s ? opt : null),
                  ))
              .toList(),
        ),
        const SizedBox(height: 6),
      ],
    );
  }
}
