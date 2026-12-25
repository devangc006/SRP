# HAR Model v3: documentation

Still / walking / vehicle classification from smartphone accelerometer, gyroscope and GPS.
Files covered: `train_har_v3.py` (training and evaluation) and `check_recording.py` (diagnosing one recording).

The **complete source code of both scripts is included at the end of this document** (sections 17 and 18), so this file can be used on its own.

---

## 1. Status: read this first

- **v3 has been run only on synthetic data and on one short real recording**, to check that the code runs end to end. It has **not yet been run on the full SHL dataset**, so there are no v3 accuracy numbers yet.
- Whether the new features and the GPS veto fix the "hand shaking while standing" problem is **not verified**. The training script is built to measure it (before/after tables), but you must run it on real data.
- The v2 reference results (from your own runs on the SHL preview, leave-one-user-out, 3 users):

| System | Accuracy |
|---|---|
| v2 motion only | 86.7% |
| v2 motion + GPS | 92.9% (94.3% with 27 s smoothing) |
| Google Activity API (stored in SHL) | 85.2% |
| GPS speed only | 82.9% |

- Alert rule on v2 (vehicle for 20+ minutes, Hips phone): 15 of 15 episodes detected with 0 false alarms in about 20 hours of still/walk data. This is a small test (3 users).
- `episode_eval.py` and `test_on_new_data.py` still work **only with v2 models**. There is no v3 episode evaluator yet.

---

## 2. Why v3 exists

In real testing (Samsung Galaxy S23, phone in hand, person standing still) the v2 model labelled all five valid windows as **walking**, with both the motion-only and the motion+GPS models giving the same answers. Hand shaking, wrist movement and changes of phone orientation make the phone move although the person does not. SHL itself shows the weakness: Hand-position still recall was only about 78-80% for two of the three SHL users.

v3 attacks the problem in four ways:

1. New motion features that separate **body movement** (a regular vertical bounce) from **phone movement** (irregular, rotation-heavy).
2. GPS features based on **net displacement** over 5, 10 and 15 s, compared with GPS accuracy.
3. Training with **your own recordings** of exactly the failing situations, weighted higher than SHL.
4. An **optional GPS veto** and causal smoothing, whose effects are reported rather than assumed.

---

## 3. v2 versus v3

| | v2 | v3 |
|---|---|---|
| Model | Random Forest, 200 trees, depth 20, min leaf 3 | same |
| Motion features | 97 | 111 (97 + 14 new) |
| GPS features | 4 (centred windows, need future GPS) | 11 (trailing windows, causal) |
| Total features | 101 | 122 |
| 100 Hz to 50 Hz | zero-phase filter (needs future samples) | average of sample pairs (causal), option `zerophase` |
| Own recordings in training | no | yes (`--own-root`, weighted) |
| Own-data evaluation | no | yes ("SHL only" vs "SHL + other own recordings") |
| GPS veto | no | optional, measured |
| Real-time portable | not directly | designed to be |
| Model file | `har_rf_v2.joblib` | `har_rf_v3.joblib` (**not compatible**) |

---

## 4. Pipeline

1. **Read** `<Position>_Motion.txt` (100 Hz grid; columns 1-7: time, accelerometer x y z including gravity, gyroscope x y z), `Label.txt` (coarse, fine, traffic), and `<Position>_Location.txt` (time, accuracy, latitude, longitude).
2. **Fill** missing sensor values (forward then backward fill).
3. **Downsample to 50 Hz.** Default `pairmean`: average two consecutive samples, stamped with the later sample's time (causal). `--decimation zerophase` reproduces v2.
4. **Cut windows:** 128 samples (2.56 s), a new window every 64 samples (1.28 s).
5. **Keep a window only if** all its samples have the same class label, the label is not null, and there is no time gap.
6. **Motion features:** 111 per window.
7. **GPS features:** 11 per window, using only fixes up to the end of the window.
8. **Classify** with two Random Forests: `motion` (111 features) and `motion+gps` (all 122).
9. **Post-process (optional):**
   - **GPS veto:** a walk window becomes still when GPS is reliable and shows no displacement.
   - **Causal majority vote** over the last K windows (default 10, about 14 s of context) within one continuous run.
10. **Alert rule (outside these scripts):** raise an alert when the smoothed prediction is "vehicle" for T minutes, tolerating gaps of up to 60 s.

---

## 5. Data and labels

### 5.1 Class mapping

| Class | SHL coarse labels | Own recordings (recorder app) |
|---|---|---|
| still | 1 | 1 |
| walk | 2 | 2 |
| vehicle | 5 car, 6 bus | 5 car, 6 bus, 9 two-wheeler, 10 auto-rickshaw |

Excluded: null (0), run (3), bike (4). Train (7) and subway (8) are excluded unless you pass `--include-rail` (SHL only).

### 5.2 Folder layouts

SHL (merged):
```
SHL_all/User1/<ddmmyy>/{Label.txt, Hips_Motion.txt, Hips_Location.txt, Hips_API.txt, ...}
SHL_all/User2/...   SHL_all/User3/...
```

Own recordings (a copy of the recorder app's `Recordings` folder):
```
OWN_DATA/User1/091226_2039_Hips/{Label.txt, Hips_Motion.txt, Hips_Location.txt, ...}
OWN_DATA/User2/...
```
- Use a different `User<N>` for each person.
- Own users are renamed `own_User<N>` inside the code, so they never clash with SHL's `User1`.
- One folder holds one phone position. The position is read from the file prefix.
- Keep **final-test people in a separate folder** (for example `OWN_TEST`) and never pass it to `--own-root`.

---

## 6. Features

### 6.1 Base motion features (97, unchanged from v2)
Computed on 8 signals: ax, ay, az, gx, gy, gz, acceleration magnitude, gyroscope magnitude.

| Group | Features |
|---|---|
| Per signal (88) | standard deviation, RMS, zero-crossing rate, dominant frequency, spectral energy ratios in 0.3-1.5, 1.5-3, 3-8 and 8-25 Hz, spectral entropy, autocorrelation peak (lags 0.3-1.0 s), log spectral energy |
| Magnitudes only (6) | mean, min, max of the acceleration and gyroscope magnitudes (raw-axis means are left out because they depend on phone orientation) |
| Correlations (3) | between the accelerometer axes (xy, xz, yz) |

### 6.2 New motion features (14)
They use the direction of gravity, estimated as the mean acceleration of the window, to split the movement into a **vertical** and a **horizontal** part.

| Feature | Meaning |
|---|---|
| `v_std` | size of the vertical movement |
| `h_rms` | size of the horizontal movement |
| `v_h_ratio` | vertical divided by horizontal |
| `v_dom` | dominant frequency of the vertical movement |
| `v_r_low`, `v_r_gait`, `v_r_high` | share of vertical energy at 0.3-1.2 Hz, 1.2-3.2 Hz (step rhythm) and 6-25 Hz |
| `v_peakiness` | sharpness of the step-rhythm peak compared with the median of the vertical spectrum |
| `v_acpeak`, `v_aclag` | regularity of the vertical movement (autocorrelation peak at lags 0.3-1.0 s) and where it occurs |
| `gyro_rms` | size of the rotation |
| `rot_trans` | rotation compared with movement (high when the phone is turned in the hand) |
| `tilt_delta` | change of the phone's tilt between the first and second half of the window (radians) |
| `jerk_rms` | how abruptly the vertical movement changes |

Idea: walking gives a regular vertical bounce at 1.2-3.2 Hz; fidgeting gives irregular, rotation-heavy movement. Whether this separates them on real data is exactly what the `--ablate` option tests.

### 6.3 GPS features (11, causal)
Only fixes with accuracy above 0 and below 50 m are used, and only fixes up to the **end** of the window.

| Feature | Meaning |
|---|---|
| `gps_disp5`, `gps_disp10`, `gps_disp15` | net distance (Haversine) between the first and last fix of the last 5, 10, 15 s |
| `gps_path15` | total path length over 15 s |
| `gps_speed_med10` | median speed between consecutive fixes over 10 s |
| `gps_speed_max15`, `gps_speed_std15` | maximum and standard deviation of the speed over 15 s |
| `gps_disp_ratio10` | `gps_disp10 / (median accuracy + 1)`: displacement relative to GPS error |
| `gps_acc_med` | median reported accuracy (m) |
| `gps_nfix15` | number of fixes in the last 15 s |
| `gps_has` | 1 if at least 2 fixes in the last 15 s, otherwise 0 |

When GPS is missing, the numeric features are -1 and `gps_has` is 0. Walking at 0.8 m/s for 15 s gives about 12 m of displacement, much more than typical outdoor GPS noise. Indoors there are often no fixes at all.

### 6.4 Where the features run
`motion` model: first 111 features. `motion+gps` model: all 122. With `--ablate`, a third model uses only the first 97 (the v2 motion features) for comparison.

---

## 7. Training

### 7.1 Model
Random Forest: 200 trees, maximum depth 20, minimum 3 samples per leaf, `class_weight="balanced_subsample"`, fixed seed.

### 7.2 Training set
- **SHL windows:** a random cap of 30,000 windows per class per fit (`--train-max-per-class`).
- **Own windows:** all of them, each with sample weight `--own-weight` (default 5).
- Class imbalance is handled by the class weights.

### 7.3 What the script does
1. Builds (or loads the cache of) SHL features: `har_out_v3/features_shl_v3.npz`. This is the slow part.
2. Builds the features of your own recordings (fast, never cached).
3. **Evaluation A, SHL benchmark:** leave-one-SHL-user-out. Own data, if given, stays in training, so you can see whether it hurts SHL.
4. **Evaluation B, own data** (only if `--own-root` is given):
   - **Before:** a model trained on SHL only, tested on all own windows.
   - **After:** leave-one-participant-out (or leave-one-recording-out when there is only one participant): the model is trained on SHL plus the *other* own recordings and tested on the held-out one.
5. **Final models:** trained on all SHL plus all own data, saved to `har_rf_v3.joblib`.

Training is always from scratch. A Random Forest cannot be updated, so adding your data means retraining on SHL plus your data together.

---

## 8. Reading the results

Columns: `windows`, `accuracy`, `macro_f1`, `still_rec`, `walk_rec`, `vehicle_rec` (recall of each class). The SHL table also has `hand_still_rec`: recall of still windows when the phone is in the hand.

System names: `motion`, `motion+gps`, `+veto` (walk changed to still by GPS), `smooth10` (majority vote over 10 windows), `+veto smooth10`, and `motion (v2 base features)` with `--ablate`.

Suggested decision steps:

1. **Do the new features help?** Compare `motion` with `motion (v2 base features)`, especially `still_rec` and `hand_still_rec`. Keep them only if still recall rises without hurting walk or vehicle recall.
2. **Does GPS help?** Compare `motion+gps` with `motion`.
3. **Veto:** the script prints how many windows it changed and how many of them were truly still or truly walking. Adopt it only if the benefit clearly outweighs the truly-walking windows it breaks (slow walking and pauses inside a walk are the main risk).
4. **Own data:** compare "SHL ONLY" with "SHL + OTHER own recordings" on still recall. The honest number is the one on people not in training.
5. **Final test:** judge the final model on recordings from people who never entered training (`OWN_TEST`), per person and per phone, and report the worst case, not only the average.

Smoothing helps only isolated mistakes. If a whole recording is misclassified, it changes nothing.

---

## 9. Collecting your own data

Each item is one steady label, about 150 s, Mode A of the recorder app. Hand: countdown 10 s, tail trim 5 s. Pocket: countdown 15 s, tail trim 10 s.

| # | Position | Activity | Condition | Environment |
|---|---|---|---|---|
| 1 | Hand | Still | held stable | outdoor and indoor |
| 2 | Hand | Still | natural hand shaking | outdoor and indoor |
| 3 | Hand | Still | changing orientation | outdoor and indoor |
| 4 | Hand | Still | wrist movement | outdoor |
| 5 | Hand | Still | reading, typing, swiping | outdoor |
| 6 | Hand | Walking | normal arm swing | outdoor |
| 7 | Hips | Still | pocket, standing | outdoor |
| 8 | Hips | Walking | normal pace | outdoor |

Also useful: Bag and Torso walking, slow and fast walkers, indoor corridors, bus (standing and sitting), car, two-wheeler and auto-rickshaw rides of at least 10 minutes (including signals, heavy traffic and idling).

Variety matters more than volume: at least 4 training people and 1-2 separate test people, at least 2 phone models, several days, indoor and outdoor. Rough starting point: about 2 hours of recording in total. This is a rule of thumb, not a measured threshold.

Until the recorder app has condition tags, write the condition in the notes field and keep a sheet linking each session folder to its condition.

---

## 10. Commands

Run everything from the project folder with the virtual environment active. Use `venv` instead of `.venv` if that is your folder name.

### 10.1 Setup
```
cd ~/Desktop/har_project
source .venv/bin/activate
pip install numpy pandas scipy scikit-learn joblib
cp ~/Downloads/train_har_v3.py ~/Downloads/check_recording.py .
```

### 10.2 Baseline: train on SHL only
```
python train_har_v3.py --shl-root SHL_all --out-dir har_out_v3_shl --ablate
```
Feature extraction takes the longest, probably 10-20 minutes in total (not timed on your machine). Result: `har_out_v3_shl/har_rf_v3.joblib`.

### 10.3 Add your own recordings
```
mkdir -p OWN_DATA/User1
unzip ~/Downloads/<recording>.zip -d OWN_DATA/User1
ls OWN_DATA/User1
```

### 10.4 Final model: SHL + own data, from scratch
```
mkdir -p har_out_v3_final
cp har_out_v3_shl/features_shl_v3.npz har_out_v3_final/
python train_har_v3.py --shl-root SHL_all --own-root OWN_DATA --out-dir har_out_v3_final --ablate
```
Copying the cache avoids rebuilding the SHL features (the settings must match).

### 10.5 Diagnose one recording
```
python check_recording.py --session OWN_DATA/User1/121226_2245_Hand \
    --model har_out_v3_final/har_rf_v3.joblib \
    --reference har_out_v3_final/features_shl_v3.npz
```
If the whole recording was one known still condition and the labels are messy:
```
python check_recording.py --session OWN_DATA/User1/121226_2245_Hand \
    --model har_out_v3_final/har_rf_v3.joblib --force-label still --trim-s 5 \
    --reference har_out_v3_final/features_shl_v3.npz
```

### 10.6 Test all held-out recordings
```
for d in OWN_TEST/User*/*/; do
  echo "=== $d"
  python check_recording.py --session "$d" --model har_out_v3_final/har_rf_v3.joblib
done
```

### 10.7 Variations
```
# only one participant so far
python train_har_v3.py --shl-root SHL_all --own-root OWN_DATA --out-dir har_out_v3_final --own-cv recording
# give own data more weight
python train_har_v3.py --shl-root SHL_all --own-root OWN_DATA --out-dir har_out_v3_final --own-weight 10
# try other veto thresholds
python train_har_v3.py --shl-root SHL_all --own-root OWN_DATA --out-dir har_out_v3_final --veto-disp-m 5 --veto-max-acc 20
# several smoothing lengths
python train_har_v3.py --shl-root SHL_all --own-root OWN_DATA --out-dir har_out_v3_final --smooth-k 5 10 20
# skip the SHL cross-validation (faster, own-data comparison only)
python train_har_v3.py --shl-root SHL_all --own-root OWN_DATA --out-dir har_out_v3_final --skip-shl-cv
# only build the SHL feature cache
python train_har_v3.py --shl-root SHL_all --out-dir har_out_v3_shl --features-only
# several own folders
python train_har_v3.py --shl-root SHL_all --own-root OWN_DATA OWN_DATA_2 --out-dir har_out_v3_final
```

### 10.8 Quick test of the scripts only
```
python train_har_v3.py --shl-root SHL_all --out-dir har_quick --max-sessions 3 --trees 50
```
Use a separate `--out-dir`: the cache does not record `--max-sessions`, so a partial cache would be reused by a later full run in the same folder.

### 10.9 Clean up
```
rm -rf har_quick har_out_v3_shl/features_all_v3.npz
```
Add `--rebuild` to any training command to force rebuilding the SHL features.

---

## 11. Parameters (`train_har_v3.py`)

| Argument | Default | Meaning |
|---|---|---|
| `--shl-root` | required | folder containing `User1`, `User2`, ... of SHL |
| `--own-root` | none | one or more folders copied from the recorder app |
| `--out-dir` | `har_out_v3` | output and cache folder |
| `--positions` | Hand Bag Hips Torso | phone positions to read |
| `--stride` | 64 | samples between windows (1.28 s) |
| `--decimation` | `pairmean` | `pairmean` (causal) or `zerophase` (v2 behaviour) |
| `--trees` | 200 | trees per forest |
| `--train-max-per-class` | 30000 | SHL windows per class per fit (0 = no cap) |
| `--own-weight` | 5.0 | sample weight of own windows |
| `--own-cv` | `auto` | `user`, `recording`, `none`; auto uses user when there are 2+ own participants |
| `--smooth-k` | 10 | majority-vote lengths to report (several allowed) |
| `--veto-disp-m` | 3.0 | veto if 15 s displacement is below this many metres |
| `--veto-max-acc` | 15.0 | veto only if median GPS accuracy is at most this many metres |
| `--ablate` | off | also train on the 97 v2 motion features |
| `--skip-shl-cv` | off | skip the SHL leave-one-user-out section |
| `--max-sessions` | all | use only the first N SHL sessions (testing) |
| `--include-rail` | off | label SHL train and subway as vehicle |
| `--features-only` | off | build the SHL cache and stop |
| `--seed` | 0 | random seed |
| `--rebuild` | off | ignore the cached SHL features |

`check_recording.py`: `--session` (required), `--model`, `--position` (auto-detected), `--force-label {still,walk,vehicle}`, `--trim-s`, `--max-rows`, `--reference`.

---

## 12. Output files

| File | Content |
|---|---|
| `har_rf_v3.joblib` | the trained models and settings (below) |
| `results_v3.json` | the evaluation tables and top features |
| `features_shl_v3.npz` | cached SHL features (with a settings signature) |
| `features_all_v3.npz` | SHL + own features, for your own analysis |

`har_rf_v3.joblib` is a dictionary with: `models` (`motion`, `motion+gps`, optionally `motion (v2 base features)`; each has `model` and `feature_names`), `classes` (still, walk, vehicle), `fs` (50), `win` (128), `stride` (64), `decimation`, `feature_names` (all 122, motion first), `n_base` (97), `veto` (`disp_m`, `max_acc`) and `smooth_k`.

---

## 13. Using the model in Python

This example was run against a quick model trained on synthetic data. Run it from the folder that contains `train_har_v3.py`.

```python
import joblib
import numpy as np
from pathlib import Path
from train_har_v3 import (OWN_COARSE, apply_veto, gps_features, load_fixes, make_lut,
                          make_windows, motion_features_chunked, smooth_predictions)

bundle = joblib.load("har_out_v3_final/har_rf_v3.joblib")
names = bundle["feature_names"]
sdir, pos = Path("OWN_TEST/User5/121226_2245_Hand"), "Hand"

# 1) windows of 2.56 s (force_class only keeps every window; labels are ignored)
win = make_windows(sdir, pos, None, make_lut(OWN_COARSE), bundle["stride"],
                   bundle["decimation"], force_class=0)
# 2) features: motion features + causal GPS features
motion, _ = motion_features_chunked(win["W"])
gps = gps_features(load_fixes(sdir, pos), win["t_end"])
X = np.concatenate([motion, gps], axis=1)
# 3) predict with the motion+gps model
m = bundle["models"]["motion+gps"]
proba = m["model"].predict_proba(X[:, :len(m["feature_names"])])
pred = proba.argmax(1)
# 4) optional GPS veto, then causal smoothing over the last K windows
veto = bundle["veto"]
pred, _ = apply_veto(pred, X, names, veto["disp_m"], veto["max_acc"])
pred = smooth_predictions(pred, np.zeros(len(pred), int), win["seq"].astype(int),
                          bundle["smooth_k"][0])
print([bundle["classes"][i] for i in pred])
```
For a recording without labels or for live data, run the steps on the windows you have. Skip the veto if your evaluation showed it does not help.

---

## 14. Putting v3 on the phone

Nothing below has been built yet. This is the checklist.

1. **Sensor stream:** the app records a regular 100 Hz grid (linear interpolation of the raw sensor events, as in the recorder's export). Average each pair of consecutive grid samples to get 50 Hz. If a phone records natively at 50 Hz, resample to 100 Hz first so the values match training, or retrain on native 50 Hz.
2. **Windows:** 128 samples, a new window every 64 samples. Skip windows containing a data gap.
3. **Features:** re-implement all 111 motion features exactly (Hann window, FFT length 128, autocorrelation from a 256-point FFT, band edges, gravity estimate as the window mean, magnitudes-only mean/min/max, tilt from the two half-window means). Use double precision.
4. **GPS features:** keep the last 15 s of fixes, filter accuracy to between 0 and 50 m, compute the 11 features as in section 6.3, with -1 and `gps_has = 0` when missing.
5. **Model export:** a 200-tree, depth-20 forest is large. Options (none tested here): write the trees from scikit-learn's `tree_` arrays to a compact JSON file and evaluate them in Dart; convert to ONNX; or generate code. Measure model size and speed, and consider fewer trees or a smaller depth if needed.
6. **Post-processing:** smoothing over the last K windows, the veto if you adopt it, and the vehicle-streak alert (T minutes, gaps up to 60 s).
7. **Parity test (essential):** export a few hundred raw windows with the Python features and probabilities as test vectors; the phone code must reproduce them within a small tolerance (for example 1e-3). Test again after any change.
8. **Cost:** measure battery use over a full shift, latency per window, and behaviour when the OS throttles background sensors.
9. **Latency:** v3 needs 2.56 s of motion and up to 15 s of GPS history for its first output, and nothing from the future.

If you instead run inference on a server, v3 can use the same Python code, but a v3 service has not been written. A first version of a v2 service was started but is not finished or tested, so it has not been delivered.

---

## 15. Known limitations

- **Unverified on real data:** the v3 benefit is unmeasured until you run it on SHL and your recordings.
- **Indoors:** GPS is often unavailable, so only motion features and your training data can help.
- **Slow walking, pacing and pauses inside a walk** look like standing still. The veto can make these worse.
- **Stopped or slow vehicles** look like standing still. GPS-only performed poorly on them in SHL.
- **Few people and phones:** SHL has 3 users on one phone brand, in the UK. Other people, phones and Kerala conditions are untested until you record them.
- **Windows need a single steady label.** Rapidly changing labels give few usable windows.
- **Classes outside the three** (running, cycling, stairs) are not modelled.
- **The model cannot tell who carries the phone,** or detect GPS spoofing or a phone left behind. Those need the fingerprint attestation and inconsistency rules of the wider system.
- **Not yet updated for v3:** `episode_eval.py` and `test_on_new_data.py`.

---

## 16. Troubleshooting

| Message or symptom | Likely cause and fix |
|---|---|
| `No Label.txt found under ...` | wrong `--shl-root` or `--own-root`; point it at the folder that contains `User*` |
| `No valid windows` (check script) | labels change too often or the recording is too short; use `--force-label` and `--trim-s 5` |
| `feature names differ from the model` | the model is from an older version; retrain with v3 |
| `Give exactly one session folder` | `--session` must be one session folder (one that contains `Label.txt`) |
| `SHL cache was built with other settings` | stride, decimation, positions or `--include-rail` changed; it rebuilds automatically |
| A full run seems to use only a few sessions | a cache from a `--max-sessions` run was reused; run with `--rebuild` or a separate `--out-dir` |
| Own windows count is 0 or very small | label changes too often, or the folder layout is wrong (`OWN_DATA/User<N>/<session>/`) |
| Memory errors | lower `--train-max-per-class` or use `--positions Hips Hand` |
| Very slow | feature extraction on all SHL data is the slow step; it is cached after the first run |
| `No module named ...` | the virtual environment is not active, or the packages are missing |
| Old scripts fail on a v3 model | `episode_eval.py` and `test_on_new_data.py` expect v2 models |

---

## 17. Source code: `train_har_v3.py`

Save this as `train_har_v3.py`. It is a copy of the delivered file. If you edit one of them, keep the other in step. Requires Python 3 with `numpy`, `pandas`, `scipy`, `scikit-learn` and `joblib`.

```python
#!/usr/bin/env python3
"""
Still / walk / vehicle classifier, version 3
Fixes "standing still while holding the phone is classified as walking".

What is new compared with train_har_v2.py
  1. 14 new MOTION features that separate body movement from phone movement:
       gravity-aligned (vertical vs horizontal) acceleration, gait-band energy and spectral
       peakiness of the VERTICAL signal, step-rhythm autocorrelation of the vertical signal,
       rotation-to-translation ratio, tilt change inside the window, jerk.
     Walking = regular vertical bounce at 1.2-3.2 Hz. Hand fidgeting = irregular, rotation-heavy.
  2. 11 GPS features that are CAUSAL (only fixes up to the end of the window) and
     accuracy-aware: net displacement over 5/10/15 s, path length, speed statistics,
     displacement relative to GPS accuracy, number of fixes, has-GPS flag.
  3. Causal 100->50 Hz downsampling (average of sample pairs) by default, so the phone can
     reproduce the pipeline in real time. Use --decimation zerophase for the old behaviour.
  4. Your OWN recordings (from the recorder app) can be added to training (--own-root) with a
     sample weight, and are evaluated honestly:
       - "SHL only"  : model trained on SHL only, tested on your recordings (the 'before' number)
       - "SHL + own" : leave-one-participant-out (or leave-one-recording-out) on your recordings
  5. Optional GPS "veto": a window predicted WALK is changed to STILL when GPS is reliable
     and shows no net displacement over 15 s. Its effect is reported, not assumed.
  6. Causal majority-vote smoothing, as before.

Typical use
  python train_har_v3.py --shl-root SHL_all --out-dir har_out_v3
  python train_har_v3.py --shl-root SHL_all --own-root OWN_DATA --out-dir har_out_v3
  python train_har_v3.py --shl-root SHL_all --features-only        # just build the SHL cache

OWN_DATA must look like:  OWN_DATA/User1/091226_2039_Hips/{Label.txt, Hips_Motion.txt, ...}
(i.e. a copy of the recorder app's Recordings folder).
"""
import argparse
import json
import time
from pathlib import Path

import joblib
import numpy as np
import pandas as pd
from numpy.lib.stride_tricks import sliding_window_view
from scipy.signal import decimate
from sklearn.ensemble import RandomForestClassifier
from sklearn.model_selection import LeaveOneGroupOut

FS = 50
WIN = 128
CLASSES = ["still", "walk", "vehicle"]
SIG_NAMES = ["ax", "ay", "az", "gx", "gy", "gz", "a_mag", "g_mag"]
SHL_COARSE = {1: 0, 2: 1, 5: 2, 6: 2}                       # Still, Walking, Car, Bus
RAIL_COARSE = {7: 2, 8: 2}                                   # Train, Subway
OWN_COARSE = {1: 0, 2: 1, 5: 2, 6: 2, 9: 2, 10: 2}           # + two-wheeler, auto-rickshaw
GPS_NAMES = ["gps_speed_med10", "gps_speed_max15", "gps_speed_std15", "gps_disp5", "gps_disp10",
             "gps_disp15", "gps_path15", "gps_disp_ratio10", "gps_acc_med", "gps_nfix15", "gps_has"]
NEW_MOTION_NAMES = ["v_std", "h_rms", "v_h_ratio", "v_dom", "v_r_low", "v_r_gait", "v_r_high",
                    "v_peakiness", "v_acpeak", "v_aclag", "gyro_rms", "rot_trans", "tilt_delta",
                    "jerk_rms"]
N_BASE = 97                                                  # the v2 motion features


# --------------------------------------------------------------------------- #
# Reading files
# --------------------------------------------------------------------------- #
def read_table(path, usecols):
    return pd.read_csv(path, sep=r"\s+", header=None, usecols=usecols, engine="c", dtype=np.float64)


def make_lut(mapping, size=16):
    lut = np.full(size, -1, dtype=np.int8)
    for k, v in mapping.items():
        lut[k] = v
    return lut


def find_sessions(root):
    root = Path(root)
    if (root / "Label.txt").exists():                         # a single session folder
        return [root]
    found = sorted(p.parent for p in root.glob("User*/*/Label.txt"))
    if not found:
        found = sorted(p.parent for p in root.glob("**/Label.txt"))
    return found


def haversine(lat1, lon1, lat2, lon2):
    r = 6371000.0
    p1, p2 = np.radians(lat1), np.radians(lat2)
    dphi, dl = p2 - p1, np.radians(lon2 - lon1)
    a = np.sin(dphi / 2) ** 2 + np.cos(p1) * np.cos(p2) * np.sin(dl / 2) ** 2
    return 2 * r * np.arcsin(np.sqrt(np.clip(a, 0, 1)))


# --------------------------------------------------------------------------- #
# Downsampling and windowing
# --------------------------------------------------------------------------- #
def downsample(sig, others, mode):
    """100 Hz -> 50 Hz. 'pairmean' is causal (average of two samples, stamped with the later one)."""
    if mode == "zerophase":
        out = decimate(sig, 2, axis=0, zero_phase=True)
        return out, [o[::2][:len(out)] for o in others]
    m = len(sig) // 2
    out = sig[: 2 * m].reshape(m, 2, -1).mean(1)
    return out, [o[1: 2 * m: 2] for o in others]


def make_windows(sdir, pos, label_df, lut, stride, decimation, force_class=None, trim_s=0.0):
    """All valid windows of one session/position, in order (seq = window index)."""
    m = read_table(sdir / f"{pos}_Motion.txt", usecols=list(range(0, 7)))
    n = len(m) if label_df is None else min(len(m), len(label_df))
    if n < WIN * 2 + 10:
        return None
    m = m.iloc[:n]
    t = m.iloc[:, 0].to_numpy()
    sig = m.iloc[:, 1:7].ffill().bfill().to_numpy()
    if label_df is not None:
        ld = label_df.iloc[:n].fillna(0).to_numpy()
        coarse, fine, traffic = ld[:, 0].astype(int), ld[:, 1].astype(int), ld[:, 2]
    else:
        coarse, fine, traffic = np.zeros(n, int), np.zeros(n, int), np.zeros(n)
    ycls = lut[np.clip(coarse, 0, len(lut) - 1)].astype(int)
    if force_class is not None:
        ycls = np.full(n, int(force_class))
    if trim_s > 0:
        k = max(1, int(trim_s * 100))
        ycls[:k] = -1
        ycls[-k:] = -1

    sig, (t, ycls, fine, traffic) = downsample(sig, [t, ycls, fine, traffic], decimation)
    n = len(sig)
    n_win = n - WIN + 1
    if n_win <= 0:
        return None
    starts = np.arange(0, n_win, stride)
    w = sliding_window_view(sig, WIN, axis=0)[::stride]            # (nw, 6, WIN)
    yw = sliding_window_view(ycls, WIN)[::stride]
    tw = sliding_window_view(traffic, WIN)[::stride]
    ymin, ymax = yw.min(1), yw.max(1)
    t_start, t_end = t[starts], t[starts + WIN - 1]
    no_gap = (t_end - t_start) <= (WIN - 1) * 1000 / FS + 60
    valid = (ymin == ymax) & (ymin >= 0) & no_gap
    ids = np.flatnonzero(valid)
    if len(ids) == 0:
        return None
    W = np.ascontiguousarray(w[ids].transpose(0, 2, 1))
    finite = np.isfinite(W).all(axis=(1, 2))
    ids, W = ids[finite], W[finite]
    return {"W": W.astype(np.float32), "y": ymin[ids].astype(np.int8),
            "t_start": t_start[ids], "t_end": t_end[ids],
            "traffic": (tw[ids].mean(1) > 0.5).astype(np.int8),
            "fine": np.clip(fine[starts + WIN // 2][ids], 0, 127).astype(np.int8),
            "seq": ids.astype(np.int32)}


# --------------------------------------------------------------------------- #
# Motion features
# --------------------------------------------------------------------------- #
def motion_features(w):
    """w: (N, WIN, 6) -> (N, 111) features and names. Port identically to the phone."""
    eps = 1e-9
    w = w.astype(np.float64)
    acc, gyr = w[:, :, :3], w[:, :, 3:]
    acc_mag = np.linalg.norm(acc, axis=2)
    gyr_mag = np.linalg.norm(gyr, axis=2)
    s = np.concatenate([w, acc_mag[:, :, None], gyr_mag[:, :, None]], axis=2)

    mean = s.mean(1)
    c = s - mean[:, None, :]
    std = c.std(1)
    rms = np.sqrt((s ** 2).mean(1))
    mn, mx = s.min(1), s.max(1)
    zcr = (np.diff(np.signbit(c), axis=1) != 0).mean(1)

    hann = np.hanning(WIN)[None, :, None]
    spec = np.abs(np.fft.rfft(c * hann, axis=1)) ** 2
    freqs = np.fft.rfftfreq(WIN, 1.0 / FS)
    body = spec[:, 1:, :]
    total = body.sum(1) + eps
    dom = freqs[1 + body.argmax(1)]

    def band(lo, hi):
        mask = (freqs >= lo) & (freqs < hi)
        return spec[:, mask, :].sum(1) / total

    p = body / total[:, None, :]
    entropy = -(p * np.log(p + eps)).sum(1)
    F = np.fft.rfft(c, n=2 * WIN, axis=1)
    ac = np.fft.irfft(np.abs(F) ** 2, axis=1)[:, :WIN, :]
    ac = ac / (ac[:, :1, :] + eps)
    ac_peak = ac[:, 15:50, :].max(1)

    cols, names = [], []

    def add(base, arr, only=None):
        for j in (only if only is not None else range(len(SIG_NAMES))):
            cols.append(arr[:, j])
            names.append(f"{base}_{SIG_NAMES[j]}")

    for base, arr in [("std", std), ("rms", rms), ("zcr", zcr), ("domfreq", dom),
                      ("r_low", band(0.3, 1.5)), ("r_gait", band(1.5, 3.0)),
                      ("r_mid", band(3.0, 8.0)), ("r_high", band(8.0, 25.0)),
                      ("entropy", entropy), ("acpeak", ac_peak), ("logE", np.log(total))]:
        add(base, arr)
    for base, arr in [("mean", mean), ("min", mn), ("max", mx)]:
        add(base, arr, only=[6, 7])
    for i, j, nm in [(0, 1, "xy"), (0, 2, "xz"), (1, 2, "yz")]:
        cov = (c[:, :, i] * c[:, :, j]).mean(1)
        cols.append(cov / (std[:, i] * std[:, j] + eps))
        names.append(f"corr_a_{nm}")
    assert len(cols) == N_BASE, len(cols)

    # ---- new: separate body movement from phone movement -------------------------------
    g_est = acc.mean(1)                                            # gravity direction in this window
    g_dir = g_est / (np.linalg.norm(g_est, axis=1, keepdims=True) + eps)
    dyn = acc - g_est[:, None, :]
    vert = np.einsum("nti,ni->nt", dyn, g_dir)                     # vertical (along gravity)
    horiz = np.linalg.norm(dyn - vert[:, :, None] * g_dir[:, None, :], axis=2)
    v_std = vert.std(1)
    h_rms = np.sqrt((horiz ** 2).mean(1))
    vc = vert - vert.mean(1, keepdims=True)
    vspec = np.abs(np.fft.rfft(vc * np.hanning(WIN)[None, :], axis=1)) ** 2
    vbody = vspec[:, 1:]
    vtot = vbody.sum(1) + eps

    def vband(lo, hi):
        mask = (freqs >= lo) & (freqs < hi)
        return vspec[:, mask].sum(1) / vtot

    gait_mask = (freqs >= 1.2) & (freqs < 3.2)
    peak = vspec[:, gait_mask].max(1) / (np.median(vbody, axis=1) + eps)
    vac = np.fft.irfft(np.abs(np.fft.rfft(vc, n=2 * WIN, axis=1)) ** 2, axis=1)[:, :WIN]
    vac = vac / (vac[:, :1] + eps)
    seg = vac[:, 15:50]
    gyro_rms = np.sqrt((gyr ** 2).sum(2).mean(1))
    a1, a2 = acc[:, :WIN // 2].mean(1), acc[:, WIN // 2:].mean(1)
    cosang = (a1 * a2).sum(1) / (np.linalg.norm(a1, axis=1) * np.linalg.norm(a2, axis=1) + eps)
    new = {
        "v_std": v_std, "h_rms": h_rms, "v_h_ratio": v_std / (h_rms + 0.02),
        "v_dom": freqs[1 + vbody.argmax(1)], "v_r_low": vband(0.3, 1.2),
        "v_r_gait": vband(1.2, 3.2), "v_r_high": vband(6.0, 25.0),
        "v_peakiness": np.log1p(peak), "v_acpeak": seg.max(1),
        "v_aclag": (15 + seg.argmax(1)) / FS, "gyro_rms": gyro_rms,
        "rot_trans": gyro_rms / (v_std + h_rms + 0.05),
        "tilt_delta": np.arccos(np.clip(cosang, -1, 1)),
        "jerk_rms": np.sqrt((np.diff(vert, axis=1) ** 2).mean(1)) * FS,
    }
    for nm in NEW_MOTION_NAMES:
        cols.append(new[nm])
        names.append(nm)
    return np.stack(cols, axis=1).astype(np.float32), names


def motion_features_chunked(W, chunk=4000):
    parts, names = [], None
    for i in range(0, len(W), chunk):
        f, names = motion_features(W[i:i + chunk])
        parts.append(f)
    return np.concatenate(parts), names


# --------------------------------------------------------------------------- #
# GPS features (causal: only fixes up to the END of the window)
# --------------------------------------------------------------------------- #
def load_fixes(sdir, pos):
    path = sdir / f"{pos}_Location.txt"
    if not path.exists():
        return None
    try:
        loc = read_table(path, usecols=[0, 3, 4, 5]).dropna().to_numpy()
    except Exception:
        return None
    loc = loc[(loc[:, 1] > 0) & (loc[:, 1] < 50)]                  # accuracy under 50 m
    if len(loc) < 2:
        return None
    return loc[np.argsort(loc[:, 0])]                              # time, accuracy, lat, lon


def gps_features(fix, t_end):
    out = np.full((len(t_end), len(GPS_NAMES)), -1.0, dtype=np.float32)
    out[:, GPS_NAMES.index("gps_nfix15")] = 0.0
    out[:, GPS_NAMES.index("gps_has")] = 0.0
    if fix is None:
        return out
    ts, acc, lat, lon = fix[:, 0], fix[:, 1], fix[:, 2], fix[:, 3]
    step_d = haversine(lat[:-1], lon[:-1], lat[1:], lon[1:])
    dt = np.diff(ts) / 1000.0
    ok = dt > 0.2
    step_v = np.where(ok, step_d / np.where(ok, dt, 1.0), np.nan)  # speed ending at fix j+1
    cum = np.r_[0.0, np.cumsum(np.where(ok, step_d, 0.0))]
    hi = np.searchsorted(ts, t_end, side="right")                  # fixes with time <= window end
    lo = {h: np.searchsorted(ts, t_end - h * 1000.0, side="right") for h in (5, 10, 15)}
    ix = {n: GPS_NAMES.index(n) for n in GPS_NAMES}

    for h, name in ((5, "gps_disp5"), (10, "gps_disp10"), (15, "gps_disp15")):
        cnt = hi - lo[h]
        good = cnt >= 2
        last = np.clip(hi - 1, 0, len(ts) - 1)
        first = np.clip(lo[h], 0, len(ts) - 1)
        d = haversine(lat[first], lon[first], lat[last], lon[last])
        out[good, ix[name]] = d[good].astype(np.float32)
    cnt15 = hi - lo[15]
    out[:, ix["gps_nfix15"]] = cnt15
    has = cnt15 >= 2
    out[:, ix["gps_has"]] = has.astype(np.float32)
    last = np.clip(hi - 1, 0, len(ts) - 1)
    first = np.clip(lo[15], 0, len(ts) - 1)
    out[has, ix["gps_path15"]] = (cum[last] - cum[first])[has]
    for i in np.flatnonzero(has):
        a15 = acc[lo[15][i]:hi[i]]
        out[i, ix["gps_acc_med"]] = np.median(a15)
        sv15 = step_v[lo[15][i]:hi[i] - 1]
        sv15 = sv15[~np.isnan(sv15)]
        if len(sv15):
            out[i, ix["gps_speed_max15"]] = sv15.max()
            out[i, ix["gps_speed_std15"]] = sv15.std()
        sv10 = step_v[lo[10][i]:hi[i] - 1]
        sv10 = sv10[~np.isnan(sv10)]
        if len(sv10):
            out[i, ix["gps_speed_med10"]] = np.median(sv10)
    d10, am = out[:, ix["gps_disp10"]], out[:, ix["gps_acc_med"]]
    r = (d10 >= 0) & (am >= 0)
    out[r, ix["gps_disp_ratio10"]] = d10[r] / (am[r] + 1.0)
    return out


def api_baseline(sdir, pos, t_mid):
    none = np.full(len(t_mid), -1, dtype=np.int8)
    path = sdir / f"{pos}_API.txt"
    if not path.exists():
        return none
    try:
        a = read_table(path, usecols=[0, 3, 4, 5, 6, 7, 8, 9, 10]).dropna().to_numpy()
    except Exception:
        return none
    if len(a) < 3:
        return none
    idx = np.clip(np.searchsorted(a[:, 0], t_mid, side="right") - 1, 0, len(a) - 1)
    p = a[idx]
    return np.stack([p[:, 1], p[:, 2:5].max(1), p[:, 6]], axis=1).argmax(1).astype(np.int8)


# --------------------------------------------------------------------------- #
# Dataset building
# --------------------------------------------------------------------------- #
def build_dataset(root, source, args):
    mapping = dict(SHL_COARSE if source == "shl" else OWN_COARSE)
    if source == "shl" and args.include_rail:
        mapping.update(RAIL_COARSE)
    lut = make_lut(mapping)
    sessions = find_sessions(root)
    if not sessions:
        raise SystemExit(f"No Label.txt found under {root}.")
    if args.max_sessions and source == "shl":
        sessions = sessions[: args.max_sessions]
    print(f"[{source}] {len(sessions)} sessions under {root}")
    keys = ["y", "user", "session", "pos", "source", "traffic", "fine", "seq", "api", "t_mid"]
    meta = {k: [] for k in keys}
    X_parts, names = [], None
    for si, sdir in enumerate(sessions, 1):
        user = ("own_" if source == "own" else "") + sdir.parent.name
        try:
            label_df = read_table(sdir / "Label.txt", usecols=[1, 2, 4])
        except Exception as e:
            print(f"  skip {sdir}: {e}")
            continue
        for pos in args.positions:
            if not (sdir / f"{pos}_Motion.txt").exists():
                continue
            try:
                out = make_windows(sdir, pos, label_df, lut, args.stride, args.decimation)
                if out is None:
                    continue
                mf, mnames = motion_features_chunked(out["W"])
                gf = gps_features(load_fixes(sdir, pos), out["t_end"])
                X_parts.append(np.concatenate([mf, gf], axis=1))
                names = mnames + GPS_NAMES
                k = len(out["y"])
                t_mid = (out["t_start"] + out["t_end"]) / 2.0
                meta["y"].append(out["y"])
                meta["user"].append(np.full(k, user))
                meta["session"].append(np.full(k, f"{user}/{sdir.name}"))
                meta["pos"].append(np.full(k, pos))
                meta["source"].append(np.full(k, source))
                meta["traffic"].append(out["traffic"])
                meta["fine"].append(out["fine"])
                meta["seq"].append(out["seq"])
                meta["api"].append(api_baseline(sdir, pos, t_mid))
                meta["t_mid"].append(t_mid)
            except Exception as e:
                print(f"  skip {sdir.name}/{pos}: {e}")
        if source == "shl" or si == len(sessions):
            print(f"  [{si}/{len(sessions)}] {user}/{sdir.name}  windows so far: "
                  f"{sum(len(p) for p in X_parts)}")
    if not X_parts:
        return None
    data = {"X": np.concatenate(X_parts), "feature_names": np.array(names)}
    for k, v in meta.items():
        data[k] = np.concatenate(v)
    return data


PER_WINDOW = ["X", "y", "user", "session", "pos", "source", "traffic", "fine", "seq", "api", "t_mid"]


def subset(data, mask):
    return {k: (data[k][mask] if k in PER_WINDOW else data[k]) for k in data}


def concat_data(parts):
    parts = [p for p in parts if p is not None]
    out = {"feature_names": parts[0]["feature_names"]}
    for k in parts[0]:
        if k != "feature_names":
            out[k] = np.concatenate([p[k] for p in parts])
    return out


# --------------------------------------------------------------------------- #
# Post-processing: smoothing and GPS veto
# --------------------------------------------------------------------------- #
def smooth_predictions(pred, gcode, seq, k):
    out = pred.copy()
    order = np.lexsort((seq, gcode))
    g, s = gcode[order], seq[order]
    brk = np.flatnonzero((g[1:] != g[:-1]) | (np.diff(s) != 1)) + 1
    bounds = np.concatenate([[0], brk, [len(order)]])
    for a, b in zip(bounds[:-1], bounds[1:]):
        idx = order[a:b]
        onehot = np.eye(3, dtype=np.int32)[pred[idx]]
        cs = np.vstack([np.zeros((1, 3), dtype=np.int32), np.cumsum(onehot, axis=0)])
        lo = np.maximum(0, np.arange(1, len(idx) + 1) - k)
        out[idx] = (cs[1:] - cs[lo]).argmax(1)
    return out


def apply_veto(pred, X, names, disp_m, max_acc):
    """WALK -> STILL when GPS is reliable and shows no net displacement over 15 s."""
    d, a, n = (X[:, names.index(c)] for c in ("gps_disp15", "gps_acc_med", "gps_nfix15"))
    cond = (pred == 1) & (n >= 3) & (a > 0) & (a <= max_acc) & (d >= 0) & (d < disp_m)
    out = pred.copy()
    out[cond] = 0
    return out, cond


# --------------------------------------------------------------------------- #
# Evaluation helpers
# --------------------------------------------------------------------------- #
def rec(y, pred, mask, c):
    sel = mask & (y == c)
    return float((pred[sel] == c).mean()) if sel.any() else None


def metric_row(name, y, pred, mask, extra=None):
    m = mask & (pred >= 0)
    if not m.any():
        return {"system": name, "windows": 0}
    f1 = []
    for c in range(3):
        tp = ((pred == c) & (y == c) & m).sum()
        fp = ((pred == c) & (y != c) & m).sum()
        fn = ((pred != c) & (y == c) & m).sum()
        f1.append(2 * tp / max(2 * tp + fp + fn, 1))
    row = {"system": name, "windows": int(m.sum()), "accuracy": float((pred[m] == y[m]).mean()),
           "macro_f1": float(np.mean(f1)), "still_rec": rec(y, pred, m, 0),
           "walk_rec": rec(y, pred, m, 1), "vehicle_rec": rec(y, pred, m, 2)}
    if extra:
        for k, mk in extra.items():
            row[k] = rec(y, pred, m & mk, 0)
    return row


def show(title, rows):
    df = pd.DataFrame(rows)
    for c in df.columns:
        if c not in ("system", "windows"):
            df[c] = df[c].map(lambda v: "-" if v is None or (isinstance(v, float) and np.isnan(v))
                              else (f"{v:.3f}" if isinstance(v, (float, np.floating)) else v))
    print(f"\n{title}")
    print(df.to_string(index=False))


def clean(o):
    if isinstance(o, dict):
        return {str(k): clean(v) for k, v in o.items()}
    if isinstance(o, (list, tuple)):
        return [clean(v) for v in o]
    if isinstance(o, np.ndarray):
        return clean(o.tolist())
    if isinstance(o, (bool, np.bool_)):
        return bool(o)
    if isinstance(o, (float, np.floating)):
        return float(o) if np.isfinite(o) else None
    if isinstance(o, (int, np.integer)):
        return int(o)
    return o


# --------------------------------------------------------------------------- #
# Training
# --------------------------------------------------------------------------- #
def make_rf(args):
    return RandomForestClassifier(n_estimators=args.trees, max_depth=20, min_samples_leaf=3,
                                  class_weight="balanced_subsample", n_jobs=-1,
                                  random_state=args.seed)


def cap_per_class(idx, y, cap, rng):
    if cap <= 0:
        return idx
    keep = []
    for c in range(3):
        ids = idx[y[idx] == c]
        if len(ids) > cap:
            ids = rng.choice(ids, cap, replace=False)
        keep.append(ids)
    return np.sort(np.concatenate(keep))


def train_set(shl_idx, own_idx, y, args, rng):
    """SHL windows (capped per class) + all own windows (weighted)."""
    shl_idx = cap_per_class(shl_idx, y, args.train_max_per_class, rng)
    idx = np.concatenate([shl_idx, own_idx]).astype(int)
    w = np.concatenate([np.ones(len(shl_idx)), np.full(len(own_idx), args.own_weight)])
    return idx, w


def model_sets(names, ablate):
    n_motion = len(names) - len(GPS_NAMES)
    sets = {"motion": slice(0, n_motion), "motion+gps": slice(None)}
    if ablate:
        sets = {"motion (v2 base features)": slice(0, N_BASE), **sets}
    return sets


def fit_predict(sets, X, y, tr, w, te_list, args):
    """Fit each feature set on (tr, w); return {set_name: [pred for each te in te_list]}."""
    res = {}
    for name, cols in sets.items():
        clf = make_rf(args)
        clf.fit(X[tr][:, cols], y[tr], sample_weight=w)
        res[name] = [clf.predict(X[te][:, cols]) for te in te_list]
    return res


def postprocess_systems(base_preds, data, args, names):
    """raw, veto, smoothed and veto+smoothed variants for each model."""
    X = data["X"]
    gstr = np.char.add(np.char.add(data["session"].astype(str), "|"), data["pos"].astype(str))
    _, gcode = np.unique(gstr, return_inverse=True)
    seq = data["seq"].astype(np.int64)
    systems, vetoed = {}, {}
    for name, p in base_preds.items():
        systems[f"{name}"] = p
        v, cond = apply_veto(p, X, names, args.veto_disp_m, args.veto_max_acc)
        vetoed[name] = cond
        systems[f"{name} +veto"] = v
        for k in args.smooth_k:
            systems[f"{name} smooth{k}"] = smooth_predictions(p, gcode, seq, k)
            systems[f"{name} +veto smooth{k}"] = smooth_predictions(v, gcode, seq, k)
    return systems, vetoed


# --------------------------------------------------------------------------- #
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("--shl-root", required=True)
    ap.add_argument("--own-root", nargs="*", default=[], help="folders copied from the recorder app")
    ap.add_argument("--out-dir", default="har_out_v3")
    ap.add_argument("--positions", nargs="+", default=["Hand", "Bag", "Hips", "Torso"])
    ap.add_argument("--stride", type=int, default=64)
    ap.add_argument("--decimation", choices=["pairmean", "zerophase"], default="pairmean")
    ap.add_argument("--trees", type=int, default=200)
    ap.add_argument("--train-max-per-class", type=int, default=30000)
    ap.add_argument("--own-weight", type=float, default=5.0)
    ap.add_argument("--own-cv", choices=["auto", "user", "recording", "none"], default="auto")
    ap.add_argument("--smooth-k", type=int, nargs="+", default=[10])
    ap.add_argument("--veto-disp-m", type=float, default=3.0)
    ap.add_argument("--veto-max-acc", type=float, default=15.0)
    ap.add_argument("--ablate", action="store_true", help="also train on the old 97 motion features")
    ap.add_argument("--skip-shl-cv", action="store_true")
    ap.add_argument("--max-sessions", type=int, default=None)
    ap.add_argument("--include-rail", action="store_true")
    ap.add_argument("--features-only", action="store_true")
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument("--rebuild", action="store_true")
    args = ap.parse_args()

    out = Path(args.out_dir)
    out.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(args.seed)
    t0 = time.time()

    cache = out / "features_shl_v3.npz"
    sig = np.array([args.decimation, str(args.stride), str(args.include_rail), ",".join(args.positions)])
    shl = None
    if cache.exists() and not args.rebuild:
        loaded = dict(np.load(cache, allow_pickle=False))
        if "sig" in loaded and np.array_equal(loaded["sig"], sig):
            print(f"Loading cached SHL features from {cache}")
            shl = {k: v for k, v in loaded.items() if k != "sig"}
        else:
            print("SHL cache was built with other settings: rebuilding.")
    if shl is None:
        shl = build_dataset(args.shl_root, "shl", args)
        np.savez_compressed(cache, sig=sig, **shl)
        print(f"Saved {cache} ({time.time() - t0:.0f}s)")
    if args.features_only:
        return
    parts = [shl]
    for r in args.own_root:
        parts.append(build_dataset(r, "own", args))
    data = concat_data(parts)
    names = [str(n) for n in data["feature_names"]]
    X, y = data["X"], data["y"].astype(int)
    source, users, poss = data["source"], data["user"], data["pos"]
    is_shl, is_own = source == "shl", source == "own"
    shl_idx, own_idx = np.flatnonzero(is_shl), np.flatnonzero(is_own)
    print(f"\nWindows: SHL {len(shl_idx)} | own {len(own_idx)} | features {len(names)} "
          f"({len(names) - len(GPS_NAMES)} motion + {len(GPS_NAMES)} GPS)")
    if len(own_idx):
        print("Own recordings:", {str(s): int((data['session'] == s).sum())
                                  for s in np.unique(data['session'][is_own])})
    sets = model_sets(names, args.ablate)
    hand = poss == "Hand"
    extra = {"hand_still_rec": hand}
    results = {"args": vars(args)}

    # ---------------- A) SHL benchmark: leave-one-SHL-user-out -------------------------
    if not args.skip_shl_cv and len(np.unique(users[shl_idx])) >= 2:
        print("\n=== A) SHL benchmark: leave-one-user-out (own data, if any, stays in training) ===")
        base = {n: np.full(len(y), -1, dtype=int) for n in sets}
        for u in np.unique(users[shl_idx]):
            te = shl_idx[users[shl_idx] == u]
            tr, w = train_set(shl_idx[users[shl_idx] != u], own_idx, y, args, rng)
            pr = fit_predict(sets, X, y, tr, w, [te], args)
            for n in sets:
                base[n][te] = pr[n][0]
            print(f"  held-out {u}: " + " | ".join(
                f"{n} acc {(pr[n][0] == y[te]).mean():.3f}" for n in sets))
        sys_, vet = postprocess_systems({n: p[is_shl] for n, p in base.items()},
                                        subset(data, is_shl), args, names)
        ysh = y[is_shl]
        allm = np.ones(len(ysh), bool)
        rows = [metric_row(n, ysh, p, allm, {"hand_still_rec": hand[is_shl]}) for n, p in sys_.items()]
        show("SHL (leave-one-user-out)", rows)
        for n, c in vet.items():
            print(f"  veto on '{n}': {int(c.sum())} windows changed walk->still "
                  f"(truly still: {int((ysh[c] == 0).sum())}, truly walking: {int((ysh[c] == 1).sum())})")
        results["shl"] = rows

    # ---------------- B) Own recordings ---------------------------------------------
    if len(own_idx):
        print("\n=== B) Your own recordings ===")
        own_users = np.unique(users[own_idx])
        mode = args.own_cv
        if mode == "auto":
            mode = "user" if len(own_users) >= 2 else "recording"
        sess = data["session"]
        group = users if mode == "user" else sess
        base_a = {n: np.full(len(y), -1, dtype=int) for n in sets}   # SHL only ("before")
        tr, w = train_set(shl_idx, np.array([], dtype=int), y, args, rng)
        pr = fit_predict(sets, X, y, tr, w, [own_idx], args)
        for n in sets:
            base_a[n][own_idx] = pr[n][0]
        sys_a, vet_a = postprocess_systems({f"{n} [SHL only]": p[is_own] for n, p in base_a.items()},
                                           subset(data, is_own), args, names)
        yo = y[is_own]
        allo = np.ones(len(yo), bool)
        show("Own data: model trained on SHL ONLY (the 'before' number)",
             [metric_row(n, yo, p, allo) for n, p in sys_a.items()])
        if mode != "none":
            base_b = {n: np.full(len(y), -1, dtype=int) for n in sets}
            groups = np.unique(group[own_idx])
            print(f"\nLeave-one-{mode}-out over {len(groups)} own group(s)...")
            for g in groups:
                te = own_idx[group[own_idx] == g]
                tr_own = own_idx[group[own_idx] != g]
                tr, w = train_set(shl_idx, tr_own, y, args, rng)
                pr = fit_predict(sets, X, y, tr, w, [te], args)
                for n in sets:
                    base_b[n][te] = pr[n][0]
            sys_b, vet_b = postprocess_systems({f"{n} [SHL+own]": p[is_own] for n, p in base_b.items()},
                                               subset(data, is_own), args, names)
            show("Own data: model trained on SHL + OTHER own recordings (the 'after' number)",
                 [metric_row(n, yo, p, allo) for n, p in sys_b.items()])
            main_model = "motion+gps"
            rows = []
            for s in np.unique(sess[is_own]):
                m = sess[is_own] == s
                for label, sysd in (("SHL only", sys_a), ("SHL+own", sys_b)):
                    key = f"{main_model} [{label}]"
                    p = sysd[key]
                    r = metric_row(f"{s}  {label}", yo, p, m)
                    r["true_still/walk/veh"] = "/".join(str(int(((yo == c) & m).sum())) for c in range(3))
                    rows.append(r)
            show("Per own recording (motion+gps, raw predictions)", rows)
            results["own"] = rows

    # ---------------- Final models --------------------------------------------------
    print("\n=== Final models: all SHL + all own data ===")
    tr, w = train_set(shl_idx, own_idx, y, args, rng)
    models = {}
    for n, cols in sets.items():
        clf = make_rf(args)
        clf.fit(X[tr][:, cols], y[tr], sample_weight=w)
        models[n] = {"model": clf, "feature_names": names[cols]}
    imp = sorted(zip(names, models["motion+gps"]["model"].feature_importances_), key=lambda x: -x[1])[:15]
    print("Top features (motion+gps):")
    for n, v in imp:
        print(f"  {n:18s} {v:.4f}")
    joblib.dump({"models": models, "classes": CLASSES, "fs": FS, "win": WIN, "stride": args.stride,
                 "decimation": args.decimation, "feature_names": names, "n_base": N_BASE,
                 "veto": {"disp_m": args.veto_disp_m, "max_acc": args.veto_max_acc},
                 "smooth_k": args.smooth_k}, out / "har_rf_v3.joblib")
    results["top_features"] = imp
    with open(out / "results_v3.json", "w") as f:
        json.dump(clean(results), f, indent=2, allow_nan=False)
    np.savez_compressed(out / "features_all_v3.npz", **data)
    print(f"\nSaved model and results to {out}/  (total {time.time() - t0:.0f}s)")


if __name__ == "__main__":
    main()
```

---

## 18. Source code: `check_recording.py`

Save this as `check_recording.py` in the same folder as `train_har_v3.py` (it imports from it).

```python
#!/usr/bin/env python3
"""
Diagnose ONE recording from the recorder app, window by window.

Shows for every valid window: the true label, the model's probabilities and predictions
(motion-only and motion+GPS), whether the GPS veto would change it, and the key features that
separate "phone moving" from "person walking". It also compares your recording's feature
medians with SHL windows of the same phone position, so you can see WHY a window was
mis-classified (domain shift, no GPS, fidgeting, ...).

Put it next to train_har_v3.py. Usage:

  # recording labelled correctly in the app
  python check_recording.py --session OWN_DATA/User1/121226_2245_Hand --model har_out_v3/har_rf_v3.joblib

  # whole recording was ONE known activity (labels messy): force the label, ignore edges
  python check_recording.py --session OWN_DATA/User1/121226_2245_Hand --model har_out_v3/har_rf_v3.joblib \
        --force-label still --trim-s 5

  # compare with SHL medians (the cache written by train_har_v3.py)
  python check_recording.py --session ... --model ... --reference har_out_v3/features_shl_v3.npz
"""
import argparse
from pathlib import Path

import joblib
import numpy as np
import pandas as pd

from train_har_v3 import (CLASSES, GPS_NAMES, OWN_COARSE, apply_veto, find_sessions, gps_features,
                          load_fixes, make_lut, make_windows, motion_features_chunked, read_table,
                          smooth_predictions)

KEY_FEATURES = ["std_a_mag", "v_std", "h_rms", "v_r_gait", "v_peakiness", "v_acpeak", "rot_trans",
                "tilt_delta", "jerk_rms", "gyro_rms", "gps_disp15", "gps_acc_med", "gps_nfix15"]


def detect_position(sdir):
    for p in ("Hand", "Bag", "Hips", "Torso"):
        if (sdir / f"{p}_Motion.txt").exists():
            return p
    raise SystemExit(f"No <Position>_Motion.txt found in {sdir}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("--session", required=True, help="a session folder (contains Label.txt)")
    ap.add_argument("--model", default="har_out_v3/har_rf_v3.joblib")
    ap.add_argument("--position", default=None)
    ap.add_argument("--force-label", choices=CLASSES, default=None,
                    help="treat the WHOLE recording as this class (ignores Label.txt)")
    ap.add_argument("--trim-s", type=float, default=0.0, help="ignore this many seconds at both ends")
    ap.add_argument("--max-rows", type=int, default=40)
    ap.add_argument("--reference", default=None, help="features_shl_v3.npz for SHL comparison")
    args = ap.parse_args()

    bundle = joblib.load(args.model)
    names = bundle["feature_names"]
    sess = find_sessions(args.session)
    if len(sess) != 1:
        raise SystemExit(f"Give exactly one session folder; found {len(sess)}.")
    sdir = sess[0]
    pos = args.position or detect_position(sdir)
    force = CLASSES.index(args.force_label) if args.force_label else None
    label_df = None
    if force is None:
        label_df = read_table(sdir / "Label.txt", usecols=[1, 2, 4])
    out = make_windows(sdir, pos, label_df, make_lut(OWN_COARSE), bundle["stride"],
                       bundle["decimation"], force_class=force, trim_s=args.trim_s)
    if out is None:
        raise SystemExit("No valid windows. Labels may change too often (a window needs ONE label for "
                         "2.56 s), or the recording is too short. Try --force-label with --trim-s 5.")
    mf, mnames = motion_features_chunked(out["W"])
    fix = load_fixes(sdir, pos)
    X = np.concatenate([mf, gps_features(fix, out["t_end"])], axis=1)
    assert mnames + GPS_NAMES == names, "feature names differ from the model: rebuild/retrain with v3"
    y = out["y"].astype(int)
    n = len(y)
    t_s = (out["t_start"] - out["t_start"][0]) / 1000.0

    preds, probs = {}, {}
    for name, mdl in bundle["models"].items():
        cols = [names.index(f) for f in mdl["feature_names"]]
        preds[name] = mdl["model"].predict(X[:, cols]).astype(int)
        probs[name] = mdl["model"].predict_proba(X[:, cols])
    best = "motion+gps"
    veto_cfg = bundle["veto"]
    vetoed, vmask = apply_veto(preds[best], X, names, veto_cfg["disp_m"], veto_cfg["max_acc"])
    seq = out["seq"].astype(np.int64)
    gcode = np.zeros(n, dtype=int)
    k = bundle["smooth_k"][0] if bundle["smooth_k"] else 10

    print(f"\nRecording: {sdir.name} | position: {pos} | valid windows: {n} "
          f"({n * 1.28:.0f} s of data) | labels: "
          f"{'forced ' + args.force_label if force is not None else 'from Label.txt'}")
    print("True classes in valid windows:", {CLASSES[c]: int((y == c).sum()) for c in range(3)})
    has_gps = X[:, names.index("gps_has")]
    print(f"GPS: {int((has_gps == 1).sum())}/{n} windows have >= 2 fixes in the last 15 s | "
          f"median accuracy {np.median(X[has_gps == 1, names.index('gps_acc_med')]) if (has_gps == 1).any() else float('nan'):.1f} m")
    if not (has_gps == 1).any():
        print("  -> No usable GPS in this recording. GPS features (and the veto) cannot help here; "
              "the model must rely on motion features only. This is common indoors.")

    rows = []
    for i in range(min(n, args.max_rows)):
        r = {"t_s": round(float(t_s[i]), 1), "true": CLASSES[y[i]]}
        for name in preds:
            r[f"pred {name}"] = CLASSES[preds[name][i]]
        pr = probs[best][i]
        r["P(still/walk/veh)"] = "/".join(f"{v:.2f}" for v in pr)
        r["veto"] = "walk->still" if vmask[i] else ""
        for f in ["v_std", "v_r_gait", "v_acpeak", "rot_trans", "gps_disp15", "gps_nfix15"]:
            r[f] = round(float(X[i, names.index(f)]), 2)
        rows.append(r)
    print(f"\nFirst {len(rows)} windows (window = 2.56 s, new window every 1.28 s):")
    print(pd.DataFrame(rows).to_string(index=False))

    summary = []
    systems = {f"{m}": p for m, p in preds.items()}
    systems[f"{best} +veto"] = vetoed
    systems[f"{best} smooth{k}"] = smooth_predictions(preds[best], gcode, seq, k)
    systems[f"{best} +veto smooth{k}"] = smooth_predictions(vetoed, gcode, seq, k)
    for name, p in systems.items():
        r = {"system": name, "accuracy": float((p == y).mean())}
        for c in range(3):
            r[f"pred_{CLASSES[c]}"] = int((p == c).sum())
        for c in range(3):
            sel = y == c
            r[f"{CLASSES[c]}_recall"] = float((p[sel] == c).mean()) if sel.any() else None
        summary.append(r)
    df = pd.DataFrame(summary)
    for c in df.columns:
        if c.endswith("recall") or c == "accuracy":
            df[c] = df[c].map(lambda v: "-" if v is None else f"{v:.3f}")
    print("\nSummary (counts are windows):")
    print(df.to_string(index=False))

    ref_path = Path(args.reference) if args.reference else None
    if ref_path and ref_path.exists():
        ref = dict(np.load(ref_path, allow_pickle=False))
        rn = [str(x) for x in ref["feature_names"]]
        rows = []
        for f in KEY_FEATURES:
            if f not in rn:
                continue
            r = {"feature": f, "this recording": round(float(np.median(X[:, names.index(f)])), 3)}
            for c in (0, 1):
                m = (ref["pos"] == pos) & (ref["y"].astype(int) == c)
                if m.any():
                    r[f"SHL {pos} {CLASSES[c]}"] = round(float(np.median(ref["X"][m, rn.index(f)])), 3)
            rows.append(r)
        print(f"\nFeature medians: this recording vs SHL windows at position {pos}:")
        print(pd.DataFrame(rows).to_string(index=False))
        print("Read it like this: if the recording's values look like SHL 'walk' (not SHL 'still') "
              "even though you stood still, the phone movement itself imitates walking and the model "
              "needs your kind of data in training.")
    elif args.reference:
        print(f"\n(reference file {args.reference} not found)")


if __name__ == "__main__":
    main()
```
