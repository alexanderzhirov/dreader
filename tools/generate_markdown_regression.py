#!/usr/bin/env python3
"""Deterministic local GFM and mixed-block regression corpus (no downloaded input)."""
from itertools import product
from pathlib import Path
import argparse
import random

def gfm():
    headers = ['a|b', '|a||c|', 'header', 'a \\| b | c', '| `x|y` | z |',
               '| `x\\|y` | z |', '[a](folder/a.md)|b', '| |']
    delimiters = ['--|--', '|---|---|---|', '|:--|--:|', '|:-:|',
                  '    |--|--|', '  \t|--|--|', '|--||--|', ':|:']
    bodies = ['x|y', 'x| |y', 'no pipes\n# heading', '```\ncode\n```',
              'x\\|y | z', '| a\\\\|b | c |', '---\ntext', '    code',
              '- item', '> quote']
    for prefix, mark, suffix in product(
        ['- ', '+ ', '* ', '1. ', '2. ', ' -  ', '  - ', '\t- '],
        ['[x]', '[X]', '[ ]', '[X]bad', '[x] ', ' [x] ', '[ ]  '],
        ['', 'foo', '> quote', '# head', 'foo\n  bar', 'foo\n\n  bar', 'foo\n- [x] next']
    ):
        yield prefix + mark + suffix + '\n'
    for i, (header, delimiter, body) in enumerate(product(headers, delimiters, bodies)):
        if i % 5:
            continue
        document = header + '\n' + delimiter + '\n' + body + '\n'
        yield document
        yield '\n'.join('> ' + line for line in document.splitlines()) + '\n'
        yield '- ' + document.replace('\n', '\n  ')[:-2]

def mixed():
    rng = random.Random(740)
    f = '`' * 3
    samples = ['plain prose', 'another sentence', '--', '---', '===', '# h', '## h',
               '###', f, '~~~', f+'md', '- item', '+ item', '* item', '1. ordered',
               '2. two', '-', '- [x] foo', '- [ ]', '> quote', '> # head', '>',
               '>> deep', '> - item', '> '+f, '- > nested', '- '+f, '|a|b|',
               '|--|--|', '| x | y |', '[r]: /path', '[r]', '']
    for _ in range(1400):
        lines = []
        for _ in range(rng.randrange(2, 9)):
            indent = rng.choices(['', ' ', '  ', '   ', '    ', '\t', '  \t'],
                                 [10, 2, 3, 2, 3, 1, 1])[0]
            lines.append(indent + rng.choice(samples))
        yield '\n'.join(lines) + '\n'

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('output', type=Path)
    args = ap.parse_args()
    for kind, cases in [('gfm', gfm()), ('mixed', mixed())]:
        target = args.output / kind
        target.mkdir(parents=True, exist_ok=True)
        n = 0
        for n, source in enumerate(cases, 1):
            (target / f'example-{kind}-{n:04d}.md').write_bytes(source.encode('utf-8'))
        print(f'{kind}: {n} examples ({target})')

if __name__ == '__main__':
    main()
