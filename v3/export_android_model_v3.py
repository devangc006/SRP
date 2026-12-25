#!/usr/bin/env python3
"""
Export the trained v3 motion+gps Random Forest (v3/har_out_v3_final/har_rf_v3.joblib)
for the BeatRecorder Android app.

Writes:
  recorder/android/app/src/main/assets/har_v3_rf.bin
  recorder/android/app/src/test/resources/har_golden_v3.json

Binary layout (little-endian, magic "HARRF002"):
  magic "HARRF002" (8 bytes)
  int32 fs, win, stride, nFeatures, nClasses, smoothK
  for each class:   int32 len, utf8 bytes
  for each feature: int32 len, utf8 bytes
  int32 nTrees
  per tree: int32 nNodes, int32 nLeaves
            int16 feature[nNodes]   (-1 = leaf)
            float64 threshold[nNodes]
            int32 left[nNodes]      (leaf: index into leaf table)
            int32 right[nNodes]
            float64 leafProba[nLeaves * nClasses]
"""
import json
import struct
import sys
from pathlib import Path

import joblib
import numpy as np

V3_DIR = Path(__file__).resolve().parent
ROOT = V3_DIR.parent
sys.path.insert(0, str(V3_DIR))
import train_har_v3 as V  # noqa: E402

MODEL = V3_DIR / "har_out_v3_final" / "har_rf_v3.joblib"
ASSET = ROOT / "recorder" / "android" / "app" / "src" / "main" / "assets" / "har_v3_rf.bin"
GOLDEN = ROOT / "recorder" / "android" / "app" / "src" / "test" / "resources" / "har_golden_v3.json"


def write_model(bundle, path):
    info = bundle["models"]["motion+gps"]
    clf = info["model"]
    names = [str(n) for n in info["feature_names"]]
    assert list(clf.classes_) == [0, 1, 2]
    assert bundle["decimation"] == "pairmean", f"Expected pairmean, got {bundle['decimation']}"
    smooth_k = int(bundle["smooth_k"][0]) if bundle.get("smooth_k") else 10

    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        f.write(b"HARRF002")
        f.write(struct.pack(
            "<6i",
            int(bundle["fs"]),
            int(bundle["win"]),
            int(bundle["stride"]),
            len(names),
            len(bundle["classes"]),
            smooth_k,
        ))
        for s in list(bundle["classes"]) + names:
            b = s.encode("utf-8")
            f.write(struct.pack("<i", len(b)) + b)
        f.write(struct.pack("<i", len(clf.estimators_)))
        for est in clf.estimators_:
            t = est.tree_
            leaf = t.children_left == -1
            leaf_idx = np.cumsum(leaf) - 1
            feat = np.where(leaf, -1, t.feature).astype("<i2")
            thr = np.where(leaf, 0.0, t.threshold).astype("<f8")
            left = np.where(leaf, leaf_idx, t.children_left).astype("<i4")
            right = np.where(leaf, leaf_idx, t.children_right).astype("<i4")
            val = t.value[leaf, 0, :].astype(np.float64)
            val = val / val.sum(axis=1, keepdims=True)
            f.write(struct.pack("<ii", t.node_count, int(leaf.sum())))
            for arr in (feat, thr, left, right, val.astype("<f8")):
                f.write(arr.tobytes())
    return names


def write_golden(bundle, names, path, n_cases=8):
    """Export real 256-sample @ 100 Hz windows + trailing GPS fixes + Python answers."""
    clf = bundle["models"]["motion+gps"]["model"]
    own_root = V3_DIR / "OWN_DATA" / "User1"
    sessions = sorted(p for p in own_root.iterdir() if p.is_dir() and (p / "Label.txt").exists())
    cases = []

    for idx, sdir in enumerate(sessions):
        pos = next(p for p in ("Hand", "Bag", "Hips", "Torso")
                   if (sdir / f"{p}_Motion.txt").exists())
        m = V.read_table(sdir / f"{pos}_Motion.txt", usecols=list(range(7))).to_numpy()
        if len(m) < 4000:
            continue
        fix = V.load_fixes(sdir, pos)
        # Pick a clean 256-sample (2.56 s) slice in the middle of the recording
        start = 3000
        raw256 = m[start:start + 256]
        t_end = float(raw256[-1, 0])
        sig50 = raw256[:, 1:7].reshape(128, 2, 6).mean(axis=1).astype(np.float32)
        mf, mnames = V.motion_features(sig50[None])
        # Include both GPS-present and no-GPS (indoor fallback) test cases
        use_fix = fix if (idx % 4 != 3) else None
        gf = V.gps_features(use_fix, np.array([t_end]))
        X = np.concatenate([mf, gf], axis=1)
        assert mnames + V.GPS_NAMES == names
        proba = clf.predict_proba(X)[0]

        if use_fix is not None:
            mask = (use_fix[:, 0] > t_end - 20000.0) & (use_fix[:, 0] <= t_end + 5000.0)
            fix_rows = use_fix[mask].tolist()
        else:
            fix_rows = []

        cases.append({
            "recording": sdir.name,
            "raw256": raw256.tolist(),
            "gps": fix_rows,
            "t_end": t_end,
            "features": X[0].astype(float).tolist(),
            "proba": proba.tolist(),
            "pred": int(proba.argmax()),
        })
        if len(cases) >= n_cases:
            break

    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"feature_names": names, "cases": cases}))
    return len(cases)


def main():
    bundle = joblib.load(MODEL)
    names = write_model(bundle, ASSET)
    print(f"model  -> {ASSET}  ({ASSET.stat().st_size / 1e6:.1f} MB, {len(names)} features)")
    n = write_golden(bundle, names, GOLDEN)
    print(f"golden -> {GOLDEN}  ({n} cases)")


if __name__ == "__main__":
    main()
