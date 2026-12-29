#!/usr/bin/env python3
"""Checks that every string the iOS app shows is in the String Catalog with a Romanian translation.

Reads the keys the Swift compiler extracted during the last build (*.stringsdata under build/ios),
so run it after a build; scripts/check-ios.sh does. Prints what is missing and exits with 1.
"""
import json
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parent.parent
catalogue = json.loads((root / "ios/Merinde/Localizable.xcstrings").read_text())["strings"]
build = root / "build/ios/Build/Intermediates.noindex/Merinde.build"
files = [f for f in build.glob("Debug-iphonesimulator/Merinde.build/Objects-normal/*/*.stringsdata")]
if not files:
    sys.exit("no build found under build/ios: build the app first")


def translated(entry, language):
    """True when the entry has a finished text, or finished plural forms, in the language."""
    localization = entry.get("localizations", {}).get(language, {})
    if localization.get("stringUnit", {}).get("state") == "translated":
        return True
    plural = localization.get("variations", {}).get("plural", {})
    needed = {"one", "few", "other"} if language == "ro" else {"one", "other"}
    return needed <= {form for form, unit in plural.items() if unit["stringUnit"]["state"] == "translated"}


used = {}
for file in files:
    data = json.loads(file.read_text())
    if not pathlib.Path(data["source"]).exists():
        continue  # left over from a deleted file
    for entry in data.get("tables", {}).get("Localizable", []):
        used.setdefault(entry["key"], pathlib.Path(data["source"]).name)

missing = sorted((source, key) for key, source in used.items() if key and not translated(catalogue.get(key, {}), "ro"))
for source, key in missing:
    print(f"no Romanian: {source}: {key!r}")
for key in sorted(set(catalogue) - set(used)):
    print(f"note: unused in the catalogue: {key!r}")
print(f"strings: {len(used)} used, {len(missing)} missing")
sys.exit(1 if missing else 0)
