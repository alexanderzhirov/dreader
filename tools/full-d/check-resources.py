#!/usr/bin/env python3
"""Verify the inputs shared by native media cache fingerprints."""
import hashlib
import json
from pathlib import Path


def sha(path: Path) -> str:
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


root = Path(__file__).resolve().parents[2]
src = root / 'src/reader'
res = root / 'engine-d/resources'
record = (src / 'native_diagrams/record.d').read_text()
spec = (src / 'native_media/spec.d').read_text()

for folder, file, fingerprint in (
    ('mermaid', 'mermaid.pbm', record),
    ('render-libs', 'libraries.pbm', spec),
):
    bundle = res / folder
    digest = sha(bundle / file)
    assert digest == json.loads((bundle / 'manifest.json').read_text())['sha256'], file
    assert digest in fingerprint, file

for name in ('OpenSans-Variable.ttf', 'JetBrainsMono-Regular.ttf'):
    digest = sha(res / 'fonts' / name)
    assert digest in spec, name
    if name == 'JetBrainsMono-Regular.ttf':
        assert digest in record, name

fonts = res / 'math-fonts/manifest.json'
assert sha(fonts) in spec
for font in json.loads(fonts.read_text())['fonts']:
    assert sha(fonts.parent / font['file']) == font['sha256'], font['file']

print('Full D media cache resource fingerprints PASS')
