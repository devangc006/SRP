#!/usr/bin/env python3
"""
Copy BeatRecorder (recorder app) sessions into the folder layout train_har_v3.py expects:

    v3/OWN_DATA/User<N>/<session>/{Label.txt, <Pos>_Motion.txt, <Pos>_Location.txt, ...}

Sources can be any mix of:
  - the phone's Recordings folder (adb pull .../files/Recordings ./Recordings)
  - single session folders (e.g. ../141226_1912_Hips)
  - session .zip files made with "Share ZIP" in the app

The participant number is read from session.json ("participantId"), then 00inf.txt, then --user.
Files are COPIED (originals are never changed). The raw/ subfolder is skipped (not needed).

Examples (run from the v3 folder):
  python import_recordings.py ~/Downloads/Recordings                  # -> OWN_DATA
  python import_recordings.py ../141226_1912_Hips ../121226_2245_Hand  # loose sessions
  python import_recordings.py ~/Downloads/*.zip --dest OWN_TEST        # final-test people
  python import_recordings.py ~/Downloads/Recordings --dry-run         # only show what would happen
"""
import argparse
import json
import shutil
import tempfile
import zipfile
from pathlib import Path

import numpy as np
import pandas as pd

KEEP_SUFFIXES = ("_Motion.txt", "_Location.txt", "_API.txt", "_Speed.txt", "_Battery.txt")
KEEP_NAMES = ("Label.txt", "00inf.txt", "session.json", "edits.json")
CLASS_OF = {1: "still", 2: "walk", 5: "vehicle", 6: "vehicle", 9: "vehicle", 10: "vehicle"}


def find_sessions(root):
    root = Path(root)
    if (root / "Label.txt").exists():
        return [root]
    return sorted(p.parent for p in root.rglob("Label.txt") if p.parent.name != "raw")


def participant_of(sdir, fallback):
    sj = sdir / "session.json"
    if sj.exists():
        try:
            pid = json.loads(sj.read_text()).get("participantId")
            if pid is not None:
                return int(pid)
        except Exception:
            pass
    inf = sdir / "00inf.txt"
    if inf.exists():
        try:
            first = inf.read_text().split()[0]
            return int("".join(ch for ch in first if ch.isdigit()))
        except Exception:
            pass
    if sdir.parent.name.startswith("User"):
        digits = "".join(ch for ch in sdir.parent.name if ch.isdigit())
        if digits:
            return int(digits)
    return fallback


def label_summary(sdir):
    try:
        lab = pd.read_csv(sdir / "Label.txt", sep=r"\s+", header=None, usecols=[1]).iloc[:, 0]
    except Exception:
        return "Label.txt unreadable"
    counts = {}
    for code, n in lab.value_counts().items():
        name = CLASS_OF.get(int(code), "ignored" if int(code) else "null")
        counts[name] = counts.get(name, 0) + n / 100.0
    return ", ".join(f"{k} {v:.0f}s" for k, v in sorted(counts.items()))


def copy_session(sdir, dest_root, user, dry):
    positions = [p.name[: -len("_Motion.txt")] for p in sdir.glob("*_Motion.txt")]
    if not positions:
        return None, "no <Pos>_Motion.txt (session not exported? open it in the app first)"
    target = dest_root / f"User{user}" / sdir.name
    if dry:
        return target, "would copy"
    target.mkdir(parents=True, exist_ok=True)
    for f in sdir.iterdir():
        if f.is_file() and (f.name in KEEP_NAMES or f.name.endswith(KEEP_SUFFIXES)):
            shutil.copy2(f, target / f.name)
    return target, "copied"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("sources", nargs="+", help="Recordings folders, session folders or .zip files")
    ap.add_argument("--dest", default=str(Path(__file__).resolve().parent / "OWN_DATA"),
                    help="OWN_DATA (training) or OWN_TEST (people kept out of training)")
    ap.add_argument("--user", type=int, default=1, help="participant number if none is found")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    dest = Path(args.dest)
    tmp = Path(tempfile.mkdtemp(prefix="har_import_"))
    sessions = []
    for s in args.sources:
        p = Path(s).expanduser()
        if p.suffix.lower() == ".zip" and p.is_file():
            out = tmp / p.stem
            with zipfile.ZipFile(p) as z:
                z.extractall(out)
            sessions += find_sessions(out)
        elif p.is_dir():
            sessions += find_sessions(p)
        else:
            print(f"skip {p}: not a folder or .zip")

    if not sessions:
        raise SystemExit("No sessions (folders with Label.txt) found.")
    print(f"Found {len(sessions)} session(s); destination: {dest}\n")
    done = 0
    for sdir in sessions:
        user = participant_of(sdir, args.user)
        target, msg = copy_session(sdir, dest, user, args.dry_run)
        done += target is not None and not args.dry_run
        print(f"  User{user}  {sdir.name:24s} {msg:12s} [{label_summary(sdir)}]")
    shutil.rmtree(tmp, ignore_errors=True)
    print(f"\n{done} session(s) copied." if not args.dry_run else "\nDry run: nothing copied.")
    if not args.dry_run and done:
        print("Next: python train_har_v3.py --shl-root ../SHL_all --own-root OWN_DATA "
              "--out-dir har_out_v3_final --ablate   (see README_v3.md)")


if __name__ == "__main__":
    main()
