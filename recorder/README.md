# BeatRecorder (v1.1)

Offline Android sensor-data collection app (Flutter UI + native Kotlin foreground service) that exports **SHL-format** recordings on a regular 100 Hz grid.

## Architecture
- **Native Kotlin Engine** (`android/app/src/main/kotlin/com/beatrecorder/app/`):
  - `RecorderService.kt`: Android foreground service (`FOREGROUND_SERVICE_LOCATION`, `PARTIAL_WAKE_LOCK`) recording `TYPE_ACCELEROMETER` & `TYPE_GYROSCOPE` (100 Hz target, `10_000 us`), plus magnetometer, rotation vector, gravity, linear acceleration, and pressure if available.
  - Single clock offset captured at session start (`startWallMs` + `startElapsedNs`) so all sensor, GPS, battery, label, and activity-recognition timestamps share one monotonic timeline.
  - Lock-free `ConcurrentLinkedQueue`s drained by a dedicated writer thread (`BeatRecorderWriter`) flushed to `raw/` CSVs.
  - Battery sampling forced at session start and end (plus every 60 s) so `<Position>_Battery.txt` is never empty; safe auto-stop and export if battery reaches `<= 3%`.
  - `FusedLocationProviderClient` (1 s, high accuracy) with `LocationManager.GPS_PROVIDER` fallback.
  - Optional `ActivityRecognitionClient` (`<Position>_API.txt`), toggleable in Setup/Settings (default off for protocol recordings).
- **Flutter UI & Pure Dart Export** (`lib/`):
  - `lib/domain/`: SHL + extension label tables, `HandCondition` & context tags, `RecordingProtocol` & `ProtocolProgressCalculator`, `LabelTimeline`, `SessionEditList` (non-destructive trim & relabel), and guided circuit `RecordingScript` presets.
  - `lib/export/`: `Resampler` (100 Hz linear interpolation, `> 200 ms` gap flagging), `UsableDataAnalyzer` (50 Hz / 128-sample / stride-64 usable-window rule), `ShlWriter`, and `SessionExporter`.
  - `lib/ui/`: `SetupScreen`, `ProtocolScreen`, `RecordingScreen`, `ReportScreen`, `EditorScreen`, `SessionsScreen`, `SettingsScreen`.

## New in v1.1

### Condition & Context Tags
- **Handling Condition** (`How is the phone being handled?`): mandatory for `Hand` and optional for `Bag`, `Hips`, `Torso`:
  1. `held_stable` — Held stable
  2. `natural_hand_shaking` — Natural hand shaking
  3. `changing_orientation` — Changing phone orientation
  4. `wrist_movement` — Wrist movement
  5. `normal_arm_swing` — Normal arm swing (for walking)
  6. `reading_typing_swiping` — Reading, typing or swiping
  7. `other` — Other (with short note)
- **Context tags:** `environment` (`indoor` / `outdoor`), `posture` (`standing` / `sitting`), `hand` (`left`, `right`, `both`, `not_applicable`), and required `purpose` (`training` / `final_test`).
- Condition changes in **Mode C** are logged with timestamps into `raw/labels_events.csv` (8 columns).
- **Label meanings** are displayed on screen for Still (*"Still means the body is not moving, even if the phone shakes or turns."*) and Walking (*"Walking means the person is taking steps."*).

### Protocol Checklist Screen
- Loaded from `protocol.json` in app documents storage (seeded with the default 8-item Hand/Hips protocol on first launch so the team can edit it without rebuilding).
- Tracks **150 s of usable data** per item and environment (`Done`, `Partly done`, `Missing`), per participant and team-wide, filterable by `Training` vs `Final test`.
- Defaults to **Mode A**, `10 s` countdown / `5 s` tail trim for `Hand`, `15 s` / `10 s` for pocket/bag, optional **Auto-stop after N usable seconds** (`150 s`), and **Record Next Condition** to launch the next unfinished target directly.

### Usable-Data Rule
After export, the 100 Hz motion timeline is reduced to **50 Hz** (every 2nd sample) and sliced into windows of **128 samples (2.56 s)** starting every **64 samples (1.28 s)**. A window is usable if all 128 samples belong to the same training class (`still`, `walking`, or `vehicle`), none are null (`0`), and none lie inside a `> 200 ms` gap. Each usable window contributes **1.28 s** of usable data.

### Non-Destructive Trim & Relabel Editor
Reachable from the Quality Report and Sessions List:
- Plots the motion magnitude line and labelled segments.
- Lets you trim start/end, set any range to Null (`0`), and change segment labels or handling conditions with live usable-seconds feedback.
- Stores edits in `edits.json` (and `session.json`) without altering `raw/*.csv`, supports **Revert**, and re-exports all SHL files on save.

### New `session.json` Fields
In addition to all v1.0 fields, v1.1 writes:
- `environment`, `posture`, `hand`, `handCondition`, `handConditionNote`, `purpose`, `protocolItemId`, `autoStopUsableSec`
- `usableWindowsPerClass`, `usableSecondsPerClass`, `totalUsableSeconds`, `usableSharePct`
- `labelChangesCount`, `labelChangesPerMin`, `shortestSegmentSec`, `longestSegmentSec`
- `gpsQuality` (`coveragePct`, `medianAccuracyM`, `fixCount`, `rating`: `good` | `poor` | `none`)
- `batterySampleCount`, `activitySampleCount`, `apiModuleStatus`, `batteryCriticalStop`, `edits`

## Setup & Build
Prerequisites: Flutter SDK (stable, >= 3.3.0), Android SDK (compileSdk 36, minSdk 26), Java 17+.

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

## Copying Data Off the Phone
```bash
adb pull /sdcard/Android/data/com.beatrecorder.app/files/Recordings ./Recordings
```
Or use **Share ZIP** directly from the Quality Report or Sessions List screen.

## Folder Layout
```
Recordings/User10/071226_1530_Hips/
  00inf.txt
  Label.txt             (8 columns, unchanged)
  Hips_Motion.txt       (23 columns @ 100 Hz, unchanged)
  Hips_Location.txt     (7 columns, unchanged)
  Hips_Battery.txt      (5 columns, unchanged)
  Hips_API.txt          (11 columns, if enabled)
  Hips_Speed.txt        (4 columns)
  session.json
  edits.json            (present if edited)
  raw/
    accel.csv, gyro.csv, mag.csv, rot.csv, gravity.csv,
    linear_acc.csv, pressure.csv, gps.csv, battery.csv,
    labels_events.csv, activity.csv, meta.json
```

## Validating Recordings
Requires Python 3 with `numpy` and `pandas`:
```bash
python3 tools/validate_recording.py ./Recordings
```

## Out of Scope / Future Work
New activity classes, changes to the SHL export format, cloud upload, iOS support, user accounts, remote labelling, and live on-device model inference.
