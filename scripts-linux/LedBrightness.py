#!/usr/bin/env python3
"""LedBrightness.py
Dim every OpenRGB device when the screens go off, restore the exact previous
state when they come back on.

Usage:
    LedBrightness.py dim      [percent]   # default 25
    LedBrightness.py restore

How it works:
  dim     -> snapshots each device's current mode + colors into an OpenRGB
             profile, then re-applies every color scaled by percent/100.
             OpenRGB's modes on this hardware (Corsair DRAM/Commander, Gigabyte
             X570S, ROG Strix 3090) expose no brightness parameter, so dimming
             is done by scaling the RGB values.
  restore -> loads the snapshot profile.
  A marker file keeps repeated dim calls from snapshotting an already-dimmed
  state.
"""

import json
import os
import subprocess
import sys

PROFILE = "led-brightness-snapshot"
MARKER = os.path.expanduser("~/.cache/led-brightness/dimmed")
PROFILE_PATHS = (
    f"/etc/openrgb/profiles/{PROFILE}.json",
    os.path.expanduser(f"~/.config/OpenRGB/profiles/{PROFILE}.json"),
    os.path.expanduser(f"~/.config/openrgb/profiles/{PROFILE}.json"),
)


def openrgb(*args):
    return subprocess.run(["openrgb", *args], capture_output=True, text=True, timeout=60)


def snapshot_path():
    for path in PROFILE_PATHS:
        if os.path.exists(path):
            return path
    return None


def snapshot():
    res = openrgb("--save-profile", PROFILE)
    if res.returncode != 0:
        print(f"openrgb --save-profile failed: {res.stderr.strip()}", file=sys.stderr)
        return None
    return snapshot_path()


def devices():
    path = snapshot_path()
    if not path:
        return None
    with open(path) as fh:
        data = json.load(fh)
    return data.get("controllers") or data.get("devices") or []


def scale(color, percent):
    # OpenRGB profiles store RGBColor as little-endian: low byte is red.
    r, g, b = color & 0xFF, (color >> 8) & 0xFF, (color >> 16) & 0xFF
    scaled = [int(channel * percent / 100 + 0.5) for channel in (r, g, b)]
    return "%02x%02x%02x" % tuple(scaled)


def dim(percent):
    if not 0 <= percent <= 100:
        print("percent must be 0-100", file=sys.stderr)
        return 1
    if os.path.exists(MARKER):
        print("LEDs already dimmed, snapshot left alone")
        return 0

    path = snapshot()
    if not path:
        return 1
    controllers = devices()
    if not controllers:
        print("no OpenRGB devices in snapshot", file=sys.stderr)
        return 1

    changed = 0
    for index, controller in enumerate(controllers):
        colors = controller.get("colors") or []
        if not colors:
            continue
        dimmed = [scale(color, percent) for color in colors]
        if set(dimmed) == {scale(color, 100) for color in colors}:
            continue
        res = openrgb("-d", str(index), "-c", ",".join(dimmed))
        if res.returncode == 0:
            changed += 1
        else:
            print(
                f"device {index} ({controller.get('name')}): {res.stderr.strip()}",
                file=sys.stderr,
            )
    os.makedirs(os.path.dirname(MARKER), exist_ok=True)
    with open(MARKER, "w") as fh:
        fh.write(f"{percent}\n")
    print(f"Dimmed {changed} of {len(controllers)} OpenRGB devices to {percent}%")
    return 0


def restore():
    if not os.path.exists(MARKER):
        print("LEDs were not dimmed, nothing to restore")
        return 0
    if not snapshot_path():
        print("no snapshot profile found", file=sys.stderr)
        return 1
    res = openrgb("--profile", PROFILE)
    if res.returncode != 0:
        print(f"openrgb --profile failed: {res.stderr.strip()}", file=sys.stderr)
        return 1
    os.remove(MARKER)
    print("Restored LED state from snapshot")
    return 0


def main():
    action = (sys.argv[1] if len(sys.argv) > 1 else "").lower()
    if action == "dim":
        percent = int(sys.argv[2]) if len(sys.argv) > 2 else 25
        return dim(percent)
    if action == "restore":
        return restore()
    print(__doc__)
    return 1


if __name__ == "__main__":
    sys.exit(main())
