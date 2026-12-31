#!/usr/bin/env python3
"""Checks that every string the iOS app shows is in the String Catalog with a Romanian translation, and that no line
breaks inside "s-a": Romanian needs U+2011 there, the hyphen that doesn't break.

Reads the keys the Swift compiler extracted during the last build (*.stringsdata under build/ios),
so run it after a build; scripts/check-ios.sh does. Prints what is missing and exits with 1.
"""
import json
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
catalogue = json.loads((root / "ios/Merinde/Localizable.xcstrings").read_text())["strings"]
build = root / "build/ios/Build/Intermediates.noindex/Merinde.build"


def newest(files):
    """What the compiler extracted from each source file the last time. A build for another architecture leaves its own
    beside it, with the texts as they were then."""
    kept = {}
    for file in sorted(files, key=lambda file: file.stat().st_mtime_ns):
        data = json.loads(file.read_text())
        kept[data["source"]] = data
    # Without those left over from a deleted file.
    return [data for source, data in kept.items() if pathlib.Path(source).exists()]


extracted = newest(build.glob("Debug-iphonesimulator/Merinde.build/Objects-normal/*/*.stringsdata"))
if not extracted:
    sys.exit("no build found under build/ios: build the app first")


def translated(entry, language):
    """True when the entry has a finished text, or finished plural forms, in the language."""
    localization = entry.get("localizations", {}).get(language, {})
    if localization.get("stringUnit", {}).get("state") == "translated":
        return True
    plural = localization.get("variations", {}).get("plural", {})
    needed = {"one", "few", "other"} if language == "ro" else {"one", "other"}
    return needed <= {form for form, unit in plural.items() if unit["stringUnit"]["state"] == "translated"}


def texts(entry):
    """Every text below this, also those of the plural forms."""
    for key, value in entry.items():
        if key == "stringUnit":
            yield value["value"]
        elif isinstance(value, dict):
            yield from texts(value)


used = {}
for data in extracted:
    for entry in data.get("tables", {}).get("Localizable", []):
        used.setdefault(entry["key"], pathlib.Path(data["source"]).name)

missing = sorted((source, key) for key, source in used.items() if key and not translated(catalogue.get(key, {}), "ro"))
for source, key in missing:
    print(f"no Romanian: {source}: {key!r}")
breaking = [text for entry in catalogue.values() for text in texts(entry.get("localizations", {}).get("ro", {}))
            if re.search(r"[^\W\d_]-[^\W\d_]", text)]
for text in breaking:
    print(f"a line can break at the hyphen, use U+2011: {text!r}")
for key in sorted(set(catalogue) - set(used)):
    print(f"note: unused in the catalogue: {key!r}")
print(f"strings: {len(used)} used, {len(missing)} missing")
sys.exit(1 if missing or breaking else 0)
