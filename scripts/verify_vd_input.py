#!/usr/bin/env python3
"""Deterministic virtual-display input check (device-side injection).

Synthetic PC mouse/keyboard events (SendInput) proved unreliable for
verifying the host's input paths across mixed-DPI monitors. This harness
bypasses the PC side entirely: it taps/types on the VD with
`adb shell input -d <displayId>` and verifies the result from a VD
screencap (`screencap -d <surfaceFlingerId>`), so a PASS here isolates
host-side regressions from OS coordinate translation.

Usage:
  python verify_vd_input.py --display-id 35 --sf-id 1152921504... \
      [--width 1024 --height 640] [--text hi] [--tap-frac 0.35,0.83]

Without --width/--height the VD size is read from `wm size -d`.
Screencaps land in logs/verify_vd_before.png / _after.png; with Pillow
installed the field region is diffed and PASS/FAIL printed. Without
Pillow it just saves the pngs for eyeball comparison.
"""
import argparse
import subprocess
import sys
import time


def adb(adb_exe, serial, *args, timeout=30):
    cmd = [adb_exe]
    if serial:
        cmd += ["-s", serial]
    cmd += list(args)
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)


def vd_size(adb_exe, serial, display_id, w, h):
    if w and h:
        return w, h
    out = adb(adb_exe, serial, "shell", "wm", "size", "-d", str(display_id)).stdout
    for line in out.splitlines():
        if "Physical size:" in line:
            dims = line.split(":", 1)[1].strip().split("x")
            return int(dims[0]), int(dims[1])
    # Fallback: probe the screencap itself.
    return w, h


def shot(adb_exe, serial, sf_id, local_path):
    adb(adb_exe, serial, "shell", "screencap", "-d", str(sf_id), "-p", "/sdcard/verify_vd.png")
    adb(adb_exe, serial, "pull", "/sdcard/verify_vd.png", local_path)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--adb", default=r"dist/scrcpy-win64/adb.exe")
    ap.add_argument("--serial", default=None)
    ap.add_argument("--display-id", required=True, type=int, help="VD displayId (e.g. from dumpsys)")
    ap.add_argument("--sf-id", required=True, help="SurfaceFlinger display id (64-bit, from dumpsys SurfaceFlinger --display-id)")
    ap.add_argument("--width", type=int)
    ap.add_argument("--height", type=int)
    ap.add_argument("--text", default="hi")
    ap.add_argument("--tap-frac", default="0.50,0.85", help="x,y fractions of VD size to tap (message field; layout-dependent — override per app/VD size)")
    ap.add_argument("--out-dir", default="logs")
    args = ap.parse_args()

    w, h = vd_size(args.adb, args.serial, args.display_id, args.width, args.height)
    if not w or not h:
        print("FAIL: could not determine VD size; pass --width/--height", file=sys.stderr)
        return 2
    fx, fy = (float(v) for v in args.tap_frac.split(","))
    tx, ty = int(fx * w), int(fy * h)
    print(f"VD {w}x{h}, tapping ({tx},{ty}), typing {args.text!r}")

    before = f"{args.out_dir}/verify_vd_before.png"
    after = f"{args.out_dir}/verify_vd_after.png"
    shot(args.adb, args.serial, args.sf_id, before)

    adb(args.adb, args.serial, "shell", "input", "-d", str(args.display_id), "tap", str(tx), str(ty))
    time.sleep(1.0)
    adb(args.adb, args.serial, "shell", "input", "-d", str(args.display_id), "text", args.text)
    time.sleep(1.0)
    shot(args.adb, args.serial, args.sf_id, after)

    try:
        from PIL import Image, ImageChops
    except ImportError:
        print(f"Saved {before} / {after} (install Pillow for automatic diff)")
        return 0

    a = Image.open(before).convert("RGB")
    b = Image.open(after).convert("RGB")
    if a.size != (w, h):
        w, h = a.size
    # Message-field region: lower-center band above the app nav bar.
    box = (int(w * 0.08), int(h * 0.77), int(w * 0.88), int(h * 0.92))
    diff = ImageChops.difference(a.crop(box), b.crop(box))
    changed = sum(1 for px in diff.getdata() if px != (0, 0, 0))
    print(f"field-region changed pixels: {changed}")
    if changed > 50:
        print("PASS: typed text (or IME focus change) visible in field region")
        return 0
    print("FAIL: no visible change in field region — tap missed or input path broken")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
