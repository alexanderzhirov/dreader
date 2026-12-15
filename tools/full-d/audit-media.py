#!/usr/bin/env python3
"""Audit statically linked production D executables and focused test builds."""
from pathlib import Path
import json
import hashlib
import re
import subprocess
import sys

out = Path(sys.argv[1])
mode = sys.argv[2]
rows = {}
all_names = (
    'pb740-native-media-worker', 'pb740-native-media-diagnostic',
    'pb740-native-reader', 'session-test', 'session-profile', 'queue-concurrency', 'warm-mermaid-test',
    'warm-highlight-test', 'provider-test', 'images-test',
    'markdown_test', 'markdown_differential_test',
    'markdown_benchmark', 'markdown_reference_test',
    'native_diagrams_test', 'native_media_test', 'warm_diagrams_test', 'navigation_test',
)
phase = sys.argv[3] if len(sys.argv) > 3 else 'all'
phase_names = {
    'all': all_names,
    '--reader-only': ('pb740-native-reader',),
    '--session-only': ('pb740-native-reader', 'session-test', 'session-profile', 'queue-concurrency', 'warm-mermaid-test',
                       'warm-highlight-test', 'provider-test', 'images-test'),
    '--core-only': ('markdown_test', 'navigation_test', 'native_diagrams_test', 'native_media_test', 'warm_diagrams_test'),
    '--markdown-reference-only': ('markdown_test', 'markdown_differential_test',
                                  'markdown_benchmark', 'markdown_reference_test'),
}
for name in phase_names[phase]:
    path = out / name
    elf = subprocess.check_output(['readelf', '-h', '-l', '-d', '-V', '-A', str(path)], text=True)
    undefined = subprocess.check_output(['nm', '-u', str(path)], text=True)
    defined = subprocess.check_output(['nm', '--defined-only', str(path)], text=True)
    exported = subprocess.check_output(['nm', '-g', '--defined-only', str(path)], text=True)
    (out / (name + '.elf')).write_text(elf)
    (out / (name + '.undefined')).write_text(undefined)
    needed = re.findall(r'Shared library: \[([^\]]+)\]', elf)
    assert not any(re.search(r'quickjs|md4c|pb740_renderer|pb740_diagrams|druntime|phobos|libstdc\+\+|libc\+\+|libssl|libcrypto', x, re.I)
                   for x in needed), (name, needed)
    # Druntime may use dlopen/dlsym for local runtime/TLS handling, but a
    # rendering-only application must not link direct networking functions.
    forbidden = re.findall(r'\b(?:socket|socketpair|connect|getaddrinfo|getnameinfo|gethostbyname|gethostbyaddr|accept|accept4|send|sendto|sendmsg|recv|recvfrom|recvmsg|bind|listen|curl_\w+)@', undefined)
    assert not forbidden, (name, forbidden)
    assert re.search(r'\b_d_run_main\b', defined), (name, 'missing initialized D runtime')
    assert not re.search(r'\b(?:_d_|_D[0-9])\w+', undefined), (name, 'unlinked D runtime symbols')
    if name not in ('markdown_differential_test', 'markdown_benchmark', 'markdown_reference_test'):
        assert not re.search(r'\b(?:md_parse|entity_lookup)\b', defined), (name, 'MD4C linked in production')
        worker = name == 'pb740-native-media-worker'
        quickjs_linked = bool(re.search(r'\b(?:JS_NewRuntime|JS_Eval|JS_NewContext|JS_Call|qjs_bridge_)', defined))
        assert quickjs_linked == worker, (name, 'QuickJS in wrong binary or missing')
        # The pinned core itself has local data symbol js_std_class_def;
        # capability imports and exported quickjs-libc functions are prohibited.
        assert not re.search(r'\b(?:js_std_\w+|js_os_\w+|js_init_module_(?:std|os))\b', exported + undefined), (name, 'QuickJS std/os capability')
        assert bool(re.search(r'_D8pbengine8jsbridge', defined)) == worker, (name, 'renderer JS bridge must remain in worker')
        if worker or name == 'pb740-native-reader':
            assert b'quickjs-mermaid-v1' in path.read_bytes(), (name, 'cache version')
    versions = sorted(set(re.findall(r'Name: GLIBC_([\d.]+)', elf)),
                      key=lambda x: tuple(map(int, x.split('.'))))
    if mode == 'arm':
        assert re.search(r'Flags:\s+0x5000200\b', elf), name
        assert 'Requesting program interpreter: /lib/ld-linux.so.3' in elf, name
        assert 'VFPv4' in elf, name
        assert versions and tuple(map(int, versions[-1].split('.'))) <= (2, 18), (name, versions[-1])
    rows[name] = {
        'dependencies': needed,
        'max_glibc': versions[-1] if versions else None,
        'bytes': path.stat().st_size,
        'sha256': hashlib.sha256(path.read_bytes()).hexdigest(),
        'runtime_statically_linked': True,
        'network_symbols': forbidden,
        'quickjs_linked': name == 'pb740-native-media-worker',
        'dynamic_loader_symbols': re.findall(r'\b(?:dlopen|dlsym)@', undefined),
    }
report = 'abi-report.json' if phase == 'all' else f'abi-report-{phase[2:]}.json'
(out / report).write_text(json.dumps({
    'passed': True, 'mode': mode, 'runtime': 'full D', 'phase': phase, 'executables': rows,
}, indent=2) + '\n')
print('Full D media ELF audit PASS')
