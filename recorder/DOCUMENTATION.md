# BeatRecorder — Complete Technical & Feature Guide

**BeatRecorder** is an offline Android sensor-data collection app built with a **Flutter UI** and a **native Kotlin recording engine**. It records high-rate motion sensors, GPS fixes, battery telemetry, and activity labels, and exports **Sussex-Huawei Locomotion (SHL)–compatible** datasets on an exact **100 Hz** grid for human activity recognition (HAR) training and evaluation (still / walk / vehicle, plus two-wheeler and auto-rickshaw extensions).

---

## 1. Architecture Overview

```text
┌───────────────────────────────────────────────────────────────────────────┐
│ Flutter UI (Portrait, High-Contrast Dark Theme, Riverpod State)           │
│  SetupScreen ─► RecordingScreen (Modes A/B/C) ─► ReportScreen / Sessions  │
└───────────────┬─────────────────────────────────────────▲─────────────────┘
                │ MethodChannel                           │ EventChannel
                │ ("com.beatrecorder.app/commands")       │ ("com.beatrecorder.app/status")
                ▼                                         │ (1 Hz telemetry)
┌───────────────────────────────────────────────────────────────────────────┐
│ Native Android Kotlin Engine                                              │
│  MainActivity.kt ──► RecorderService.kt (Foreground Service, WakeLock)    │
│    ├─ SensorManager (10,000 µs / 100 Hz target, maxReportLatencyUs = 0)   │
│    ├─ FusedLocationProviderClient (1 Hz) + LocationManager GPS fallback   │
│    ├─ ActivityRecognitionClient (5 s, optional via Receiver)              │
│    ├─ BatteryManager sampler (60 s)                                       │
│    └─ Lock-free ConcurrentLinkedQueues ─► BeatRecorderWriter Thread       │
└───────────────────────────────────────────┬───────────────────────────────┘
                                            ▼
                     <ExternalFilesDir>/Recordings/User<N>/<ddmmyy>_<HHMM>_<Pos>/raw/*.csv
                                            │
                                            ▼ (On Stop or Crash Recovery)
┌───────────────────────────────────────────────────────────────────────────┐
│ Pure Dart Export Engine (lib/export/ & lib/domain/)                       │
│  Resampler (100 Hz linear interp + >200 ms gap detection)                 │
│  + LabelTimeline (countdown, tail trim, 10 s undo, gap-to-null)           │
│  + ShlWriter ─► Motion.txt, Label.txt, Location.txt, Battery.txt,         │
│                 Speed.txt, API.txt, 00inf.txt, session.json (+ ZIP)       │
└───────────────────────────────────────────────────────────────────────────┘
```

### Core Design Principles
- **Single Monotonic Clock Offset:** Captured once at session start (`startWallMs = System.currentTimeMillis()`, `startElapsedNs = SystemClock.elapsedRealtimeNanos()`). Every sensor event, GPS fix, label tap, battery reading, and activity update is converted via `epoch_ms = startWallMs + (event_ns - startElapsedNs) / 1e6`, preventing wall-clock drift or cross-stream desynchronization.
- **Zero File I/O on Sensor Threads:** Sensor callbacks only push CSV strings into `ConcurrentLinkedQueue`s; a dedicated background thread (`BeatRecorderWriter`) drains and flushes buffers to disk continuously.
- **100% Offline & Privacy-First:** No `INTERNET` permission, no accounts, no analytics, no Firebase, and only numeric participant IDs (`User<N>`).
- **Pure Dart Resampling & Labelling:** Kept independent of Flutter/Android UI so the 100 Hz grid math, timeline rules, and SHL writers are unit-tested directly.

---

## 2. File-by-File Reference

### Root Configuration & Documentation

| File | Purpose |
|---|---|
| `pubspec.yaml` | Defines the Flutter package (`beat_recorder`), Dart SDK constraint (`>=3.3.0 <4.0.0`), and pinned dependencies: `flutter_riverpod`, `permission_handler`, `device_info_plus`, `path_provider`, `share_plus`, `archive`, `flutter_tts`, `shared_preferences`, `intl`, `path`, and `flutter_lints`. |
| `analysis_options.yaml` | Enables `flutter_lints` plus `prefer_const_constructors`, `prefer_const_literals_to_create_immutables`, and `avoid_print`. |
| `README.md` | Quick-start instructions for building the APK, pulling recordings via `adb`, folder layout, running `tools/validate_recording.py`, and v1 scope limits. |
| `recorder_app_prompt.md` | Original product and engineering specification for BeatRecorder. |
| `DOCUMENTATION.md` | This comprehensive architecture, file, and feature reference. |

---

### Android Build & Manifest (`android/`)

| File | Purpose |
|---|---|
| `android/settings.gradle` | Configures Flutter's Gradle plugin loader (`dev.flutter.flutter-plugin-loader`) and pins Android Gradle Plugin (`com.android.application` `9.1.1`) and Kotlin (`org.jetbrains.kotlin.android` `2.2.20`). |
| `android/gradle/wrapper/gradle-wrapper.properties` | Pins the Gradle distribution (`gradle-9.5.0-all.zip`). |
| `android/build.gradle` | Root Gradle repositories (`google()`, `mavenCentral()`) and shared `buildDir` configuration. |
| `android/gradle.properties` | JVM heap settings (`-Xmx4G`) and AndroidX flags (`android.useAndroidX=true`). |
| `android/app/build.gradle` | App-level Android config: `applicationId "com.beatrecorder.app"`, `compileSdk 36`, `minSdk 26`, `targetSdk 35`, Java/Kotlin 17, and dependencies on `play-services-location:21.3.0` and `androidx.core:core-ktx:1.13.1`. |
| `android/app/src/main/AndroidManifest.xml` | Declares offline-only permissions (`ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_LOCATION`, `POST_NOTIFICATIONS`, `WAKE_LOCK`, `VIBRATE`, `HIGH_SAMPLING_RATE_SENSORS`, `ACTIVITY_RECOGNITION`, `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`), locks `MainActivity` to `portrait`, and registers `RecorderService` (`foregroundServiceType="location"`) and `ActivityRecognitionReceiver`. |
| `android/app/src/main/res/values/styles.xml` | Defines dark launch and normal window themes (`@android:color/black`) to avoid bright white flashes outdoors. |

---

### Native Kotlin Engine (`android/app/src/main/kotlin/com/beatrecorder/app/`)

| File | Key Classes / Components | Purpose |
|---|---|---|
| `MainActivity.kt` | `MainActivity` | Sets up `MethodChannel("com.beatrecorder.app/commands")` and `EventChannel("com.beatrecorder.app/status")`. Implements environment checks (`checkEnvironment`: accel/gyro presence, battery exemption, GPS status, Play Services, free storage, manufacturer/model/SDK), `startRecording` / `stopRecording`, `logLabelEvent`, `getActiveSessionState`, `runRestCalibration` (20 s accel & gyro per-axis mean/std), `vibrateCue`, and Android settings deep-links (battery, location, app details). |
| `RecorderService.kt` | `RecorderService` | Foreground service (`FOREGROUND_SERVICE_LOCATION`) holding a `PARTIAL_WAKE_LOCK` and displaying a persistent notification (`"Recording, tap to open"`) with a **Stop** action button (`ACTION_STOP`). Registers 7 hardware sensor types at `10_000 µs` (`TYPE_ACCELEROMETER`, `TYPE_GYROSCOPE`, `TYPE_MAGNETIC_FIELD`, `TYPE_ROTATION_VECTOR`, `TYPE_GRAVITY`, `TYPE_LINEAR_ACCELERATION`, `TYPE_PRESSURE`), records 1 Hz GPS via `FusedLocationProviderClient` with `LocationManager.GPS_PROVIDER` fallback, samples battery every 60 s, optionally requests 5 s Activity Recognition updates, drains 11 `ConcurrentLinkedQueue`s in `BeatRecorderWriter` into `raw/*.csv`, updates `raw/meta.json` (`sessionCompleted`), and emits 1 Hz live status & warnings to Flutter. |
| `ActivityRecognitionReceiver.kt` | `ActivityRecognitionReceiver` | `BroadcastReceiver` that extracts `ActivityRecognitionResult` from Google Play Services broadcasts, maps all 8 `DetectedActivity` types (`STILL`, `ON_FOOT`, `WALKING`, `RUNNING`, `ON_BICYCLE`, `IN_VEHICLE`, `TILTING`, `UNKNOWN`) into an integer confidence array, and forwards them to `RecorderService.onActivityRecognitionUpdate`. |

---

### App Entry, State, Strings & Native Bridge (`lib/`)

| File | Key Symbols | Purpose |
|---|---|---|
| `lib/main.dart` | `main()`, `BeatRecorderApp` | Locks app orientation to `DeviceOrientation.portraitUp`, initializes `SharedPreferences`, wraps the app in Riverpod `ProviderScope`, applies a high-contrast `ThemeData.dark(useMaterial3: true)` (`Colors.black` scaffold, `Colors.tealAccent` primary, `Colors.amberAccent` secondary, `CardThemeData`), and launches `SetupScreen`. |
| `lib/l10n/strings.dart` | `AppStrings` | Centralizes all user-facing strings (titles, privacy notice, mode descriptions, consent text, dialogs, buttons) in one file for straightforward localization. |
| `lib/providers/app_providers.dart` | `sharedPreferencesProvider`, `recordingStatusProvider`, `SettingsNotifier`, `AppSettings`, `settingsProvider` | Manages persistent settings (`participant_id`, `api_module_enabled`, `privacy_accepted`, and custom/preset Mode B `guided_scripts` JSON) and exposes the live `StreamProvider<RecordingStatus>` from `RecorderChannel`. |
| `lib/services/recorder_channel.dart` | `EnvironmentStatus`, `RecorderChannel` | Typed Dart wrapper around `MethodChannel` and `EventChannel`. Creates the session directory `<Recordings>/User<N>/<ddmmyy>_<HHMM>_<Position>/raw/`, writes initial `raw/meta.json`, starts/stops `RecorderService`, logs label events, invokes `runRestCalibration`, triggers native vibration cues, and opens Android settings screens. |

---

### Pure Dart Domain Models & Timeline (`lib/domain/`)

| File | Key Symbols | Purpose |
|---|---|---|
| `lib/domain/labels.dart` | `PhonePosition`, `RecordingMode`, `RoadType`, `ActivityLabel` | Defines the 4 phone positions (`Hand`, `Bag`, `Hips`, `Torso`) with UI hints; modes `A`, `B`, `C`; road codes (`1` City, `2` Motorway, `3` Countryside, `4` Dirt Road, `0` Unknown); and the full SHL + custom activity table (`validCoarseCodes`, `validFineCodes`, `allActivities`). |
| `lib/domain/session_models.dart` | `RestCalibration`, `SessionConfig`, `RecordingStatus`, `QualityReport`, `SessionSummary` | Immutable data models for session configuration, 20 s rest calibration statistics (`accelMean/Std`, `gyroMean/Std`), 1 Hz live service telemetry, post-export quality metrics, and session history list entries. |
| `lib/domain/script_models.dart` | `ScriptSegment`, `RecordingScript` | Models guided circuits for Mode B (`id`, `name`, `segments`, `gapSec = 5`), JSON serialization (`encodeList`/`decodeList`), and 3 editable default presets: *"Walking and standing circuit"*, *"Full circuit"*, and *"Custom"*. |
| `lib/domain/label_timeline.dart` | `LabelEvent`, `ResolvedLabel`, `LabelTimeline` | Builds a resolved timeline from raw `labels_events.csv` rows. Handles `'label'`, `'traffic'`, `'stop'`, and `'undo'` (reverting the previous label change if triggered within `10,000 ms`), applies Mode A `countdownMs` and `tailTrimMs` trimming to `(0, 0)`, and overrides any grid timestamp marked `isGap` to `(0, 0)`. |

---

### Pure Dart Resampling & SHL Export (`lib/export/`)

| File | Key Symbols | Purpose |
|---|---|---|
| `lib/export/resampler.dart` | `RawSample`, `MotionRow`, `ResampleResult`, `Resampler` | Converts nanosecond timestamps to floating-point epoch ms, finds the common accel+gyro range rounded inward to 10 ms boundaries (`gridStartMs`..`gridEndMs`), linearly interpolates all channels onto an exact **10 ms (100 Hz)** grid, computes low-pass gravity (`alpha = 0.9`) and `acc - gravity` linear acceleration when hardware virtual sensors are missing, flags `> 200 ms` intervals in accel or gyro as gaps (`isGap = true`), ensures zero `NaN`/`Infinity` values, and computes median and worst sample intervals. |
| `lib/export/shl_writer.dart` | `GpsFixRow`, `BatteryRow`, `ApiActivityRow`, `ShlWriter` | Formats each output line strictly according to SHL specifications (space-separated, no header, `.` decimal, `\n` line endings): 23-column Motion (3 decimals for accel/gravity/linearAcc, 4 for gyro, 1 for mag, 3 for rotation, 2 for pressure), 8-column Label, 7-column Location (7 decimals for lat/lon, 1 for accuracy/altitude), 5-column Battery, 4-column Speed, 11-column API, and 6-line `00inf.txt`. |
| `lib/export/exporter.dart` | `SessionExporter` | Orchestrates end-to-end export (`exportSession` with progress callbacks) from `raw/` CSVs to SHL text files + `session.json`, computes GPS coverage (%) and median accuracy, packages sessions into `.zip` archives (`zipSession`), lists all sessions (`listSessions`), and detects incomplete recordings (`findUnfinishedSessions`) for crash recovery. |

---

### Flutter UI Screens (`lib/ui/`)

| File | Key Widgets | Purpose |
|---|---|---|
| `lib/ui/setup_screen.dart` | `SetupScreen` | Entry screen handling first-launch privacy notice, crash recovery dialog, numeric Participant ID (remembered), Phone Position selector, Mode A/B/C configuration, optional session metadata (road type, notes, age group, height range, shoe type), live Device Readiness checklist with tap-to-fix buttons, 20 s Rest Calibration modal, and required consent checkbox. |
| `lib/ui/recording_screen.dart` | `RecordingScreen` | Active recording interface displaying current label, total and segment timers, live accel/gyro Hz, GPS fix status & accuracy, battery %, free storage, and active warning banners. Implements Mode A countdown/tail-trim view, Mode B TTS (`"In five seconds: ..."`) + vibration state machine, Mode C ≥ 64 dp activity grid + Heavy Traffic toggle + Transition (0) + 10 s Undo, and tap/long-press Stop (also reacting if stopped from the Android notification). |
| `lib/ui/report_screen.dart` | `ReportScreen` | Runs `SessionExporter.exportSession` with a linear progress indicator, then displays the Quality Report (duration, row count, accel/gyro median & worst intervals, gaps > 200 ms, GPS coverage & median accuracy, seconds per label, warnings) with **Share ZIP**, **Folder Path** (view & copy), **Delete Session**, and **Record Another** actions. |
| `lib/ui/sessions_screen.dart` | `SessionsScreen` | Lists all `Recordings/User*/*` sessions sorted newest-first with participant, position, date, duration, size, and export status, allowing users to re-export/view report, share ZIP, or delete sessions. |
| `lib/ui/settings_screen.dart` | `SettingsScreen` | Lets users toggle the optional Google Play Services Activity Recognition module (`<Position>_API.txt`) and jump to Android Battery Optimisation or App Permission settings. |
| `lib/ui/script_editor_dialog.dart` | `ScriptEditorDialog` | Modal dialog to rename a Mode B guided script and add, edit, or delete `(activity, durationSec)` segments. |

---

### Tests & Validation (`test/`, `tools/`)

| File | Purpose |
|---|---|
| `test/resampler_test.dart` | Unit tests verifying 3 Hz sine reconstruction from jittered 30–70 Hz samples onto an exact 100 Hz grid, plus `300 ms` gap flagging and exact row counts. |
| `test/label_timeline_test.dart` | Unit tests verifying Mode A countdown/tail-trim, gap-to-null override, and Mode C undo (reverted within 10 s, ignored after 10 s). |
| `test/shl_writer_test.dart` | Unit tests verifying exact column counts, decimal formatting, and spacing for Motion (23 cols), Label (8 cols), Location (7 cols), Battery (5 cols), API (11 cols), and `00inf.txt` (6 lines). |
| `tools/validate_recording.py` | Standalone Python 3 (`numpy` + `pandas`) validator for a single session folder or a `Recordings/` root. Verifies required files, column counts, row/timestamp alignment between Motion and Label, exact 10 ms steps, finite values, low-variance gravity magnitude (`9.0–10.6 m/s²`), valid coarse/fine label codes, non-decreasing GPS timestamps, positive GPS accuracy, valid lat/lon bounds, and prints a summary + `PASS`/`FAIL`. |

---

## 3. All Features in Detail

### A. Pre-Recording Setup & Calibration
- **Participant ID & Folder Structure:** Numeric ID saved as `User<N>` and remembered across launches. Sessions are stored in `getExternalFilesDir(null)/Recordings/User<N>/<ddmmyy>_<HHMM>_<Position>/` so they are accessible via USB/MTP or `adb pull`.
- **Phone Positions:** `Hand`, `Bag`, `Hips`, `Torso` — each with an explanatory hint; the chosen name prefixes output files (`Hips_Motion.txt`, etc.).
- **Readiness Checklist:** Checks accelerometer & gyroscope hardware (mandatory to start), location permission, notification permission (Android 13+), battery optimization exemption, GPS enabled (warns if off, allows motion-only recording), and free storage (warns below 500 MB).
- **20 s Rest Calibration:** Measures 20 seconds of stationary accelerometer and gyroscope samples and stores per-axis mean and standard deviation in `session.json` under `restCalibration` for per-device normalization.
- **Consent & Optional Metadata:** Required participant consent checkbox plus optional chips (road type, age group, height range, shoe type) and free-text notes stored only in `session.json`.

### B. Three Labelling Modes
1. **Mode A — Continuous Single Activity (Vehicle/Ride Default):**
   - Pick an activity and configurable **countdown** (default `15 s`) and **tail trim** (default `10 s`).
   - Countdown lets the user pocket the phone (`coarse = 0, fine = 0`), then automatically labels the chosen activity until stop, trimming the final tail period back to `0` during export.
2. **Mode B — Guided Circuit (Hands-Free Pocket Mode):**
   - Runs a JSON script of `(activity, duration)` segments with automatic `5 s` null (`0`) transition gaps between segments.
   - Ships with 3 editable presets (*Walking and standing circuit*, *Full circuit*, *Custom*).
   - Uses `flutter_tts` to announce `"In five seconds: <activity>"` and `"Start: <activity>"`, paired with native Android vibration cues.
3. **Mode C — Manual Labelling:**
   - Large touch targets (≥ 64 dp height) for all 13 fine activities, a **Transition (0)** button, a **Heavy Traffic** toggle (`traffic = 1` vs `0`), and an **Undo** button active for 10 seconds after any label change. Every button triggers haptic feedback and logs a timestamped event to `raw/labels_events.csv`.

### C. Background Recording & Safety Guardrails
- **Screen-Off Persistence:** Foreground service (`FOREGROUND_SERVICE_LOCATION`) + `PARTIAL_WAKE_LOCK` + persistent notification with a **Stop** button.
- **Live Telemetry & Warnings:** Displays live accel/gyro Hz, GPS fix status/accuracy, battery %, and free MB. Raises warnings if:
  - Accel or gyro rate drops below `90 Hz` for `> 10 s` (with shortcut to Battery Settings),
  - No GPS fix is received for `> 60 s`,
  - Battery drops below `15%`,
  - Free storage drops below `200 MB`.
- **Crash Recovery:** On startup, scans `Recordings/` for any folder containing `raw/meta.json` with `sessionCompleted != true` and `raw/accel.csv`, offering **Recover & Export** or **Discard**.

### D. Label Codes (`Label.txt`)

| Coarse | Meaning | Fine | Meaning |
|---:|---|---:|---|
| `0` | Null / Transition | `0` | Null |
| `1` | Still | `1` / `2` | Still;Stand;Outside / Inside |
| `1` | Still | `3` / `4` | Still;Sit;Outside / Inside |
| `2` | Walking | `5` / `6` | Walking;Outside / Inside |
| `5` | Car | `9` / `10` | Car;Driver / Car;Passenger |
| `6` | Bus | `11` / `12` | Bus;Stand / Bus;Sit |
| `9` | Two-wheeler | `20` / `21` | Two-wheeler;Rider / Pillion |
| `10` | Auto-rickshaw | `22` | Auto-rickshaw;Sit |

Additional `Label.txt` columns: `road` (`1` city, `2` motorway, `3` countryside, `4` dirt road, `0` unknown), `traffic` (`1` heavy, `0` normal), `tunnels` (`0`), `social` (`0`), `food` (`4`).

### E. Output Files per Session

```text
Recordings/User10/071226_1530_Hips/
  00inf.txt            # 6 lines: UserID, firstMs, lastMs, readable start, lengthMs, recordId
  Label.txt            # 8 cols @ 100 Hz: time coarse fine road traffic 0 0 4
  Hips_Motion.txt      # 23 cols @ 100 Hz: time, acc(3), gyro(3), mag(3), rot(4), grav(3), linAcc(3), press(1), 0, 0
  Hips_Location.txt    # 7 cols (real GPS fixes): time_ms 0 0 acc lat lon alt
  Hips_Battery.txt     # 5 cols (60 s): time_ms 0 0 percent temp_c
  Hips_Speed.txt       # 4 cols (extra): time_ms speed_mps speed_acc_mps bearing_deg
  Hips_API.txt         # 11 cols (optional): time_ms 0 0 still on_foot walking running bicycle vehicle tilting unknown
  session.json         # Full metadata, device info, sensor hardware specs, intervals, gaps, calibration, warnings
  raw/                 # Untouched CSVs (accel, gyro, mag, rot, gravity, linear_acc, pressure, gps, battery, labels_events, activity, meta.json)
```

---

## 4. Build, Test & Validation Commands

```bash
# Static analysis & unit tests
flutter analyze
flutter test

# Build release APK
flutter build apk --release

# Install on connected Android phone
adb install build/app/outputs/flutter-apk/app-release.apk

# Pull recorded sessions from phone
adb pull /sdcard/Android/data/com.beatrecorder.app/files/Recordings ./Recordings

# Validate exported SHL files (requires Python 3, numpy, pandas)
python3 tools/validate_recording.py ./Recordings
```
