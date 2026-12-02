#!/usr/bin/env python3
"""Select an available iPhone simulator compatible with the deployment target."""
import argparse
import json
import re
import subprocess
import sys


def select_iphone(payload, minimum_ios, *, ios_major=None):
    candidates = []
    for runtime, devices in payload.get("devices", {}).items():
        match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+)-(\d+)(?:-(\d+))?", runtime)
        if not match:
            continue
        version = tuple(int(part or 0) for part in match.groups())
        if version[:2] < minimum_ios or (ios_major is not None and version[0] != ios_major):
            continue
        for device in devices:
            device_type = device.get("deviceTypeIdentifier")
            if (device.get("isAvailable") is True and isinstance(device_type, str)
                    and device_type.startswith("com.apple.CoreSimulator.SimDeviceType.iPhone-") and device.get("udid")):
                candidates.append((version, device_type, device["udid"]))
    if not candidates:
        if ios_major is not None:
            raise ValueError(f"No available iPhone simulator on iOS {ios_major}.x; a newer major cannot verify compatibility")
        raise ValueError(f"No available iPhone simulator with iOS {minimum_ios[0]}.{minimum_ios[1]} or newer")
    return (min(candidates) if ios_major is not None else max(candidates))[2]


def available_iphone(minimum_ios, *, ios_major=None):
    output = subprocess.run(
        ["xcrun", "simctl", "list", "devices", "available", "--json"],
        check=True, capture_output=True, text=True,
    )
    return select_iphone(json.loads(output.stdout), minimum_ios, ios_major=ios_major)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    versions = parser.add_mutually_exclusive_group()
    versions.add_argument("--minimum-ios", help="select the newest available runtime at or above major.minor (default 18.0)")
    versions.add_argument("--ios-major", type=int, help="select the oldest installed iPhone runtime within this major only")
    args = parser.parse_args()
    minimum_ios = args.minimum_ios or (f"{args.ios_major}.0" if args.ios_major is not None else "18.0")
    if not re.fullmatch(r"\d+\.\d+", minimum_ios):
        parser.error("--minimum-ios must use major.minor format")
    minimum = tuple(int(part) for part in minimum_ios.split("."))
    try:
        print(available_iphone(minimum, ios_major=args.ios_major))
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        print(f"Simulator selection failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
