"""Writes the AltStore / SideStore source file that points at the latest build.
Usage: python3 Scripts/make_source.py <owner/repo> <version> <ipa path> <output.json>"""
import datetime
import json
import os
import sys


def main(repo: str, version: str, ipa: str, out: str) -> None:
    release = f"https://github.com/{repo}/releases/download/latest"
    source = {
        "name": "Lazy Keyboard test builds",
        "identifier": "app.lazykeyboard.source",
        "sourceURL": f"{release}/altstore-source.json",
        "apps": [
            {
                "name": "Lazy Keyboard",
                "bundleIdentifier": "app.lazykeyboard",
                "developerName": repo.split("/")[0],
                "subtitle": "Keyboard with AI dictation",
                "localizedDescription": "A keyboard that forgives sloppy thumbs, with dictation "
                                        "through on-device models or your own API key.",
                "iconURL": f"https://raw.githubusercontent.com/{repo}/main/Docs/icon.png",
                "tintColor": "#2E5CF6",
                "versions": [
                    {
                        "version": version,
                        "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                        "localizedDescription": "Automatic test build.",
                        "downloadURL": f"{release}/LazyKeyboard.ipa",
                        "size": os.path.getsize(ipa),
                        "minOSVersion": "17.0",
                    }
                ],
                "appPermissions": {
                    "entitlements": ["com.apple.security.application-groups"],
                    "privacy": {
                        "NSMicrophoneUsageDescription": "Records your voice only while you dictate.",
                        "NSSpeechRecognitionUsageDescription": "Optional on-device transcription.",
                    },
                },
            }
        ],
        "news": [],
    }
    with open(out, "w", encoding="utf-8") as f:
        json.dump(source, f, indent=2)


if __name__ == "__main__":
    main(*sys.argv[1:5])
