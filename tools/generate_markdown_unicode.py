#!/usr/bin/env python3
"""Regenerate only the compile-time Unicode tables for Markdown slugs.
No Python dependency at runtime/build; optional regeneration with Unicode 16.0.0.
"""
import unicodedata as u
from pathlib import Path
if u.unidata_version != "16.0.0":
    raise RuntimeError("Use Python with Unicode data 16.0.0 to reproduce the checked-in tables")
source = Path(__file__).resolve().parents[1] / "src/reader/markdown/unicode.d"
prefix = source.read_text().split("private immutable uint[2][", 1)[0]
ranges = []
start = None
for cp in range(0x110000):
    keep = u.category(chr(cp))[0] in "LMN"
    if keep and start is None:
        start = cp
    if not keep and start is not None:
        ranges.append((start, cp - 1))
        start = None
if start is not None:
    ranges.append((start, 0x10FFFF))
cases = []
begin = end = delta = None
for cp in range(0x110000):
    lc = chr(cp).lower()
    if len(lc) == 1 and ord(lc) != cp:
        d = ord(lc) - cp
        if begin is not None and cp == end + 1 and d == delta:
            end = cp
        else:
            if begin is not None:
                cases.append((begin, end, delta))
            begin = end = cp
            delta = d
    elif begin is not None:
        cases.append((begin, end, delta))
        begin = end = delta = None
if begin is not None:
    cases.append((begin, end, delta))

def rows(items, per):
    return "\n".join("    " + "".join(f"{v}, " for v in items[i:i + per])
                     for i in range(0, len(items), per))

result = prefix + f"private immutable uint[2][{len(ranges)}] letterNumbers = [\n"
result += rows([f"[0x{a:X}, 0x{b:X}]" for a, b in ranges], 4) + "\n];\n"
result += "private struct LowerRange { uint start, end; int delta; }\n"
result += f"private immutable LowerRange[{len(cases)}] lowerRanges = [\n"
result += rows([f"LowerRange(0x{a:X},0x{b:X},{d})" for a, b, d in cases], 3) + "\n];\n"
source.write_text(result)
