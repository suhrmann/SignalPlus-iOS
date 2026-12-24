#!/usr/bin/env python3
#
# Fork addition (not part of upstream Signal-iOS).
#
# Writes the AltStore / SideStore source (source.json) for one release, from
# the output of Scripts/SignalPlus/build-sideload-ipa.sh.
#
# AltStore compares the source's appPermissions with the app: they are read
# from the build itself (entitlements, usage descriptions), so they always
# match.
#
#   AltStore/make_source.py <build-dir> <tag> <release-notes-file> > source.json

import datetime
import json
import os
import plistlib
import sys

REPO = "suhrmann/SignalPlus-iOS"

DESCRIPTION = (
    "Signal+ is an unofficial fork of Signal for iOS that adds CarPlay and Siri "
    "messaging. It follows Signal's stable releases. Not affiliated with or "
    "endorsed by Signal.\n\n"
    "Sideloaded builds: Siri needs a paid Apple developer account, push "
    "notifications need your own Signal+ push gateway and APNs key, and CarPlay "
    "is not available (Apple grants it per developer account)."
)


def main():
    build_dir, tag, notes_file = sys.argv[1:4]
    with open(os.path.join(build_dir, "Info.plist"), "rb") as f:
        info = plistlib.load(f)
    with open(notes_file) as f:
        notes = f.read().strip()

    entitlements = set()
    entitlements_dir = os.path.join(build_dir, "entitlements")
    for name in sorted(os.listdir(entitlements_dir)):
        with open(os.path.join(entitlements_dir, name), "rb") as f:
            entitlements.update(plistlib.load(f).keys())

    privacy = {key: value for key, value in info.items() if key.endswith("UsageDescription")}

    download = f"https://github.com/{REPO}/releases/download/{tag}"
    ipa_size = os.path.getsize(os.path.join(build_dir, "SignalPlus.ipa"))

    source = {
        "name": "Signal+",
        "identifier": "io.github.signalplus.source",
        "subtitle": "Unofficial Signal iOS fork · CarPlay · Siri",
        "website": f"https://github.com/{REPO}",
        "apps": [
            {
                "name": "Signal+",
                "bundleIdentifier": info["CFBundleIdentifier"],
                "developerName": "Signal+ (unofficial)",
                "subtitle": "Unofficial Signal iOS fork · CarPlay · Siri",
                "localizedDescription": DESCRIPTION,
                "iconURL": f"{download}/icon.png",
                "tintColor": "#3A76F0",
                "category": "social",
                "versions": [
                    {
                        "version": info["CFBundleShortVersionString"],
                        "buildVersion": info["CFBundleVersion"],
                        "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                        "localizedDescription": notes or tag,
                        "downloadURL": f"{download}/SignalPlus.ipa",
                        "size": ipa_size,
                        "minOSVersion": info.get("MinimumOSVersion", "15.0"),
                    }
                ],
                "appPermissions": {
                    "entitlements": sorted(entitlements),
                    "privacy": privacy,
                },
            }
        ],
        "news": [],
    }
    json.dump(source, sys.stdout, indent=2, ensure_ascii=False)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
