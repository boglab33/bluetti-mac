#!/usr/bin/env python3
"""Lists the translations missing in Resources/Localization.

Keys are the English text. The compiler reports every SwiftUI literal and
String(localized:) (-emit-localized-strings); loc("...") calls (BluettiCore and
a few dynamic labels) are found by a regular expression. For each language the
script prints the keys with no translation and the translations nobody uses.

    tools/check_strings.py            all languages
    tools/check_strings.py uk de      some
"""

import glob
import json
import os
import re
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# Literals SwiftUI sees as keys but nobody reads (chart series ids, digits).
IGNORED = {"", "—", "%", "%lld", "Time", "Power", "Series"}


def source_keys():
    keys = set()
    with tempfile.TemporaryDirectory() as out:
        # Touch nothing: a clean build is needed for every file to be compiled again.
        subprocess.run(["swift", "build", "--build-path", os.path.join(out, "build"),
                        "-Xswiftc", "-emit-localized-strings",
                        "-Xswiftc", "-emit-localized-strings-path", "-Xswiftc", out],
                       cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
        for f in glob.glob(os.path.join(out, "*.stringsdata")):
            for entries in json.load(open(f)).get("tables", {}).values():
                keys.update(e["key"] for e in entries)
    # loc(...) with its arguments (two levels of nested parentheses), then every literal in it:
    # loc("%lld min", m) and loc(big ? "%.0f kW" : "%.1f kW", w) alike.
    call = re.compile(r'\bloc\(((?:[^()"]|"(?:[^"\\]|\\.)*"|\((?:[^()]|\([^()]*\))*\))*)\)')
    literal = re.compile(r'"((?:[^"\\]|\\.)*)"')
    for f in glob.glob(os.path.join(ROOT, "Sources", "**", "*.swift"), recursive=True):
        for m in call.finditer(open(f).read()):
            keys.update(literal.findall(m.group(1)))
    return keys - IGNORED


def translations(lproj):
    found = {}
    for f in glob.glob(os.path.join(lproj, "*.strings")):
        if os.path.basename(f) == "InfoPlist.strings":
            continue
        data = subprocess.run(["plutil", "-convert", "json", "-o", "-", f],
                              check=True, capture_output=True).stdout
        found.update(json.loads(data))
    return found


def main():
    keys = source_keys()
    langs = sys.argv[1:] or sorted(
        os.path.basename(d)[:-6] for d in glob.glob(os.path.join(ROOT, "Resources", "Localization", "*.lproj")))
    for lang in langs:
        if lang == "en":
            continue
        have = translations(os.path.join(ROOT, "Resources", "Localization", f"{lang}.lproj"))
        missing = sorted(keys - have.keys())
        unused = sorted(have.keys() - keys)
        print(f"{lang}: {len(keys) - len(missing)}/{len(keys)} translated")
        for k in missing:
            print(f"  missing: {k!r}")
        for k in unused:
            print(f"  unused:  {k!r}")


if __name__ == "__main__":
    main()
