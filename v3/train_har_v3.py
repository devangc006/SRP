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
