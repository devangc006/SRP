import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/protocol_models.dart';
import '../domain/script_models.dart';
import '../domain/session_models.dart';
import '../services/recorder_channel.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError('SharedPreferences must be overridden in main()');
});

final recordingStatusProvider = StreamProvider<RecordingStatus>((ref) {
  return RecorderChannel.statusStream;
});

final liveHarStatusProvider = StreamProvider<LiveHarStatus>((ref) {
  return RecorderChannel.liveHarStream;
});

class ProtocolRepository {
  static Future<File> _protocolFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File(p.join(dir.path, 'protocol.json'));
  }

  static Future<RecordingProtocol> loadProtocol() async {
    try {
      final file = await _protocolFile();
      if (!await file.exists()) {
        final def = RecordingProtocol.defaultProtocol();
        await file.writeAsString(def.toPrettyJson());
        return def;
      }
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final parsed = RecordingProtocol.fromJson(decoded);
      if (parsed.items.isEmpty) {
        return RecordingProtocol.defaultProtocol();
      }
      return parsed;
    } catch (_) {
      return RecordingProtocol.defaultProtocol();
    }
  }

  static Future<void> saveProtocol(RecordingProtocol protocol) async {
    final file = await _protocolFile();
    await file.writeAsString(protocol.toPrettyJson());
  }
}

class SettingsNotifier extends StateNotifier<AppSettings> {
  final SharedPreferences _prefs;

  SettingsNotifier(this._prefs)
      : super(AppSettings(
          lastParticipantId: _prefs.getInt('participant_id') ?? 1,
          apiModuleEnabled: _prefs.getBool('api_module_enabled') ?? true,
          liveHarEnabled: _prefs.getBool('live_har_enabled') ?? true,
          privacyAccepted: _prefs.getBool('privacy_accepted') ?? false,
          seenModeHints: {
            'A': _prefs.getBool('seen_mode_hint_A') ?? false,
            'B': _prefs.getBool('seen_mode_hint_B') ?? false,
            'C': _prefs.getBool('seen_mode_hint_C') ?? false,
          },
          scripts: _loadScripts(_prefs),
        ));

  static List<RecordingScript> _loadScripts(SharedPreferences prefs) {
    final raw = prefs.getString('guided_scripts');
    if (raw == null || raw.isEmpty) {
      return RecordingScript.defaultPresets();
    }
    try {
      final decoded = RecordingScript.decodeList(raw);
      return decoded.isNotEmpty ? decoded : RecordingScript.defaultPresets();
    } catch (_) {
      return RecordingScript.defaultPresets();
    }
  }

  Future<void> setParticipantId(int id) async {
    await _prefs.setInt('participant_id', id);
    state = state.copyWith(lastParticipantId: id);
  }

  Future<void> setApiModuleEnabled(bool enabled) async {
    await _prefs.setBool('api_module_enabled', enabled);
    state = state.copyWith(apiModuleEnabled: enabled);
  }

  Future<void> setLiveHarEnabled(bool enabled) async {
    await _prefs.setBool('live_har_enabled', enabled);
    state = state.copyWith(liveHarEnabled: enabled);
  }

  Future<void> setPrivacyAccepted() async {
    await _prefs.setBool('privacy_accepted', true);
    state = state.copyWith(privacyAccepted: true);
  }

  Future<void> markModeHintSeen(String modeCode) async {
    await _prefs.setBool('seen_mode_hint_$modeCode', true);
    final updated = Map<String, bool>.from(state.seenModeHints);
    updated[modeCode] = true;
    state = state.copyWith(seenModeHints: updated);
  }

  Future<void> saveScripts(List<RecordingScript> scripts) async {
    await _prefs.setString('guided_scripts', RecordingScript.encodeList(scripts));
    state = state.copyWith(scripts: scripts);
  }
}

class AppSettings {
  final int lastParticipantId;
  final bool apiModuleEnabled;
  final bool liveHarEnabled;
  final bool privacyAccepted;
  final Map<String, bool> seenModeHints;
  final List<RecordingScript> scripts;

  const AppSettings({
    required this.lastParticipantId,
    required this.apiModuleEnabled,
    required this.liveHarEnabled,
    required this.privacyAccepted,
    required this.seenModeHints,
    required this.scripts,
  });

  AppSettings copyWith({
    int? lastParticipantId,
    bool? apiModuleEnabled,
    bool? liveHarEnabled,
    bool? privacyAccepted,
    Map<String, bool>? seenModeHints,
    List<RecordingScript>? scripts,
  }) {
    return AppSettings(
      lastParticipantId: lastParticipantId ?? this.lastParticipantId,
      apiModuleEnabled: apiModuleEnabled ?? this.apiModuleEnabled,
      liveHarEnabled: liveHarEnabled ?? this.liveHarEnabled,
      privacyAccepted: privacyAccepted ?? this.privacyAccepted,
      seenModeHints: seenModeHints ?? this.seenModeHints,
      scripts: scripts ?? this.scripts,
    );
  }
}

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, AppSettings>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  return SettingsNotifier(prefs);
});
