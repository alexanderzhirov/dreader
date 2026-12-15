#!/usr/bin/env python3
"""Regenerate inline delimiter punctuation/symbol intervals (Unicode 16.0.0)."""
from pathlib import Path
import unicodedata as u
if u.unidata_version != '16.0.0':
    raise RuntimeError('Use Python with Unicode 16.0.0 data')
p = Path(__file__).resolve().parents[1] / 'src/reader/markdown/native/inline_unicode.d'
begin = None
intervals = []
for cp in range(0x110000):
    selected = u.category(chr(cp))[0] in 'PS'
    if selected and begin is None:
        begin = cp
    elif not selected and begin is not None:
        intervals.append((begin, cp - 1))
        begin = None
if begin is not None:
    intervals.append((begin, 0x10FFFF))
source = p.read_text()
marker = 'private immutable uint[2][] intervals = [\n'
head, old = source.split(marker, 1)
_, tail = old.split('];', 1)
values = [f'[0x{a:x},0x{b:x}]' for a, b in intervals]
rows = ['    ' + ', '.join(values[i:i+5]) + ',' for i in range(0, len(values), 5)]
result = head + marker + '\n'.join(rows) + '\n];' + tail
# Do not modify the hand-written functions below the generated table.
p.write_text(result)
