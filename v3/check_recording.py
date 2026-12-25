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
