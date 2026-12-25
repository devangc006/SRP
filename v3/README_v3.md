# HAR model v3 (separate from v2)

Everything for v3 lives in this folder. **v2 is not touched**: `../train_har_v2.py`, `../test_har.py`,
`../har_out_v2/`, `../deploy/` and the Android app's on-device v2 model keep working as before.

| File | Purpose |
|---|---|
| `train_har_v3.py` | v3 training and evaluation (111 motion + 11 causal GPS features), copied unchanged from the documentation |
| `check_recording.py` | diagnose one recording window by window |
| `import_recordings.py` | copy recorder-app sessions into `OWN_DATA/User<N>/<session>/` (originals untouched) |
| `HAR_model_v3_documentation.md` | full v3 documentation |

> **Status:** no v3 model has been trained yet (on purpose: own data is still being collected).
> The code was only checked to run: one real recording gives 204 windows × 122 finite features.

## Folders that will be created later

```
v3/
  OWN_DATA/User<N>/<session>/   own recordings used for training   (import_recordings.py)
  OWN_TEST/User<N>/<session>/   people kept OUT of training (final honest test)
  har_out_v3_shl/               SHL-only baseline model + SHL feature cache
  har_out_v3_final/             final model: SHL + own data
```

Run every command below **from this folder** with the venv active:

```bash
cd ~/Desktop/har_project/v3
source ../venv/bin/activate
```

## Step 1 — collect your data (now)

Record with the BeatRecorder app (Mode A, ~150 s per item); see section 9 of the documentation
for the list (hand still: stable / shaking / turning / wrist / typing, hand walking, hips still/walk,
vehicle rides ≥ 10 min). Use a different participant ID for every person, and keep 1–2 people
completely separate for testing.

## Step 2 — import the recordings

```bash
adb pull /sdcard/Android/data/com.beatrecorder.app/files/Recordings ~/Downloads/Recordings
python import_recordings.py ~/Downloads/Recordings --dry-run          # check first
python import_recordings.py ~/Downloads/Recordings                    # -> OWN_DATA
python import_recordings.py ~/Downloads/TestPeople --dest OWN_TEST    # test people only
```

ZIPs made with "Share ZIP" also work: `python import_recordings.py ~/Downloads/*.zip`.
Sessions must have been exported in the app (they need `Label.txt` and `<Pos>_Motion.txt`).

The 12 sessions already in `../` (participant 1) can be imported the same way when you want them:
`python import_recordings.py ../1*_Hand ../1*_Hips`

## Step 3 — train (only when the data is ready)

```bash
# a) SHL-only baseline (builds the SHL feature cache, the slow part)
python train_har_v3.py --shl-root ../SHL_all --out-dir har_out_v3_shl --ablate

# b) final model: SHL + own data (reuse the cache)
mkdir -p har_out_v3_final
cp har_out_v3_shl/features_shl_v3.npz har_out_v3_final/
python train_har_v3.py --shl-root ../SHL_all --own-root OWN_DATA --out-dir har_out_v3_final --ablate
#    only one participant so far:  add  --own-cv recording
```

The script prints the "SHL only" (before) and "SHL + other own recordings" (after) tables on your data.

## Step 4 — test on people not used in training

```bash
for d in OWN_TEST/User*/*/; do
  python check_recording.py --session "$d" --model har_out_v3_final/har_rf_v3.joblib \
      --reference har_out_v3_final/features_shl_v3.npz
done
```

## Notes

- v3 models (`har_rf_v3.joblib`) are **not compatible** with v2 tools (`test_har.py`, `deploy/`,
  `episode_eval.py`, the app's `har_motion_rf.bin`).
- Putting v3 on the phone needs its own export + Kotlin port of the 14 new motion features, the
  pair-mean downsampling and the 11 GPS features — to be done after v3 is trained and shown to be
  better than v2.
