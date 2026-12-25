// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/strings.dart';
import '../providers/app_providers.dart';
import '../services/recorder_channel.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  bool _playServicesAvailable = false;

  @override
  void initState() {
    super.initState();
    _loadEnv();
  }

  Future<void> _loadEnv() async {
    final env = await RecorderChannel.checkEnvironment();
    if (mounted) {
      setState(() => _playServicesAvailable = env.playServicesAvailable);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);

    return Scaffold(
      appBar: AppBar(title: const Text(AppStrings.settingsTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SwitchListTile(
            title: const Text(AppStrings.apiModuleTitle),
            subtitle: Text(
              _playServicesAvailable
                  ? AppStrings.apiModuleSubtitle
                  : '${AppStrings.apiModuleSubtitle}\n(Google Play Services not detected on this phone)',
            ),
            value: settings.apiModuleEnabled && _playServicesAvailable,
            onChanged: _playServicesAvailable
                ? (v) => ref.read(settingsProvider.notifier).setApiModuleEnabled(v)
                : null,
          ),
          const Divider(),
          SwitchListTile(
            title: const Text('On-Device Live Prediction (HAR v3)'),
            subtitle: const Text(
              'Runs the offline HAR v3 Motion+GPS Random Forest during recordings, displays live '
              'activity, and saves <Position>_Predictions.txt without altering SHL files.',
            ),
            value: settings.liveHarEnabled,
            onChanged: (v) => ref.read(settingsProvider.notifier).setLiveHarEnabled(v),
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.battery_alert),
            title: const Text('Battery Optimisation Settings'),
            subtitle: const Text('Exempt BeatRecorder to prevent sensor throttling'),
            onTap: () => RecorderChannel.openBatterySettings(),
          ),
          ListTile(
            leading: const Icon(Icons.settings_applications),
            title: const Text('App Permissions'),
            onTap: () => RecorderChannel.openAppSettings(),
          ),
        ],
      ),
    );
  }
}
