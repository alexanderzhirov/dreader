#!/usr/bin/env python3
"""Generate compact, independent Unicode 16.0 extended grapheme properties.

Use the four original Unicode UCD files: GraphemeBreakProperty.txt,
emoji-data.txt, DerivedCoreProperties.txt, GraphemeBreakTest.txt. No Unicode
library implementation or external runtime is used.
"""
from pathlib import Path
import hashlib
import sys

if len(sys.argv) != 2:
    raise SystemExit("usage: generate-grapheme.py UCD_DIRECTORY")
source = Path(sys.argv[1])
root = Path(__file__).resolve().parents[1]
files = ("GraphemeBreakProperty.txt", "emoji-data.txt",
         "DerivedCoreProperties.txt", "GraphemeBreakTest.txt")
raw = {name: (source / name).read_bytes() for name in files}
for name in files:
    version = b"Emoji Version 16.0" if name == "emoji-data.txt" else b"-16.0.0.txt"
    if version not in raw[name][:1024]:
        raise SystemExit(f"Unexpected Unicode version: {name}")

gcb = ["Other", "CR", "LF", "Control", "Extend", "ZWJ",
       "Regional_Indicator", "Prepend", "SpacingMark", "L", "V", "T", "LV", "LVT"]
incb = ["None", "Consonant", "Extend", "Linker"]
props = bytearray(0x110000)

def rows(name):
    for line in raw[name].decode("utf-8").splitlines():
        line = line.partition("#")[0].strip()
        if line:
            yield [part.strip() for part in line.split(";")]

def assign(code_range, mask, value):
    limits = code_range.split("..")
    start, end = int(limits[0], 16), int(limits[-1], 16) + 1
    for i in range(start, end):
        props[i] = (props[i] & ~mask) | value

for cp, name in rows("GraphemeBreakProperty.txt"):
    # The Hangul syllable LV/LVT distinction is algorithmic in UAX #29.
    if name not in ("LV", "LVT"):
        assign(cp, 0x0f, gcb.index(name))
for cp, name in rows("emoji-data.txt"):
    if name == "Extended_Pictographic":
        assign(cp, 0x10, 0x10)
for row in rows("DerivedCoreProperties.txt"):
    if row[1] == "InCB":
        assign(row[0], 0x60, incb.index(row[2]) << 5)

ranges = []
i = 0
while i < len(props):
    v = props[i]
    j = i + 1
    while j < len(props) and props[j] == v:
        j += 1
    if v:
        ranges.append((i, j - 1, v))
    i = j

header = """// Generated Unicode 16.0.0 property data. Do not edit.
// Sources: Unicode Character Database and Emoji Data, © 2024 Unicode, Inc.
// License: engine-d/vendor/licenses/Unicode-3.0.txt.
"""
header += "\n".join(f"// {name}: SHA256 {hashlib.sha256(raw[name]).hexdigest()}" for name in files[:3])
text = [header, "module pbengine.webplatform.grapheme.unicode16;",
        "package struct PropertyRange { uint first, last; ubyte bits; }",
        f"package immutable PropertyRange[{len(ranges)}] ranges = ["]
for i in range(0, len(ranges), 3):
    text.append("    " + " ".join(f"PropertyRange(0x{a:X},0x{b:X},0x{v:02X})," for a,b,v in ranges[i:i+3]))
text.append("];\n")
(root / "src/pbengine/webplatform/grapheme/unicode16.d").write_text("\n".join(text))

# Preserve every normative test as compact source data for the native test.
# Convert the original boundary markers to ASCII delimiters, no comments needed.
test_cases = [line.partition("#")[0].strip() for line in raw[files[3]].decode("utf-8").splitlines()]
test_cases = [line.replace("÷", "/").replace("×", "*") for line in test_cases if line]
fixture = ["# Unicode 16.0.0 GraphemeBreakTest, © 2024 Unicode, Inc.",
           "# Unicode-3.0.txt license retained with source.",
           "# SHA256 original: " + hashlib.sha256(raw[files[3]]).hexdigest(),
           "# / marks a boundary, * marks no boundary."] + test_cases
(root / "tests/data/grapheme-16.txt").write_text("\n".join(fixture) + "\n")
print(f"Unicode 16: {len(ranges)} compressed ranges, {len(test_cases)} conformance cases")
