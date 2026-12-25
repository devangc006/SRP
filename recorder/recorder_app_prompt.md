# Prompt: build "BeatRecorder", an Android sensor-data collection app (Flutter UI + native Kotlin engine)

You are an expert Flutter and Android engineer. Build the complete app described below. Work in milestones, check library APIs against their current documentation instead of guessing, and finish each milestone with passing tests before starting the next. Ask me at most five clarifying questions, and only if something below is genuinely ambiguous. Otherwise state your assumption in one line and continue.

---

## 1. Context and goal

Our team is building a police beat-verification system. One component is an on-phone model that classifies motion as **still / walk / vehicle** from accelerometer, gyroscope and GPS. The model is trained on the public Sussex-Huawei Locomotion (SHL) dataset and is evaluated by Python scripts that read **SHL-format files**. We now need an Android app that **records our own labelled data** (several people, several phone models, Kerala roads, including two-wheelers) and exports it in exactly that format, so the scripts can read it without conversion.

Primary users: team members and volunteers recording walking, standing, sitting, car, bus, two-wheeler and auto-rickshaw trips, usually with the phone in a pocket, bag, hand or chest pocket.

Success means: a 10-minute recording exports to a folder that passes the Python validator in section 10 and loads with our existing pipeline without errors.

---

## 2. Hard requirements (summary)

1. Record **accelerometer (including gravity) and gyroscope** with the highest reliable timing, target **100 Hz**, using sensor-event timestamps (not Dart arrival time).
2. Record **GPS fixes** (about 1 Hz) with accuracy, latitude, longitude, altitude and speed.
3. Keep recording with the **screen off** and the app in the background, for at least 60 minutes (foreground service + wake lock).
4. Let the user **label activities** while recording (three modes, section 4).
5. On stop, export **SHL-format files on a regular 100 Hz grid** (section 6), plus raw logs and a `session.json`.
6. Work **fully offline**. No accounts, no analytics, no Firebase, no network calls.
7. Survive crashes: raw data is written to disk continuously, and an unfinished session can be recovered and exported.
8. Collect **no personal data** beyond a numeric participant ID.

---

## 3. Tech stack and architecture

- **Android only** (minSdk 26, targetSdk 34 or newer). Flutter stable, null-safe Dart. Portrait only.
- **Recording engine in native Kotlin**, as an Android **foreground service** (not a Dart isolate):
  - `SensorManager.registerListener(listener, sensor, 10_000 /*us*/, 0 /*maxReportLatencyUs*/)` for `TYPE_ACCELEROMETER`, `TYPE_GYROSCOPE`; also `TYPE_MAGNETIC_FIELD`, `TYPE_ROTATION_VECTOR`, `TYPE_GRAVITY`, `TYPE_LINEAR_ACCELERATION`, `TYPE_PRESSURE` if present.
  - Use `event.timestamp` (monotonic `elapsedRealtimeNanos`) and map to epoch milliseconds with one offset captured at start: `epoch_ms = start_wall_ms + (event_ns - start_elapsed_ns) / 1e6`.
  - `FusedLocationProviderClient` at 1 s interval, high accuracy; fall back to `LocationManager` if Play Services are missing. Use `Location.elapsedRealtimeNanos` with the same offset.
  - Writer thread with in-memory queues and buffered file output, flushed at least every 2 seconds. Never write files from the sensor callback thread.
  - Foreground notification ("Recording, tap to open"), foreground service type `location`, partial wake lock.
- **Flutter UI** talks to the service through a `MethodChannel` (commands) and an `EventChannel` (status once per second). The UI must stay responsive and cheap on battery.
- Suggested packages (verify current versions and pin them): `permission_handler`, `device_info_plus`, `path_provider`, `share_plus`, `archive`, `flutter_tts`, `vibration` or `HapticFeedback`, `shared_preferences`, and one state-management package (Riverpod or Provider).
- Code structure: `lib/ui/...`, `lib/domain/...` (label timeline, session model, scripts), `lib/export/...` (resampler, SHL writers, zip), `android/.../RecorderService.kt`, plus unit tests. Keep the resampler and label-timeline logic pure Dart so they can be unit-tested.
- Fallback: if you believe a plugin-only approach is more reliable than a native service, explain why in one paragraph before choosing it.

---

## 4. Screens and flows

### 4.1 Setup screen
- **Participant ID**: number, saved as folder `User<N>` (for example 10 gives `User10`). Remember the last value.
- **Phone position** (required): `Hand`, `Bag`, `Hips` (trouser front pocket), `Torso` (chest pocket or strap). Show a one-line hint for each. These exact words become file name prefixes.
- **Recording mode**: A, B or C (below).
- Optional notes field, and optional chips: age group, height range, shoe type, road type (city, highway, rural). These go only in `session.json`.
- **Consent checkbox**, required: "The participant knows this phone records motion and location and agreed to take part."
- Checklist with status icons: location permission, notification permission, battery-optimisation exemption, free storage (warn below 500 MB), GPS enabled.
- **Optional 20 s rest calibration**: ask the user to lay the phone still on a table, then compute per-axis mean and standard deviation of accelerometer and gyroscope (noise floor and gyro bias) and save them in `session.json` under `rest_calibration`. Used later for per-phone normalisation.

### 4.2 Recording modes
- **Mode A, continuous single activity (default for vehicles).**
  Choose the activity (and inside/outside or driver/passenger/sit/stand). Press Start: a **countdown of 15 s** (configurable) lets the person pocket the phone. Labelling begins when the countdown ends. Recording stops from the notification or the app. The **last 10 s** (configurable) are labelled null (0) to cover pulling the phone out. Everything before and after is labelled 0.
- **Mode B, guided circuit (phone in pocket, hands free).**
  A script is a list of segments (activity, duration). The app speaks each upcoming activity with text-to-speech ("In five seconds: walk outside"), vibrates, and switches the label at the cue. Include a 5 s null (0) gap between segments. Ship three editable presets: "Walking and standing circuit", "Full circuit" (still sit inside 60 s, walk outside 120 s, stand outside 30 s, walk inside 60 s, still sit inside 30 s), and "Custom". Scripts are JSON stored in app storage.
- **Mode C, manual labelling.**
  Large buttons (min 64 dp) for each activity, a toggle for **heavy traffic**, a **Transition (0)** button that sets the null label, and an **Undo last change** button (valid for 10 s). Show the current label, segment timer and total timer. Every tap writes an event with a timestamp.

### 4.3 Recording screen (all modes)
- Big status: current label, elapsed time, **live sensor rate in Hz** (accelerometer and gyroscope), **GPS fix state and accuracy**, battery level, free storage.
- Warnings: sensor rate below 90 Hz for more than 10 s, no GPS fix for more than 60 s, battery below 15%, storage below 200 MB.
- Stop requires a **long press** or confirmation dialog.
- Screen may turn off. The notification has a Stop action.

### 4.4 After recording
- Export runs in the background with a progress bar. Then show a **quality report**: duration, median and worst sensor interval, number of gaps above 200 ms, GPS coverage (% of time with a fix) and median accuracy, seconds per label, and any warnings.
- Buttons: **Share zip**, **Open folder path** (show the full path), **Delete session** (with confirmation), **Record another**.
- A **Sessions list** screen shows past sessions with date, participant, position, duration and size, and lets the user re-export, share or delete them.
- **Crash recovery**: on launch, if an unfinished session exists, offer "Recover and export" or "Discard".

---

## 5. Label codes

Use exactly these numbers (they match SHL; codes above 8 or 12 are our extensions).

| Coarse | Meaning | Fine | Meaning |
|---|---|---|---|
| 0 | Null / transition | 0 | Null |
| 1 | Still | 1 / 2 | Still;Stand;Outside / Inside |
| | | 3 / 4 | Still;Sit;Outside / Inside |
| 2 | Walking | 5 / 6 | Walking;Outside / Inside |
| 5 | Car | 9 / 10 | Car;Driver / Car;Passenger |
| 6 | Bus | 11 / 12 | Bus;Stand / Bus;Sit |
| 9 | Two-wheeler (ours) | 20 / 21 | Rider / Pillion |
| 10 | Auto-rickshaw (ours) | 22 | Auto;Sit |

Other label columns in `Label.txt`: road (1 city, 2 motorway, 3 countryside, 4 dirt road, 0 unknown; default 1), traffic (1 heavy traffic, else 0), tunnels (0), social (0), food (4 = null).

---

## 6. Output files (exact formats)

Storage location: `<app external files dir>/Recordings/User<N>/<ddmmyy>_<HHMM>_<Position>/` (create with `getExternalFilesDir`, so it is reachable over USB). **One phone = one session folder containing only its own position's files.** Our Python scripts find sessions with the glob `User*/*/Label.txt`, take the user from the parent folder name, and take the position from the file prefix.

```
Recordings/User10/071226_1530_Hips/
  00inf.txt
  Label.txt
  Hips_Motion.txt
  Hips_Location.txt
  Hips_Battery.txt
  Hips_API.txt          (only if the optional activity-recognition module is on)
  Hips_Speed.txt        (extra, not read by the scripts)
  session.json
  raw/ accel.csv gyro.csv mag.csv gps.csv labels_events.csv ...
```

All SHL-format files are plain text, **space-separated, no header, `.` decimal point, `\n` line endings**.

### 6.1 `<Position>_Motion.txt`, 23 columns, regular 100 Hz grid
| Col | Content |
|---|---|
| 1 | time, integer epoch ms, **exactly 10 ms apart on every row** |
| 2-4 | accelerometer x, y, z in m/s², **including gravity** (`TYPE_ACCELEROMETER`) |
| 5-7 | gyroscope x, y, z in rad/s |
| 8-10 | magnetic field x, y, z in µT (0 if unavailable) |
| 11-14 | orientation quaternion w, x, y, z from `TYPE_ROTATION_VECTOR` (0 if unavailable) |
| 15-17 | gravity x, y, z (`TYPE_GRAVITY`, or low-pass estimate) |
| 18-20 | linear acceleration x, y, z (`TYPE_LINEAR_ACCELERATION`, or acc minus gravity) |
| 21 | pressure in hPa (0 if unavailable) |
| 22-23 | 0, 0 |

Example row: `1796117400010 -1.460 3.361 9.047 -0.0118 0.0046 0.0037 17.7 0.0 -37.8 -0.923 -0.191 -0.014 0.333 -1.506 3.374 9.087 0.046 -0.013 -0.040 1008.00 0 0`

Columns 1-7 are mandatory and must be real data. Use 3 decimals for acceleration and 4 for gyroscope.

**Resampling to the grid (export step):**
1. Convert all sensor events to epoch ms with the offset from section 3.
2. Grid start = first timestamp common to accelerometer and gyroscope rounded up to a multiple of 10 ms; end = last common timestamp rounded down.
3. For each grid time, linearly interpolate each channel between the two neighbouring raw samples. Slower sensors (magnetometer, pressure) use linear interpolation or zero-order hold.
4. If the two neighbouring raw samples are more than **200 ms** apart, still write the row but mark it as a gap: its coarse label in `Label.txt` becomes 0, and the gap is counted in `session.json`.
5. Never drop rows, never duplicate timestamps, never emit NaN.

### 6.2 `Label.txt`, 8 columns, one row per Motion row (same row count, same time column)
`time coarse fine road traffic tunnels social food`

Example: `1796117400010 1 4 1 0 0 0 4`

Labels come from the label timeline (section 4) evaluated at each grid time; rows outside labelled segments, inside gaps, or inside countdown and tail-trim periods are coarse 0, fine 0.

### 6.3 `<Position>_Location.txt`, 7 columns, real fixes only (no interpolation)
`time_ms 0 0 accuracy_m latitude longitude altitude_m`

Example: `1796117401951 0 0 30.8 9.9161967 76.2750146 1.3` (latitude and longitude with 7 decimals, accuracy and altitude with 1).

### 6.4 `<Position>_Battery.txt`, 5 columns, once every 60 s
`time_ms 0 0 battery_percent temperature_celsius`

### 6.5 `<Position>_Speed.txt` (extra)
`time_ms speed_mps speed_accuracy_mps bearing_deg` for each GPS fix that has them.

### 6.6 `<Position>_API.txt`, 11 columns (optional module)
Use the Google Play Services `ActivityRecognitionClient` (native Kotlin, permission `ACTIVITY_RECOGNITION`) and write one row per update, with the confidences from `getProbableActivities()`:
`time_ms 0 0 still on_foot walking running on_bicycle in_vehicle tilting unknown` (integers 0-100; 0 for types not reported). Request updates about every 5 s. Make this module switchable in settings, default **on** if Play Services are available.

### 6.7 `00inf.txt` (6 lines)
user id (`User10`), first sample time ms, last sample time ms, start date in readable form, length in ms, record id (the folder name).

### 6.8 `session.json`
App version, participant id, position, mode and script used, start and end epoch ms, device manufacturer/model/Android SDK, **sensor list with vendor, resolution, max range, min delay**, requested and **achieved** median sample interval for accelerometer and gyroscope, number and total length of gaps, GPS fix count and median accuracy, battery at start and end, notes and optional chips, `rest_calibration` (if done), label durations, countdown and tail-trim settings, and any warnings raised.

### 6.9 `raw/`
Untouched logs written during recording and used for recovery and re-export:
`accel.csv` (`t_ns,x,y,z`), `gyro.csv`, `mag.csv`, `rot.csv`, `pressure.csv`, `gps.csv` (all location fields), `labels_events.csv` (`t_ms,event,coarse,fine,traffic,road,note`), `activity.csv`.

Expected size: about 50 MB per hour per phone for the SHL files, similar for raw.

---

## 7. Robustness

- Handle permission denial gracefully (explain, link to settings). On Android 13+ request notifications; on Android 14+ declare `FOREGROUND_SERVICE_LOCATION`.
- Detect aggressive battery management: if sensor rate drops, show a clear warning and a link to battery settings.
- Use a single start event so all streams share one clock offset.
- Handle phones without gyroscope or GPS: refuse to start without accelerometer and gyroscope; warn (but allow) without GPS.
- Handle phones that deliver less than 100 Hz (many budget phones deliver 50 Hz): the export still writes a 100 Hz grid, and `session.json` records the real rate and a warning.
- Never lose data on stop: flush, close files, then export.

---

## 8. Privacy and ethics

No names, phone numbers, IMEI, advertising ID or contacts. Participant ID is a number only. Location data is sensitive, so keep everything on the device until the user shares it, and show a short on-screen note on first launch explaining what is recorded. Do not request any permission that is not needed.

---

## 9. UX details

- Dark theme, high contrast, large text, usable outdoors in sunlight.
- All buttons that start or end a label give haptic feedback.
- No hidden state: the current label and recording status are always visible.
- English UI is enough for now; keep strings in one file so they can be translated.

---

## 10. Testing and acceptance

**Unit tests (Dart):**
- Resampler: feed a 3 Hz sine sampled with random timestamp jitter (30-70 Hz) and check the 100 Hz output matches the true signal within a small tolerance; check a 300 ms gap is flagged and row counts are exact.
- Label timeline: segments, countdown, tail trim, undo, and gap-to-null produce the expected `Label.txt` rows.
- Writers: column counts, decimals and spacing exactly as specified.

**Device tests:**
- 30-minute run with the screen off on a mid-range phone: no sensor stall, median accelerometer interval close to 10 ms (or the phone's real rate, reported honestly).
- Kill the app mid-recording, relaunch, recover, export.

**Validator deliverable:** also write `tools/validate_recording.py` (Python 3, numpy and pandas only) that takes a session folder or a root folder and checks:
- all required files exist; Motion has 23 columns, Location 7, Label 8, Battery 5
- Motion and Label have the same number of rows and the same time column; time steps are exactly 10 ms
- no NaN or infinity; median accelerometer magnitude is between 9 and 10.6 m/s² on windows with low variance
- coarse labels are in {0,1,2,5,6,9,10}; fine labels are in the table of section 5
- Location times increase; accuracy is greater than 0; latitude and longitude are in range
- prints a short report: duration, label seconds, GPS coverage, number of gaps, and PASS or FAIL.

**Final acceptance:** record a 10-minute test (still 2 min, walk 3 min, stand 1 min, vehicle or simulated ride 3 min, still 1 min). The exported session must **pass the validator** and be loadable by our `train_har_v2.py` pipeline (`build_dataset` with `--data-root` pointing at the `Recordings` folder) without errors.

---

## 11. Deliverables and working method

1. A short **plan** first: architecture, package choices with versions, and milestones.
2. Milestones: (1) project skeleton, permissions, service start/stop; (2) sensor and GPS logging with raw files and live status; (3) label timeline and modes A and C; (4) resampler and SHL export plus validator; (5) mode B with voice cues, quality report, sessions list, recovery; (6) optional activity-recognition module, polish, README.
3. After each milestone: run `flutter analyze`, the unit tests, and tell me how to test it on a real phone.
4. Final output: complete project source, `README.md` (setup, build, run, how to copy data off the phone, folder layout, known limits), the validator script, and a list of anything you could not verify.
5. Do not invent plugin APIs. If a package cannot do something required here, say so and use platform code.

## 12. Out of scope for version 1

iOS, cloud upload, user accounts, remote labelling from a second phone, live model inference, maps, video. (Mention them in the README as future work.)
