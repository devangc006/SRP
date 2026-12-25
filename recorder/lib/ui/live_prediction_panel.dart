// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/session_models.dart';
import '../providers/app_providers.dart';
import '../services/recorder_channel.dart';

Color _activityColor(String activity) {
  switch (activity.toLowerCase()) {
    case 'still':
      return Colors.lightBlueAccent;
    case 'walk':
      return Colors.greenAccent;
    case 'vehicle':
      return Colors.amberAccent;
    default:
      return Colors.white70;
  }
}

IconData _activityIcon(String activity) {
  switch (activity.toLowerCase()) {
    case 'still':
      return Icons.accessibility_new;
    case 'walk':
      return Icons.directions_walk;
    case 'vehicle':
      return Icons.directions_car;
    default:
      return Icons.sensors;
  }
}

String _activityLabel(String activity) {
  switch (activity.toLowerCase()) {
    case 'still':
      return 'STILL';
    case 'walk':
      return 'WALKING';
    case 'vehicle':
      return 'VEHICLE';
    default:
      return activity.isEmpty ? '—' : activity.toUpperCase();
  }
}

/// Compact always-visible live prediction card embedded in RecordingScreen.
class LivePredictionCard extends StatelessWidget {
  final HarLiveState har;

  const LivePredictionCard({super.key, required this.har});

  @override
  Widget build(BuildContext context) {
    if (!har.enabled) {
      return const SizedBox.shrink();
    }

    final latest = har.latest;
    final status = har.status;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Card(
        color: const Color(0xFF141A1F),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: latest != null
                ? _activityColor(latest.smoothedActivity).withValues(alpha: 0.65)
                : Colors.white24,
            width: 1.2,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: latest == null
              ? _buildWarmup(status, har.bufferedSamples)
              : _buildPrediction(latest, status),
        ),
      ),
    );
  }

  Widget _buildWarmup(String status, int buffered) {
    final progress = (buffered / 256.0).clamp(0.0, 1.0);
    final text = status.startsWith('error:')
        ? 'Model error: ${status.substring(6)}'
        : status == 'loading'
            ? 'Loading on-device HAR model...'
            : status == 'gap'
                ? 'Sensor gap detected — waiting for clean 2.56 s window...'
                : 'Buffering motion (${(buffered / 100.0).toStringAsFixed(1)} s / 2.6 s)...';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.psychology, size: 18, color: Colors.tealAccent),
            const SizedBox(width: 6),
            const Text(
              'LIVE PREDICTION (HAR v3)',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.6,
                color: Colors.tealAccent,
              ),
            ),
            const Spacer(),
            Text(
              status.toUpperCase(),
              style: const TextStyle(fontSize: 10, color: Colors.white54),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(text, style: const TextStyle(fontSize: 13, color: Colors.white70)),
        const SizedBox(height: 6),
        LinearProgressIndicator(
          value: status == 'loading' ? null : progress,
          minHeight: 5,
          backgroundColor: Colors.white12,
          color: Colors.tealAccent,
        ),
      ],
    );
  }

  Widget _buildPrediction(HarPredictionEntry p, String status) {
    final color = _activityColor(p.smoothedActivity);
    final rawColor = _activityColor(p.rawActivity);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(_activityIcon(p.smoothedActivity), color: color, size: 26),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        _activityLabel(p.smoothedActivity),
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: color,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: rawColor.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'Raw: ${_activityLabel(p.rawActivity)} ${(p.confidence * 100).toStringAsFixed(0)}%',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: rawColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Text(
                    'v3 • K=${p.smoothedHistorySize} • ${p.gpsAvailable ? 'Motion+GPS' : 'Motion only'} • Win #${p.windowIndex + 1} • ${p.inferenceMs.toStringAsFixed(1)} ms${status == 'gap' ? ' • GAP' : ''}',
                    style: const TextStyle(fontSize: 11, color: Colors.white54),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: _miniProbBar('Still', p.probaStill, Colors.lightBlueAccent)),
            const SizedBox(width: 8),
            Expanded(child: _miniProbBar('Walk', p.probaWalk, Colors.greenAccent)),
            const SizedBox(width: 8),
            Expanded(child: _miniProbBar('Vehicle', p.probaVehicle, Colors.amberAccent)),
          ],
        ),
        if (har.recent.length > 1) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              const Text('Recent: ', style: TextStyle(fontSize: 10, color: Colors.white54)),
              ...har.recent.map((e) {
                final c = _activityColor(e.rawActivity);
                return Container(
                  width: 10,
                  height: 10,
                  margin: const EdgeInsets.only(right: 4),
                  decoration: BoxDecoration(
                    color: c,
                    shape: BoxShape.circle,
                  ),
                );
              }),
            ],
          ),
        ],
      ],
    );
  }

  Widget _miniProbBar(String label, double prob, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 11, color: Colors.white70)),
            Text(
              '${(prob * 100).toStringAsFixed(0)}%',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: color),
            ),
          ],
        ),
        const SizedBox(height: 3),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: prob.clamp(0.0, 1.0),
            minHeight: 5,
            backgroundColor: Colors.white12,
            color: color,
          ),
        ),
      ],
    );
  }
}

/// Standalone live prediction screen accessible from SetupScreen without starting a recording.
class LivePredictionScreen extends ConsumerStatefulWidget {
  const LivePredictionScreen({super.key});

  @override
  ConsumerState<LivePredictionScreen> createState() => _LivePredictionScreenState();
}

class _LivePredictionScreenState extends ConsumerState<LivePredictionScreen> {
  bool _running = false;
  String? _startError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    setState(() => _startError = null);
    try {
      final ok = await RecorderChannel.startLivePrediction();
      if (mounted) {
        setState(() {
          _running = ok;
          if (!ok) {
            _startError = 'Accelerometer and gyroscope sensors are required.';
          }
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _running = false;
          _startError = e.toString();
        });
      }
    }
  }

  Future<void> _stop() async {
    try {
      await RecorderChannel.stopLivePrediction();
    } catch (_) {}
    if (mounted) {
      setState(() => _running = false);
    }
  }

  @override
  void dispose() {
    RecorderChannel.stopLivePrediction();
    super.dispose();
  }

  String _formatElapsed(int ms) {
    final s = ms ~/ 1000;
    final m = s ~/ 60;
    final rem = s % 60;
    return '${m.toString().padLeft(2, '0')}:${rem.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final asyncStatus = ref.watch(liveHarStatusProvider);
    final status = asyncStatus.valueOrNull ?? const LiveHarStatus();
    final har = status.har;
    final latest = har.latest;
    final isRunning = _running || status.running;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Live Activity Predictor'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Center(
              child: Chip(
                label: Text(
                  isRunning ? 'LIVE' : 'PAUSED',
                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                ),
                backgroundColor: isRunning ? Colors.teal.shade800 : Colors.grey.shade800,
                visualDensity: VisualDensity.compact,
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_startError != null)
              Card(
                color: Colors.red.shade900.withValues(alpha: 0.7),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(_startError!, style: const TextStyle(color: Colors.white)),
                ),
              ),

            // Main Prediction Hero Card
            Card(
              color: const Color(0xFF141A1F),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(
                  color: latest != null
                      ? _activityColor(latest.smoothedActivity).withValues(alpha: 0.7)
                      : Colors.white24,
                  width: 1.5,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    const Text(
                      'PREDICTED ACTIVITY (HAR v3 • SMOOTHED K=10)',
                      style: TextStyle(
                        fontSize: 12,
                        letterSpacing: 0.8,
                        color: Colors.white60,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Icon(
                      latest != null ? _activityIcon(latest.smoothedActivity) : Icons.sensors,
                      size: 64,
                      color: latest != null
                          ? _activityColor(latest.smoothedActivity)
                          : Colors.tealAccent,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      latest != null ? _activityLabel(latest.smoothedActivity) : 'WAITING...',
                      style: TextStyle(
                        fontSize: 36,
                        fontWeight: FontWeight.bold,
                        color: latest != null
                            ? _activityColor(latest.smoothedActivity)
                            : Colors.white70,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (latest != null) ...[
                      Text(
                        'Latest 2.56 s window: ${_activityLabel(latest.rawActivity)} (${(latest.confidence * 100).toStringAsFixed(1)}%)',
                        style: TextStyle(
                          fontSize: 15,
                          color: _activityColor(latest.rawActivity),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Window #${latest.windowIndex + 1} • ${latest.gpsAvailable ? 'Motion+GPS' : 'Motion only (no GPS)'} • ${latest.inferenceMs.toStringAsFixed(1)} ms',
                        style: const TextStyle(fontSize: 12, color: Colors.white54),
                      ),
                    ] else ...[
                      Text(
                        har.status.startsWith('error:')
                            ? 'Error: ${har.status.substring(6)}'
                            : har.status == 'loading'
                                ? 'Loading 200-tree Random Forest model...'
                                : 'Collecting first 2.56 s window (${(har.bufferedSamples / 100.0).toStringAsFixed(1)} s)...',
                        style: const TextStyle(fontSize: 14, color: Colors.white70),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 12),
                      LinearProgressIndicator(
                        value: har.status == 'loading'
                            ? null
                            : (har.bufferedSamples / 256.0).clamp(0.0, 1.0),
                        minHeight: 8,
                        backgroundColor: Colors.white12,
                        color: Colors.tealAccent,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Class Probabilities Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Class Probabilities (Current Window)',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    _probRow('Still', latest?.probaStill ?? 0.0, Colors.lightBlueAccent),
                    const SizedBox(height: 10),
                    _probRow('Walking', latest?.probaWalk ?? 0.0, Colors.greenAccent),
                    const SizedBox(height: 10),
                    _probRow('Vehicle', latest?.probaVehicle ?? 0.0, Colors.amberAccent),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Sensor Telemetry Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _chip('Elapsed', _formatElapsed(status.elapsedMs), Colors.white),
                    _chip('Accel', '${status.accelHz} Hz',
                        status.accelHz >= 90 ? Colors.greenAccent : Colors.amberAccent),
                    _chip('Gyro', '${status.gyroHz} Hz',
                        status.gyroHz >= 90 ? Colors.greenAccent : Colors.amberAccent),
                    _chip('Buffer', '${(har.bufferedSamples / 100.0).toStringAsFixed(1)} s',
                        Colors.tealAccent),
                    _chip('Windows', '${har.predictionCount}', Colors.white70),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Recent Predictions History
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Recent Predictions (Every 1.28 s)',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 8),
                    if (har.recent.isEmpty)
                      const Text(
                        'No windows predicted yet.',
                        style: TextStyle(color: Colors.white54),
                      )
                    else
                      ...har.recent.reversed.map((p) {
                        final rawColor = _activityColor(p.rawActivity);
                        final smColor = _activityColor(p.smoothedActivity);
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              SizedBox(
                                width: 42,
                                child: Text(
                                  '#${p.windowIndex + 1}',
                                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  _activityLabel(p.rawActivity),
                                  style: TextStyle(color: rawColor, fontWeight: FontWeight.w600),
                                ),
                              ),
                              SizedBox(
                                width: 52,
                                child: Text(
                                  '${(p.confidence * 100).toStringAsFixed(0)}%',
                                  style: const TextStyle(color: Colors.white70, fontSize: 13),
                                ),
                              ),
                              const Text('→ ', style: TextStyle(color: Colors.white38)),
                              Expanded(
                                child: Text(
                                  _activityLabel(p.smoothedActivity),
                                  style: TextStyle(color: smColor, fontWeight: FontWeight.bold),
                                ),
                              ),
                            ],
                          ),
                        );
                      }),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            const Text(
              '100% offline on-device HAR v3 Random Forest (111 motion + 11 causal GPS features, '
              '100 Hz → 50 Hz pair-mean downsampling, 128-sample / 2.56 s window, 1.28 s stride, '
              'causal K=10 smoothing). No data is written to disk.',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
            const SizedBox(height: 16),

            ElevatedButton.icon(
              onPressed: isRunning ? _stop : _start,
              icon: Icon(isRunning ? Icons.stop : Icons.play_arrow, size: 26),
              label: Text(
                isRunning ? 'STOP LIVE PREDICTION' : 'START LIVE PREDICTION',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: isRunning ? Colors.red.shade800 : Colors.tealAccent.shade700,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(54),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _probRow(String label, double prob, Color color) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 14, color: Colors.white)),
            Text(
              '${(prob * 100).toStringAsFixed(1)}%',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: color),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: prob.clamp(0.0, 1.0),
            minHeight: 9,
            backgroundColor: Colors.white12,
            color: color,
          ),
        ),
      ],
    );
  }

  Widget _chip(String label, String value, Color color) {
    return Column(
      children: [
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.white54)),
        const SizedBox(height: 2),
        Text(value, style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: color)),
      ],
    );
  }
}
