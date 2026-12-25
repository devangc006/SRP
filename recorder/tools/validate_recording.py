#!/usr/bin/env python3
"""
Validate BeatRecorder SHL-format session folders (v1.0 and v1.1).
Uses Python 3, numpy, and pandas only.
"""

import json
import sys
from pathlib import Path
import numpy as np
import pandas as pd

VALID_COARSE = {0, 1, 2, 5, 6, 9, 10}
VALID_FINE = {0, 1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 20, 21, 22}


def find_session_dirs(target: Path):
    if (target / "Label.txt").exists() or (target / "00inf.txt").exists():
        return [target]
    sessions = []
    for label_file in sorted(target.glob("User*/*/Label.txt")):
        sessions.append(label_file.parent)
    if not sessions:
        for inf_file in sorted(target.glob("*/*/00inf.txt")):
            sessions.append(inf_file.parent)
    return sessions


def compute_usable_windows_from_label(coarse_arr: np.ndarray):
    """Compute usable 50 Hz / 128-sample / stride-64 windows from 100 Hz coarse labels."""
    c50 = coarse_arr[::2]
    counts = {"still": 0, "walking": 0, "vehicle": 0}
    cls_map = {1: "still", 2: "walking", 5: "vehicle", 6: "vehicle", 9: "vehicle", 10: "vehicle"}
    n = len(c50)
    for start in range(0, n - 128 + 1, 64):
        win = c50[start : start + 128]
        first = int(win[0])
        if first not in cls_map:
            continue
        target_cls = cls_map[first]
        if all(cls_map.get(int(x)) == target_cls for x in win):
            counts[target_cls] += 1
    secs = {k: round(v * 1.28, 2) for k, v in counts.items()}
    return counts, secs


def validate_v11_session_json(meta: dict, position: str, errors: list):
    is_v11 = str(meta.get("appVersion", "")).startswith("1.1")

    def check_field(key, expected_type, required_in_v11=True, allowed_values=None):
        if key not in meta or meta[key] is None:
            if is_v11 and required_in_v11:
                errors.append(f"session.json missing v1.1 field: {key}")
            return
        val = meta[key]
        if not isinstance(val, expected_type):
            errors.append(
                f"session.json field '{key}' has type {type(val).__name__}, expected {expected_type}"
            )
            return
        if allowed_values is not None and val not in allowed_values:
            errors.append(
                f"session.json field '{key}' has invalid value '{val}', expected one of {allowed_values}"
            )

    check_field("environment", str, required_in_v11=True, allowed_values={"indoor", "outdoor"})
    check_field("posture", str, required_in_v11=True, allowed_values={"standing", "sitting"})
    check_field(
        "hand",
        str,
        required_in_v11=True,
        allowed_values={"left", "right", "both", "not_applicable"},
    )
    check_field(
        "handCondition",
        str,
        required_in_v11=(position.lower() == "hand"),
    )
    check_field("protocolItemId", str, required_in_v11=False)
    check_field("purpose", str, required_in_v11=True, allowed_values={"training", "final_test"})
    check_field("labelChangesPerMin", (int, float), required_in_v11=True)
    check_field("batterySampleCount", int, required_in_v11=True)
    check_field("activitySampleCount", int, required_in_v11=True)

    # usableWindowsPerClass & usableSecondsPerClass
    check_field("usableWindowsPerClass", dict, required_in_v11=True)
    if isinstance(meta.get("usableWindowsPerClass"), dict):
        for k, v in meta["usableWindowsPerClass"].items():
            if not isinstance(k, str) or not isinstance(v, int):
                errors.append(f"session.json usableWindowsPerClass['{k}'] must be int")

    check_field("usableSecondsPerClass", dict, required_in_v11=True)
    if isinstance(meta.get("usableSecondsPerClass"), dict):
        for k, v in meta["usableSecondsPerClass"].items():
            if not isinstance(k, str) or not isinstance(v, (int, float)):
                errors.append(f"session.json usableSecondsPerClass['{k}'] must be numeric")

    # gpsQuality
    check_field("gpsQuality", dict, required_in_v11=True)
    if isinstance(meta.get("gpsQuality"), dict):
        gq = meta["gpsQuality"]
        for req_k, req_t in [
            ("coveragePct", (int, float)),
            ("medianAccuracyM", (int, float)),
            ("fixCount", int),
            ("rating", str),
        ]:
            if req_k not in gq or not isinstance(gq[req_k], req_t):
                errors.append(f"session.json gpsQuality.{req_k} missing or wrong type")
        if gq.get("rating") not in {"good", "poor", "none"}:
            errors.append(f"session.json gpsQuality.rating invalid: {gq.get('rating')}")


def validate_session(session_dir: Path) -> bool:
    errors = []
    warnings = []

    position = session_dir.name.split("_")[-1]
    required_files = [
        "00inf.txt",
        "Label.txt",
        f"{position}_Motion.txt",
        f"{position}_Location.txt",
        f"{position}_Battery.txt",
        "session.json",
    ]
    for fname in required_files:
        if not (session_dir / fname).exists():
            errors.append(f"Missing required file: {fname}")

    if errors:
        print(f"=== {session_dir} ===")
        for e in errors:
            print(f"  ERROR: {e}")
        print("Result: FAIL\n")
        return False

    motion_path = session_dir / f"{position}_Motion.txt"
    label_path = session_dir / "Label.txt"
    loc_path = session_dir / f"{position}_Location.txt"
    bat_path = session_dir / f"{position}_Battery.txt"

    motion_df = pd.read_csv(motion_path, sep=r"\s+", header=None)
    label_df = pd.read_csv(label_path, sep=r"\s+", header=None)

    if motion_df.shape[1] != 23:
        errors.append(f"Motion has {motion_df.shape[1]} columns, expected 23")
    if label_df.shape[1] != 8:
        errors.append(f"Label has {label_df.shape[1]} columns, expected 8")

    if motion_df.shape[0] != label_df.shape[0]:
        errors.append(
            f"Row count mismatch: Motion={motion_df.shape[0]}, Label={label_df.shape[0]}"
        )
    elif not np.array_equal(motion_df.iloc[:, 0].values, label_df.iloc[:, 0].values):
        errors.append("Motion and Label time columns do not match")

    # Time step check (exactly 10 ms)
    times = motion_df.iloc[:, 0].values
    if len(times) > 1:
        diffs = np.diff(times)
        if not np.all(diffs == 10):
            bad = int(np.sum(diffs != 10))
            errors.append(f"Motion time steps are not all 10 ms ({bad} non-10ms steps)")

    # NaN / Inf check
    motion_vals = motion_df.to_numpy(dtype=np.float64)
    if not np.all(np.isfinite(motion_vals)):
        errors.append("Motion contains NaN or Inf values")
    label_vals = label_df.to_numpy(dtype=np.float64)
    if not np.all(np.isfinite(label_vals)):
        errors.append("Label contains NaN or Inf values")

    # Gravity magnitude check on low-variance windows (2s = 200 samples)
    if motion_df.shape[1] >= 4 and len(motion_df) >= 200:
        acc = motion_df.iloc[:, 1:4].to_numpy(dtype=np.float64)
        mag = np.linalg.norm(acc, axis=1)
        win = 200
        n_win = len(mag) // win
        low_var_mags = []
        for i in range(n_win):
            seg = mag[i * win : (i + 1) * win]
            if np.var(seg) < 0.5:
                low_var_mags.append(np.median(seg))
        if low_var_mags:
            med_mag = float(np.median(low_var_mags))
            if not (9.0 <= med_mag <= 10.6):
                errors.append(
                    f"Median low-variance accel magnitude {med_mag:.2f} m/s^2 outside [9.0, 10.6]"
                )
        else:
            med_mag = float(np.median(mag))
            if not (8.5 <= med_mag <= 11.5):
                warnings.append(f"Overall median accel magnitude {med_mag:.2f} m/s^2")

    # Label code checks
    coarse_set = set(label_df.iloc[:, 1].astype(int).unique())
    fine_set = set(label_df.iloc[:, 2].astype(int).unique())
    if not coarse_set.issubset(VALID_COARSE):
        errors.append(f"Invalid coarse labels: {coarse_set - VALID_COARSE}")
    if not fine_set.issubset(VALID_FINE):
        errors.append(f"Invalid fine labels: {fine_set - VALID_FINE}")

    # Location checks
    gps_fix_count = 0
    if loc_path.stat().st_size > 0:
        loc_df = pd.read_csv(loc_path, sep=r"\s+", header=None)
        if loc_df.shape[1] != 7:
            errors.append(f"Location has {loc_df.shape[1]} columns, expected 7")
        else:
            gps_fix_count = len(loc_df)
            loc_times = loc_df.iloc[:, 0].values
            if len(loc_times) > 1 and np.any(np.diff(loc_times) < 0):
                errors.append("Location timestamps are not non-decreasing")
            acc_col = loc_df.iloc[:, 3].values
            lat_col = loc_df.iloc[:, 4].values
            lon_col = loc_df.iloc[:, 5].values
            if np.any(acc_col <= 0):
                errors.append("Location accuracy <= 0 found")
            if np.any((lat_col < -90) | (lat_col > 90)):
                errors.append("Location latitude out of [-90, 90]")
            if np.any((lon_col < -180) | (lon_col > 180)):
                errors.append("Location longitude out of [-180, 180]")

    # Battery check
    if bat_path.stat().st_size > 0:
        bat_df = pd.read_csv(bat_path, sep=r"\s+", header=None)
        if bat_df.shape[1] != 5:
            errors.append(f"Battery has {bat_df.shape[1]} columns, expected 5")

    with open(session_dir / "session.json", "r", encoding="utf-8") as f:
        meta = json.load(f)

    validate_v11_session_json(meta, position, errors)

    duration_s = len(times) * 0.01
    label_counts = label_df.iloc[:, 1].value_counts().to_dict()
    label_secs = {int(k): round(int(v) * 0.01, 2) for k, v in sorted(label_counts.items())}
    gps_cov = meta.get("gpsCoveragePct", 0.0)
    gap_count = meta.get("gapCount", 0)
    usable_win, usable_sec = compute_usable_windows_from_label(
        label_df.iloc[:, 1].astype(int).to_numpy()
    )

    print(f"=== {session_dir} ===")
    print(f"  Duration       : {duration_s:.2f} s ({len(times)} rows)")
    print(f"  Purpose / Env  : {meta.get('purpose', 'n/a')} / {meta.get('environment', 'n/a')}")
    print(f"  Label seconds  : {label_secs}")
    print(f"  Usable windows : {usable_win} -> {usable_sec} s")
    print(f"  GPS coverage   : {gps_cov:.1f}% ({gps_fix_count} fixes)")
    print(f"  Gaps (>200ms)  : {gap_count}")
    for w in warnings:
        print(f"  WARNING        : {w}")
    for e in errors:
        print(f"  ERROR          : {e}")

    passed = len(errors) == 0
    print(f"Result: {'PASS' if passed else 'FAIL'}\n")
    return passed


def main():
    if len(sys.argv) < 2:
        print("Usage: python3 tools/validate_recording.py <session_or_recordings_dir>")
        sys.exit(2)

    target = Path(sys.argv[1])
    if not target.exists():
        print(f"Path not found: {target}")
        sys.exit(2)

    sessions = find_session_dirs(target)
    if not sessions:
        print(f"No sessions found under {target}")
        sys.exit(1)

    all_ok = True
    for s in sessions:
        if not validate_session(s):
            all_ok = False

    sys.exit(0 if all_ok else 1)


if __name__ == "__main__":
    main()
